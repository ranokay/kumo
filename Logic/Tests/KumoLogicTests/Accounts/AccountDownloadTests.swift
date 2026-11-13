import Foundation
import KumoLogic
import KumoMegaFake
import SQLite3
import Testing

@Suite("Account downloads")
struct AccountDownloadTests {
  @Test("OPEN-1: a fetch forwards to the app and hands back a staged clone")
  func aFetchForwardsToTheAppAndHandsBackAStagedClone() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let signedIn = try await signIn(harness)
    let row = signedIn.row
    harness.server.downloads.stall(row.handle)
    let router = ExtensionRequestRouter(engine: harness.engine, appDescription: "Kumo")

    let id = UUID()
    let recorder = ProgressRecorder()
    let call = Task {
      await router.handle(
        .fetchContents(id: id, domain: harness.engine.domainIdentifier, item: row.identifier.hex),
        send: { recorder.record($0) }
      )
    }
    #expect(await harness.server.downloads.waitUntilStalled(row.handle))
    try await eventually { recorder.events.contains(.download(id: id, transferred: 0, total: 76)) }
    harness.server.downloads.resume(row.handle)

    guard case .contents(let answerID, let path, let handle) = await call.value else {
      Issue.record("expected contents")
      return
    }
    #expect(answerID == id)
    #expect(recorder.events.first == .started(id: id))
    #expect(handle == row.handle.hex)
    #expect(FileManager.default.contents(atPath: path) == harness.fixture.fileContents[row.handle])
    #expect(
      URL(fileURLWithPath: path).deletingLastPathComponent().path
        == harness.downloadsDirectory.appendingPathComponent("Handoff").path
    )
    #expect(
      !FileManager.default.fileExists(
        atPath: harness.downloadsDirectory.appendingPathComponent(row.identifier.hex).path),
      "the served call left the staged source behind"
    )
  }

  @Test("OPEN-5: a download with no progress for 30 seconds fails its call")
  func aDownloadWithNoProgressForThirtySecondsFailsItsCall() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let signedIn = try await signIn(harness)
    harness.server.downloads.stall(signedIn.row.handle)
    let router = ExtensionRequestRouter(engine: harness.engine, appDescription: "Kumo")
    let recorder = ProgressRecorder()

    let call = Task {
      await router.handle(
        .fetchContents(
          id: UUID(), domain: harness.engine.domainIdentifier, item: signedIn.row.identifier.hex),
        send: { recorder.record($0) }
      )
    }
    #expect(await harness.server.downloads.waitUntilStalled(signedIn.row.handle))
    // Let the app forward the first tick before the clock moves, so the
    // watchdog's deadline is based on the progress it has seen.
    try await eventually { recorder.events.contains { $0.isDownload } }
    harness.clock.advance(by: 31)

    guard case .failure(_, let reason) = await call.value else {
      Issue.record("the call did not fail after 30 seconds without progress")
      return
    }
    #expect(reason.contains("no progress"))
    #expect(
      harness.manager.downloadRequests.isEmpty,
      "a failed call must not request the download again while the SDK runs it"
    )

    harness.server.downloads.resume(signedIn.row.handle)
    try await eventually { harness.manager.downloadRequests == [signedIn.row.identifier.hex] }
    #expect(
      FileManager.default.fileExists(
        atPath: harness.downloadsDirectory.appendingPathComponent(signedIn.row.identifier.hex).path)
    )
  }

  @Test("OPEN-5, OPEN-7: a landed download requests itself and the next fetch is staged")
  func aDownloadThatLandsWithNoCallWaitingRequestsItAndTheNextFetchIsStaged()
    async throws
  {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let signedIn = try await signIn(harness)
    harness.server.downloads.stall(signedIn.row.handle)
    let router = ExtensionRequestRouter(engine: harness.engine, appDescription: "Kumo")
    let firstRecorder = ProgressRecorder()

    let first = Task {
      await router.handle(
        .fetchContents(
          id: UUID(), domain: harness.engine.domainIdentifier, item: signedIn.row.identifier.hex),
        send: { firstRecorder.record($0) }
      )
    }
    #expect(await harness.server.downloads.waitUntilStalled(signedIn.row.handle))
    try await eventually { firstRecorder.events.contains { $0.isDownload } }
    harness.clock.advance(by: 31)
    _ = await first.value
    harness.server.downloads.resume(signedIn.row.handle)
    try await eventually { harness.manager.downloadRequests == [signedIn.row.identifier.hex] }

    let recorder = ProgressRecorder()
    let second = await router.handle(
      .fetchContents(
        id: UUID(), domain: harness.engine.domainIdentifier, item: signedIn.row.identifier.hex),
      send: { recorder.record($0) }
    )
    guard case .contents(_, let path, let handle) = second else {
      Issue.record("the second fetch did not answer from the staged file: \(second)")
      return
    }
    #expect(handle == signedIn.row.handle.hex)
    #expect(
      FileManager.default.contents(atPath: path)
        == harness.fixture.fileContents[signedIn.row.handle]
    )
    #expect(
      recorder.events.count == 1 && recorder.events.first?.isStarted == true,
      "the second fetch started a download instead of answering from the staged file"
    )
    #expect(
      !FileManager.default.fileExists(
        atPath: harness.downloadsDirectory.appendingPathComponent(signedIn.row.identifier.hex).path),
      "the staged file survived the fetch that used it"
    )
  }

  @Test("OPEN-5: a download whose item changed is dropped")
  func aDownloadWhoseItemChangedIsDropped() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let signedIn = try await signIn(harness)
    harness.server.downloads.stall(signedIn.row.handle)
    let router = ExtensionRequestRouter(engine: harness.engine, appDescription: "Kumo")
    let recorder = ProgressRecorder()

    let call = Task {
      await router.handle(
        .fetchContents(
          id: UUID(), domain: harness.engine.domainIdentifier, item: signedIn.row.identifier.hex),
        send: { recorder.record($0) }
      )
    }
    #expect(await harness.server.downloads.waitUntilStalled(signedIn.row.handle))
    try await eventually { recorder.events.contains { $0.isDownload } }
    harness.clock.advance(by: 31)
    _ = await call.value
    try setStoredHandle(
      MegaHandle(0xBBBB_0000_0000_0002),
      for: signedIn.row.identifier,
      storeURL: harness.engine.storeURL(for: harness.engine.domainIdentifier)
    )
    harness.server.downloads.resume(signedIn.row.handle)
    try await eventually {
      !FileManager.default.fileExists(
        atPath: harness.downloadsDirectory.appendingPathComponent(signedIn.row.identifier.hex).path)
    }
    #expect(harness.manager.downloadRequests.isEmpty)
  }

  @Test("OPEN-5: a download whose item left the Drive is dropped")
  func aDownloadWhoseItemLeftTheDriveIsDropped() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let signedIn = try await signIn(harness)
    harness.server.downloads.stall(signedIn.row.handle)
    let router = ExtensionRequestRouter(engine: harness.engine, appDescription: "Kumo")
    let recorder = ProgressRecorder()

    let call = Task {
      await router.handle(
        .fetchContents(
          id: UUID(), domain: harness.engine.domainIdentifier, item: signedIn.row.identifier.hex),
        send: { recorder.record($0) }
      )
    }
    #expect(await harness.server.downloads.waitUntilStalled(signedIn.row.handle))
    try await eventually { recorder.events.contains { $0.isDownload } }
    harness.clock.advance(by: 31)
    _ = await call.value
    let writer = try ItemStoreWriter(
      url: harness.engine.storeURL(for: harness.engine.domainIdentifier))
    try writer.writeFullDrive(
      root: harness.fixture.rootHandle,
      items: harness.fixture.nodes.filter {
        $0.handle != signedIn.row.handle && $0.handle != harness.fixture.rootHandle
      }
    )
    harness.server.downloads.resume(signedIn.row.handle)
    try await eventually {
      !FileManager.default.fileExists(
        atPath: harness.downloadsDirectory.appendingPathComponent(signedIn.row.identifier.hex).path)
    }
    #expect(harness.manager.downloadRequests.isEmpty)
  }

  @Test("OPEN-4: cancelling a download deletes its bytes and fails the call")
  func cancellingADownloadDeletesItsBytesAndFailsTheCall() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let signedIn = try await signIn(harness)
    harness.server.downloads.stall(signedIn.row.handle)
    let router = ExtensionRequestRouter(engine: harness.engine, appDescription: "Kumo")
    let fetchID = UUID()

    let call = Task {
      await router.handle(
        .fetchContents(
          id: fetchID, domain: harness.engine.domainIdentifier, item: signedIn.row.identifier.hex),
        send: { _ in
          // The fetch is not observed through progress in this test.
        }
      )
    }
    #expect(await harness.server.downloads.waitUntilStalled(signedIn.row.handle))

    let cancel = await router.handle(
      .cancelFetch(
        id: fetchID, domain: harness.engine.domainIdentifier, item: signedIn.row.identifier.hex),
      send: { _ in
        // The fetch is not observed through progress in this test.
      }
    )
    #expect(cancel == .cancelled(id: fetchID))
    #expect(await call.value == .cancelled(id: fetchID))
    #expect(
      !FileManager.default.fileExists(
        atPath: harness.downloadsDirectory.appendingPathComponent(signedIn.row.identifier.hex).path),
      "the cancelled download left its staged bytes"
    )
  }

  @Test("OPEN-6: resume signals serverUnreachable resolved on its Drive")
  func resumeSignalsServerUnreachableResolvedOnItsDrive() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let signedIn = try await signIn(harness)

    let resumed = try makeHarness(
      directory: harness.directory,
      domainIdentifier: signedIn.record.domainIdentifier,
      options: HarnessOptions(
        server: harness.server,
        sessions: harness.sessions,
        manager: harness.manager,
      )
    )
    try await resumed.engine.resume(signedIn.record)

    #expect(
      harness.manager.resolvedSignals == [
        RecordingFileProviderManager.ResolvedSignal(
          identifier: signedIn.record.domainIdentifier,
          error: .serverUnreachable
        )
      ])
  }

  private func signIn(_ harness: Harness) async throws -> (
    record: AccountRecord, row: StoredItem
  ) {
    let record = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    let row = try #require(try await harness.engine.readRow(at: "Documents/budget.csv"))
    return (record, row)
  }

}

