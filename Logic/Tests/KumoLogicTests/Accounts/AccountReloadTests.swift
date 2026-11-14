import Foundation
import KumoLogic
import KumoMegaFake
import Testing

/// FEED-3 at the engine: a server-forced reload and a reload Kumo asks for
/// both write the reloaded tree's differences as ordinary changes, keeping
/// identifiers and anchors. A routine `NULL` changes nothing.
@Suite("Account reload")
struct AccountReloadTests {
  @Test("FEED-3: EVENT_RELOADING then NULL reconciles adds, removals, renames, moves and versions")
  func serverReloadReconcilesTheStore() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let session = try await signedIn(harness)
    let email = session.email
    let reader = session.reader
    let oldAnchor = try reader.anchor()
    let oldBudget = try #require(try reader.item(at: ["Documents", "budget.csv"]))
    let oldVersioned = try #require(try reader.item(at: ["Documents", "versioned.txt"]))
    let oldProjects = try #require(try reader.item(at: ["Documents", "Projects"]))
    let oldEmpty = try #require(try reader.item(at: ["Empty Folder"]))

    harness.server.pauseChangeDelivery(for: email)
    let changes = try await makeReloadChanges(harness)

    harness.server.forceServerReload(for: email)

    let invoice = try await requireRow(
      reader, ["Documents", "invoice.csv"], "the reload did not rename budget.csv")
    #expect(invoice.identifier == oldBudget.identifier, "the rename changed the identifier")

    let version = try await requireRow(
      reader, ["Documents", "versioned.txt"], "the reload dropped versioned.txt")
    #expect(version.identifier == oldVersioned.identifier, "the new Version changed the identifier")
    #expect(version.handle == changes.version.handle, "the reload kept the old Version's handle")
    #expect(version.size == changes.version.size)

    let projects = try await requireRow(
      reader, ["Documents", "Reports", "Projects"], "the reload did not move Projects")
    #expect(projects.identifier == oldProjects.identifier, "the move changed the identifier")

    let added = try await requireRow(
      reader, ["Documents", "added.txt"], "the reload did not add added.txt")
    #expect(added.sequence > oldAnchor.sequence)

