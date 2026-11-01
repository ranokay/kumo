import Foundation
import Testing

@testable import KumoLogic

/// ADR-0003's second and third cases: a new Version made elsewhere keeps the
/// item's identifier, whether MEGA reports the old node under the new file node
/// (versioning on) or the old file removed and a same-named file added
/// (versioning off). ADR-0004's 1-second signal covers the split callbacks.
@Suite("Item store versions")
struct ItemStoreVersionTests {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)

  @Test(
    "FEED-11: a new Version with versioning on keeps the identifier",
    arguments: [false, true]
  )
  func versioningOnKeepsIdentifier(newFirst: Bool) throws {
    let store = try makeStore()
    defer { store.remove() }
    let start = try store.reader.anchor()
    let new = makeNode(
      0xC200, parent: store.folder.handle, name: store.file.name, kind: .file, size: 90)
    let old = makeNode(
      store.file.handle.rawValue,
      parent: new.handle,
      name: store.file.name,
      kind: .file,
      size: 76
    )
    let changes = (newFirst ? [new, old] : [old, new]).map {
      MegaNodeChange(node: $0, isRemoved: false)
    }

    try store.writer.applyChanges(changes, now: now)

    let row = try #require(try store.reader.item(store.fileIdentifier))
    #expect(row.identifier == store.fileIdentifier)
    #expect(row.handle == new.handle, "the row still points at the old handle")
    #expect(row.size == 90)
    #expect(
      ItemPresentation.present(row).contentVersion == Data(new.handle.hex.utf8),
      "BROWSE-3: the content version is not the new handle")
    #expect(try store.reader.itemCount() == 3, "the old version became an item")
    let page = try store.reader.changes(
      after: start, current: try store.reader.anchor(), limit: 10)
    #expect(page.items.count == 1)
    #expect(page.items.first?.identifier == store.fileIdentifier)
    #expect(page.items.first?.handle == new.handle)
    #expect(page.deleted.isEmpty)
  }

  @Test(
    "FEED-12: with versioning off, a remove and a same-name add keep the identifier",
    arguments: [false, true]
  )
  func versioningOffKeepsIdentifier(newFirst: Bool) throws {
    let store = try makeStore()
    defer { store.remove() }
    let start = try store.reader.anchor()
    let new = makeNode(
      0xC200, parent: store.folder.handle, name: store.file.name, kind: .file, size: 90)
    let old = MegaNodeChange(node: store.file, isRemoved: true)
    let added = MegaNodeChange(node: new, isRemoved: false)
    let changes = newFirst ? [added, old] : [old, added]

    try store.writer.applyChanges(changes, now: now)

    let row = try #require(try store.reader.item(store.fileIdentifier))
    #expect(row.identifier == store.fileIdentifier)
    #expect(row.handle == new.handle)
    #expect(try store.reader.itemCount() == 3, "the removed file left an item behind")
    let page = try store.reader.changes(
      after: start, current: try store.reader.anchor(), limit: 10)
    #expect(page.items.count == 1)
    #expect(page.items.first?.identifier == store.fileIdentifier)
    #expect(page.deleted.isEmpty)
  }

  @Test("FEED-13: two callbacks with the old half first keep one item")
  func splitWithOldHalfFirst() throws {
    let store = try makeStore()
    defer { store.remove() }
    let start = try store.reader.anchor()

    try store.writer.applyChanges(
      [MegaNodeChange(node: store.file, isRemoved: true)], now: now)
    let new = makeNode(
      0xC200, parent: store.folder.handle, name: store.file.name, kind: .file, size: 90)
    try store.writer.applyChanges(
      [MegaNodeChange(node: new, isRemoved: false)], now: now)

    let row = try #require(try store.reader.item(store.fileIdentifier))
    #expect(row.handle == new.handle)
    #expect(try store.reader.itemCount() == 3)
    let page = try store.reader.changes(
      after: start, current: try store.reader.anchor(), limit: 10)
    #expect(page.items.count == 1)
    #expect(page.items.first?.identifier == store.fileIdentifier)
    #expect(page.deleted.isEmpty, "the split left a tombstone for the item")
  }

  @Test("FEED-13: two callbacks with the new half first merge the temporary row")
  func splitWithNewHalfFirst() throws {
    let store = try makeStore()
    defer { store.remove() }
    let start = try store.reader.anchor()

    let new = makeNode(
      0xC200, parent: store.folder.handle, name: store.file.name, kind: .file, size: 90)
    try store.writer.applyChanges(
      [MegaNodeChange(node: new, isRemoved: false)], now: now)
    let temporary = try #require(
      try store.reader.allItems(after: nil, limit: 10).items.first {
        $0.handle == new.handle
      })
    #expect(temporary.identifier != store.fileIdentifier)
    #expect(try store.reader.itemCount() == 4, "the temporary row did not appear")

    try store.writer.applyChanges(
      [MegaNodeChange(node: store.file, isRemoved: true)], now: now)

    let row = try #require(try store.reader.item(store.fileIdentifier))
    #expect(row.handle == new.handle)
    #expect(try store.reader.itemCount() == 3, "the temporary row survived the merge")
    let page = try store.reader.changes(
      after: start, current: try store.reader.anchor(), limit: 10)
    #expect(page.items.count == 1)
    #expect(page.items.first?.identifier == store.fileIdentifier)
    #expect(page.deleted == [temporary.identifier], "the temporary row left no tombstone")
  }

  @Test("FEED-11: a three-version chain keeps one item with the newest handle")
  func threeVersionChain() throws {
    let store = try makeStore()
    defer { store.remove() }
    let start = try store.reader.anchor()
    let chain = try applyThreeVersionChain(store)
    let firstOld = chain.firstOld
    let third = chain.third

    let row = try #require(try store.reader.item(store.fileIdentifier))
    #expect(row.identifier == store.fileIdentifier)
    #expect(row.handle == third.handle)
    #expect(row.size == 95)
    #expect(try store.reader.itemCount() == 3, "an older Version became an item")
    let page = try store.reader.changes(
      after: start, current: try store.reader.anchor(), limit: 10)
    #expect(page.items.count == 1)
    #expect(page.items.first?.handle == third.handle)
    #expect(page.deleted.isEmpty)

    // A stale change for a Version the row no longer names, and one whose
    // parent is the file the row was re-keyed to, still make no item.
    let stale = MegaNodeChange(node: firstOld, isRemoved: false)
    let underCurrent = MegaNodeChange(
      node: makeNode(
        0xC400, parent: third.handle, name: store.file.name, kind: .file, size: 70),
      isRemoved: false
    )
    let applied = try store.writer.applyChanges([stale, underCurrent], now: now)
    #expect(applied == nil, "an old Version wrote a change")
    #expect(try store.reader.itemCount() == 3)
    #expect(try store.reader.item(store.fileIdentifier)?.handle == third.handle)
  }

  /// The binding note: an old node whose parent the store does not know must
  /// not leave a live row when its new node never arrives.
  @Test("FEED-13: an unpaired old node with an unknown parent is tombstoned")
  func unpairedOldNodeIsTombstoned() throws {
    let store = try makeStore()
    defer { store.remove() }
    let start = try store.reader.anchor()
    let orphan = makeNode(
      store.file.handle.rawValue,
      parent: MegaHandle(0xF000),
      name: store.file.name,
      kind: .file,
      size: 76
    )

    try store.writer.applyChanges(
      [MegaNodeChange(node: orphan, isRemoved: false)], now: now)

    #expect(try store.reader.item(store.fileIdentifier) == nil)
    #expect(try store.reader.itemCount() == 2, "the old node kept a live row")
    let page = try store.reader.changes(
      after: start, current: try store.reader.anchor(), limit: 10)
    #expect(page.deleted == [store.fileIdentifier])
    #expect(page.items.isEmpty)
  }

  @Test("FEED-13: a second half after the window is a delete and a new create")
  func halfAfterTheWindowIsNotPaired() throws {
    let store = try makeStore()
    defer { store.remove() }
    let start = try store.reader.anchor()
    try store.writer.applyChanges(
      [MegaNodeChange(node: store.file, isRemoved: true)], now: now)

    let late = now.addingTimeInterval(ItemStoreVersionHalves.lifetime + 1)
    let new = makeNode(
      0xC200, parent: store.folder.handle, name: store.file.name, kind: .file, size: 90)
    try store.writer.applyChanges(
      [MegaNodeChange(node: new, isRemoved: false)], now: late)

    let row = try #require(try store.reader.item(at: ["Documents", store.file.name]))
    #expect(row.handle == new.handle)
    #expect(row.identifier != store.fileIdentifier, "the stale half gave away the identifier")
    let page = try store.reader.changes(
      after: start, current: try store.reader.anchor(), limit: 10)
    #expect(page.items.count == 1)
    #expect(page.items.first?.identifier == row.identifier)
    #expect(page.deleted == [store.fileIdentifier])
  }

  @Test("FEED-13: a same-name file in another folder never takes the identifier")
  func anotherFolderNeverTakesTheIdentifier() throws {
    let store = try makeStore()
    defer { store.remove() }
    try store.writer.applyChanges(
      [MegaNodeChange(node: store.file, isRemoved: true)], now: now)

    let elsewhere = makeNode(
      0xC200, parent: store.otherFolder.handle, name: store.file.name, kind: .file, size: 90)
    try store.writer.applyChanges(
      [MegaNodeChange(node: elsewhere, isRemoved: false)], now: now)

    #expect(try store.reader.item(at: ["Documents", store.file.name]) == nil)
    let row = try #require(
      try store.reader.item(at: ["Archive", store.file.name]))
    #expect(row.identifier != store.fileIdentifier)
    #expect(row.handle == elsewhere.handle)
  }

  @Test("FEED-13: a same-name folder never takes the identifier")
  func sameNameFolderNeverTakesTheIdentifier() throws {
    let store = try makeStore()
    defer { store.remove() }
    try store.writer.applyChanges(
      [MegaNodeChange(node: store.file, isRemoved: true)], now: now)

    let folder = makeNode(
      0xC200, parent: store.folder.handle, name: store.file.name, kind: .folder)
    try store.writer.applyChanges(
      [MegaNodeChange(node: folder, isRemoved: false)], now: now)

    let row = try #require(
      try store.reader.item(named: store.file.name, parent: store.folderIdentifier))
    #expect(row.kind == .folder)
    #expect(row.identifier != store.fileIdentifier)
  }
}

