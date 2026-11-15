import Foundation
import KumoMegaFake
import Testing

@testable import KumoLogic

/// CONF-12's failure paths and fall-throughs: a read that fails, a marker that
/// cannot be written, a Trash item, a file the store has no row for, and a
/// Version left over from before versioning was turned off.
extension AccountReimportTests {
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

  @Test("CONF-12: a resume finishes a rebuild an earlier run left half done")
  func aResumeFinishesAPendingRebuild() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let record = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    let storeURL = harness.engine.storeURL(for: record.domainIdentifier)
    // The store is the rebuilt one and the marker is up, as a crash between the
    // write and the system's re-import leaves them.
    try RebuildMarker(storeURL: storeURL).set()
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

    let reimport = try #require(
      harness.manager.reimports.first,
      "the resume did not finish the pending re-import")
    #expect(reimport.markerWasSet, "the re-import ran without the marker")
    #expect(!RebuildMarker(storeURL: storeURL).isSet, "the marker outlived the re-import")
  }

  @Test("CONF-12: an edited Trash item becomes a Conflicted copy")
  func anEditedTrashItemBecomesAConflictedCopy() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let session = try await signedIn(harness)
    let folder = try #require(try session.reader.item(at: ["Documents"]))
    let (row, local) = try await downloadInFakeAndKeepOnDisk(
      harness, folder: folder, name: "trashed.txt", contents: Data("the cloud bytes".utf8))
    try await harness.engine.deleteItem(item: row.identifier, recursive: false)
    let trashed = try #require(
      await waitForRow(session.reader, row.identifier, where: { $0.inTrash }),
      "the file never reached the Trash")
    // The Mac's edit reached the Trash item's file but not MEGA.
    try Data("the Mac's edit".utf8).write(to: local)
    _ = try await harness.engine.rebuildItemStore()
    let rebuilt = try #require(
      try session.reader.trashPage(after: nil, limit: 100).items.first {
        $0.name == row.name
      },
      "the rebuilt store lost the Trash item")
    #expect(rebuilt.identifier != trashed.identifier, "the rebuild kept the identifier")

    let outcome = try await harness.engine.reimport(
      parent: nil,
      name: rebuilt.name,
      kind: .file,
      stagedPath: local,
      inTrash: true
    )

    let copy = try #require(outcome.row)
    #expect(outcome.fetchContent == false, "the edited Trash item answered a fetch")
    #expect(
      copy.name.contains("(Conflicted copy "),
      "the edited Trash item did not become a copy: \(copy.name)")
    #expect(copy.inTrash, "the copy left the Trash")
    #expect(copy.identifier == rebuilt.identifier)
    #expect(try Data(contentsOf: local) == Data("the Mac's edit".utf8))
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