    #expect(try reader.item(at: ["Empty Folder"]) == nil, "the removed folder is still a row")
    let deleted = try reader.changes(
      after: oldAnchor,
      current: try reader.anchor(),
      limit: 100
    )
    #expect(deleted.deleted.contains(oldEmpty.identifier), "the removal wrote no tombstone")
    #expect(
      deleted.anchor.epoch == oldAnchor.epoch,
      "the reload changed the store's epoch")
    #expect(
      deleted.items.contains { $0.identifier == invoice.identifier },
      "the old anchor cannot page the reload's change")

    try await signalAfterReload(harness)
  }

  @Test("FEED-3: a reload Kumo asks for reconciles the store")
  func forcedReloadReconcilesTheStore() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let reader = try await signedIn(harness).reader
    let oldBudget = try #require(try reader.item(at: ["Documents", "budget.csv"]))
    try await pausedWriter(
      harness, email: harness.fixture.account.email, renameTo: "forced.csv")

    try await harness.engine.forceReload()

    let row = try #require(try reader.item(at: ["Documents", "forced.csv"]))
    #expect(row.identifier == oldBudget.identifier)
    #expect(harness.server.catchUpCount(for: harness.fixture.account.email) == 0)
  }

  @Test("a node moved into a newly created folder keeps its identifier")
  func moveIntoNewFolder() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let session = try await signedIn(harness)
    let oldEmpty = try #require(try session.reader.item(at: ["Empty Folder"]))
    harness.server.pauseChangeDelivery(for: session.email)
    let writer = try await secondWriter(harness)
    let folder = try await writer.createFolder(
      named: "Fresh", in: harness.fixture.folderHandle)
    let empty = try #require(harness.fixture.nodes.first { $0.name == "Empty Folder" })
    _ = try await writer.move(empty.handle, to: folder.handle)
    try? await writer.logout()

    harness.server.forceServerReload(for: session.email)

    let moved = try await requireRow(
      session.reader,
      ["Documents", "Fresh", "Empty Folder"],
      "the reload did not move the top-level folder into the new folder"
    )
    #expect(moved.identifier == oldEmpty.identifier)
    let fresh = try #require(try session.reader.item(at: ["Documents", "Fresh"]))
    #expect(moved.parent == fresh.identifier)
  }

  @Test("a reconciliation failure reaches forceReload")
  func forcedReloadReportsFailure() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let session = try await signedIn(harness)
    let failure = MegaError.mega(code: -2, message: "test root read")
    harness.server.failRootNodeReads(for: session.email, with: failure)

    await #expect(throws: failure) {
      try await harness.engine.forceReload()
    }
    harness.server.clearRootNodeFailure(for: session.email)

    let writer = try await uploadAsSecondWriter(
      harness, name: "after-failed-reload.txt")
    let row = try #require(
      await waitForRow(session.reader, ["Documents", "after-failed-reload.txt"]),
      "the applier stayed held after a failed reload")
    #expect(row.handle == writer.handle)
  }

  @Test("a change batch between EVENT_RELOADING and NULL is dropped")
  func batchesBeforeTheNullAreDropped() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let session = try await signedIn(harness)
    let email = session.email
    let reader = session.reader
    try await pausedWriter(harness, email: email, renameTo: "after-reload.csv")

    let dropped = node(0xE100, parent: harness.fixture.folderHandle, name: "dropped.txt")
    harness.server.beginServerReload(for: email)
    harness.server.deliverChange(
      MegaNodeChangeBatch(changes: [MegaNodeChange(node: dropped, isRemoved: false)]),
      for: email
    )
    harness.server.finishServerReload(for: email)

    _ = try await requireRow(
      reader, ["Documents", "after-reload.csv"], "the reload did not read the renamed tree")
    #expect(
      try reader.item(at: ["Documents", "dropped.txt"]) == nil,
      "a batch from before the reload's NULL survived")
  }

  @Test("a change batch after NULL applies after the reconciliation")
  func batchesAfterTheNullApplyAfterTheReconcile() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let session = try await signedIn(harness)
    let email = session.email
    let reader = session.reader
    try await pausedWriter(harness, email: email, renameTo: "reconciled.csv")

    harness.server.holdNodeReads(for: email)
    harness.server.beginServerReload(for: email)
    harness.server.finishServerReload(for: email)
    try await waitForNodeRead(harness)

    let later = node(0xE200, parent: harness.fixture.folderHandle, name: "after-null.txt")
    harness.server.deliverChange(
      MegaNodeChangeBatch(changes: [MegaNodeChange(node: later, isRemoved: false)]),
      for: email
    )
    harness.server.releaseNodeReads(for: email)

    let renamed = try await requireRow(
      reader, ["Documents", "reconciled.csv"], "the reload did not write the rename")
    let added = try await requireRow(
      reader, ["Documents", "after-null.txt"], "the batch after the NULL was lost")
    #expect(
      added.sequence > renamed.sequence,
      "the after-NULL batch was applied before the reconciliation")
  }

  @Test("a NULL with no reload changes nothing")
  func nullWithoutReloadChangesNothing() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let session = try await signedIn(harness)
    let email = session.email
    let reader = session.reader
    let anchor = try reader.anchor()
    let reads = harness.server.childrenReadCount(for: email)

    harness.server.finishServerReload(for: email)
    try await Task.sleep(for: .milliseconds(100))

    #expect(try reader.anchor() == anchor, "a routine NULL moved the journal")
    #expect(
      harness.server.childrenReadCount(for: email) == reads,
      "a routine NULL started a reconciliation")
    #expect(harness.manager.workingSetSignals.isEmpty, "a routine NULL signalled Finder")
  }

  @Test("sign-in's and resume's end-of-fetch NULL are ignored")
  func routineFetchNullsAreIgnored() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let session = try await signedIn(harness)
    let email = session.email
    let record = session.record
    // Starting an Account lists the staging folder once for its cleanup. A
    // wrongly triggered reconciliation reads the whole tree, so the count must
    // stay still after sign-in returns.
    let afterSignIn = harness.server.childrenReadCount(for: email)
    try await Task.sleep(for: .milliseconds(100))
    #expect(harness.server.childrenReadCount(for: email) == afterSignIn)

    let resumed = try makeHarness(
      directory: harness.directory,
      domainIdentifier: record.domainIdentifier,
      clock: harness.clock,
      options: HarnessOptions(
        server: harness.server,
        sessions: harness.sessions,
        manager: harness.manager,
      )
    )
    let reader = ItemStoreReader(url: resumed.engine.storeURL(for: record.domainIdentifier))
    let anchor = try reader.anchor()
    try await resumed.engine.resume(record)
    let afterResume = harness.server.childrenReadCount(for: email)
    try await Task.sleep(for: .milliseconds(100))
    #expect(
      harness.server.childrenReadCount(for: email) == afterResume,
      "resume's NULL started a reconciliation")
    #expect(try reader.anchor() == anchor, "resume's NULL moved the journal")
  }
}

