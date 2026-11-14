import Foundation
import KumoMegaFake
import Testing

@testable import KumoLogic

/// ADR-0005's rules for two writers: the Mac's rename or move wins when both
/// sides change the item, a move cycle keeps MEGA's parent, an edit follows the
/// item into the Rubbish Bin, and a recursive `rm` never deletes for good
/// (CONF-5, CONF-6, CONF-8).
@Suite("Move and delete conflicts")
struct MoveDeleteConflictTests {

  @Test("CONF-5: both sides rename, and the Mac's name wins in the store and on MEGA")
  func bothSidesRename() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let budget = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let client = try await uploadSecondClient(harness)
    _ = try await client.rename(budget.handle, to: "mega.csv")
    _ = try #require(
      await waitForRow(context.reader, budget.identifier, where: { $0.name == "mega.csv" }),
      "the store never took MEGA's rename")

    let row = try await harness.engine.changeItem(
      item: budget.identifier,
      name: "mac.csv",
      destination: .parent(budget.parent)
    )

    #expect(row.name == "mac.csv", "the Mac's rename lost to MEGA's")
    #expect(row.parent == budget.parent)
    #expect(row.handle == budget.handle)
    let node = try await client.node(budget.handle)
    #expect(node.name == "mac.csv", "MEGA kept its own name")
    #expect(node.parent == context.documents.handle)
    try? await client.logout()
  }

  @Test("CONF-5: both sides move, and the Mac's parent wins in the store and on MEGA")
  func bothSidesMove() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let budget = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let reports = try #require(try context.reader.item(at: ["Documents", "Reports"]))
    let projects = try #require(try context.reader.item(at: ["Documents", "Projects"]))
    let client = try await uploadSecondClient(harness)
    _ = try await client.move(budget.handle, to: reports.handle)
    _ = try #require(
      await waitForRow(
        context.reader, budget.identifier, where: { $0.parent == reports.identifier }),
      "the store never took MEGA's move")

    let row = try await harness.engine.changeItem(
      item: budget.identifier,
      name: budget.name,
      destination: .parent(projects.identifier)
    )

    #expect(row.parent == projects.identifier, "the Mac's move lost to MEGA's")
    #expect(row.name == budget.name)
    #expect(row.handle == budget.handle)
    let node = try await client.node(budget.handle)
    #expect(node.parent == projects.handle, "MEGA kept its own parent")
    #expect(node.name == budget.name)
    try? await client.logout()
  }

  @Test("CONF-5: both sides rename and move, and the Mac's name and parent win")
  func bothSidesRenameAndMove() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let versioned = try #require(try context.reader.item(at: ["Documents", "versioned.txt"]))
    let reports = try #require(try context.reader.item(at: ["Documents", "Reports"]))
    let projects = try #require(try context.reader.item(at: ["Documents", "Projects"]))
    let client = try await uploadSecondClient(harness)
    _ = try await client.rename(versioned.handle, to: "mega.txt")
    _ = try await client.move(versioned.handle, to: reports.handle)
    _ = try #require(
      await waitForRow(
        context.reader, versioned.identifier,
        where: { $0.name == "mega.txt" && $0.parent == reports.identifier }),
      "the store never took MEGA's rename and move")

    let row = try await harness.engine.changeItem(
      item: versioned.identifier,
      name: "mac.txt",
      destination: .parent(projects.identifier)
    )

    #expect(row.name == "mac.txt", "the Mac's rename lost to MEGA's")
    #expect(row.parent == projects.identifier, "the Mac's move lost to MEGA's")
    let node = try await client.node(versioned.handle)
    #expect(node.name == "mac.txt")
    #expect(node.parent == projects.handle)
    try? await client.logout()
  }

  @Test("CONF-5: a move cycle keeps MEGA's parent and still applies the Mac's rename")
  func aMoveCycleKeepsMegasParent() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let reports = try #require(try context.reader.item(at: ["Documents", "Reports"]))
    let projects = try #require(try context.reader.item(at: ["Documents", "Projects"]))
    let client = try await uploadSecondClient(harness)
    // MEGA puts Reports inside Projects; the Mac then moves Projects into
    // Reports, which would close the loop.
    _ = try await client.move(reports.handle, to: projects.handle)
    _ = try #require(
      await waitForRow(
        context.reader, reports.identifier, where: { $0.parent == projects.identifier }),
      "the store never took MEGA's move")
    let moveRequests = harness.server.edits.requestCount(.move, named: projects.name)

    let row = try await harness.engine.changeItem(
      item: projects.identifier,
      name: "renamed-project",
      destination: .parent(reports.identifier)
    )

    #expect(row.name == "renamed-project", "the Mac's rename was dropped")
    #expect(row.parent == context.documents.identifier, "the cycle moved the folder")
    #expect(
      harness.server.edits.requestCount(.move, named: projects.name) == moveRequests,
      "the cycle's move reached MEGA")
    #expect(
      harness.server.edits.requestCount(.rename, named: projects.name) == 1,
      "the Mac's rename never reached MEGA")
    let node = try await client.node(projects.handle)
    #expect(node.name == "renamed-project", "MEGA kept the old name")
    #expect(node.parent == context.documents.handle, "MEGA lost its parent")
    let inside = try await client.children(of: projects.handle)
    #expect(inside.contains { $0.handle == reports.handle })
    try? await client.logout()
  }

  @Test("CONF-6: an edit to a file MEGA moved to the Rubbish Bin uploads there")
  func anEditToABinnedFileUploadsThere() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let budget = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let client = try await uploadSecondClient(harness)
    let bin = try await client.rubbishNode()

    _ = try await client.move(budget.handle, to: bin.handle)
    let binned = try #require(
      await waitForRow(context.reader, budget.identifier, where: { $0.inTrash }),
      "the store never took MEGA's move to the bin")

    let row = try await saveInPlace(
      harness, item: binned, contents: "the Mac's edit", base: budget.handle)

    #expect(row.inTrash, "the edit took the item out of the Trash")
    #expect(row.identifier == budget.identifier)
    #expect(row.handle != budget.handle, "the edit made no new Version")
    #expect(!row.conflictedCopy, "a move to the bin became a conflict")
    let inBin = try await client.children(of: bin.handle)
    let names = inBin.filter { $0.name == budget.name }
    #expect(names.count == 1, "the bin holds \(names.count) items named \(budget.name)")
    #expect(names.first?.handle == row.handle)
    let documents = try await client.children(of: context.documents.handle)
    #expect(!documents.contains { $0.kind == .file && $0.name == budget.name })
    try? await client.logout()
  }

  @Test("CONF-8: a recursive rm of a folder with a file the Mac never saw only moves them")
  func aRecursiveRemoveKeepsTheChildren() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let client = try await uploadSecondClient(harness)
    let folderNode = try await client.createFolder(
      named: "rm-\(UUID().uuidString.prefix(6))", in: context.documents.handle)
    let childNode = try await uploadSecondWriterFile(
      client, name: "never-enumerated.txt", in: folderNode.handle)
    let folder = try #require(
      await waitForRow(context.reader, ["Documents", folderNode.name]),
      "the folder never reached the store")
    let child = try #require(
      await waitForRow(context.reader, ["Documents", folderNode.name, childNode.name]),
      "the child never reached the store")

    try await harness.engine.deleteItem(item: folder.identifier, recursive: true)

    let trashed = try #require(try context.reader.item(folder.identifier))
    #expect(trashed.inTrash, "the rm did not move the folder to the Trash")
    let inBin = try await client.children(of: harness.fixture.rubbishNode.handle)
    #expect(inBin.contains { $0.handle == folder.handle }, "MEGA's bin holds no folder")
    // Nothing was deleted for good: both nodes still answer under the folder.
    let childNodeAfter = try await client.node(child.handle)
    #expect(childNodeAfter.parent == folderNode.handle)
    let inside = try await client.children(of: folderNode.handle)
    #expect(inside.contains { $0.handle == child.handle }, "the child was removed for good")
    #expect(try context.reader.item(child.identifier) != nil, "the child's row went")
    try? await client.logout()
  }
}

