import Foundation
import SQLite3

/// Row and statement helpers for one change batch.
extension ItemStoreChangeApplication {
  func perform(_ operation: Operation, sequence: UInt64) throws {
    switch operation {
    case .insert(let node, let parent, let inTrash, let identifier):
      try insert(node, parent: parent, inTrash: inTrash, identifier: identifier, sequence: sequence)
    case .update(let node, let parent, let inTrash, let identifier):
      try update(node, parent: parent, inTrash: inTrash, identifier: identifier, sequence: sequence)
    case .updateStored(let identifier, let source):
      try updateStored(source, identifier: identifier, sequence: sequence)
    case .delete(let identifier, let recordsHalf):
      try delete(identifier, recordsHalf: recordsHalf, sequence: sequence)
    }
  }

  private func insert(
    _ node: MegaNode,
    parent: ItemIdentifier?,
    inTrash: Bool,
    identifier: ItemIdentifier,
    sequence: UInt64
  ) throws {
    try deleteTombstone(identifier)
    try ItemStoreVersionHalves.recordAddition(
      identifier: identifier,
      parent: parent,
      name: node.name,
      now: now,
      in: handle
    )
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
    bind(node, parent: parent, identifier: identifier, to: insert)
    ItemStoreDatabase.bind(insert, 10, Int64(sequence))
    ItemStoreDatabase.bind(insert, 11, Int64(inTrash ? 1 : 0))
    _ = try ItemStoreDatabase.step(insert, in: handle)
  }

  private func update(
    _ node: MegaNode,
    parent: ItemIdentifier?,
    inTrash: Bool,
    identifier: ItemIdentifier,
    sequence: UInt64
  ) throws {
    let update = try ItemStoreDatabase.prepare(
      handle,
      """
      UPDATE items SET
        handle = ?, parent_identifier = ?, name = ?, kind = ?, size = ?,
        creation_date = ?, modification_date = ?, fingerprint = ?, sequence = ?,
        in_trash = ?
      WHERE identifier = ?
      """
    )
    defer { sqlite3_finalize(update) }
    ItemStoreDatabase.bind(update, 1, node.handle.hex)
    bindOptionalParent(parent, to: update, at: 2)
    ItemStoreDatabase.bind(update, 3, node.name)
    ItemStoreDatabase.bind(update, 4, node.kind == .folder ? "folder" : "file")
    ItemStoreDatabase.bindOptional(update, 5, node.size)
    ItemStoreDatabase.bind(update, 6, ItemStoreWriter.seconds(node.creationDate))
    ItemStoreDatabase.bindOptional(
      update, 7, node.modificationDate.map(ItemStoreWriter.seconds))
    ItemStoreDatabase.bindOptional(update, 8, node.fingerprint)
    ItemStoreDatabase.bind(update, 9, Int64(sequence))
    ItemStoreDatabase.bind(update, 10, Int64(inTrash ? 1 : 0))
    ItemStoreDatabase.bind(update, 11, identifier.hex)
    _ = try ItemStoreDatabase.step(update, in: handle)
  }

  private func updateStored(
    _ source: StoredItem,
    identifier: ItemIdentifier,
    sequence: UInt64
  ) throws {
    let update = try ItemStoreDatabase.prepare(
      handle,
      """
      UPDATE items SET
        handle = ?, parent_identifier = ?, name = ?, kind = ?, size = ?,
        creation_date = ?, modification_date = ?, fingerprint = ?, sequence = ?,
        in_trash = ?
      WHERE identifier = ?
      """
    )
    defer { sqlite3_finalize(update) }
    ItemStoreDatabase.bind(update, 1, source.handle.hex)
    bindOptionalParent(source.parent, to: update, at: 2)
    ItemStoreDatabase.bind(update, 3, source.name)
    ItemStoreDatabase.bind(update, 4, source.kind == .folder ? "folder" : "file")
    ItemStoreDatabase.bindOptional(update, 5, source.size)
    ItemStoreDatabase.bind(update, 6, ItemStoreWriter.seconds(source.creationDate))
    ItemStoreDatabase.bindOptional(
      update, 7, source.modificationDate.map(ItemStoreWriter.seconds))
    ItemStoreDatabase.bindOptional(update, 8, source.fingerprint)
    ItemStoreDatabase.bind(update, 9, Int64(sequence))
    ItemStoreDatabase.bind(update, 10, Int64(source.inTrash ? 1 : 0))
    ItemStoreDatabase.bind(update, 11, identifier.hex)
    _ = try ItemStoreDatabase.step(update, in: handle)
  }

  private func delete(
    _ identifier: ItemIdentifier,
    recordsHalf: Bool,
    sequence: UInt64
  ) throws {
    // The row's path is kept with its tombstone so a later create or move into
    // a folder MEGA deleted can re-create the folder (ADR-0005).
    let removed = try loadRemovedItem(identifier)
    if recordsHalf, let item = try? loadItem(identifier) {
      try ItemStoreVersionHalves.recordRemoval(of: item, now: now, in: handle)
    }
    try ItemStoreDatabase.execute(
      handle,
      "DELETE FROM items WHERE identifier = \(Self.quoted(identifier.hex))")
    let tombstone = try ItemStoreDatabase.prepare(
      handle,
      """
      INSERT INTO tombstones (
        identifier, sequence, deleted_at, name, parent_identifier, kind
      ) VALUES (?, ?, ?, ?, ?, ?)
      ON CONFLICT(identifier) DO UPDATE SET
        sequence = excluded.sequence, deleted_at = excluded.deleted_at,
        name = excluded.name, parent_identifier = excluded.parent_identifier,
        kind = excluded.kind
      """
    )
    defer { sqlite3_finalize(tombstone) }
    ItemStoreDatabase.bind(tombstone, 1, identifier.hex)
    ItemStoreDatabase.bind(tombstone, 2, Int64(sequence))
    ItemStoreDatabase.bind(tombstone, 3, ItemStoreWriter.seconds(now))
    ItemStoreDatabase.bindOptional(tombstone, 4, removed?.name)
    ItemStoreDatabase.bindOptional(tombstone, 5, removed?.parent?.hex)
    ItemStoreDatabase.bindOptional(
      tombstone, 6, removed.map { $0.kind == .folder ? "folder" : "file" })
    _ = try ItemStoreDatabase.step(tombstone, in: handle)
  }

