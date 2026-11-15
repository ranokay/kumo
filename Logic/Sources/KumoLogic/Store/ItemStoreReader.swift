import Foundation
import SQLite3

/// The shared read side of an Account's item store. The app and the extension
/// both use it; it never writes. Each call opens a read-only connection, so a
/// reader is safe while the app's writer commits (WAL, ADR-0002).
public struct ItemStoreReader: Sendable {
  public let url: URL

  public init(url: URL) {
    self.url = url
  }

  public func item(_ identifier: ItemIdentifier) throws -> StoredItem? {
    let handle = try open()
    defer { sqlite3_close(handle) }
    let statement = try ItemStoreDatabase.prepare(
      handle,
      "SELECT \(ItemStoreColumns.names) FROM items WHERE identifier = ?"
    )
    defer { sqlite3_finalize(statement) }
    ItemStoreDatabase.bind(statement, 1, identifier.hex)
    guard try ItemStoreDatabase.step(statement, in: handle) else { return nil }
    return try ItemStoreColumns.item(from: statement)
  }

  /// One row by its MEGA handle, for a resumed upload whose transfer names its
  /// destination folder by handle rather than by the store's identifier.
  public func item(handle: MegaHandle) throws -> StoredItem? {
    let handlePointer = try open()
    defer { sqlite3_close(handlePointer) }
    let statement = try ItemStoreDatabase.prepare(
      handlePointer,
      "SELECT \(ItemStoreColumns.names) FROM items WHERE handle = ?"
    )
    defer { sqlite3_finalize(statement) }
    ItemStoreDatabase.bind(statement, 1, handle.hex)
    guard try ItemStoreDatabase.step(statement, in: handlePointer) else { return nil }
    return try ItemStoreColumns.item(from: statement)
  }

  /// A finished upload no call has claimed. It is not an item, so no other read
  /// path returns it.
  public func unclaimedUpload(identifier: ItemIdentifier) throws -> UnclaimedUpload? {
    let handle = try open()
    defer { sqlite3_close(handle) }
    return try ItemStoreUnclaimedUploads.find(identifier: identifier, in: handle)
  }

  public func unclaimedUpload(templateIdentifier: String) throws -> UnclaimedUpload? {
    let handle = try open()
    defer { sqlite3_close(handle) }
    return try ItemStoreUnclaimedUploads.find(template: templateIdentifier, in: handle)
  }

  public func unclaimedUploads() throws -> [UnclaimedUpload] {
    let handle = try open()
    defer { sqlite3_close(handle) }
    return try ItemStoreUnclaimedUploads.all(in: handle)
  }

  func unclaimedUploadHandles() throws -> UnclaimedUploadHandles {
    let handle = try open()
    defer { sqlite3_close(handle) }
    return try ItemStoreUnclaimedUploads.handles(in: handle)
  }

  /// One row by its parent and name. A nil parent is the Cloud Drive root.
  /// A direct child of the Rubbish Bin is never an item of the Cloud Drive, so
  /// it never answers a lookup.
  public func item(named name: String, parent: ItemIdentifier?) throws -> StoredItem? {
    let handle = try open()
    defer { sqlite3_close(handle) }
    let statement = try ItemStoreDatabase.prepare(
      handle,
      "SELECT \(ItemStoreColumns.names) FROM items "
        + "WHERE name = ? AND parent_identifier IS ? AND in_trash = 0"
    )
    defer { sqlite3_finalize(statement) }
    ItemStoreDatabase.bind(statement, 1, name)
    bindParent(parent, to: statement, at: 2)
    guard try ItemStoreDatabase.step(statement, in: handle) else { return nil }
    return try ItemStoreColumns.item(from: statement)
  }

  /// Whether this store was written over one that was lost, so fileproviderd
  /// holds identifiers it never minted (ADR-0003, CONF-12).
  public func wasRebuilt() throws -> Bool {
    let handle = try open()
    defer { sqlite3_close(handle) }
    return try ItemStoreDatabase.metadata(handle, key: "rebuilt") == "1"
  }

  /// Whether this store ever minted the identifier. One it did not mint belongs
  /// to a store the Account has since rebuilt, so the system still holds it and
  /// the store cannot answer for it (ADR-0003, CONF-12).
  public func knows(_ identifier: ItemIdentifier) throws -> Bool {
    let handle = try open()
    defer { sqlite3_close(handle) }
    let statement = try ItemStoreDatabase.prepare(
      handle, "SELECT 1 FROM used_identifiers WHERE identifier = ?")
    defer { sqlite3_finalize(statement) }
    ItemStoreDatabase.bind(statement, 1, identifier.hex)
    return try ItemStoreDatabase.step(statement, in: handle)
  }