/// One file the other writer uploads, so the Mac never enumerated it.
func uploadSecondWriterFile(
  _ client: FakeMega,
  name: String,
  in folder: MegaHandle
) async throws -> MegaNode {
  let url = FileManager.default.temporaryDirectory
    .appendingPathComponent("kumo-second-\(UUID().uuidString)")
  try Data("a file the Mac never saw".utf8).write(to: url)
  defer { try? FileManager.default.removeItem(at: url) }
  return try await client.uploadFile(at: url, named: name, in: folder)
}

/// Saves the item where it already is, as Finder's `modifyItem` does when the
/// call changes no name or parent. A binned item stays in the Trash.
@discardableResult
func saveInPlace(
  _ harness: Harness,
  item: StoredItem,
  contents: String,
  base: MegaHandle
) async throws -> StoredItem {
  let destination = AccountEdits.currentDestination(item)
  let staged = try stageUpload(Data(contents.utf8), for: item.identifier, in: harness)
  return try await harness.engine.upload(
    item: item.identifier,
    template: nil,
    parent: item.parent,
    name: item.name,
    destination: destination,
    targetDestination: destination,
    kind: .file,
    stagedPath: staged,
    baseVersion: SocketItemVersion(
      content: Data(base.hex.utf8), metadata: Data("m".utf8))
  )
}