  /// The row a delete removes, so its path goes with the tombstone. A row that
  /// has already gone keeps the path an earlier delete recorded.
  private func loadRemovedItem(_ identifier: ItemIdentifier) throws -> StoredItem? {
    let select = try ItemStoreDatabase.prepare(
      handle, "SELECT \(ItemStoreColumns.names) FROM items WHERE identifier = ?")
    defer { sqlite3_finalize(select) }
    ItemStoreDatabase.bind(select, 1, identifier.hex)
    guard try ItemStoreDatabase.step(select, in: handle) else { return nil }
    return try ItemStoreColumns.item(from: select)
  }

  func bind(
    _ node: MegaNode,
    parent: ItemIdentifier?,
    identifier: ItemIdentifier,
    to statement: OpaquePointer
  ) {
    ItemStoreDatabase.bind(statement, 1, identifier.hex)
    ItemStoreDatabase.bind(statement, 2, node.handle.hex)
    bindOptionalParent(parent, to: statement, at: 3)
    ItemStoreDatabase.bind(statement, 4, node.name)
    ItemStoreDatabase.bind(statement, 5, node.kind == .folder ? "folder" : "file")
    ItemStoreDatabase.bindOptional(statement, 6, node.size)
    ItemStoreDatabase.bind(statement, 7, ItemStoreWriter.seconds(node.creationDate))
    ItemStoreDatabase.bindOptional(
      statement, 8, node.modificationDate.map(ItemStoreWriter.seconds))
    ItemStoreDatabase.bindOptional(statement, 9, node.fingerprint)
  }

  func bindOptionalParent(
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

  func loadItem(_ identifier: ItemIdentifier) throws -> StoredItem {
    let select = try ItemStoreDatabase.prepare(
      handle,
      "SELECT \(ItemStoreColumns.names) FROM items WHERE identifier = ?")
    defer { sqlite3_finalize(select) }
    ItemStoreDatabase.bind(select, 1, identifier.hex)
    guard try ItemStoreDatabase.step(select, in: handle) else {
      throw ItemStoreError.corruptedRow("missing row \(identifier.hex)")
    }
    return try ItemStoreColumns.item(from: select)
  }

  func childIdentifiers(of identifier: ItemIdentifier) throws -> [ItemIdentifier] {
    let select = try ItemStoreDatabase.prepare(
      handle, "SELECT identifier FROM items WHERE parent_identifier = ?")
    defer { sqlite3_finalize(select) }
    ItemStoreDatabase.bind(select, 1, identifier.hex)
    var children: [ItemIdentifier] = []
    while try ItemStoreDatabase.step(select, in: handle) {
      if let text = ItemStoreDatabase.text(select, 0), let child = ItemIdentifier(hex: text) {
        children.append(child)
      }
    }
    return children
  }

  func deleteTombstone(_ identifier: ItemIdentifier) throws {
    try ItemStoreDatabase.execute(
      handle,
      "DELETE FROM tombstones WHERE identifier = \(Self.quoted(identifier.hex))")
  }

  func currentSequence() throws -> UInt64 {
    let text = try ItemStoreDatabase.metadata(handle, key: "sequence") ?? "0"
    return UInt64(text) ?? 0
  }

  func mintIdentifier(_ insert: OpaquePointer) throws -> ItemIdentifier {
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

  static func matches(
    _ node: MegaNode,
    parent: ItemIdentifier?,
    inTrash: Bool = false,
    existing: StoredItem
  ) -> Bool {
    existing.handle == node.handle
      && existing.parent == parent
      && existing.inTrash == inTrash
      && existing.name == node.name
      && existing.kind == node.kind
      && existing.size == node.size
      && ItemStoreWriter.seconds(existing.creationDate)
        == ItemStoreWriter.seconds(node.creationDate)
      && existing.modificationDate.map(ItemStoreWriter.seconds)
        == node.modificationDate.map(ItemStoreWriter.seconds)
      && existing.fingerprint == node.fingerprint
  }

  /// SQLite strings in this file are internal identifiers and timestamps, never
  /// user text, so quoting them is safe. Node names bind as parameters.
  static func quoted(_ value: String) -> String {
    "'\(value.replacingOccurrences(of: "'", with: "''"))'"
  }
}

extension ItemStoreChangeApplication {
  /// One final intent per handle; the last report in the batch wins, and a
  /// replayed batch collapses to the same intents.
  static func collapse(
    _ changes: [MegaNodeChange]
  ) -> (order: [MegaHandle], final: [MegaHandle: MegaNodeChange]) {
    var order: [MegaHandle] = []
    var final: [MegaHandle: MegaNodeChange] = [:]
    for change in changes {
      let nodeHandle = change.node.handle
      if final[nodeHandle] == nil {
        order.append(nodeHandle)
      }
      final[nodeHandle] = change
    }
    return (order, final)
  }
}
