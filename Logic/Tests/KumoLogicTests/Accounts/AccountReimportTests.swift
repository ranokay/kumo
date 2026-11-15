import Foundation
import KumoMegaFake
import Testing

@testable import KumoLogic

/// CONF-12 at the engine: an Account's store is lost, rebuilt from the SDK with
/// new identifiers and a new epoch, and the items the system re-offers are
/// matched to it by parent and filename (ADR-0003, ADR-0005).
@Suite("Item store rebuild and re-import")
struct AccountReimportTests {
  @Test("CONF-12: a rebuilt store mints new identifiers, a new epoch, and expires the old anchor")
  func aRebuiltStoreMintsNewIdentifiersAndAnEpoch() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let session = try await signedIn(harness)
    let oldAnchor = try session.reader.anchor()
    let oldBudget = try #require(try session.reader.item(at: ["Documents", "budget.csv"]))
    let oldDocuments = try #require(try session.reader.item(at: ["Documents"]))

    let report = try await harness.engine.rebuildItemStore()

    #expect(report.itemCount > 0)
    let newAnchor = try session.reader.anchor()
    #expect(newAnchor.epoch == report.epoch)
    #expect(report.epoch != oldAnchor.epoch, "the rebuild kept the store's epoch")
    #expect(try session.reader.wasRebuilt(), "the store does not know it was rebuilt")

    let budget = try #require(
      try session.reader.item(at: ["Documents", "budget.csv"]),
      "the rebuilt store lost the file")
    #expect(budget.identifier != oldBudget.identifier, "the rebuild reused an identifier")
    #expect(budget.handle == oldBudget.handle, "the rebuild changed the file's handle")
    #expect(budget.fingerprint == oldBudget.fingerprint)
    let documents = try #require(try session.reader.item(at: ["Documents"]))
    #expect(documents.identifier != oldDocuments.identifier, "the folder kept its identifier")

    #expect(throws: ItemStoreError.syncAnchorExpired) {
      _ = try session.reader.changes(
        after: oldAnchor, current: newAnchor, limit: 100)
    }

    // The order the marker guarantees: it was up when the system was asked to
    // re-import, so no read answered for the old identifiers in between.
    let reimport = try #require(harness.manager.reimports.first)
    #expect(reimport.markerWasSet, "the store was rebuilt before the rebuild marker went up")
    #expect(reimport.identifier == harness.engine.domainIdentifier)
    #expect(reimport.epoch == report.epoch, "the re-import ran before the new store was written")
    #expect(reimport.itemCount == report.itemCount)
    #expect(!marker(harness).isSet, "the rebuild marker outlived the re-import")
    print(
      "CONF-12: rebuilt \(report.itemCount) items into epoch "
        + String(format: "%016llx", report.epoch))
  }

  @Test("CONF-12: a refused re-import keeps the marker up and retries until the system takes it")
  func aRefusedReimportRetriesWithTheMarkerUp() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let session = try await signedIn(harness)
    let oldBudget = try #require(try session.reader.item(at: ["Documents", "budget.csv"]))
    harness.manager.failReimports(2)

    var failed = false
    do {
      _ = try await harness.engine.rebuildItemStore()
    } catch {
      failed = true
    }
    #expect(failed, "a refused re-import answered success")
    #expect(marker(harness).isSet, "the marker came down before the system took the re-import")
    #expect(harness.manager.reimports.count == 1)
    let rebuilt = try #require(try session.reader.item(at: ["Documents", "budget.csv"]))
    #expect(rebuilt.identifier != oldBudget.identifier, "the store was not rebuilt")
    #expect(try session.reader.anchor().epoch != 0)

    // Two more attempts, each after its backoff, and the third is accepted.
    try await advanceRetry(
      harness, after: AccountEngine.reimportRetryFirst, until: 2)
    try await advanceRetry(
      harness, after: AccountEngine.reimportRetryFirst * 2, until: 3)
    #expect(harness.manager.reimports.count == 3)
    #expect(harness.manager.reimports.allSatisfy { $0.markerWasSet })
    #expect(!marker(harness).isSet, "the marker outlived the accepted re-import")
    let count = try session.reader.itemCount()
    #expect(harness.manager.reimports.allSatisfy { $0.itemCount == count })
  }

  @Test("CONF-12: an unchanged downloaded file matches its row and asks for no download")
  func anUnchangedDownloadedFileMatchesItsRow() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let session = try await signedIn(harness)
    _ = try await harness.engine.rebuildItemStore()
    let folder = try #require(try session.reader.item(at: ["Documents"]))
    let (row, local) = try await downloadInFakeAndKeepOnDisk(
      harness, folder: folder, name: "kept.txt", contents: Data("the kept bytes".utf8))
    let downloadsBefore = harness.manager.downloadRequests

    let outcome = try await harness.engine.reimport(
      parent: folder.identifier,
      name: row.name,
      kind: .file,
      stagedPath: local
    )

    #expect(
      outcome == .matched(row: row, fetchContent: false),
      "the unchanged file answered \(outcome)")
    #expect(
      harness.manager.downloadRequests == downloadsBefore,
      "the unchanged file asked the system to download it")
    let children = try await session.mega.children(of: folder.handle)
    #expect(children.filter { $0.name == row.name }.count == 1)
    print("CONF-12: \(row.name) kept identifier \(row.identifier.hex) with no download")
  }
}