extension ItemStoreVersionTests {
  struct Store {
    let directory: URL
    let writer: ItemStoreWriter
    let reader: ItemStoreReader
    let folder: MegaNode
    let otherFolder: MegaNode
    let file: MegaNode
    let folderIdentifier: ItemIdentifier
    let fileIdentifier: ItemIdentifier

    func remove() {
      try? FileManager.default.removeItem(at: directory)
    }
  }

  /// v1 to v2 to v3, each in one batch that names the old node under the new
  /// file, as MEGA reports a new Version.
  func applyThreeVersionChain(_ store: Store) throws -> (firstOld: MegaNode, third: MegaNode) {
    let second = makeNode(
      0xC200, parent: store.folder.handle, name: store.file.name, kind: .file, size: 80)
    let firstOld = makeNode(
      store.file.handle.rawValue,
      parent: second.handle,
      name: store.file.name,
      kind: .file,
      size: 76
    )
    let third = makeNode(
      0xC300, parent: store.folder.handle, name: store.file.name, kind: .file, size: 95)
    let secondOld = makeNode(
      second.handle.rawValue,
      parent: third.handle,
      name: store.file.name,
      kind: .file,
      size: 80
    )
    try store.writer.applyChanges(
      [
        MegaNodeChange(node: second, isRemoved: false),
        MegaNodeChange(node: firstOld, isRemoved: false),
      ],
      now: now
    )
    try store.writer.applyChanges(
      [
        MegaNodeChange(node: third, isRemoved: false),
        MegaNodeChange(node: secondOld, isRemoved: false),
      ],
      now: now
    )
    return (firstOld, third)
  }

  func makeStore() throws -> Store {
    let directory = try makeTemporaryDirectory("store-versions")
    let url = directory.appendingPathComponent("store.sqlite")
    let root = MegaHandle(0xA100)
    let folder = makeNode(0xB100, parent: root, name: "Documents", kind: .folder)
    let otherFolder = makeNode(0xB200, parent: root, name: "Archive", kind: .folder)
    let file = makeNode(
      0xC100,
      parent: folder.handle,
      name: "budget.csv",
      kind: .file,
      size: 76
    )
    let writer = try ItemStoreWriter(url: url)
    try writer.writeFullDrive(root: root, items: [folder, otherFolder, file])
    let reader = ItemStoreReader(url: url)
    let folderRow = try #require(try reader.item(at: ["Documents"]))
    let fileRow = try #require(try reader.item(at: ["Documents", "budget.csv"]))
    return Store(
      directory: directory,
      writer: writer,
      reader: reader,
      folder: folder,
      otherFolder: otherFolder,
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
        ? Date(timeIntervalSince1970: 1_792_118_600) : nil,
      fingerprint: kind == .file ? "fingerprint-\(handle)" : nil
    )
  }
}
