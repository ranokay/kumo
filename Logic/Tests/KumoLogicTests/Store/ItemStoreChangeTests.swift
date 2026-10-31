import Foundation
import KumoLogic
import Testing

/// ADR-0004's change journal: one sequence number per change, tombstones, exact
/// paging, and anchors that expire only from another epoch or below the pruned
/// floor.
@Suite("Item store change journal")
struct ItemStoreChangeTests {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)
  private let month: TimeInterval = 30 * 24 * 60 * 60

  @Test("FEED-6: a replayed change batch changes nothing")
  func replayedBatchChangesNothing() throws {
    let store = try makeStore()
    defer { store.remove() }
    let before = try store.reader.anchor()
    let renamed = rename(store.file, to: "invoice.csv")

    let first = try store.writer.applyChanges(
      [MegaNodeChange(node: renamed, isRemoved: false)], now: now)
    let afterFirst = try store.reader.anchor()
    #expect(first != nil)
    #expect(afterFirst.sequence == before.sequence + 1)
    #expect(try store.reader.item(store.fileIdentifier)?.name == "invoice.csv")

    let second = try store.writer.applyChanges(
      [MegaNodeChange(node: renamed, isRemoved: false)], now: now)
    #expect(second == nil, "a replayed batch wrote a row")
    #expect(try store.reader.anchor() == afterFirst, "a replayed batch moved the sequence")
  }

  @Test("FEED-6: each row and tombstone takes its own sequence number")
  func eachChangeTakesItsOwnSequence() throws {
    let store = try makeStore()
    defer { store.remove() }
    let start = try store.reader.anchor().sequence
    let added = makeNode(
      0xD100, parent: store.folder.handle, name: "notes.txt", kind: .file, size: 4)
    let renamed = rename(store.file, to: "invoice.csv")

    try store.writer.applyChanges(
      [
        MegaNodeChange(node: added, isRemoved: false),
        MegaNodeChange(node: renamed, isRemoved: false),
      ],
      now: now
    )
    #expect(try store.reader.anchor().sequence == start + 2)

    try store.writer.applyChanges(
      [MegaNodeChange(node: added, isRemoved: true)], now: now)
    #expect(try store.reader.anchor().sequence == start + 3)

    let current = try store.reader.anchor()
    let page = try store.reader.changes(
      after: ItemStoreAnchor(epoch: current.epoch, sequence: start),
      current: current,
      limit: 10
    )
    #expect(page.items.map(\.name).sorted() == ["invoice.csv"])
    #expect(page.items.first?.sequence == start + 2)
    #expect(page.deleted.count == 1)
    let tombstonePage = try store.reader.changes(
      after: ItemStoreAnchor(epoch: current.epoch, sequence: start + 2),
      current: current,
      limit: 1
    )
    #expect(tombstonePage.deleted == page.deleted)
    #expect(tombstonePage.anchor.sequence == start + 3)
  }

  @Test("FEED-6: repeated changes to one item collapse into one")
  func repeatedChangesCollapse() throws {
    let store = try makeStore()
    defer { store.remove() }
    let start = try store.reader.anchor()
    let firstName = rename(store.file, to: "first.csv")
    let secondName = rename(store.file, to: "second.csv")

    try store.writer.applyChanges(
      [MegaNodeChange(node: firstName, isRemoved: false)], now: now)
    try store.writer.applyChanges(
      [MegaNodeChange(node: secondName, isRemoved: false)], now: now)

    let page = try store.reader.changes(
      after: start, current: try store.reader.anchor(), limit: 10)
    #expect(page.items.count == 1, "the journal kept both names of one item")
    #expect(page.items.first?.name == "second.csv")
    #expect(page.items.first?.sequence == start.sequence + 2)
  }

  @Test("FEED-7: a page larger than the limit ends at its last change")
  func pagingIsExact() throws {
    let store = try makeStore()
    defer { store.remove() }
    let start = try store.reader.anchor()
    let nodes = ["alpha.txt", "bravo.txt", "charlie.txt"].enumerated().map { index, name in
      makeNode(
        UInt64(0xD200 + index), parent: store.folder.handle, name: name, kind: .file, size: 1)
    }
    try store.writer.applyChanges(
      nodes.map { MegaNodeChange(node: $0, isRemoved: false) }, now: now)

    var anchor = start
    var names: [String] = []
    var moreComing = true
    var pages = 0
    while moreComing {
      let page = try store.reader.changes(
        after: anchor, current: try store.reader.anchor(), limit: 1)
      names.append(contentsOf: page.items.map(\.name))
      #expect(page.items.count + page.deleted.count <= 1)
      anchor = page.anchor
      moreComing = page.moreComing
      pages += 1
    }

    #expect(names.sorted() == nodes.map(\.name).sorted())
    #expect(pages == 3, "the batch did not page one change at a time")
  }

  @Test("FEED-7: an anchor below a kept tombstone still gets that tombstone")
  func keptTombstoneIsReturned() throws {
    let store = try makeStore()
    defer { store.remove() }
    let beforeTombstone = try store.reader.anchor()
    let added = makeNode(
      0xD300, parent: store.folder.handle, name: "gone.txt", kind: .file, size: 1)
    try store.writer.applyChanges(
      [MegaNodeChange(node: added, isRemoved: false)], now: now)
    try store.writer.applyChanges(
      [MegaNodeChange(node: added, isRemoved: true)], now: now)

    let page = try store.reader.changes(
      after: beforeTombstone, current: try store.reader.anchor(), limit: 10)
    #expect(page.deleted.count == 1, "the kept tombstone was hidden behind its anchor")
  }

  @Test("FEED-7: an anchor from another epoch expires")
  func anotherEpochExpires() throws {
    let store = try makeStore()
    defer { store.remove() }
    let current = try store.reader.anchor()
    let old = ItemStoreAnchor(epoch: current.epoch &+ 1, sequence: current.sequence)
    #expect(throws: ItemStoreError.syncAnchorExpired) {
      _ = try store.reader.changes(after: old, current: current, limit: 10)
    }
  }

  @Test("FEED-8: a tombstone pruned after 30 days expires older anchors")
  func prunedTombstoneExpiresOldAnchors() throws {
    let store = try makeStore()
    defer { store.remove() }
    let before = try store.reader.anchor()
    let added = makeNode(
      0xD400, parent: store.folder.handle, name: "gone.txt", kind: .file, size: 1)
    try store.writer.applyChanges(
      [MegaNodeChange(node: added, isRemoved: false)], now: now)
    try store.writer.applyChanges(
      [MegaNodeChange(node: added, isRemoved: true)], now: now)

    #expect(try store.writer.pruneTombstones(now: now.addingTimeInterval(month)) == 0)
    let floor = try store.writer.pruneTombstones(
      now: now.addingTimeInterval(month + 1))
    #expect(floor > before.sequence)

    #expect(throws: ItemStoreError.syncAnchorExpired) {
      _ = try store.reader.changes(
        after: before, current: try store.reader.anchor(), limit: 10)
    }
    let atFloor = ItemStoreAnchor(
      epoch: try store.reader.anchor().epoch, sequence: floor)
    let page = try store.reader.changes(
      after: atFloor, current: try store.reader.anchor(), limit: 10)
    #expect(page.deleted.isEmpty)
  }

  @Test("FEED-6: a folder removed for good tombstones its descendants")
  func removedFolderTombstonesDescendants() throws {
    let store = try makeStore()
    defer { store.remove() }
    let start = try store.reader.anchor()

    try store.writer.applyChanges(
      [MegaNodeChange(node: store.folder, isRemoved: true)], now: now)

    let page = try store.reader.changes(
      after: start, current: try store.reader.anchor(), limit: 10)
    #expect(page.deleted.count == 2, "the folder and its child did not both leave tombstones")
    #expect(try store.reader.item(store.folderIdentifier) == nil)
    #expect(try store.reader.item(store.fileIdentifier) == nil)
    #expect(try store.reader.anchor().sequence == start.sequence + 2)
  }

  @Test("FEED-6: a move out of the Drive tombstones the node and its children")
  func movedOutTombstonesSubtree() throws {
    let store = try makeStore()
    defer { store.remove() }
    let outside = MegaHandle(0xF000)
    let movedFolder = makeNode(
      store.folder.handle.rawValue,
      parent: outside,
      name: store.folder.name,
      kind: .folder
    )
    try store.writer.applyChanges(
      [MegaNodeChange(node: movedFolder, isRemoved: false)], now: now)

    #expect(try store.reader.item(store.folderIdentifier) == nil)
    #expect(try store.reader.item(store.fileIdentifier) == nil)
  }

  @Test("FEED-6: a child before its new parent in one batch is accepted")
  func childBeforeParentInOneBatch() throws {
    let store = try makeStore()
    defer { store.remove() }
    let folder = makeNode(0xB900, parent: store.root, name: "New", kind: .folder)
    let child = makeNode(
      0xC900, parent: folder.handle, name: "inside.txt", kind: .file, size: 1)

    try store.writer.applyChanges(
      [
        MegaNodeChange(node: child, isRemoved: false),
        MegaNodeChange(node: folder, isRemoved: false),
      ],
      now: now
    )

    #expect(try store.reader.item(at: ["New", "inside.txt"]) != nil)
  }

  @Test("FEED-6: a parent moved outside cannot keep a changed child")
  func parentMovedOutsideDropsChangedChild() throws {
    let store = try makeStore()
    defer { store.remove() }
    let renamedChild = rename(store.file, to: "renamed.csv")
    let movedFolder = MegaNode(
      handle: store.folder.handle,
      parent: nil,
      name: store.folder.name,
      kind: .folder,
      size: nil,
      creationDate: store.folder.creationDate,
      modificationDate: nil,
      fingerprint: nil
    )

    try store.writer.applyChanges(
      [
        MegaNodeChange(node: renamedChild, isRemoved: false),
        MegaNodeChange(node: movedFolder, isRemoved: false),
      ],
      now: now
    )

    #expect(try store.reader.item(store.folderIdentifier) == nil)
    #expect(try store.reader.item(store.fileIdentifier) == nil)
  }

  @Test("FEED-6: a nil-parent node is outside the Drive, never a top-level item")
  func nilParentIsOutsideTheDrive() throws {
    let store = try makeStore()
    defer { store.remove() }
    let countBefore = try store.reader.itemCount()
    let orphan = makeNode(
      0xF100, parent: nil, name: "rubbish.txt", kind: .file, size: 3)

    let applied = try store.writer.applyChanges(
      [MegaNodeChange(node: orphan, isRemoved: false)], now: now)

    #expect(applied == nil, "a nil-parent node wrote a change")
    #expect(try store.reader.itemCount() == countBefore)
    #expect(try store.reader.item(at: ["rubbish.txt"]) == nil)
  }
}

