import Foundation
import SQLite3
import Synchronization
import Testing

@testable import KumoLogic

/// THUMB-2 and the gate half of THUMB-3: a request that reaches the app while
/// its Account is not ready waits, and a system cancel ends it at once even
/// then.
@Suite("Thumbnail waits")
struct ThumbnailWaitTests {
  @Test("THUMB-2: a request waits until the app answers")
  func requestWaitsUntilTheAccountIsReady() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let record = try await signInFirstAccount(harness)
    let video = try #require(
      try await harness.engine.readRow(at: "Videos/large-test-pattern.mp4"))
    let imageHandle = try #require(harness.fixture.imageFileHandle)

    let waiting = makeUnreadyEngine(harness, domainIdentifier: record.domainIdentifier)
    let router = ExtensionRequestRouter(engine: waiting, appDescription: "Kumo")
    let answer = Mutex<SocketAnswer?>(nil)
    let call = Task {
      let value = await router.handle(
        .fetchThumbnails(
          id: UUID(),
          domain: record.domainIdentifier,
          items: [video.identifier.hex]
        ),
        send: ignoreProgress
      )
      answer.withLock { $0 = value }
    }
    try await Task.sleep(for: .milliseconds(300))
    #expect(
      answer.withLock { $0 } == nil,
      "the request was answered before the Account was ready")

    try await waiting.resume(record)
    _ = await call.value
    guard case .thumbnails(_, let images) = answer.withLock({ $0 }) else {
      Issue.record("the waiting request did not answer with thumbnails")
      return
    }
    #expect(images.first?.data == harness.fixture.images[imageHandle]?.preview)
  }

  @Test("THUMB-2: a failed resume fails a held request instead of parking it forever")
  func failedResumeFailsAHeldRequest() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let record = try await signInFirstAccount(harness)
    let video = try #require(
      try await harness.engine.readRow(at: "Videos/large-test-pattern.mp4"))
    // A client whose node fetch fails, as an offline resume does.
    let failing = RecordingMegaFactory(
      server: harness.server,
      fetchError: .mega(code: -3, message: "offline")
    )
    let waiting = makeUnreadyEngine(
      harness,
      domainIdentifier: record.domainIdentifier,
      megaFactory: failing
    )
    let router = ExtensionRequestRouter(engine: waiting, appDescription: "Kumo")
    let domain = record.domainIdentifier
    let answer = Mutex<SocketAnswer?>(nil)
    let call = Task {
      let value = await router.handle(
        .fetchThumbnails(
          id: UUID(),
          domain: domain,
          items: [video.identifier.hex]
        ),
        send: ignoreProgress
      )
      answer.withLock { $0 = value }
    }
    try await waitUntilParked(at: waiting)

    do {
      try await waiting.resume(record)
      Issue.record("the failed fetch resumed the Account")
    } catch {
      // The resume fails; the held request must not stay parked.
    }

    #expect(
      await waitUntil { answer.withLock { $0 } != nil },
      "the failed resume left the request parked at the gate")
    guard case .failure? = answer.withLock({ $0 }) else {
      Issue.record("the held request did not fail with a retryable error")
      return
    }
    #expect(await waiting.thumbnailWaiters.isEmpty)
    _ = await call.value
  }

  @Test("THUMB-2: a resume whose store migration fails releases a held request")
  func failedMigrationFailsAHeldRequest() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let record = try await signInFirstAccount(harness)
    let video = try #require(
      try await harness.engine.readRow(at: "Videos/large-test-pattern.mp4"))
    // A store a newer build wrote fails the migration before the resume's own
    // failure path, so only the attempt's release can free the request.
    markStoreAsNewerThanThisBuild(
      harness.storeDirectory.appendingPathComponent("\(record.domainIdentifier).sqlite"))

    let waiting = makeUnreadyEngine(harness, domainIdentifier: record.domainIdentifier)
    let router = ExtensionRequestRouter(engine: waiting, appDescription: "Kumo")
    let domain = record.domainIdentifier
    let answer = Mutex<SocketAnswer?>(nil)
    let call = Task {
      let value = await router.handle(
        .fetchThumbnails(
          id: UUID(),
          domain: domain,
          items: [video.identifier.hex]
        ),
        send: ignoreProgress
      )
      answer.withLock { $0 = value }
    }
    try await waitUntilParked(at: waiting)

    do {
      try await waiting.resume(record)
      Issue.record("the missing store resumed the Account")
    } catch {
      // The migration fails; the held request must not stay parked.
    }

    #expect(
      await waitUntil { answer.withLock { $0 } != nil },
      "the failed migration left the request parked at the gate")
    guard case .failure? = answer.withLock({ $0 }) else {
      Issue.record("the held request did not fail with a retryable error")
      return
    }
    #expect(await waiting.thumbnailWaiters.isEmpty)
    _ = await call.value
  }

  @Test("THUMB-3: a cancel ends a request held at the engine gate at once")
  func cancelEndsARequestWaitingAtTheGate() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let record = try await signInFirstAccount(harness)
    let video = try #require(
      try await harness.engine.readRow(at: "Videos/large-test-pattern.mp4"))
    let waiting = makeUnreadyEngine(harness, domainIdentifier: record.domainIdentifier)
    let router = ExtensionRequestRouter(engine: waiting, appDescription: "Kumo")
    let domain = record.domainIdentifier
    let callID = UUID()
    let answer = Mutex<SocketAnswer?>(nil)
    let call = Task {
      let value = await router.handle(
        .fetchThumbnails(id: callID, domain: domain, items: [video.identifier.hex]),
        send: ignoreProgress
      )
      answer.withLock { $0 = value }
    }
    try await waitUntilParked(at: waiting)

    #expect(
      await router.handle(
        .cancelThumbnails(id: callID, domain: domain), send: ignoreProgress)
        == .cancelled(id: callID))
    #expect(
      await waitUntil { answer.withLock { $0 } != nil },
      "the cancelled request stayed parked at the gate")
    #expect(answer.withLock { $0 } == .cancelled(id: callID))
    #expect(
      await waiting.thumbnailWaiters.isEmpty,
      "the gate still holds the cancelled call")
    _ = await call.value
  }

  @Test("THUMB-3: a cancel that arrives before the request still ends it at the gate")
  func cancelThatArrivesBeforeTheRequestEndsIt() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let record = try await signInFirstAccount(harness)
    let video = try #require(
      try await harness.engine.readRow(at: "Videos/large-test-pattern.mp4"))
    let waiting = makeUnreadyEngine(harness, domainIdentifier: record.domainIdentifier)
    let router = ExtensionRequestRouter(engine: waiting, appDescription: "Kumo")
    let domain = record.domainIdentifier
    let callID = UUID()

    // The cancel reaches the app before the fetch, as two socket connections can
    // arrive in either order.
    #expect(
      await router.handle(
        .cancelThumbnails(id: callID, domain: domain), send: ignoreProgress)
        == .cancelled(id: callID))
    #expect(
      await router.handle(
        .fetchThumbnails(id: callID, domain: domain, items: [video.identifier.hex]),
        send: ignoreProgress
      ) == .cancelled(id: callID))
    #expect(await waiting.thumbnailWaiters.isEmpty)
  }

  /// Waits for a request to park at the gate of an engine that is not ready.
  private func waitUntilParked(at engine: AccountEngine) async throws {
    try await eventually("the request did not park at the gate") {
      await engine.thumbnailWaiters.count == 1
    }
  }

  private func waitUntil(
    timeout: TimeInterval = 2,
    _ condition: () -> Bool
  ) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
  }
}

/// Stamps the store with a schema a newer build wrote, so this build's migration
/// refuses it (ADR-0004).
func markStoreAsNewerThanThisBuild(_ url: URL) {
  var handle: OpaquePointer?
  guard sqlite3_open(url.path, &handle) == SQLITE_OK, let handle else {
    Issue.record("could not open \(url.path) to stamp its schema")
    return
  }
  defer { sqlite3_close(handle) }
  let newer = ItemStoreWriter.schemaVersion + 1
  guard sqlite3_exec(handle, "PRAGMA user_version = \(newer)", nil, nil, nil) == SQLITE_OK else {
    Issue.record("could not stamp the store's schema")
    return
  }
}