final class ProgressRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: [SocketProgress] = []

  func record(_ event: SocketProgress) {
    lock.lock()
    stored.append(event)
    lock.unlock()
  }

  var events: [SocketProgress] {
    lock.lock()
    defer { lock.unlock() }
    return stored
  }
}

extension SocketProgress {
  var isStarted: Bool {
    if case .started = self { return true }
    return false
  }

  var isDownload: Bool {
    if case .download = self { return true }
    return false
  }

}

/// Rewrites a row's MEGA handle, standing in for the change journal that a
/// later ticket writes through the store's own interface.
func setStoredHandle(
  _ handle: MegaHandle,
  for identifier: ItemIdentifier,
  storeURL: URL
) throws {
  var database: OpaquePointer?
  guard sqlite3_open(storeURL.path, &database) == SQLITE_OK, let database else {
    throw ItemStoreError.storeMissing(storeURL.path)
  }
  defer { sqlite3_close(database) }
  var statement: OpaquePointer?
  guard
    sqlite3_prepare_v2(
      database,
      "UPDATE items SET handle = ? WHERE identifier = ?",
      -1,
      &statement,
      nil
    )
      == SQLITE_OK
  else {
    throw ItemStoreError.corruptedRow("could not prepare the handle update")
  }
  defer { sqlite3_finalize(statement) }
  sqlite3_bind_text(
    statement, 1, handle.hex, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
  sqlite3_bind_text(
    statement, 2, identifier.hex, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
  guard sqlite3_step(statement) == SQLITE_DONE else {
    throw ItemStoreError.corruptedRow("could not update the handle")
  }
}

/// Waits for a state another task is about to reach, and records an issue
/// when `timeout` passes first. A fixed sleep before the assertion is a guess
/// at how long that takes: UPLOAD-14's supersede check slept 100 ms and failed
/// while another worktree ran a clean build.
///
/// It is for an effect that must happen. A check that something did not
/// happen still needs its sleep.
func eventually(
  _ failure: Comment? = nil,
  timeout: TimeInterval = 5,
  _ condition: () async -> Bool
) async throws {
  let deadline = Date().addingTimeInterval(timeout)
  while Date() < deadline {
    if await condition() { return }
    try await Task.sleep(for: .milliseconds(20))
  }
  Issue.record(failure ?? "the condition did not hold within \(timeout) seconds")
}
