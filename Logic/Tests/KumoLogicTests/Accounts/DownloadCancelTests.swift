import Foundation
import KumoLogic
import KumoMegaFake
import Testing

/// Cancels carry their call's identity: one call's cancel never stops another
/// call's download, however late it arrives.
@Suite("Download cancels")
struct DownloadCancelTests {
  @Test("OPEN-4: a cancel that races a new fetch of the same item leaves the new run alone")
  func aCancelThatRacesANewFetchKeepsTheNewRun() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let signedIn = try await signIn(harness)
    harness.server.downloads.stall(signedIn.row.handle)
    harness.server.downloads.holdNextCancel()
    let router = ExtensionRequestRouter(engine: harness.engine, appDescription: "Kumo")
    let domain = harness.engine.domainIdentifier
    let item = signedIn.row.identifier.hex

    let firstID = UUID()
    let first = Task {
      await router.handle(
        .fetchContents(id: firstID, domain: domain, item: item),
        send: { _ in }
      )
    }
    #expect(await harness.server.downloads.waitUntilStalled(signedIn.row.handle))

    let cancel = Task {
      await router.handle(
        .cancelFetch(id: firstID, domain: domain, item: item),
        send: { _ in }
      )
    }
    #expect(await harness.server.downloads.waitUntilCancelParked())

    // The old run's cancel is still in flight when the new fetch starts.
    let secondID = UUID()
    let second = Task {
      await router.handle(
        .fetchContents(id: secondID, domain: domain, item: item),
        send: { _ in }
      )
    }
    #expect(await harness.server.downloads.waitUntilStalled(signedIn.row.handle))

    harness.server.downloads.releaseCancel()
    #expect(await cancel.value == .cancelled(id: firstID))
    #expect(await first.value == .cancelled(id: firstID))