  /// Up to `limit` rows of one kind and name anywhere in the store, oldest row
  /// first. A re-import whose parent identifier the store never minted matches
  /// this way, and only when it finds exactly one (ADR-0003, CONF-12).
  public func rows(
    named name: String,
    kind: MegaNodeKind,
    inTrash: Bool = false,
    limit: Int = 2
  ) throws -> [StoredItem] {
    let handle = try open()
    defer { sqlite3_close(handle) }
    let statement = try ItemStoreDatabase.prepare(
      handle,
      """
      SELECT \(ItemStoreColumns.names) FROM items
      WHERE name = ? AND kind = ? AND in_trash = ?
      ORDER BY sequence, identifier
      LIMIT ?
      """
    )
    defer { sqlite3_finalize(statement) }
    ItemStoreDatabase.bind(statement, 1, name)
    ItemStoreDatabase.bind(statement, 2, kind == .folder ? "folder" : "file")
    ItemStoreDatabase.bind(statement, 3, Int64(inTrash ? 1 : 0))
    ItemStoreDatabase.bind(statement, 4, Int64(limit))
    var rows: [StoredItem] = []
    while try ItemStoreDatabase.step(statement, in: handle) {
      rows.append(try ItemStoreColumns.item(from: statement))
    }
    return rows
  }

  /// The row at a slash-separated path below the root, walked one name at a
  /// time so a never-opened folder needs no File Provider enumeration.
  public func item(at path: [String]) throws -> StoredItem? {
    var parent: ItemIdentifier?
    var found: StoredItem?
    for component in path {
      guard let row = try item(named: component, parent: parent) else { return nil }
      found = row
      parent = row.identifier
    }
    return found
  }

  /// The creation Kumo recorded for a system template identifier, so a
  /// replayed `createItem` finds the same identifier (ADR-0003).
  public func pendingUpload(templateIdentifier: String) throws -> PendingUpload? {
    let handle = try open()
    defer { sqlite3_close(handle) }
    return try ItemStorePendingUploads.find(template: templateIdentifier, in: handle)
  }

  /// The path a deleted row had, kept with its tombstone. A tombstone written
  /// by a re-key or by a store that predates the columns has none.
  public func removedItem(_ identifier: ItemIdentifier) throws -> RemovedItem? {
    let handle = try open()
    defer { sqlite3_close(handle) }
    let statement = try ItemStoreDatabase.prepare(
      handle,
      """
      SELECT name, parent_identifier, kind FROM tombstones
      WHERE identifier = ? AND name IS NOT NULL
      """
    )
    defer { sqlite3_finalize(statement) }
    ItemStoreDatabase.bind(statement, 1, identifier.hex)
    guard try ItemStoreDatabase.step(statement, in: handle),
      let name = ItemStoreDatabase.text(statement, 0),
      let kindText = ItemStoreDatabase.text(statement, 2)
    else {
      return nil
    }
    let parent = ItemStoreDatabase.text(statement, 1).flatMap(ItemIdentifier.init(hex:))
    return RemovedItem(
      identifier: identifier,
      name: name,
      parent: parent,
      kind: kindText == "folder" ? .folder : .file
    )
  }

  /// The identifier a creation committed, for a replay after its completion
  /// was lost.
  public func createdItem(templateIdentifier: String) throws -> ItemIdentifier? {
    let handle = try open()
    defer { sqlite3_close(handle) }
    return try ItemStorePendingUploads.created(template: templateIdentifier, in: handle)
  }

  /// The name a creation was first asked under, which a bounced replay carries.
  /// nil when the store did not record it.
  public func createdOriginalName(templateIdentifier: String) throws -> String? {
    let handle = try open()
    defer { sqlite3_close(handle) }
    return try ItemStorePendingUploads.createdOriginalName(
      template: templateIdentifier, in: handle)
  }

  public func pendingUpload(identifier: ItemIdentifier) throws -> PendingUpload? {
    let handle = try open()
    defer { sqlite3_close(handle) }
    return try ItemStorePendingUploads.find(identifier: identifier, in: handle)
  }

  /// Every upload marker in the store, so resume can hold its node's feed
  /// change until the SDK says whether the transfer resumed.
  public func pendingUploads() throws -> [PendingUpload] {
    let handle = try open()
    defer { sqlite3_close(handle) }
    return try ItemStorePendingUploads.all(in: handle)
  }

  /// A store with a pending creation may have lost held changes to a crash, so
  /// resume reconciles the whole tree (ADR-0012).
  public func pendingUploadCount() throws -> Int {
    let handle = try open()
    defer { sqlite3_close(handle) }
    return try ItemStorePendingUploads.count(in: handle)
  }