// The remaining scenarios need a downloaded file, a second writer and the manual
// clock, so they live in an extension of the same suite.
extension AccountReimportTests {
  @Test("CONF-12: a stale file is answered with the cloud version, not a download request")
  func aStaleFileIsReplacedByTheCloudVersion() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let session = try await signedIn(harness)
    let folderBefore = try #require(try session.reader.item(at: ["Documents"]))
    let (row, local) = try await downloadInFakeAndKeepOnDisk(
      harness, folder: folderBefore, name: "stale.txt", contents: Data("the first Version".utf8))
    // MEGA moves on, so the bytes on disk match an older Version.
    let current = try await uploadInFake(
      harness, folder: folderBefore, name: row.name, contents: Data("the second Version".utf8))
    _ = await waitForPath(session.reader, ["Documents", "stale.txt"]) {
      $0.handle == current.handle
    }
    _ = try await harness.engine.rebuildItemStore()
    let folder = try #require(try session.reader.item(at: ["Documents"]))
    let rebuilt = try #require(try session.reader.item(at: ["Documents", "stale.txt"]))
    let downloadsBefore = harness.manager.downloadRequests

    let outcome = try await harness.engine.reimport(
      parent: folder.identifier,
      name: rebuilt.name,
      kind: .file,
      stagedPath: local
    )

