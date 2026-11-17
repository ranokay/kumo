import Foundation
import KumoMegaFake
import Testing

@testable import KumoLogic

/// ADR-0005's rule that an edit beats a permanent deletion, in both
/// directions: a save MEGA deleted forever answers `noSuchItem` and the system
/// re-creates it, a create or move into a deleted folder re-creates the folder,
/// and a permanent delete of an item with a newer Version is rejected
/// (CONF-7).
@Suite("Deleted-file conflicts")
struct DeletedFileConflictTests {

  @Test("CONF-7: a save against a node MEGA deleted is noSuchItem at the first check")
  func aSaveAtTheFirstCheckAnswersNoSuchItem() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let budget = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let client = try await uploadSecondClient(harness)
    // MEGA deletes the file before the feed reaches the store: the row is still
    // there and the node is gone.
    harness.server.forgetNode(budget.handle, for: harness.fixture.account.email)

    let staged = try stageUpload(Data("the Mac's edit".utf8), for: budget.identifier, in: harness)
    let error = await failure {
      try await harness.engine.upload(
        item: budget.identifier,
        template: nil,
        parent: budget.parent,
        name: budget.name,
        kind: .file,
        stagedPath: staged,
        baseVersion: SocketItemVersion(
          content: Data(budget.handle.hex.utf8), metadata: Data("m".utf8))
      )
    }

