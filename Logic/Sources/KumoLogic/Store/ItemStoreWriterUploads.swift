import Foundation
import SQLite3

/// The upload side of the store: the pending creation, and the one transaction
/// that writes the row MEGA's answer produced (ADR-0003, ADR-0012).
extension ItemStoreWriter {
  /// Records a creation before MEGA answers. A replay with the same template
  /// identifier returns the row already recorded (ADR-0003).
  public func beginUpload(  // swiftlint:disable:this function_parameter_count
    identifier: ItemIdentifier,
    templateIdentifier: String?,
    parent: ItemIdentifier?,
    name: String,
    kind: MegaNodeKind,
    now: Date
  ) throws -> PendingUpload {
    let upload = PendingUpload(
      identifier: identifier,
      templateIdentifier: templateIdentifier,
      parent: parent,
      name: name,
      kind: kind,
      createdAt: now
    )
    return try inTransaction { handle in
      try ItemStorePendingUploads.record(upload, in: handle)
    }
  }

  /// Writes the row an upload produced and drops its pending creation. It is
  /// the only writer of an upload's journal entry (ADR-0012): a row already
  /// matching the node needs no sequence, and a row another path wrote for the
  /// same handle is re-keyed to the identifier `createItem` minted.
  @discardableResult
  public func commitUpload(
    identifier: ItemIdentifier,
    templateIdentifier: String?,
    node: MegaNode,
    parent: ItemIdentifier?,
    now: Date
  ) throws -> StoredItem {
    try inTransaction { handle in
      try ItemStorePendingUploads.delete(identifier: identifier, in: handle)
      if let templateIdentifier {
        try ItemStorePendingUploads.recordCreated(
          template: templateIdentifier,
          identifier: identifier,
          now: now,
          in: handle
        )
      }
      var sequence = try sequence(handle)
      let used = try ItemStoreDatabase.prepare(
        handle, "INSERT OR IGNORE INTO used_identifiers (identifier) VALUES (?)")
      defer { sqlite3_finalize(used) }
      ItemStoreDatabase.bind(used, 1, identifier.hex)
      _ = try ItemStoreDatabase.step(used, in: handle)

      if let existing = try selectRow(handle, identifier: identifier) {
        if !ItemStoreChangeApplication.matches(node, parent: parent, existing: existing) {
          sequence += 1
          try writeRow(node, parent: parent, identifier: identifier, sequence: sequence, in: handle)
          try ItemStoreDatabase.setMetadata(handle, key: "sequence", value: String(sequence))
        }
        guard let stored = try selectRow(handle, identifier: identifier) else {
          throw ItemStoreError.corruptedRow("uploaded row \(identifier.hex) vanished")
        }
        return stored
      }

      if let claimed = try selectRow(handle, handle: node.handle) {
        // A reload reconciled the creation after a crash, before its call
        // returned. Keep the identifier the system is waiting for.
        sequence += 1
        try removeRow(claimed.identifier, sequence: sequence, now: now, in: handle)
      }

      sequence += 1
      try insertRow(node, parent: parent, identifier: identifier, sequence: sequence, in: handle)
      try ItemStoreDatabase.setMetadata(handle, key: "sequence", value: String(sequence))
      guard let stored = try selectRow(handle, identifier: identifier) else {
        throw ItemStoreError.corruptedRow("uploaded row \(identifier.hex) vanished")
      }
      return stored
    }
  }

  /// Drops the markers a new Version's upload leaves. Resume calls it once the
  /// reconcile has recovered everything they held.
  public func clearEditMarkers() throws {
    try inTransaction { handle in
      try ItemStorePendingUploads.deleteEdits(in: handle)
    }
  }

  /// Forgets a creation's committed identifier when its row no longer exists.
  public func deleteCreatedItem(templateIdentifier: String) throws {
    try inTransaction { handle in
      try ItemStorePendingUploads.deleteCreated(template: templateIdentifier, in: handle)
    }
  }

  /// Drops a pending creation without writing an item. A failed call keeps its
  /// row for the system's retry; this is for a call that never reached MEGA.
  public func discardPendingUpload(identifier: ItemIdentifier) throws {
    try inTransaction { handle in
      try ItemStorePendingUploads.delete(identifier: identifier, in: handle)
    }
  }

  private func selectRow(
    _ handle: OpaquePointer,
    identifier: ItemIdentifier
  ) throws -> StoredItem? {
    let select = try ItemStoreDatabase.prepare(
      handle, "SELECT \(ItemStoreColumns.names) FROM items WHERE identifier = ?")
    defer { sqlite3_finalize(select) }
    ItemStoreDatabase.bind(select, 1, identifier.hex)
    guard try ItemStoreDatabase.step(select, in: handle) else { return nil }
    return try ItemStoreColumns.item(from: select)
  }