    #expect(
      outcome == .matched(row: rebuilt, fetchContent: true),
      "the stale file answered \(outcome)")
    #expect(
      harness.manager.downloadRequests == downloadsBefore,
      "the stale answer asked for a download instead of using shouldFetchContent")
    print("CONF-12: stale \(rebuilt.name) answered the cloud Version \(rebuilt.handle.hex)")
  }

  @Test("CONF-12: an edited file becomes a Conflicted copy and keeps the Mac's bytes")
  func anEditedFileBecomesAConflictedCopy() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let session = try await signedIn(harness)
    let folderBefore = try #require(try session.reader.item(at: ["Documents"]))
    let (row, local) = try await downloadInFakeAndKeepOnDisk(
      harness, folder: folderBefore, name: "edited.txt", contents: Data("the cloud bytes".utf8))
    // The Mac's edit reached the file but not MEGA.
    try Data("the Mac's edit".utf8).write(to: local)
    _ = try await harness.engine.rebuildItemStore()
    let folder = try #require(try session.reader.item(at: ["Documents"]))
    let rebuilt = try #require(try session.reader.item(at: ["Documents", "edited.txt"]))
    #expect(rebuilt.identifier != row.identifier, "the rebuild kept the identifier")

    let outcome = try await harness.engine.reimport(
      parent: folder.identifier,
      name: rebuilt.name,
      kind: .file,
      stagedPath: local
    )

    let copy = try #require(outcome.row)
    #expect(copy.identifier == rebuilt.identifier, "the copy changed the identifier")
    #expect(copy.name.contains("(Conflicted copy "), "the copy is named \(copy.name)")
    #expect(copy.name.hasSuffix(".txt"), "the copy lost the extension")
    #expect(copy.conflictedCopy, "the row is not marked as a Conflicted copy")
    #expect(
      try Data(contentsOf: local) == Data("the Mac's edit".utf8),
      "the Mac's bytes were not kept")

    let children = try await session.mega.children(of: folder.handle)
    #expect(children.contains { $0.name == copy.name }, "MEGA has no Conflicted copy")
    #expect(children.contains { $0.name == rebuilt.name }, "MEGA lost the cloud version")

    // The cloud version comes back under the item's name once the system reports
    // the copy's new name (ADR-0005).
    harness.manager.setLocalName(copy.name, forItem: rebuilt.identifier.hex)
    let cloud = try await waitForCloudRow(
      harness, item: rebuilt, cloud: rebuilt.handle)
    #expect(cloud.identifier != copy.identifier, "the cloud version kept the copy's identifier")
    #expect(cloud.name == rebuilt.name)
    print("CONF-12: edited \(rebuilt.name) became \(copy.name)")
  }

  @Test("CONF-12: with versioning off, a difference is a Conflicted copy")
  func withVersioningOffAnyDifferenceIsAnEdit() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let session = try await signedIn(harness)
    let folderBefore = try #require(try session.reader.item(at: ["Documents"]))
    let wasVersioning = try await session.mega.fileVersioning()
    try await session.mega.setFileVersioning(false)

    let (row, local) = try await downloadInFakeAndKeepOnDisk(
      harness, folder: folderBefore, name: "unversioned.txt",
      contents: Data("the first bytes".utf8))
    // With versioning off the earlier node is gone, so the file on disk matches
    // no Version at all.
    let current = try await uploadInFake(
      harness, folder: folderBefore, name: row.name, contents: Data("the second bytes".utf8))
    _ = await waitForPath(session.reader, ["Documents", "unversioned.txt"]) {
      $0.handle == current.handle
    }
    #expect(try await session.mega.versions(of: current.handle).count == 1)
    _ = try await harness.engine.rebuildItemStore()
    let folder = try #require(try session.reader.item(at: ["Documents"]))
    let rebuilt = try #require(try session.reader.item(at: ["Documents", "unversioned.txt"]))

    let outcome = try await harness.engine.reimport(
      parent: folder.identifier,
      name: rebuilt.name,
      kind: .file,
      stagedPath: local
    )

    let copy = try #require(outcome.row)
    #expect(copy.name.contains("(Conflicted copy "), "the difference was not an edit")
    #expect(copy.conflictedCopy)
    #expect(outcome.fetchContent == false)
    let children = try await session.mega.children(of: folder.handle)
    #expect(children.contains { $0.name == copy.name })
    #expect(children.contains { $0.name == rebuilt.name })
    try await session.mega.setFileVersioning(wasVersioning)
    print("CONF-12: versioning off turned a difference into \(copy.name)")
  }

  @Test("CONF-12: a resume with no store rebuilds it and re-imports the items on disk")
  func aResumeRebuildsALostStore() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let record = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    let storeURL = harness.engine.storeURL(for: record.domainIdentifier)
    let oldAnchor = try ItemStoreReader(url: storeURL).anchor()
    let oldBudget = try #require(
      try ItemStoreReader(url: storeURL).item(at: ["Documents", "budget.csv"]))
    // The store is lost while the Account is quit, as a restored backup or a
    // deleted container leaves it.
    for suffix in ["", "-wal", "-shm"] {
      try? FileManager.default.removeItem(atPath: storeURL.path + suffix)
    }

    let resumed = try makeHarness(
      directory: harness.directory,
      domainIdentifier: record.domainIdentifier,
      clock: harness.clock,
      options: HarnessOptions(
        server: harness.server,
        sessions: harness.sessions,
        manager: harness.manager
      )
    )
    try await resumed.engine.resume(record)

    let reader = ItemStoreReader(url: storeURL)
    let anchor = try reader.anchor()
    #expect(anchor.epoch != oldAnchor.epoch, "the resume kept the lost store's epoch")
    let budget = try #require(try reader.item(at: ["Documents", "budget.csv"]))
    #expect(budget.identifier != oldBudget.identifier, "the resume kept an identifier")
    #expect(budget.handle == oldBudget.handle)
    let reimport = try #require(harness.manager.reimports.last)
    #expect(reimport.markerWasSet, "the resume re-imported before the marker went up")
    #expect(reimport.epoch == anchor.epoch)
    #expect(!marker(resumed).isSet)
    print(
      "CONF-12: a resume rebuilt the lost store into epoch \(reimport.epoch.map { String($0) } ?? "?")"
    )
  }

  @Test("CONF-12: an item whose parent the store never minted is matched only by its bytes")
  func anUnknownParentNeedsTheBytes() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let session = try await signedIn(harness)
    let folderBefore = try #require(try session.reader.item(at: ["Documents"]))
    let (row, local) = try await downloadInFakeAndKeepOnDisk(
      harness, folder: folderBefore, name: "notes.txt", contents: Data("the cloud bytes".utf8))
    _ = try await harness.engine.rebuildItemStore()
    let rebuilt = try #require(try session.reader.item(at: ["Documents", "notes.txt"]))
    // fileproviderd still holds a folder from the store the rebuild replaced.
    let vanishedParent = ItemIdentifier.random()

    // The bytes are the row's own current Version, so they prove the identity
    // the missing parent cannot.
    let matched = try await harness.engine.reimport(
      parent: vanishedParent, name: rebuilt.name, kind: .file, stagedPath: local)
    #expect(matched == .matched(row: rebuilt, fetchContent: false))

    // The Mac's file at the same name under the lost folder holds other bytes.
    // It must not adopt the row in Documents, and no copy may be made: the call
    // waits for the folder's own re-import instead (ADR-0003, CONF-12).
    let editBytes = Data("the Mac's edit at the lost path".utf8)
    let edited = try temporaryFile("notes.txt", editBytes)
    let childrenBefore = try await session.mega.children(of: folderBefore.handle)
    await #expect(throws: UploadFailure.serverUnreachable) {
      _ = try await harness.engine.reimport(
        parent: vanishedParent, name: rebuilt.name, kind: .file, stagedPath: edited)
    }
    let childrenAfter = try await session.mega.children(of: folderBefore.handle)
    #expect(childrenAfter.count == childrenBefore.count, "the retryable call made a MEGA node")
    #expect(
      !childrenAfter.contains { $0.name.contains("(Conflicted copy ") },
      "the retryable call made a Conflicted copy")
    #expect(try session.reader.item(at: ["Documents", rebuilt.name]) == rebuilt)

    // A folder and a dataless file have no bytes to prove anything with, so they
    // wait too.
    let photos = try #require(try session.reader.item(at: ["Photos"]))
    await #expect(throws: UploadFailure.serverUnreachable) {
      _ = try await harness.engine.reimport(
        parent: vanishedParent, name: photos.name, kind: .folder, stagedPath: nil)
    }
    await #expect(throws: UploadFailure.serverUnreachable) {
      _ = try await harness.engine.reimport(
        parent: vanishedParent, name: rebuilt.name, kind: .file, stagedPath: nil)
    }
  }

  @Test("CONF-12: a failed Version-chain read makes no copy and answers retryably")
  func aFailedVersionReadMakesNoCopy() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let session = try await signedIn(harness)
    let folderBefore = try #require(try session.reader.item(at: ["Documents"]))
    let (row, local) = try await downloadInFakeAndKeepOnDisk(
      harness, folder: folderBefore, name: "unreadable.txt",
      contents: Data("the cloud bytes".utf8))
    // The Mac's bytes match no Version, so only the Version chain can tell.
    try Data("the Mac's edit".utf8).write(to: local)
    _ = try await harness.engine.rebuildItemStore()
    let rebuilt = try #require(try session.reader.item(at: ["Documents", "unreadable.txt"]))
    #expect(rebuilt.identifier != row.identifier)
    let folder = try #require(try session.reader.item(at: ["Documents"]))
    let transient = MegaError.mega(code: -3, message: "the servers did not answer")
    harness.server.failVersions(of: rebuilt.handle, with: transient)
    let childrenBefore = try await session.mega.children(of: folder.handle)

    // The system's call is answered retryably, and nothing is decided on a read
    // that failed.
    let call = UUID()
    let router = ExtensionRequestRouter(engine: harness.engine, appDescription: "Kumo")
    let answer = await router.handle(
      .reimport(
        id: call,
        domain: harness.engine.domainIdentifier,
        parent: folder.identifier.hex,
        name: rebuilt.name,
        kind: "file",
        path: local.path,
        inTrash: false
      ),
      send: { _ in
        // The call reports no progress.
      })
    guard case .uploadFailure(let answerID, _, let code) = answer else {
      Issue.record("the failed read answered \(answer)")
      return
    }
    #expect(answerID == call)
    #expect(code == .serverUnreachable, "a failed read answered \(code)")
    let childrenAfter = try await session.mega.children(of: folder.handle)
    #expect(childrenAfter.count == childrenBefore.count, "the failed read made a MEGA node")
    #expect(
      !childrenAfter.contains { $0.name.contains("(Conflicted copy ") },
      "the failed read made a Conflicted copy")
    #expect(try session.reader.item(at: ["Documents", rebuilt.name]) == rebuilt)

    // Once the read works, the same call makes the copy: the failure was the
    // only reason it did not.
    harness.server.clearVersionFailure(of: rebuilt.handle)
    let outcome = try await harness.engine.reimport(
      parent: folder.identifier, name: rebuilt.name, kind: .file, stagedPath: local)
    #expect(outcome.row?.name.contains("(Conflicted copy ") == true)
  }

  @Test("CONF-12: a rebuild that cannot write its marker leaves the store as it was")
  func aRebuildWithoutAMarkerDoesNothing() async throws {
    let harness = try makeHarness()
    defer {
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: harness.storeDirectory.path)
      try? FileManager.default.removeItem(at: harness.directory)
    }
    let session = try await signedIn(harness)
    let oldAnchor = try session.reader.anchor()
    let oldBudget = try #require(try session.reader.item(at: ["Documents", "budget.csv"]))
    // A store directory this process cannot write makes the marker's write fail,
    // as a full disk does.
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o500], ofItemAtPath: harness.storeDirectory.path)

    await #expect(throws: RebuildMarker.Failure.self) {
      _ = try await harness.engine.rebuildItemStore()
    }

    #expect(try session.reader.anchor() == oldAnchor, "the store was replaced anyway")
    #expect(try session.reader.item(at: ["Documents", "budget.csv"]) == oldBudget)
    #expect(
      harness.manager.reimports.isEmpty,
      "the system was asked to re-import a store the rebuild never wrote")
  }

  @Test("CONF-12: a re-imported item in the Trash is matched by name")
  func aTrashItemMatchesByName() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let session = try await signedIn(harness)
    let row = try #require(try session.reader.item(at: ["Documents", "budget.csv"]))
    try await harness.engine.deleteItem(item: row.identifier, recursive: false)
    _ = try await harness.engine.rebuildItemStore()
    let trashed = try #require(
      try session.reader.trashPage(after: nil, limit: 100).items.first {
        $0.name == row.name
      },
      "the rebuilt store lost the Trash item")

    // A Trash item has no parent identifier of the Drive's kind, so the row is
    // matched by name among the rows in the Trash.
    let outcome = try await harness.engine.reimport(
      parent: nil,
      name: trashed.name,
      kind: .file,
      stagedPath: nil,
      inTrash: true
    )
    #expect(outcome == .matched(row: trashed, fetchContent: false))
  }

  @Test("CONF-12: an item with no row falls through to the ordinary creation")
  func anItemWithNoRowIsCreated() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let session = try await signedIn(harness)
    let folderBefore = try #require(try session.reader.item(at: ["Documents"]))
    let name = "mac-only.txt"
    let local = try temporaryFile(name, Data("a file the Mac made".utf8))

    // No row matched: a file MEGA lost, or one the Mac made while the store was
    // gone, is new to the store and none of its bytes are discarded.
    let outcome = try await harness.engine.reimport(
      parent: folderBefore.identifier,
      name: name,
      kind: .file,
      stagedPath: local
    )
    #expect(outcome == .newItem, "an unknown item answered \(outcome)")

    // The ordinary creation then uploads it and lands its row.
    let template = UUID().uuidString
    let pending = try await harness.engine.beginCreation(
      template: template, parent: folderBefore.identifier, name: name, kind: .file)
    let staged = try stageUpload(
      Data("a file the Mac made".utf8), for: pending.identifier, in: harness)
    let row = try await harness.engine.upload(
      item: pending.identifier,
      template: template,
      parent: folderBefore.identifier,
      name: name,
      kind: .file,
      stagedPath: staged
    )
    #expect(row.name == name)
    #expect(try session.reader.item(at: ["Documents", name]) != nil)
    let children = try await session.mega.children(of: folderBefore.handle)
    #expect(children.contains { $0.name == name }, "the creation never reached MEGA")
    print("CONF-12: \(name) was created with identifier \(row.identifier.hex)")
  }
}