extension ItemStoreChangeTests {
  struct Store {
    let directory: URL
    let url: URL
    let writer: ItemStoreWriter
    let reader: ItemStoreReader
    let root: MegaHandle
    let folder: MegaNode
    let file: MegaNode
    let folderIdentifier: ItemIdentifier
    let fileIdentifier: ItemIdentifier
  }

  func makeStore() throws -> Store {
    let directory = try makeTemporaryDirectory("change-journal")
    let url = directory.appendingPathComponent("store.sqlite")
    let root = MegaHandle(0xA100)
    let folder = makeNode(0xB100, parent: root, name: "Documents", kind: .folder)
    let file = makeNode(
      0xC100,
      parent: folder.handle,
      name: "budget.csv",
      kind: .file,
      size: 76,
      modified: 1_792_118_555,
      fingerprint: "DAUw3oQ-fDOaGB1LBGHD3fPK1QQbj9Fq"
    )
    let writer = try ItemStoreWriter(url: url)
    try writer.writeFullDrive(root: root, items: [folder, file])
    let reader = ItemStoreReader(url: url)
    let folderRow = try #require(try reader.item(at: ["Documents"]))
    let fileRow = try #require(try reader.item(at: ["Documents", "budget.csv"]))
    return Store(
      directory: directory,
      url: url,
      writer: writer,
      reader: reader,
      root: root,
      folder: folder,
      file: file,
      folderIdentifier: folderRow.identifier,
      fileIdentifier: fileRow.identifier
    )
  }

  func makeNode(
    _ handle: UInt64,
    parent: MegaHandle?,
    name: String,
    kind: MegaNodeKind,
    size: Int64? = nil,
    modified: TimeInterval? = nil,
    fingerprint: String? = nil
  ) -> MegaNode {
    MegaNode(
      handle: MegaHandle(handle),
      parent: parent,
      name: name,
      kind: kind,
      size: kind == .file ? size : nil,
      creationDate: Date(timeIntervalSince1970: 1_792_118_600),
      modificationDate: kind == .file
        ? Date(timeIntervalSince1970: modified ?? 1_792_118_600) : nil,
      fingerprint: kind == .file ? fingerprint : nil
    )
  }

  func rename(_ node: MegaNode, to name: String) -> MegaNode {
    MegaNode(
      handle: node.handle,
      parent: node.parent,
      name: name,
      kind: node.kind,
      size: node.size,
      creationDate: node.creationDate,
      modificationDate: node.modificationDate,
      fingerprint: node.fingerprint
    )
  }
}

extension ItemStoreChangeTests.Store {
  func remove() {
    try? FileManager.default.removeItem(at: directory)
  }
}