  private func selectRow(
    _ handle: OpaquePointer,
    handle nodeHandle: MegaHandle
  ) throws -> StoredItem? {
    let select = try ItemStoreDatabase.prepare(
      handle, "SELECT \(ItemStoreColumns.names) FROM items WHERE handle = ?")
    defer { sqlite3_finalize(select) }
    ItemStoreDatabase.bind(select, 1, nodeHandle.hex)
    guard try ItemStoreDatabase.step(select, in: handle) else { return nil }
    return try ItemStoreColumns.item(from: select)
  }

  private func insertRow(
    _ node: MegaNode,
    parent: ItemIdentifier?,
    identifier: ItemIdentifier,
    sequence: UInt64,
    in handle: OpaquePointer
  ) throws {
    let insert = try ItemStoreDatabase.prepare(
      handle,
      """
      INSERT INTO items (
        identifier, handle, parent_identifier, name, kind, size,
        creation_date, modification_date, fingerprint, sequence
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      """
    )
    defer { sqlite3_finalize(insert) }
    ItemStoreDatabase.bind(insert, 1, identifier.hex)
    ItemStoreDatabase.bind(insert, 2, node.handle.hex)
    if let parent {
      ItemStoreDatabase.bind(insert, 3, parent.hex)
    } else {
      ItemStoreDatabase.bindNull(insert, 3)
    }
    ItemStoreDatabase.bind(insert, 4, node.name)
    ItemStoreDatabase.bind(insert, 5, node.kind == .folder ? "folder" : "file")
    ItemStoreDatabase.bindOptional(insert, 6, node.size)
    ItemStoreDatabase.bind(insert, 7, Self.seconds(node.creationDate))
    ItemStoreDatabase.bindOptional(insert, 8, node.modificationDate.map(Self.seconds))
    ItemStoreDatabase.bindOptional(insert, 9, node.fingerprint)
    ItemStoreDatabase.bind(insert, 10, Int64(sequence))
    _ = try ItemStoreDatabase.step(insert, in: handle)
  }

  private func writeRow(
    _ node: MegaNode,
    parent: ItemIdentifier?,
    identifier: ItemIdentifier,
    sequence: UInt64,
    in handle: OpaquePointer
  ) throws {
    let update = try ItemStoreDatabase.prepare(
      handle,
      """
      UPDATE items SET
        handle = ?, parent_identifier = ?, name = ?, kind = ?, size = ?,
        creation_date = ?, modification_date = ?, fingerprint = ?, sequence = ?
      WHERE identifier = ?
      """
    )
    defer { sqlite3_finalize(update) }
    ItemStoreDatabase.bind(update, 1, node.handle.hex)
    if let parent {
      ItemStoreDatabase.bind(update, 2, parent.hex)
    } else {
      ItemStoreDatabase.bindNull(update, 2)
    }
    ItemStoreDatabase.bind(update, 3, node.name)
    ItemStoreDatabase.bind(update, 4, node.kind == .folder ? "folder" : "file")
    ItemStoreDatabase.bindOptional(update, 5, node.size)
    ItemStoreDatabase.bind(update, 6, Self.seconds(node.creationDate))
    ItemStoreDatabase.bindOptional(update, 7, node.modificationDate.map(Self.seconds))
    ItemStoreDatabase.bindOptional(update, 8, node.fingerprint)
    ItemStoreDatabase.bind(update, 9, Int64(sequence))
    ItemStoreDatabase.bind(update, 10, identifier.hex)
    _ = try ItemStoreDatabase.step(update, in: handle)
  }

  private func removeRow(
    _ identifier: ItemIdentifier,
    sequence: UInt64,
    now: Date,
    in handle: OpaquePointer
  ) throws {
    let delete = try ItemStoreDatabase.prepare(
      handle, "DELETE FROM items WHERE identifier = ?")
    defer { sqlite3_finalize(delete) }
    ItemStoreDatabase.bind(delete, 1, identifier.hex)
    _ = try ItemStoreDatabase.step(delete, in: handle)
    let tombstone = try ItemStoreDatabase.prepare(
      handle,
      """
      INSERT INTO tombstones (identifier, sequence, deleted_at) VALUES (?, ?, ?)
      ON CONFLICT(identifier) DO UPDATE SET
        sequence = excluded.sequence, deleted_at = excluded.deleted_at
      """
    )
    defer { sqlite3_finalize(tombstone) }
    ItemStoreDatabase.bind(tombstone, 1, identifier.hex)
    ItemStoreDatabase.bind(tombstone, 2, Int64(sequence))
    ItemStoreDatabase.bind(tombstone, 3, Self.seconds(now))
    _ = try ItemStoreDatabase.step(tombstone, in: handle)
  }
}
