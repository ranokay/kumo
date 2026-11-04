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
        send: { _ in
          // The fetch is not observed through progress in this test.
        }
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
      domainIdentifier: signedIn.record.domainIdentifier,
      options: HarnessOptions(
        server: harness.server,
        sessions: harness.sessions,
        manager: harness.manager,
      )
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

    _ = await router.handle(
      .appDescription(id: UUID()),
      send: { _ in
        // This request has no progress to observe.
      }
    )
    #expect(harness.server.retryCount(for: signedIn.record.email) == 1)

    _ = await router.handle(
      .fetchContents(
        id: UUID(), domain: harness.engine.domainIdentifier, item: signedIn.row.identifier.hex),
      send: { _ in
        // The fetch is not observed through progress in this test.
      }
    )
    #expect(harness.server.retryCount(for: signedIn.record.email) == 2)
  }

  @Test("OPEN-5: one Account's launch sweep leaves another Account's staging alone")
  func aSweepLeavesAnotherAccountsStagingAlone() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let signedIn = try await signIn(harness)
    let manager = FileManager.default

    // Another Account's folder sits beside this one and must survive.
    let other = harness.downloadsBase.appendingPathComponent(
      "11111111-1111-1111-1111-111111111111", isDirectory: true)
    try manager.createDirectory(at: other, withIntermediateDirectories: true)
    let otherFile = other.appendingPathComponent("00000000000000ff")
    try Data("staged".utf8).write(to: otherFile)

    try manager.createDirectory(
      at: harness.downloadsDirectory, withIntermediateDirectories: true)
    let ownOrphan = harness.downloadsDirectory.appendingPathComponent("00000000000000fe")
    try Data("stale".utf8).write(to: ownOrphan)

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

    #expect(!manager.fileExists(atPath: ownOrphan.path))
    #expect(
      manager.fileExists(atPath: otherFile.path),
      "one Account's sweep deleted another Account's staged file")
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
