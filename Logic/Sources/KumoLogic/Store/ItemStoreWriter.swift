import Foundation
import SQLite3

/// The app's write side of an Account's item store. It creates the database,
/// mints the store's epoch and writes the first full fetch, then applies each
/// MEGA change batch as one journal transaction (ADR-0004). Every write opens
/// its own connection, so no SQLite handle crosses an isolation boundary.
public struct ItemStoreWriter: Sendable {
  /// The schema this build writes, kept in the store's `user_version`. A store
  /// stamped with it needs no migration, so opening a writer costs one pragma
  /// read instead of the whole schema and a probe per added column. Raise it
  /// with every change to `ItemStoreDatabase.schema` or to `migrate`.
  public static let schemaVersion: Int32 = 6

  public let url: URL

  public init(url: URL) throws {
    self.url = url
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )

    let handle = try ItemStoreDatabase.open(url, readOnly: false)
    defer { sqlite3_close(handle) }
    let stamped = try ItemStoreDatabase.userVersion(handle)
    guard stamped <= Self.schemaVersion else {
      throw ItemStoreError.unsupportedSchema(found: stamped, supported: Self.schemaVersion)
    }
    guard stamped < Self.schemaVersion else { return }
    // WAL can't be set inside a transaction, and it persists in the file.
    try ItemStoreDatabase.execute(handle, "PRAGMA journal_mode=WAL")
    // One writer migrates at a time: a second one waits here, then finds the
    // store stamped.
    try ItemStoreDatabase.execute(handle, "BEGIN IMMEDIATE")
    do {
      if try ItemStoreDatabase.userVersion(handle) < Self.schemaVersion {
        try migrate(handle)
        try ItemStoreDatabase.execute(handle, "PRAGMA user_version = \(Self.schemaVersion)")
      }
      try ItemStoreDatabase.execute(handle, "COMMIT")
    } catch {
      try? ItemStoreDatabase.execute(handle, "ROLLBACK")
      throw error
    }
  }

  /// Creates a new store's tables and brings an older store up to this build's
  /// schema. Every step is safe to repeat on a store that already has it.
  private func migrate(_ handle: OpaquePointer) throws {
    try ItemStoreDatabase.execute(handle, ItemStoreDatabase.schema)
    try ItemStoreDatabase.addSequenceColumnIfNeeded(handle)
    try ItemStoreDatabase.addColumnIfNeeded(
      handle,
      table: "items",
      column: "in_trash",
      definition: "INTEGER NOT NULL DEFAULT 0"
    )
    try ItemStoreDatabase.addColumnIfNeeded(
      handle,
      table: "items",
      column: "presented_content_version",
      definition: "TEXT"
    )
    try ItemStoreDatabase.addColumnIfNeeded(
      handle,
      table: "created_items",
      column: "original_name",
      definition: "TEXT"
    )
    try ItemStoreDatabase.addColumnIfNeeded(
      handle,
      table: "pending_uploads",
      column: "stamp_size",
      definition: "INTEGER"
    )
    try ItemStoreDatabase.addColumnIfNeeded(
      handle,
      table: "pending_uploads",
      column: "stamp_modified",
      definition: "INTEGER"
    )
    try ItemStoreDatabase.addColumnIfNeeded(
      handle,
      table: "pending_uploads",
      column: "collided",
      definition: "INTEGER NOT NULL DEFAULT 0"
    )
    try ItemStoreDatabase.addColumnIfNeeded(
      handle,
      table: "unclaimed_uploads",
      column: "in_trash",
      definition: "INTEGER NOT NULL DEFAULT 0"
    )
    try ItemStoreDatabase.addColumnIfNeeded(
      handle,
      table: "items",
      column: "conflicted_copy",
      definition: "INTEGER NOT NULL DEFAULT 0"
    )
    try ItemStoreDatabase.addColumnIfNeeded(
      handle,
      table: "pending_cloud_versions",
      column: "cloud_parent",
      definition: "TEXT NOT NULL DEFAULT ''"
    )
    try ItemStoreDatabase.addColumnIfNeeded(
      handle,
      table: "tombstones",
      column: "name",
      definition: "TEXT"
    )
    try ItemStoreDatabase.addColumnIfNeeded(
      handle,
      table: "tombstones",
      column: "parent_identifier",
      definition: "TEXT"
    )
    try ItemStoreDatabase.addColumnIfNeeded(
      handle,
      table: "tombstones",
      column: "kind",
      definition: "TEXT"
    )
    // A pending publication written before the hold existed cannot be held
    // safely; it is dropped rather than published early.
    try ItemStoreDatabase.execute(
      handle, "DELETE FROM pending_cloud_versions WHERE cloud_parent = ''")
    try ItemStoreDatabase.execute(handle, ItemStoreDatabase.sequenceIndexes)
    try createMetadataIfNeeded(handle)
  }

  /// Writes a removed row's tombstone, and keeps the path an earlier delete
  /// recorded when this removal has no row left to describe it (ADR-0005,
  /// CONF-7). A tombstone written by a re-key has no path at all, and a later
  /// delete fills it in.
  static func recordTombstone(
    identifier: ItemIdentifier,
    removed: StoredItem?,
    sequence: UInt64,
    now: Date,
    in handle: OpaquePointer
  ) throws {
    let tombstone = try ItemStoreDatabase.prepare(
      handle,
      """
      INSERT INTO tombstones (
        identifier, sequence, deleted_at, name, parent_identifier, kind
      ) VALUES (?, ?, ?, ?, ?, ?)
      ON CONFLICT(identifier) DO UPDATE SET
        sequence = excluded.sequence, deleted_at = excluded.deleted_at,
        name = COALESCE(excluded.name, tombstones.name),
        parent_identifier = COALESCE(excluded.parent_identifier, tombstones.parent_identifier),
        kind = COALESCE(excluded.kind, tombstones.kind)
      """
    )
    defer { sqlite3_finalize(tombstone) }
    ItemStoreDatabase.bind(tombstone, 1, identifier.hex)
    ItemStoreDatabase.bind(tombstone, 2, Int64(sequence))
    ItemStoreDatabase.bind(tombstone, 3, Int64(seconds(now)))
    ItemStoreDatabase.bindOptional(tombstone, 4, removed?.name)
    ItemStoreDatabase.bindOptional(tombstone, 5, removed?.parent?.hex)
    ItemStoreDatabase.bindOptional(
      tombstone, 6, removed.map { $0.kind == .folder ? "folder" : "file" })
    _ = try ItemStoreDatabase.step(tombstone, in: handle)
  }

  /// Replaces every row with the tree from a full fetch. The root is not an
  /// item; top-level rows get a nil parent, and a direct child of the Rubbish
  /// Bin gets `in_trash` instead.
  ///
  /// `rebuilt` marks a store written over one that was lost. Its identifiers are
  /// new while fileproviderd still holds the old ones, so the extension answers
  /// for an identifier this store never minted retryably rather than
  /// `noSuchItem` (ADR-0003, CONF-12).
  public func writeFullDrive(
    root: MegaHandle,
    trashRoot: MegaHandle? = nil,
    items: [MegaNode],
    staging: MegaHandle? = nil,
    pendingCloud: PendingCloudHold = .none,
    building: Set<MegaHandle> = [],
    rebuilt: Bool = false
  ) throws {
    guard items.allSatisfy({ $0.handle != root }) else {
      throw ItemStoreError.rootIsNotAnItem(root)
    }
    try inTransaction { handle in
      // A Conflicted copy's mark belongs to the node, not to a run of the
      // store: the full fetch mints new identifiers, so the handle carries it.
      let marked = try Self.conflictedHandles(handle)
      try replaceRows(
        handle, root: root, trashRoot: trashRoot,
        items: Self.tree(
          items, excluding: staging, pendingCloud: pendingCloud, building: building))
      try Self.restoreConflictedHandles(marked, handle)
      try ItemStoreDatabase.setMetadata(
        handle, key: "rebuilt", value: rebuilt ? "1" : "0")
    }
  }

  /// The current journal position. A store that predates the journal has every
  /// row at sequence 1 and starts from its existing metadata sequence.
  func sequence(_ handle: OpaquePointer) throws -> UInt64 {
    guard let text = try ItemStoreDatabase.metadata(handle, key: "sequence"),
      let value = UInt64(text)
    else {
      throw ItemStoreError.notInitialized(url.path)
    }
    return value
  }

  private func replaceRows(
    _ handle: OpaquePointer,
    root: MegaHandle,
    trashRoot: MegaHandle?,
    items: [MegaNode]
  ) throws {
    try ItemStoreDatabase.execute(handle, "DELETE FROM items")
    // The Version halves named rows the full fetch replaces, so none can pair
    // with the new tree.
    try ItemStoreDatabase.execute(handle, "DELETE FROM version_halves")

    let mint = try ItemStoreDatabase.prepare(
      handle, "INSERT OR IGNORE INTO used_identifiers (identifier) VALUES (?)")
    defer { sqlite3_finalize(mint) }
    var identifiers: [MegaHandle: ItemIdentifier] = [:]
    for item in items {
      identifiers[item.handle] = try mintIdentifier(mint, handle)
    }

    let next = try sequence(handle) + 1
    try insertRows(
      handle,
      root: root,
      trashRoot: trashRoot,
      items: items,
      identifiers: identifiers,
      sequence: next
    )

    try ItemStoreDatabase.setMetadata(handle, key: "root_handle", value: root.hex)
    try ItemStoreDatabase.setMetadata(
      handle,
      key: "rubbish_handle",
      value: trashRoot?.hex ?? ""
    )
    try ItemStoreDatabase.setMetadata(handle, key: "sequence", value: String(next))
  }

  private func insertRows(
    _ handle: OpaquePointer,
    root: MegaHandle,
    trashRoot: MegaHandle?,
    items: [MegaNode],
    identifiers: [MegaHandle: ItemIdentifier],
    sequence: UInt64
  ) throws {
    let insert = try ItemStoreDatabase.prepare(
      handle,
      """
      INSERT INTO items (
        identifier, handle, parent_identifier, name, kind, size,
        creation_date, modification_date, fingerprint, sequence, in_trash,
        presented_content_version
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL)
      """
    )
    defer { sqlite3_finalize(insert) }

    for item in items {
      guard let identifier = identifiers[item.handle] else { continue }
      let parent: ItemIdentifier?
      let inTrash: Bool
      if item.parent == nil || item.parent == root {
        parent = nil
        inTrash = false
      } else if let trashRoot, item.parent == trashRoot {
        parent = nil
        inTrash = true
      } else if let parentHandle = item.parent, let parentIdentifier = identifiers[parentHandle] {
        parent = parentIdentifier
        inTrash = false
      } else {
        throw ItemStoreError.invalidTree(item.parent ?? root)
      }

      ItemStoreDatabase.bind(insert, 1, identifier.hex)
      ItemStoreDatabase.bind(insert, 2, item.handle.hex)
      if let parent {
        ItemStoreDatabase.bind(insert, 3, parent.hex)
      } else {
        ItemStoreDatabase.bindNull(insert, 3)
      }
      ItemStoreDatabase.bind(insert, 4, item.name)
      ItemStoreDatabase.bind(insert, 5, item.kind == .folder ? "folder" : "file")
      ItemStoreDatabase.bindOptional(insert, 6, item.size)
      ItemStoreDatabase.bind(insert, 7, Self.seconds(item.creationDate))
      ItemStoreDatabase.bindOptional(insert, 8, item.modificationDate.map(Self.seconds))
      ItemStoreDatabase.bindOptional(insert, 9, item.fingerprint)
      ItemStoreDatabase.bind(insert, 10, Int64(sequence))
      ItemStoreDatabase.bind(insert, 11, Int64(inTrash ? 1 : 0))
      _ = try ItemStoreDatabase.step(insert, in: handle)
      sqlite3_reset(insert)
      sqlite3_clear_bindings(insert)
    }
  }

  /// Inserts a fresh identifier into the store's used set. A value that was
  /// used by an earlier row, even a deleted one, is never issued again.
  func mintIdentifier(
    _ insert: OpaquePointer,
    _ handle: OpaquePointer
  ) throws -> ItemIdentifier {
    while true {
      let candidate = ItemIdentifier.random()
      ItemStoreDatabase.bind(insert, 1, candidate.hex)
      _ = try ItemStoreDatabase.step(insert, in: handle)
      let inserted = sqlite3_changes(handle) == 1
      sqlite3_reset(insert)
      sqlite3_clear_bindings(insert)
      if inserted {
        return candidate
      }
    }
  }

  static let tombstoneLifetime: TimeInterval = 30 * 24 * 60 * 60

  static func seconds(_ date: Date) -> Int64 {
    Int64(date.timeIntervalSince1970.rounded())
  }
}