    harness.server.downloads.resume(signedIn.row.handle)
    guard case .contents(let answerID, let path, let handle) = await second.value else {
      Issue.record("the new fetch did not return the file")
      return
    }
    #expect(answerID == secondID)
    #expect(handle == signedIn.row.handle.hex)
    #expect(
      FileManager.default.contents(atPath: path)
        == harness.fixture.fileContents[signedIn.row.handle]
    )
  }

  @Test("OPEN-4: a delayed cancel for an earlier call does not stop the newer call")
  func aDelayedCancelForAnEarlierCallLeavesTheNewerCallAlone() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let signedIn = try await signIn(harness)
    harness.server.downloads.stall(signedIn.row.handle)
    let router = ExtensionRequestRouter(engine: harness.engine, appDescription: "Kumo")
    let domain = harness.engine.domainIdentifier
    let item = signedIn.row.identifier.hex

    let firstID = UUID()
    let first = Task {
      await router.handle(
        .fetchContents(id: firstID, domain: domain, item: item),
        send: { _ in }
      )
    }
    #expect(await harness.server.downloads.waitUntilStalled(signedIn.row.handle))
    #expect(
      await router.handle(
        .cancelFetch(id: firstID, domain: domain, item: item),
        send: { _ in }
      ) == .cancelled(id: firstID))
    #expect(await first.value == .cancelled(id: firstID))

    let secondID = UUID()
    let second = Task {
      await router.handle(
        .fetchContents(id: secondID, domain: domain, item: item),
        send: { _ in }
      )
    }
    #expect(await harness.server.downloads.waitUntilStalled(signedIn.row.handle))

    // The earlier call's cancel arrives late, while the newer call runs.
    #expect(
      await router.handle(
        .cancelFetch(id: firstID, domain: domain, item: item),
        send: { _ in }
      ) == .cancelled(id: firstID))

    harness.server.downloads.resume(signedIn.row.handle)
    guard case .contents(let answerID, let path, let handle) = await second.value else {
      Issue.record("the late cancel stopped the newer call")
      return
    }
    #expect(answerID == secondID)
    #expect(handle == signedIn.row.handle.hex)
    #expect(
      FileManager.default.contents(atPath: path)
        == harness.fixture.fileContents[signedIn.row.handle]
    )
  }

  @Test("OPEN-4: a cancel that arrives before the fake run starts is not lost")
  func aCancelBeforeTheRunStartsIsNotLost() async throws {
    let fixture = MegaFixtures.firstAccount
    let server = FakeMegaServer(
      accounts: [FakeMegaAccount(fixture: fixture, password: MegaFixtures.fakePassword)])
    let mega = FakeMega(server: server)
    _ = try await mega.signIn(
      email: fixture.account.email, password: MegaFixtures.fakePassword)
    try await mega.fetchNodes { _ in }
    let node = try #require(fixture.fileNode)
    let token = MegaDownloadToken()
    await mega.cancelDownload(node.handle, as: token)

    let directory = try makeTemporaryDirectory("fake-cancel")
    defer { try? FileManager.default.removeItem(at: directory) }
    let destination = directory.appendingPathComponent("file")
    await #expect(throws: MegaError.cancelled) {
      try await mega.download(node.handle, as: token, to: destination) { _ in }
    }
    #expect(!FileManager.default.fileExists(atPath: destination.path))
  }

  @Test("OPEN-5: a delayed cancel keeps a landed staged file")
  func aDelayedCancelKeepsALandedStagedFile() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let signedIn = try await signIn(harness)
    harness.server.downloads.stall(signedIn.row.handle)
    let router = ExtensionRequestRouter(engine: harness.engine, appDescription: "Kumo")
    let domain = harness.engine.domainIdentifier
    let item = signedIn.row.identifier.hex
    let recorder = ProgressRecorder()

    let firstID = UUID()
    let first = Task {
      await router.handle(
        .fetchContents(id: firstID, domain: domain, item: item),
        send: { recorder.record($0) }
      )
    }
    #expect(await harness.server.downloads.waitUntilStalled(signedIn.row.handle))
    try await eventually { recorder.events.contains { $0.isDownload } }
    harness.clock.advance(by: 31)
    _ = await first.value
    harness.server.downloads.resume(signedIn.row.handle)
    try await eventually { harness.manager.downloadRequests == [item] }

    let staged = harness.downloadsDirectory.appendingPathComponent(item)
    #expect(FileManager.default.fileExists(atPath: staged.path))

    // The timed-out call's cancel arrives late; the completed file is kept for
    // the system's download request.
    _ = await router.handle(
      .cancelFetch(id: firstID, domain: domain, item: item), send: { _ in })
    #expect(
      FileManager.default.fileExists(atPath: staged.path),
      "a delayed cancel deleted the completed staged file")
  }

  @Test("OPEN-4: a cancel that arrives before the fetch is kept")
  func aCancelBeforeTheFetchIsKept() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let signedIn = try await signIn(harness)
    let router = ExtensionRequestRouter(engine: harness.engine, appDescription: "Kumo")
    let domain = harness.engine.domainIdentifier
    let item = signedIn.row.identifier.hex
    let call = UUID()

    // The extension sends cancel on another queue; it can reach the app first.
    #expect(
      await router.handle(
        .cancelFetch(id: call, domain: domain, item: item),
        send: { _ in }
      ) == .cancelled(id: call))

    let answer = await router.handle(
      .fetchContents(id: call, domain: domain, item: item),
      send: { _ in }
    )
    #expect(answer == .cancelled(id: call))
  }

  @Test("OPEN-4: a retried fetch releases the stale waiter")
  func aRetriedFetchReleasesTheStaleWaiter() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let signedIn = try await signIn(harness)
    harness.server.downloads.stall(signedIn.row.handle)
    let router = ExtensionRequestRouter(engine: harness.engine, appDescription: "Kumo")
    let domain = harness.engine.domainIdentifier
    let item = signedIn.row.identifier.hex
    let call = UUID()

    let first = Task {
      await router.handle(
        .fetchContents(id: call, domain: domain, item: item),
        send: { _ in }
      )
    }
    #expect(await harness.server.downloads.waitUntilStalled(signedIn.row.handle))

    let second = Task {
      await router.handle(
        .fetchContents(id: call, domain: domain, item: item),
        send: { _ in }
      )
    }
    if case .failure = await first.value {
      // The stale waiter was released instead of leaking its socket worker.
    } else {
      Issue.record("the retried call's stale waiter was not released")
    }

    harness.server.downloads.resume(signedIn.row.handle)
    guard case .contents(let answerID, _, _) = await second.value else {
      Issue.record("the retried call did not get the file")
      return
    }
    #expect(answerID == call)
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
