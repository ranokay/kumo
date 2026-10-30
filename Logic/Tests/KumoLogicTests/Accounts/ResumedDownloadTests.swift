import Foundation
import KumoLogic
import KumoMegaFake
import Testing

/// The downloads that finish without the call that started them: one the SDK
/// resumed after a restart, a row that changed, and the launch sweep.
@Suite("Resumed downloads")
struct ResumedDownloadTests {
  @Test("OPEN-7: a waiting call gets the downloaded content version when the row moved on")
  func aWaitingCallThatSeesAChangedRowGetsTheDownloadedContentVersion() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let signedIn = try await signIn(harness)
    harness.server.downloads.stall(signedIn.row.handle)
    let router = ExtensionRequestRouter(engine: harness.engine, appDescription: "Kumo")

    let call = Task {
      await router.handle(
        .fetchContents(
          id: UUID(), domain: harness.engine.domainIdentifier, item: signedIn.row.identifier.hex),
        send: { _ in }
      )
    }
    #expect(await harness.server.downloads.waitUntilStalled(signedIn.row.handle))
    let newHandle = MegaHandle(0xAAAA_0000_0000_0001)
    try setStoredHandle(
      newHandle,
      for: signedIn.row.identifier,
      storeURL: harness.engine.storeURL(for: harness.engine.domainIdentifier)
    )
    harness.server.downloads.resume(signedIn.row.handle)

    guard case .contents(_, let path, let handle) = await call.value else {
      Issue.record("the call did not hand back the downloaded bytes")
      return
    }
    #expect(handle == signedIn.row.handle.hex, "the answer carried the row's newer handle")
    #expect(
      FileManager.default.contents(atPath: path)
        == harness.fixture.fileContents[signedIn.row.handle]
    )
  }

  @Test("OPEN-5: a download the SDK resumed after a restart lands through requestDownloadForItem")
  func aResumedDownloadLandsThroughRequestDownloadForItem() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let signedIn = try await signIn(harness)
    let staged = try stageFile(for: signedIn.row, in: harness)

    harness.server.emitDownloadCompletion(
      path: staged,
      handle: signedIn.row.handle,
      size: 76
    )

    try await eventually { harness.manager.downloadRequests == [signedIn.row.identifier.hex] }
    #expect(FileManager.default.fileExists(atPath: staged.path))
  }

  @Test("OPEN-5: a resumed download for a changed item is dropped")
  func aResumedDownloadForAChangedItemIsDropped() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let signedIn = try await signIn(harness)
    let staged = try stageFile(for: signedIn.row, in: harness)
    try setStoredHandle(
      MegaHandle(0xCCCC_0000_0000_0003),
      for: signedIn.row.identifier,
      storeURL: harness.engine.storeURL(for: harness.engine.domainIdentifier)
    )

    harness.server.emitDownloadCompletion(
      path: staged,
      handle: signedIn.row.handle,
      size: 76
    )

    try await eventually { !FileManager.default.fileExists(atPath: staged.path) }
    #expect(harness.manager.downloadRequests.isEmpty)
  }

  @Test("OPEN-5: the launch sweep drops leftovers and keeps a file whose row survives")
  func theLaunchSweepDropsLeftoversAndKeepsAFileWhoseRowSurvives() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let signedIn = try await signIn(harness)
    let manager = FileManager.default
    try manager.createDirectory(at: harness.downloadsDirectory, withIntermediateDirectories: true)
    let handoff = harness.downloadsDirectory.appendingPathComponent("Handoff", isDirectory: true)
    try manager.createDirectory(at: handoff, withIntermediateDirectories: true)
    let leftover = handoff.appendingPathComponent("leftover")
    try Data("stale".utf8).write(to: leftover)
    let orphan = harness.downloadsDirectory.appendingPathComponent("00000000000000ff")
    try Data("stale".utf8).write(to: orphan)
    let transferTemporary = harness.downloadsDirectory.appendingPathComponent(
      ".getxfer.1.1.mega")
    try Data("partial".utf8).write(to: transferTemporary)
    let kept = try stageFile(for: signedIn.row, in: harness)

    let resumed = try makeHarness(
      directory: harness.directory,
      server: harness.server,
      sessions: harness.sessions,
      manager: harness.manager,
      domainIdentifier: signedIn.record.domainIdentifier
    )
    try await resumed.engine.resume(signedIn.record)

    #expect(!manager.fileExists(atPath: leftover.path))
    #expect(!manager.fileExists(atPath: orphan.path))
    #expect(
      manager.fileExists(atPath: transferTemporary.path),
      "the sweep deleted the SDK's partial download")
    #expect(manager.fileExists(atPath: kept.path))
  }

  @Test func everyRequestRetriesPendingConnections() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let signedIn = try await signIn(harness)
    let router = ExtensionRequestRouter(engine: harness.engine, appDescription: "Kumo")

    _ = await router.handle(.appDescription(id: UUID()), send: { _ in })
    #expect(harness.server.retryCount(for: signedIn.record.email) == 1)

    _ = await router.handle(
      .fetchContents(
        id: UUID(), domain: harness.engine.domainIdentifier, item: signedIn.row.identifier.hex),
      send: { _ in }
    )
    #expect(harness.server.retryCount(for: signedIn.record.email) == 2)
  }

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

    let cancelID = UUID()
    let cancel = Task {
      await router.handle(
        .cancelFetch(id: cancelID, domain: domain, item: item),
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
    #expect(await cancel.value == .cancelled(id: cancelID))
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

  private func stageFile(for row: StoredItem, in harness: Harness) throws -> URL {
    try FileManager.default.createDirectory(
      at: harness.downloadsDirectory, withIntermediateDirectories: true)
    let url = harness.downloadsDirectory.appendingPathComponent(row.identifier.hex)
    guard let content = harness.fixture.fileContents[row.handle] else {
      throw DownloadFailure.itemMissing
    }
    try content.write(to: url)
    return url
  }
}