extension AccountReloadTests {
  struct ReloadChanges {
    let version: MegaNode
  }

  struct SignedIn {
    let email: String
    let reader: ItemStoreReader
    let record: AccountRecord
  }

  func signedIn(_ harness: Harness) async throws -> SignedIn {
    let record = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    return SignedIn(
      email: harness.fixture.account.email,
      reader: ItemStoreReader(url: harness.engine.storeURL(for: record.domainIdentifier)),
      record: record
    )
  }

  func requireRow(
    _ reader: ItemStoreReader,
    _ path: [String],
    _ message: Comment
  ) async throws -> StoredItem {
    try #require(await waitForRow(reader, path), message)
  }

  /// A second writer changes the tree while the feed is paused, so the store
  /// is stale when the reload reads it.
  func makeReloadChanges(_ harness: Harness) async throws -> ReloadChanges {
    let writer = try await secondWriter(harness)
    _ = try await writer.rename(harness.fixture.fileHandle, to: "invoice.csv")

    let versionURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-version-\(UUID().uuidString)")
    try Data("a new Version from elsewhere".utf8).write(to: versionURL)
    defer { try? FileManager.default.removeItem(at: versionURL) }
    let version = try await writer.uploadFile(
      at: versionURL,
      named: "versioned.txt",
      in: harness.fixture.folderHandle
    )

    let projects = harness.fixture.nodes.first { $0.name == "Projects" }
    let reports = harness.fixture.nodes.first { $0.name == "Reports" }
    _ = try await writer.move(try #require(projects).handle, to: try #require(reports).handle)

    let addedURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-added-\(UUID().uuidString)")
    try Data("added".utf8).write(to: addedURL)
    defer { try? FileManager.default.removeItem(at: addedURL) }
    _ = try await writer.uploadFile(
      at: addedURL,
      named: "added.txt",
      in: harness.fixture.folderHandle
    )

    let empty = harness.fixture.nodes.first { $0.name == "Empty Folder" }
    try await writer.remove(try #require(empty).handle)
    try? await writer.logout()
    return ReloadChanges(version: version)
  }

  /// Pauses the feed, then renames a file with a second writer, so the store
  /// is stale until the reload.
  func pausedWriter(
    _ harness: Harness,
    email: String,
    renameTo name: String
  ) async throws {
    harness.server.pauseChangeDelivery(for: email)
    let writer = try await secondWriter(harness)
    _ = try await writer.rename(harness.fixture.fileHandle, to: name)
  }

  func secondWriter(_ harness: Harness) async throws -> FakeMega {
    let client = FakeMega(server: harness.server)
    _ = try await client.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    try await client.fetchNodes { _ in
      // The test does not need fetch progress.
    }
    return client
  }

  func node(_ handle: UInt64, parent: MegaHandle, name: String) -> MegaNode {
    MegaNode(
      handle: MegaHandle(handle),
      parent: parent,
      name: name,
      kind: .file,
      size: 4,
      creationDate: Date(timeIntervalSince1970: 1_800_000_000),
      modificationDate: Date(timeIntervalSince1970: 1_800_000_000),
      fingerprint: nil
    )
  }

  func waitForNodeRead(_ harness: Harness, timeout: TimeInterval = 10) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if harness.server.nodeReadsWaiting(for: harness.fixture.account.email) > 0 {
        return
      }
      try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("the reconciliation never reached the tree read")
  }

  func signalAfterReload(_ harness: Harness) async throws {
    try await waitForSignalSleeper(harness.clock)
    harness.clock.advance(by: 1)
    #expect(await harness.manager.waitForWorkingSetSignals(1))
  }
}