  public func itemCount() throws -> Int {
    let handle = try open()
    defer { sqlite3_close(handle) }
    let statement = try ItemStoreDatabase.prepare(handle, "SELECT COUNT(*) FROM items")
    defer { sqlite3_finalize(statement) }
    guard try ItemStoreDatabase.step(statement, in: handle) else { return 0 }
    return Int(ItemStoreDatabase.int64(statement, 0))
  }

  /// Lists one folder in keyset order. The page token holds the last row's
  /// sort key and identifier, so pages stay stable while the store changes.
  /// A direct child of the Rubbish Bin is not a child of the Drive root, so
  /// the root's page never lists one.
  public func page(
    parent: ItemIdentifier?,
    after token: ItemPageToken?,
    limit: Int
  ) throws -> ItemPage {
    let pageSize = max(limit, 1)
    let handle = try open()
    defer { sqlite3_close(handle) }

    let statement: OpaquePointer
    if let token {
      statement = try ItemStoreDatabase.prepare(
        handle,
        """
        SELECT \(ItemStoreColumns.names) FROM items
        WHERE parent_identifier IS ?
          AND in_trash = 0
          AND (name > ? OR (name = ? AND identifier > ?))
        ORDER BY name, identifier
        LIMIT ?
        """
      )
      bindParent(parent, to: statement, at: 1)
      ItemStoreDatabase.bind(statement, 2, token.name)
      ItemStoreDatabase.bind(statement, 3, token.name)
      ItemStoreDatabase.bind(statement, 4, token.identifier.hex)
      ItemStoreDatabase.bind(statement, 5, Int64(pageSize + 1))
    } else {
      statement = try ItemStoreDatabase.prepare(
        handle,
        """
        SELECT \(ItemStoreColumns.names) FROM items
        WHERE parent_identifier IS ?
          AND in_trash = 0
        ORDER BY name, identifier
        LIMIT ?
        """
      )
      bindParent(parent, to: statement, at: 1)
      ItemStoreDatabase.bind(statement, 2, Int64(pageSize + 1))
    }
    defer { sqlite3_finalize(statement) }

    return try Self.collect(statement, in: handle, limit: pageSize)
  }

  /// Lists every item, the working set's first enumeration (ADR-0004).
  public func allItems(after token: ItemPageToken?, limit: Int) throws -> ItemPage {
    let pageSize = max(limit, 1)
    let handle = try open()
    defer { sqlite3_close(handle) }

    let statement: OpaquePointer
    if let token {
      statement = try ItemStoreDatabase.prepare(
        handle,
        """
        SELECT \(ItemStoreColumns.names) FROM items
        WHERE name > ? OR (name = ? AND identifier > ?)
        ORDER BY name, identifier
        LIMIT ?
        """
      )
      ItemStoreDatabase.bind(statement, 1, token.name)
      ItemStoreDatabase.bind(statement, 2, token.name)
      ItemStoreDatabase.bind(statement, 3, token.identifier.hex)
      ItemStoreDatabase.bind(statement, 4, Int64(pageSize + 1))
    } else {
      statement = try ItemStoreDatabase.prepare(
        handle,
        """
        SELECT \(ItemStoreColumns.names) FROM items
        ORDER BY name, identifier
        LIMIT ?
        """
      )
      ItemStoreDatabase.bind(statement, 1, Int64(pageSize + 1))
    }
    defer { sqlite3_finalize(statement) }

    return try Self.collect(statement, in: handle, limit: pageSize)
  }

  public func anchor() throws -> ItemStoreAnchor {
    let handle = try open()
    defer { sqlite3_close(handle) }
    guard
      let epochText = try ItemStoreDatabase.metadata(handle, key: "epoch"),
      let sequenceText = try ItemStoreDatabase.metadata(handle, key: "sequence"),
      let epoch = UInt64(epochText, radix: 16),
      let sequence = UInt64(sequenceText)
    else {
      throw ItemStoreError.notInitialized(url.path)
    }
    return ItemStoreAnchor(epoch: epoch, sequence: sequence)
  }

  /// The Cloud Drive root's MEGA handle, which the first full fetch records.
  /// Change batches name it as the parent of top-level items.
  public func rootHandle() throws -> MegaHandle? {
    try metadataHandle(key: "root_handle")
  }

  func open() throws -> OpaquePointer {
    guard FileManager.default.fileExists(atPath: url.path) else {
      throw ItemStoreError.storeMissing(url.path)
    }
    return try ItemStoreDatabase.open(url, readOnly: true)
  }

