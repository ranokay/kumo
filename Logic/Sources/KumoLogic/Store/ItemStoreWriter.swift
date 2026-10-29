import Foundation
import SQLite3

/// The app's write side of an Account's item store. It creates the database,
/// mints the store's epoch and writes the first full fetch. Every write opens
/// its own connection, so no SQLite handle crosses an isolation boundary.
public struct ItemStoreWriter: Sendable {
  public let url: URL

  public init(url: URL) throws {
    self.url = url
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )

    let handle = try ItemStoreDatabase.open(url, readOnly: false)
    defer { sqlite3_close(handle) }
    try ItemStoreDatabase.execute(handle, "PRAGMA journal_mode=WAL")
    try ItemStoreDatabase.execute(handle, ItemStoreDatabase.schema)
    try createMetadataIfNeeded(handle)
  }

  /// Replaces every row with the tree from a full fetch. The root is not an
  /// item; top-level rows get a nil parent. The whole write is one transaction.
  public func writeFullDrive(root: MegaHandle, items: [MegaNode]) throws {
    guard items.allSatisfy({ $0.handle != root }) else {
      throw ItemStoreError.rootIsNotAnItem(root)
    }

    let handle = try ItemStoreDatabase.open(url, readOnly: false)
    defer { sqlite3_close(handle) }
    try ItemStoreDatabase.execute(handle, "BEGIN IMMEDIATE")
    do {
      try replaceRows(handle, root: root, items: items)
      try ItemStoreDatabase.execute(handle, "COMMIT")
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
  }

  private func replaceRows(_ handle: OpaquePointer, root: MegaHandle, items: [MegaNode]) throws {
    try ItemStoreDatabase.execute(handle, "DELETE FROM items")

    let mint = try ItemStoreDatabase.prepare(
      handle, "INSERT OR IGNORE INTO used_identifiers (identifier) VALUES (?)")
    defer { sqlite3_finalize(mint) }
    var identifiers: [MegaHandle: ItemIdentifier] = [:]
    for item in items {
      identifiers[item.handle] = try mintIdentifier(mint, handle)
    }

    try insertRows(handle, root: root, items: items, identifiers: identifiers)

    try ItemStoreDatabase.setMetadata(handle, key: "root_handle", value: root.hex)
    try ItemStoreDatabase.execute(
      handle,
      "UPDATE metadata SET value = CAST(CAST(value AS INTEGER) + 1 AS TEXT) "
        + "WHERE key = 'sequence'"
    )
  }

  private func insertRows(
    _ handle: OpaquePointer,
    root: MegaHandle,
    items: [MegaNode],
    identifiers: [MegaHandle: ItemIdentifier]
  ) throws {
    let insert = try ItemStoreDatabase.prepare(
      handle,
      """
      INSERT INTO items (
        identifier, handle, parent_identifier, name, kind, size,
        creation_date, modification_date, fingerprint
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
      """
    )
    defer { sqlite3_finalize(insert) }

    for item in items {
      guard let identifier = identifiers[item.handle] else { continue }
      let parent: ItemIdentifier?
      if item.parent == nil || item.parent == root {
        parent = nil
      } else if let parentHandle = item.parent, let parentIdentifier = identifiers[parentHandle] {
        parent = parentIdentifier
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
      _ = try ItemStoreDatabase.step(insert, in: handle)
      sqlite3_reset(insert)
      sqlite3_clear_bindings(insert)
    }
  }

  /// Inserts a fresh identifier into the store's used set. A value that was
  /// used by an earlier row, even a deleted one, is never issued again.
  private func mintIdentifier(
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

  private static func seconds(_ date: Date) -> Int64 {
    Int64(date.timeIntervalSince1970.rounded())
  }
}

private enum Minter {
  static func epoch() -> String {
    String(format: "%016llx", UInt64.random(in: 1...UInt64.max))
  }
}
