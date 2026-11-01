import Foundation
import KumoLogic
import Testing

/// ADR-0005's store half: MEGA's Rubbish Bin is the Drive's Trash. Only the
/// bin's direct children carry `in_trash`; everything below a trashed folder
/// keeps its ordinary parent. Every writer follows that rule: a full fetch, a
/// change the feed reports from another client, a reload and a reconcile.
@Suite("Item store trash")
struct ItemStoreTrashTests {
  private let root = MegaHandle(0xA100)
  private let bin = MegaHandle(0xA200)

  @Test("MOVE-2: a full fetch separates the Rubbish Bin from the Drive")
  func aFullFetchSeparatesTheBin() throws {
    let directory = try makeTemporaryDirectory("store-trash-fetch")
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("store.sqlite")
    let documents = node(0xB100, parent: root, name: "Documents", kind: .folder)
    let budget = node(0xC100, parent: documents.handle, name: "budget.csv", kind: .file, size: 76)
    let trashedFile = node(0xC200, parent: bin, name: "old.txt", kind: .file, size: 3)
    let trashedFolder = node(0xB200, parent: bin, name: "Old Folder", kind: .folder)
    let insideTrashed = node(
      0xC300, parent: trashedFolder.handle, name: "inside.txt", kind: .file, size: 4)

    let writer = try ItemStoreWriter(url: url)
    try writer.writeFullDrive(
      root: root,
      trashRoot: bin,
      items: [documents, budget, trashedFile, trashedFolder, insideTrashed]
    )
    let reader = ItemStoreReader(url: url)

    #expect(try reader.rubbishHandle() == bin)
    let drive = try reader.page(parent: nil, after: nil, limit: 100)
    #expect(drive.items.map(\.name) == ["Documents"])

    let trash = try reader.trashPage(after: nil, limit: 100)
    #expect(trash.items.map(\.name).sorted() == ["Old Folder", "old.txt"])
    #expect(trash.items.allSatisfy { $0.inTrash && $0.parent == nil })

    let trashFolder = try #require(trash.items.first { $0.kind == .folder })
    let children = try reader.page(parent: trashFolder.identifier, after: nil, limit: 10)
    let child = try #require(children.items.first { $0.name == "inside.txt" })
    #expect(child.inTrash == false, "a descendant of a trashed folder carries the trash flag")
    #expect(child.parent == trashFolder.identifier)

    #expect(try reader.item(named: "old.txt", parent: nil) == nil)
    #expect(try reader.item(at: ["old.txt"]) == nil)
    #expect(try reader.allItems(after: nil, limit: 100).items.count == 5)
  }

  @Test("MOVE-2: a move from another client puts the item in the Trash and out of its folder")
  func aFeedMoveToTheBin() throws {
    let (writer, reader) = try makeStore()
    let documents = try #require(try reader.item(at: ["Documents"]))
    let budget = try #require(try reader.item(at: ["Documents", "Reports", "budget.csv"]))
    let trashed = node(
      budget.handle.rawValue,
      parent: bin,
      name: "budget.csv",
      kind: .file,
      size: budget.size
    )

    try writer.applyChanges(
      [MegaNodeChange(node: trashed, isRemoved: false)],
      now: Date(timeIntervalSince1970: 1_800_000_100)
    )

    let row = try #require(try reader.item(budget.identifier))
    #expect(row.inTrash)
    #expect(row.parent == nil)
    #expect(row.identifier == budget.identifier, "trashing changed the identifier")
    let inside = try reader.page(parent: documents.identifier, after: nil, limit: 100)
    #expect(!inside.items.contains { $0.identifier == budget.identifier })
    let trash = try reader.trashPage(after: nil, limit: 100)
    #expect(trash.items.contains { $0.identifier == budget.identifier })
  }

  @Test("MOVE-2: a move out of the Trash puts the item back and keeps its identifier")
  func aFeedMoveOutOfTheBin() throws {
    let (writer, reader) = try makeStore()
    let budget = try #require(try reader.item(at: ["Documents", "Reports", "budget.csv"]))
    try writer.applyChanges(
      [MegaNodeChange(node: copy(budget, parent: bin), isRemoved: false)],
      now: Date(timeIntervalSince1970: 1_800_000_100)
    )
    let reports = try #require(try reader.item(at: ["Documents", "Reports"]))

    try writer.applyChanges(
      [MegaNodeChange(node: copy(budget, parent: reports.handle), isRemoved: false)],
      now: Date(timeIntervalSince1970: 1_800_000_200)
    )

    let row = try #require(try reader.item(budget.identifier))
    #expect(row.inTrash == false)
    #expect(row.parent == reports.identifier)
    #expect(try reader.trashPage(after: nil, limit: 100).items.isEmpty)
  }

  @Test("MOVE-2: trashing a folder leaves its children under it, not in the Trash's list")
  func trashingAFolderKeepsItsChildren() throws {
    let (writer, reader) = try makeStore()
    let documents = try #require(try reader.item(at: ["Documents"]))
    let report = try #require(try reader.item(at: ["Documents", "Reports"]))
    try writer.applyChanges(
      [MegaNodeChange(node: copy(report, parent: bin), isRemoved: false)],
      now: Date(timeIntervalSince1970: 1_800_000_100)
    )

    let trash = try reader.trashPage(after: nil, limit: 100)
    #expect(trash.items.map(\.identifier) == [report.identifier])
    let inside = try reader.page(parent: report.identifier, after: nil, limit: 100)
    #expect(inside.items.map(\.name) == ["budget.csv"])
    #expect(inside.items.allSatisfy { !$0.inTrash })
    let oldFolder = try reader.page(parent: documents.identifier, after: nil, limit: 100)
    #expect(!oldFolder.items.contains { $0.identifier == report.identifier })
  }