    #expect(error as? UploadFailure == .noSuchItem, "the save answered \(error as Any)")
    let row = try #require(try context.reader.item(budget.identifier))
    #expect(row.handle == budget.handle, "the failed save moved the row")
    #expect(try context.reader.stagedEdit(identifier: budget.identifier) == nil)
    #expect(try Data(contentsOf: staged) == Data("the Mac's edit".utf8), "the Mac's bytes went")
    let documents = try await client.children(of: context.documents.handle)
    #expect(!documents.contains { $0.kind == .file && $0.name == budget.name })
    try? await client.logout()
  }

  @Test("CONF-7: a save against a node MEGA deleted is noSuchItem at the second check")
  func aSaveAtTheSecondCheckAnswersNoSuchItem() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let budget = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let client = try await uploadSecondClient(harness)
    let stopPoints = await harness.engine.debugStopPoints
    try await harness.engine.armStopPoint(DebugStopPoints.uploadCommit)

    let staged = try stageUpload(Data("the Mac's edit".utf8), for: budget.identifier, in: harness)
    let call = Task {
      try await harness.engine.upload(
        item: budget.identifier,
        template: nil,
        parent: budget.parent,
        name: budget.name,
        kind: .file,
        stagedPath: staged,
        baseVersion: SocketItemVersion(
          content: Data(budget.handle.hex.utf8), metadata: Data("m".utf8))
      )
    }
    #expect(
      await harness.engine.waitForStopPoint(DebugStopPoints.uploadCommit, timeout: 5),
      "the staged upload never reached the commit point")
    let record = try #require(try context.reader.stagedEdit(identifier: budget.identifier))
    let stagedHandle = try #require(record.stagedHandle)
    harness.server.forgetNode(budget.handle, for: harness.fixture.account.email)
    await harness.engine.releaseStopPoint(DebugStopPoints.uploadCommit)
    _ = stopPoints

    let error = await failure { try await call.value }

    #expect(error as? UploadFailure == .noSuchItem, "the save answered \(error as Any)")
    // The staged node is deleted for good and the record goes, so no copy is
    // made and no row is written.
    await #expect(throws: MegaError.nodeNotFound(stagedHandle)) {
      _ = try await client.node(stagedHandle)
    }
    #expect(try context.reader.stagedEdit(identifier: budget.identifier) == nil)
    let row = try #require(try context.reader.item(budget.identifier))
    #expect(row.handle == budget.handle, "the failed save made a Version")
    #expect(try Data(contentsOf: staged) == Data("the Mac's edit".utf8), "the Mac's bytes went")
    try? await client.logout()
  }

  @Test("CONF-7: a transient MEGA failure is not a deletion")
  func aTransientLookupIsNotADeletion() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let budget = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    harness.server.failNextNodeRead(.mega(code: -3, message: "transient"))

    let staged = try stageUpload(Data("the Mac's edit".utf8), for: budget.identifier, in: harness)
    let error = await failure {
      try await harness.engine.upload(
        item: budget.identifier,
        template: nil,
        parent: budget.parent,
        name: budget.name,
        kind: .file,
        stagedPath: staged,
        baseVersion: SocketItemVersion(
          content: Data(budget.handle.hex.utf8), metadata: Data("m".utf8))
      )
    }

    // A failed lookup is thrown, not read as a permanent deletion: the row and
    // the Mac's bytes stay, and nothing is staged.
    #expect(error as? MegaError == .mega(code: -3, message: "transient"))
    #expect(try context.reader.item(budget.identifier) != nil, "the row went")
    #expect(try context.reader.stagedEdit(identifier: budget.identifier) == nil)
    #expect(try Data(contentsOf: staged) == Data("the Mac's edit".utf8))
  }

  @Test("CONF-7: a deletion-conflicted create keeps a live row's identifier")
  func aDeletionConflictedCreateKeepsALiveRowsIdentifier() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let budget = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let client = try await uploadSecondClient(harness)
    // MEGA deletes the file, but its feed has not reached the store yet: the
    // row is still there when the create arrives.
    harness.server.forgetNode(budget.handle, for: harness.fixture.account.email)

    let pending = try await harness.engine.beginCreation(
      template: budget.identifier.hex,
      parent: budget.parent,
      name: budget.name,
      kind: .file,
      deletionConflicted: true
    )

    #expect(pending.identifier == budget.identifier, "the create minted a new identifier")
    #expect(try context.reader.item(budget.identifier) == nil, "the dead row stayed")
    #expect(try context.reader.removedItem(budget.identifier)?.name == budget.name)

    let staged = try stageUpload(Data("the Mac's edit".utf8), for: pending.identifier, in: harness)
    let row = try await harness.engine.upload(
      item: pending.identifier,
      template: budget.identifier.hex,
      parent: budget.parent,
      name: budget.name,
      kind: .file,
      stagedPath: staged
    )
    #expect(row.identifier == budget.identifier)
    let node = try await client.node(row.handle)
    #expect(node.parent == context.documents.handle)
    #expect(node.name == budget.name)
    try? await client.logout()
  }

  @Test(
    "CONF-7: a deletion-conflicted create re-creates the folder and keeps the file's identifier")
  func aDeletionConflictedCreateRestoresTheFolder() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let budget = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let reports = try #require(try context.reader.item(at: ["Documents", "Reports"]))
    let client = try await uploadSecondClient(harness)
    _ = try await harness.engine.changeItem(
      item: budget.identifier, name: budget.name, destination: .parent(reports.identifier))
    try await deleteForever(client, reports.handle, in: context.reader)
    #expect(try context.reader.item(reports.identifier) == nil)
    #expect(try context.reader.item(budget.identifier) == nil)

    let pending = try await harness.engine.beginCreation(
      template: budget.identifier.hex,
      parent: reports.identifier,
      name: budget.name,
      kind: .file,
      deletionConflicted: true
    )

    #expect(pending.identifier == budget.identifier, "the create minted a new identifier")
    let folder = try #require(
      try context.reader.item(at: ["Documents", reports.name]),
      "the folder was not re-created")
    #expect(folder.kind == .folder)
    #expect(folder.parent == context.documents.identifier)
    #expect(try context.reader.removedItem(folder.identifier) == nil, "the folder is a tombstone")

    let staged = try stageUpload(
      Data("the Mac's edit".utf8), for: pending.identifier, in: harness)
    let row = try await harness.engine.upload(
      item: pending.identifier,
      template: budget.identifier.hex,
      parent: reports.identifier,
      name: budget.name,
      kind: .file,
      stagedPath: staged
    )

    #expect(row.identifier == budget.identifier)
    #expect(row.parent == folder.identifier)
    let node = try await client.node(row.handle)
    #expect(node.parent == folder.handle)
    let children = try await client.children(of: folder.handle)
    #expect(children.contains { $0.handle == row.handle && $0.name == budget.name })
    try? await client.logout()
  }

  @Test("CONF-7: a move into a folder MEGA deleted re-creates the folder")
  func aMoveIntoADeletedFolderRestoresIt() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let versioned = try #require(try context.reader.item(at: ["Documents", "versioned.txt"]))
    let reports = try #require(try context.reader.item(at: ["Documents", "Reports"]))
    let client = try await uploadSecondClient(harness)
    try await deleteForever(client, reports.handle, in: context.reader)
    #expect(try context.reader.item(reports.identifier) == nil)

    let row = try await harness.engine.changeItem(
      item: versioned.identifier,
      name: versioned.name,
      destination: .parent(reports.identifier)
    )

    let folder = try #require(
      try context.reader.item(at: ["Documents", reports.name]),
      "the folder was not re-created")
    #expect(folder.parent == context.documents.identifier)
    #expect(row.parent == folder.identifier)
    let node = try await client.node(versioned.handle)
    #expect(node.parent == folder.handle)
    try? await client.logout()
  }

  @Test("CONF-7: a rename alone of a file MEGA deleted forever answers noSuchItem")
  func aRenameOfADeletedFileAnswersNoSuchItem() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let budget = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let reports = try #require(try context.reader.item(at: ["Documents", "Reports"]))
    let client = try await uploadSecondClient(harness)
    _ = try await harness.engine.changeItem(
      item: budget.identifier, name: budget.name, destination: .parent(reports.identifier))
    try await deleteForever(client, reports.handle, in: context.reader)

    let error = await failure {
      try await harness.engine.changeItem(
        item: budget.identifier,
        name: "renamed.csv",
        destination: .parent(context.documents.identifier)
      )
    }

    #expect(error as? UploadFailure == .noSuchItem, "the rename answered \(error as Any)")
    #expect(try context.reader.item(budget.identifier) == nil, "the rename brought the file back")
    let documents = try await client.children(of: context.documents.handle)
    #expect(!documents.contains { $0.name == reports.name }, "the folder came back")
    #expect(!documents.contains { $0.name == "renamed.csv" })
    try? await client.logout()
  }

  @Test("CONF-7: a permanent delete after the Mac's own save goes through")
  func aDeleteAfterTheMacsOwnSaveGoesThrough() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let budget = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let client = try await uploadSecondClient(harness)
    let trashed = try await harness.engine.changeItem(
      item: budget.identifier, name: budget.name, destination: .trash)

    let saved = try await saveInPlace(
      harness, item: trashed, contents: "the Mac's edit", base: trashed.handle)
    #expect(saved.handle != trashed.handle, "the save made no Version")
    #expect(try context.reader.isOwnVersion(identifier: budget.identifier, handle: saved.handle))

    try await harness.engine.deleteItem(
      item: budget.identifier,
      recursive: false,
      version: SocketItemVersion(
        content: Data(trashed.handle.hex.utf8), metadata: Data("m".utf8))
    )

    #expect(try context.reader.item(budget.identifier) == nil, "the delete was refused")
    await #expect(throws: MegaError.nodeNotFound(saved.handle)) {
      _ = try await client.node(saved.handle)
    }
    try? await client.logout()
  }

  @Test("CONF-7: a second writer's Version rejects the permanent delete")
  func aForeignVersionRejectsTheDelete() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let budget = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let client = try await uploadSecondClient(harness)
    let trashed = try await harness.engine.changeItem(
      item: budget.identifier, name: budget.name, destination: .trash)
    let foreign = try await uploadVersion(
      client, name: budget.name, in: harness.fixture.rubbishNode.handle,
      contents: "the other writer's edit")
    try await waitForHandle(context.reader, budget.identifier, foreign.handle)
    let error = await failure {
      try await harness.engine.deleteItem(
        item: budget.identifier,
        recursive: false,
        version: SocketItemVersion(
          content: Data(trashed.handle.hex.utf8), metadata: Data("m".utf8))
      )
    }

    if case .deletionRejected? = error as? UploadFailure {
      // The rejection carries the row the system needs to put the item back.
    } else {
      Issue.record("the delete answered \(error as Any)")
    }
    // A rejected deletion is the router's normal answer, not a failed upload:
    // no Failed row and no "Couldn't upload" notification.
    #expect(try context.reader.failedCall(identifier: budget.identifier) == nil)
    #expect(uploadFailureNotifications(harness).isEmpty)
    let row = try #require(try context.reader.item(budget.identifier), "the row went")
    #expect(row.inTrash)
    #expect(row.handle == foreign.handle)
    let node = try await client.node(foreign.handle)
    #expect(node.name == budget.name, "MEGA lost the file")
    try? await client.logout()
  }
}

/// Removes a folder and its children for good, then waits for the store to
/// drop every row.
func deleteForever(
  _ client: FakeMega,
  _ handle: MegaHandle,
  in reader: ItemStoreReader
) async throws {
  let removed = try await client.children(of: handle)
  try await client.remove(handle)
  let deadline = Date().addingTimeInterval(5)
  while Date() < deadline {
    let gone = try removed.allSatisfy {
      (try? reader.item(handle: $0.handle)) == nil
    }
    if gone { return }
    try? await Task.sleep(for: .milliseconds(10))
  }
  Issue.record("the store never applied the permanent delete")
}

/// Runs a throwing call and answers the error it threw.
func failure<T>(_ body: () async throws -> T) async -> (any Error)? {
  do {
    _ = try await body()
    return nil
  } catch {
    return error
  }
}
