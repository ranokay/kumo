import Foundation
import SQLite3

/// The app's write side of an Account's item store. It creates the database,
/// mints the store's epoch and writes the first full fetch, then applies each
/// MEGA change batch as one journal transaction (ADR-0004). Every write opens
/// its own connection, so no SQLite handle crosses an isolation boundary.
public struct ItemStoreWriter: Sendable {  // swiftlint:disable:this type_body_length
  /// The schema this build writes, kept in the store's `user_version`. A store
  /// stamped with it needs no migration, so opening a writer costs one pragma
  /// read instead of the whole schema and a probe per added column. Raise it
  /// with every change to `ItemStoreDatabase.schema` or to `migrate`.
  public static let schemaVersion: Int32 = 1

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
    try ItemStoreDatabase.execute(handle, ItemStoreDatabase.sequenceIndexes)
    try createMetadataIfNeeded(handle)
  }

  /// Replaces every row with the tree from a full fetch. The root is not an
  /// item; top-level rows get a nil parent, and a direct child of the Rubbish
  /// Bin gets `in_trash` instead.
  public func writeFullDrive(
    root: MegaHandle,
    trashRoot: MegaHandle? = nil,
    items: [MegaNode]
  ) throws {
    guard items.allSatisfy({ $0.handle != root }) else {
      throw ItemStoreError.rootIsNotAnItem(root)
    }
    try inTransaction { handle in
      try replaceRows(handle, root: root, trashRoot: trashRoot, items: items)
    }
  }

  /// Applies one `onNodesUpdate` batch as one transaction. Every row or
  /// tombstone it writes takes the next Account-wide sequence number, so a page
  /// can end anywhere. A replayed batch writes nothing and changes no number.
  /// Returns the highest number written, or nil when the batch changed nothing.
  @discardableResult
  public func applyChanges(
    _ changes: [MegaNodeChange],
    now: Date
  ) throws -> UInt64? {
    try inTransaction { handle in
      try ItemStoreChangeApplication(
        handle: handle,
        root: try rootHandle(handle),
        trashRoot: try metadataHandle("rubbish_handle", in: handle),
        now: now
      ).apply(changes)
    }
  }

  /// Reconciles the store with the whole tree a full reload reports. Each
  /// difference is written as an ordinary change in one transaction, so
  /// identifiers, the store's epoch and existing anchors survive (ADR-0004).
  /// Returns the highest sequence written, or nil when the tree matches.
  @discardableResult
  public func reconcile(
    items: [MegaNode],
    root: MegaHandle,
    trashRoot: MegaHandle? = nil,
    now: Date,
    hidden: HiddenUploads = .none
  ) throws -> UInt64? {
    guard items.allSatisfy({ $0.handle != root }) else {
      throw ItemStoreError.rootIsNotAnItem(root)
    }
    return try inTransaction { handle in
      guard try rootHandle(handle) == root else {
        throw ItemStoreError.invalidTree(root)
      }
      try ItemStoreDatabase.setMetadata(
        handle,
        key: "rubbish_handle",
        value: trashRoot?.hex ?? ""
      )
      let changes = try ItemStoreReload.changes(
        handle: handle,
        root: root,
        trashRoot: trashRoot,
        items: items,
        hidden: hidden
      )
      return try ItemStoreChangeApplication(
        handle: handle,
        root: root,
        trashRoot: trashRoot,
        now: now
      ).apply(changes)
    }
  }

  /// Removes tombstones older than 30 days. The sequence of the highest removed
  /// tombstone becomes the store's floor: an anchor below it has missed a
  /// deletion and expires (ADR-0004).
  @discardableResult
  public func pruneTombstones(now: Date) throws -> UInt64 {
    try inTransaction { handle in
      try ItemStoreTombstones.prune(handle, now: now)
    }
  }

  /// Runs one write in a transaction on its own connection, so no SQLite
  /// handle crosses an isolation boundary.
  func inTransaction<T>(_ body: (OpaquePointer) throws -> T) throws -> T {
    let handle = try ItemStoreDatabase.open(url, readOnly: false)
    defer { sqlite3_close(handle) }
    try ItemStoreDatabase.execute(handle, "BEGIN IMMEDIATE")
    do {
      let value = try body(handle)
      try ItemStoreDatabase.execute(handle, "COMMIT")
      return value
    } catch {
      try? ItemStoreDatabase.execute(handle, "ROLLBACK")
      throw error
    }
  }

  private func createMetadataIfNeeded(_ handle: OpaquePointer) throws {
    if try ItemStoreDatabase.metadata(handle, key: "epoch") == nil {
      try ItemStoreDatabase.setMetadata(handle, key: "epoch", value: Minter.epoch())
    }
    if try ItemStoreDatabase.metadata(handle, key: "sequence") == nil {
      try ItemStoreDatabase.setMetadata(handle, key: "sequence", value: "0")
    }
    if try ItemStoreDatabase.metadata(handle, key: "tombstone_floor") == nil {
      try ItemStoreDatabase.setMetadata(handle, key: "tombstone_floor", value: "0")
    }
  }

  private func rootHandle(_ handle: OpaquePointer) throws -> MegaHandle {
    guard let root = try metadataHandle("root_handle", in: handle) else {
      throw ItemStoreError.notInitialized(url.path)
    }
    return root
  }

  private func metadataHandle(_ key: String, in handle: OpaquePointer) throws -> MegaHandle? {
    guard let text = try ItemStoreDatabase.metadata(handle, key: key),
      let raw = UInt64(text, radix: 16)
    else {
      return nil
    }
    return MegaHandle(raw)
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

  // swiftlint:disable:next function_parameter_count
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
        creation_date, modification_date, fingerprint, sequence, in_trash
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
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

private enum Minter {
  static func epoch() -> String {
    String(format: "%016llx", UInt64.random(in: 1...UInt64.max))
  }
}
