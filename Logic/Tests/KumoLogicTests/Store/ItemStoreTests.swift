import Foundation
import KumoLogic
import SQLite3
import Testing

@Suite("Item store")
struct ItemStoreTests {
  /// BROWSE-2: a lookup returns the stored row.
  @Test func lookupReturnsTheStoredRow() throws {
    let directory = try makeTemporaryDirectory("store-lookup")
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("store.sqlite")

    let root = MegaHandle(0xA100)
    let folder = node(0xB100, parent: root, name: "Documents", kind: .folder)
    let file = node(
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

    let top = try reader.page(parent: nil, after: nil, limit: 10)
    let storedFolder = try #require(top.items.first)
    #expect(storedFolder.name == "Documents")
    #expect(storedFolder.parent == nil)
    #expect(storedFolder.identifier.hex.count == 16)
    #expect(storedFolder.identifier.hex == storedFolder.identifier.hex.lowercased())

    let inside = try reader.page(parent: storedFolder.identifier, after: nil, limit: 10)
    let storedFile = try #require(inside.items.first)
    #expect(storedFile.handle == file.handle)
    #expect(storedFile.name == "budget.csv")
    #expect(storedFile.kind == .file)
    #expect(storedFile.size == 76)
    #expect(storedFile.creationDate == file.creationDate)
    #expect(storedFile.modificationDate == file.modificationDate)
    #expect(storedFile.fingerprint == file.fingerprint)
    #expect(storedFile.parent == storedFolder.identifier)
    #expect(try reader.item(storedFile.identifier) == storedFile)
    #expect(try reader.rootHandle() == root)
  }

  @Test func thePendingCloudVersionJoinsTheCopyTransaction() throws {
    let directory = try makeTemporaryDirectory("store-pending-cloud")
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("store.sqlite")

    let root = MegaHandle(0xE100)
    let folder = node(0xE200, parent: root, name: "Documents", kind: .folder)
    let cloud = node(0xE300, parent: folder.handle, name: "budget.csv", kind: .file, size: 76)
    let copy = node(
      0xE400, parent: folder.handle, name: "budget (Conflicted copy).csv",
      kind: .file, size: 76)
    let writer = try ItemStoreWriter(url: url)
    try writer.writeFullDrive(root: root, items: [folder, cloud])
    let reader = ItemStoreReader(url: url)
    let row = try #require(try reader.item(handle: cloud.handle))
    let pending = PendingCloudVersion(
      identifier: row.identifier, cloudHandle: cloud.handle, cloudName: cloud.name,
      cloudParent: folder.handle, createdAt: Date(timeIntervalSince1970: 1_800_000_000))

    // The copy's row and the publication are one write: a crash after the copy
    // cannot lose the cloud version.
    let committed = try writer.commitUpload(
      identifier: row.identifier, templateIdentifier: nil, node: copy,
      parent: try #require(try reader.item(at: ["Documents"])).identifier,
      conflictedCopy: true, pendingCloud: pending,
      now: Date(timeIntervalSince1970: 1_800_000_000))

    #expect(committed.handle == copy.handle)
    #expect(committed.conflictedCopy)
    #expect(try reader.pendingCloudVersions() == [pending])
    let hold = try reader.pendingCloudHold()
    #expect(hold.holds(cloud), "the cloud version is no longer held")
  }

  @Test func aPathLookupWalksTheStoreWithoutEnumerating() throws {
    let directory = try makeTemporaryDirectory("store-path")
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("store.sqlite")

    let root = MegaHandle(0xA600)
    let folder = node(0xB600, parent: root, name: "Photos", kind: .folder)
    let trip = node(0xB601, parent: folder.handle, name: "Trip", kind: .folder)
    let photo = node(
      0xC600,
      parent: trip.handle,
      name: "IMG_0001.jpg",
      kind: .file,
      size: 174_186,
      modified: 1_792_118_555,
      fingerprint: "DAUw3oQ-fDOaGB1LBGHD3fPK1QQbj9Fq"
    )
    let writer = try ItemStoreWriter(url: url)
    try writer.writeFullDrive(root: root, items: [folder, trip, photo])
    let reader = ItemStoreReader(url: url)

    let stored = try #require(try reader.item(at: ["Photos", "Trip", "IMG_0001.jpg"]))
    #expect(stored.name == "IMG_0001.jpg")
    #expect(stored.handle == photo.handle)
    #expect(stored.size == 174_186)
    #expect(try reader.item(at: ["Photos", "Trip"])?.name == "Trip")
    #expect(try reader.item(at: ["Photos", "Missing", "IMG_0001.jpg"]) == nil)
    #expect(try reader.item(at: []) == nil)
  }

  /// BROWSE-2: keyset pages come in a stable order and miss nothing.
  @Test func keysetPagesAreStableAndComplete() throws {
    let directory = try makeTemporaryDirectory("store-pages")
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("store.sqlite")

    let root = MegaHandle(0xA200)
    let names = ["delta", "alpha", "golf", "bravo", "echo", "charlie", "foxtrot"]
    let nodes = names.enumerated().map { index, name in
      node(
        UInt64(0xB200 + index), parent: root, name: name, kind: .folder)
    }
    let writer = try ItemStoreWriter(url: url)
    try writer.writeFullDrive(root: root, items: nodes)
    let reader = ItemStoreReader(url: url)

    var collected: [String] = []
    var token: ItemPageToken?
    var pages = 0
    repeat {
      let page = try reader.page(parent: nil, after: token, limit: 2)
      #expect(page.items.count <= 2)
      collected.append(contentsOf: page.items.map(\.name))
      token = page.next
      pages += 1
    } while token != nil

    #expect(collected == names.sorted())
    #expect(Set(collected).count == names.count)
    #expect(pages == 4)

    var all: [String] = []
    var allToken: ItemPageToken?
    repeat {
      let page = try reader.allItems(after: allToken, limit: 3)
      all.append(contentsOf: page.items.map(\.name))
      allToken = page.next
    } while allToken != nil
    #expect(all == names.sorted())
  }

  /// BROWSE-2: identifiers are 16 hex characters and never reused.
  @Test func identifiersAreSixteenHexAndNeverReused() throws {
    let directory = try makeTemporaryDirectory("store-identifiers")
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("store.sqlite")

    let root = MegaHandle(0xA300)
    let nodes = (0..<12).map { index in
      node(
        UInt64(0xB300 + index), parent: root, name: "item-\(index)", kind: .folder)
    }
    let writer = try ItemStoreWriter(url: url)
    try writer.writeFullDrive(root: root, items: nodes)
    let first = try ItemStoreReader(url: url).allItems(after: nil, limit: 100)
    let firstIDs = Set(first.items.map(\.identifier))

    try writer.writeFullDrive(root: root, items: nodes)
    let second = try ItemStoreReader(url: url).allItems(after: nil, limit: 100)
    let secondIDs = Set(second.items.map(\.identifier))

    #expect(firstIDs.count == nodes.count)
    #expect(secondIDs.count == nodes.count)
    #expect(firstIDs.isDisjoint(with: secondIDs))
    for identifier in firstIDs.union(secondIDs) {
      #expect(identifier.hex.count == 16)
      #expect(identifier.hex.allSatisfy { $0.isHexDigit })
      #expect(identifier.hex == identifier.hex.lowercased())
    }
  }

  @Test func readerReadsWhileAWriterHoldsATransaction() throws {
    let directory = try makeTemporaryDirectory("store-reader")
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("store.sqlite")

    let root = MegaHandle(0xA500)
    let nodes = (0..<3).map { index in
      node(UInt64(0xB500 + index), parent: root, name: "held-\(index)", kind: .folder)
    }
    let writer = try ItemStoreWriter(url: url)
    try writer.writeFullDrive(root: root, items: nodes)
    let reader = ItemStoreReader(url: url)

    var database: OpaquePointer?
    #expect(
      sqlite3_open_v2(
        url.path, &database, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK)
    defer { sqlite3_close(database) }
    #expect(sqlite3_exec(database, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK)
    defer { sqlite3_exec(database, "ROLLBACK", nil, nil, nil) }

    #expect(try reader.itemCount() == nodes.count)
    #expect(try reader.anchor().sequence == 1)
    #expect(try reader.allItems(after: nil, limit: 10).items.count == nodes.count)
  }

  /// The extension opens the store read-only and can't create these files.
  @Test func theWALFilesOutliveTheLastWriterSoAReadOnlyReaderCanOpen() throws {
    let directory = try makeTemporaryDirectory("store-persist-wal")
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("store.sqlite")

    let root = MegaHandle(0xA700)
    let writer = try ItemStoreWriter(url: url)
    try writer.writeFullDrive(
      root: root, items: [node(0xB700, parent: root, name: "Documents", kind: .folder)])

    for suffix in ["-wal", "-shm"] {
      #expect(FileManager.default.fileExists(atPath: url.path + suffix), "\(suffix) was deleted")
    }
    #expect(try ItemStoreReader(url: url).itemCount() == 1)
  }

  @Test func epochIsMintedOnceAndAnchorAdvances() throws {
    let directory = try makeTemporaryDirectory("store-anchor")
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("store.sqlite")

    let root = MegaHandle(0xA400)
    let nodes = [node(0xB400, parent: root, name: "one", kind: .folder)]
    let writer = try ItemStoreWriter(url: url)
    let first = try ItemStoreReader(url: url).anchor()
    #expect(first.epoch != 0)
    #expect(first.sequence == 0)
    #expect(ItemStoreAnchor(data: first.data) == first)

    try writer.writeFullDrive(root: root, items: nodes)
    let written = try ItemStoreReader(url: url).anchor()
    #expect(written.epoch == first.epoch)
    #expect(written.sequence == 1)

    let reopened = try ItemStoreWriter(url: url)
    try reopened.writeFullDrive(root: root, items: nodes)
    let again = try ItemStoreReader(url: url).anchor()
    #expect(again.epoch == first.epoch)
    #expect(again.sequence == 2)
  }

  private func node(
    _ handle: UInt64,
    parent: MegaHandle,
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
      modificationDate: kind == .file ? modified.map(Date.init(timeIntervalSince1970:)) : nil,
      fingerprint: kind == .file ? fingerprint : nil
    )
  }
}