  @Test("MOVE-2: a reconcile keeps trashed rows and writes only real differences")
  func aReconcileKeepsTheTrash() throws {
    let (writer, reader) = try makeStore()
    let documents = try #require(try reader.item(at: ["Documents"]))
    let reports = try #require(try reader.item(at: ["Documents", "Reports"]))
    let budget = try #require(try reader.item(at: ["Documents", "Reports", "budget.csv"]))
    let items = [
      copy(documents, parent: root),
      copy(reports, parent: documents.handle),
      copy(budget, parent: bin),
    ]

    let first = try writer.reconcile(
      items: items, root: root, trashRoot: bin, now: Date())
    #expect(first != nil)
    let trash = try reader.trashPage(after: nil, limit: 100)
    #expect(trash.items.contains { $0.identifier == budget.identifier })
    #expect(try reader.item(at: ["Documents", "Reports", "budget.csv"]) == nil)

    let second = try writer.reconcile(
      items: items, root: root, trashRoot: bin, now: Date())
    #expect(second == nil, "the same tree wrote a change")
  }

  @Test("MOVE-3: deleting rows tombstones the item and every descendant")
  func deletingRowsTombstonesTheSubtree() throws {
    let (writer, reader) = try makeStore()
    let report = try #require(try reader.item(at: ["Documents", "Reports"]))
    let before = try reader.anchor()
    #expect(try writer.deleteItemRows(identifier: report.identifier, now: Date()))
    #expect(try reader.item(report.identifier) == nil)
    #expect(try reader.item(at: ["Documents", "Reports"]) == nil)
    #expect(try reader.item(at: ["Documents", "Reports", "budget.csv"]) == nil)
    let changes = try reader.changes(
      after: before, current: try reader.anchor(), limit: 100)
    #expect(changes.deleted.count == 2)
    #expect(changes.deleted.contains(report.identifier))
    #expect(try !writer.deleteItemRows(identifier: report.identifier, now: Date()))
  }

  @Test("MOVE-1: a committed rename and move writes MEGA's row")
  func aCommittedChangeWritesTheRow() throws {
    let (writer, reader) = try makeStore()
    let budget = try #require(try reader.item(at: ["Documents", "Reports", "budget.csv"]))
    let reports = try #require(try reader.item(at: ["Documents", "Reports"]))
    let renamed = node(
      budget.handle.rawValue,
      parent: reports.handle,
      name: "invoice.csv",
      kind: .file,
      size: budget.size
    )
    let row = try #require(
      try writer.commitItemChange(
        identifier: budget.identifier,
        node: renamed,
        parent: budget.parent,
        inTrash: false
      )
    )
    #expect(row.name == "invoice.csv")
    #expect(row.sequence > budget.sequence)
    #expect(
      try reader.item(at: ["Documents", "Reports", "invoice.csv"])?.identifier
        == budget.identifier)
    #expect(
      try writer.commitItemChange(
        identifier: budget.identifier,
        node: renamed,
        parent: budget.parent,
        inTrash: false
      )?.sequence == row.sequence,
      "an unchanged row took a new sequence number")
  }

  private func makeStore() throws -> (ItemStoreWriter, ItemStoreReader) {
    let directory = try makeTemporaryDirectory("store-trash")
    let url = directory.appendingPathComponent("store.sqlite")
    let documents = node(0xB100, parent: root, name: "Documents", kind: .folder)
    let reports = node(0xB200, parent: documents.handle, name: "Reports", kind: .folder)
    let budget = node(
      0xC100, parent: reports.handle, name: "budget.csv", kind: .file, size: 76)
    let writer = try ItemStoreWriter(url: url)
    try writer.writeFullDrive(
      root: root, trashRoot: bin, items: [documents, reports, budget])
    return (writer, ItemStoreReader(url: url))
  }

  private func copy(_ row: StoredItem, parent: MegaHandle) -> MegaNode {
    MegaNode(
      handle: row.handle,
      parent: parent,
      name: row.name,
      kind: row.kind,
      size: row.size,
      creationDate: row.creationDate,
      modificationDate: row.modificationDate,
      fingerprint: row.fingerprint
    )
  }

  private func node(
    _ handle: UInt64,
    parent: MegaHandle,
    name: String,
    kind: MegaNodeKind,
    size: Int64? = nil
  ) -> MegaNode {
    MegaNode(
      handle: MegaHandle(handle),
      parent: parent,
      name: name,
      kind: kind,
      size: kind == .file ? size : nil,
      creationDate: Date(timeIntervalSince1970: 1_792_118_600),
      modificationDate: kind == .file
        ? Date(timeIntervalSince1970: 1_792_118_555) : nil,
      fingerprint: kind == .file ? "DAUw3oQ-fDOaGB1LBGHD3fPK1QQbj9Fq" : nil
    )
  }
}