  private func bindParent(
    _ parent: ItemIdentifier?,
    to statement: OpaquePointer,
    at index: Int32
  ) {
    if let parent {
      ItemStoreDatabase.bind(statement, index, parent.hex)
    } else {
      ItemStoreDatabase.bindNull(statement, index)
    }
  }

  static func collect(
    _ statement: OpaquePointer,
    in handle: OpaquePointer,
    limit: Int
  ) throws -> ItemPage {
    var items: [StoredItem] = []
    var hasMore = false
    while try ItemStoreDatabase.step(statement, in: handle) {
      if items.count == limit {
        hasMore = true
        break
      }
      items.append(try ItemStoreColumns.item(from: statement))
    }
    guard hasMore, let last = items.last else {
      return ItemPage(items: items, next: nil)
    }
    return ItemPage(items: items, next: ItemPageToken(name: last.name, identifier: last.identifier))
  }
}

extension ItemStoreReader {
  /// The change journal above `anchor` (ADR-0004). Each row and tombstone holds
  /// its own sequence number, so a page ends at the last returned sequence and
  /// the next call continues exactly there. `current` is the anchor the caller
  /// read before paging; it becomes the page's anchor when the page is not cut.
  public func changes(
    after anchor: ItemStoreAnchor,
    current: ItemStoreAnchor,
    limit: Int
  ) throws -> ItemChangePage {
    let pageSize = max(limit, 1)
    let handle = try open()
    defer { sqlite3_close(handle) }
    // The floor check and the journal rows must come from one snapshot: a
    // writer can prune a tombstone between two implicit transactions and leave
    // this page without the deletion it should have reported.
    try ItemStoreDatabase.execute(handle, "BEGIN DEFERRED")
    defer { try? ItemStoreDatabase.execute(handle, "COMMIT") }

    guard
      let epochText = try ItemStoreDatabase.metadata(handle, key: "epoch"),
      let epoch = UInt64(epochText, radix: 16),
      epoch == anchor.epoch, epoch == current.epoch
    else {
      throw ItemStoreError.syncAnchorExpired
    }
    let floorText = try ItemStoreDatabase.metadata(handle, key: "tombstone_floor") ?? "0"
    guard anchor.sequence >= (UInt64(floorText) ?? 0) else {
      throw ItemStoreError.syncAnchorExpired
    }

    let collected = try collectChanges(
      handle, after: anchor.sequence, pageSize: pageSize)
    let end =
      collected.hasMore
      ? collected.lastSequence
      : max(current.sequence, collected.lastSequence)
    return ItemChangePage(
      items: collected.items,
      deleted: collected.deleted,
      anchor: ItemStoreAnchor(epoch: epoch, sequence: end),
      moreComing: collected.hasMore
    )
  }

  private func collectChanges(
    _ handle: OpaquePointer,
    after sequence: UInt64,
    pageSize: Int
  ) throws -> CollectedChanges {
    let statement = try ItemStoreDatabase.prepare(
      handle,
      """
      SELECT * FROM (
        SELECT \(ItemStoreColumns.names), 0 AS tombstone
        FROM items WHERE sequence > ?
        UNION ALL
        SELECT identifier, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL,
               sequence, NULL, NULL, NULL, 1 AS tombstone
        FROM tombstones WHERE sequence > ?
      )
      ORDER BY sequence, identifier
      LIMIT ?
      """
    )
    defer { sqlite3_finalize(statement) }
    ItemStoreDatabase.bind(statement, 1, Int64(sequence))
    ItemStoreDatabase.bind(statement, 2, Int64(sequence))
    ItemStoreDatabase.bind(statement, 3, Int64(pageSize + 1))

    var items: [StoredItem] = []
    var deleted: [ItemIdentifier] = []
    var lastSequence = sequence
    var hasMore = false
    while try ItemStoreDatabase.step(statement, in: handle) {
      if items.count + deleted.count == pageSize {
        hasMore = true
        break
      }
      lastSequence = UInt64(ItemStoreDatabase.int64(statement, 9))
      if ItemStoreDatabase.int64(statement, 13) == 1 {
        guard let identifier = ItemIdentifier(hex: ItemStoreDatabase.text(statement, 0) ?? "")
        else {
          throw ItemStoreError.corruptedRow("a tombstone has no identifier")
        }
        deleted.append(identifier)
      } else {
        items.append(try ItemStoreColumns.item(from: statement))
      }
    }
    return CollectedChanges(
      items: items, deleted: deleted, lastSequence: lastSequence, hasMore: hasMore)
  }
}

private struct CollectedChanges {
  let items: [StoredItem]
  let deleted: [ItemIdentifier]
  let lastSequence: UInt64
  let hasMore: Bool
}
