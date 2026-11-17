import Foundation
import SQLite3

/// The store side of a change without content: a rename, a move, a move to the
/// Trash or out of it (ADR-0005), and the permanent delete of a trashed item.
/// Each write is one journal transaction, like every other store write, so the
/// working set reports it with its own sequence number.
extension ItemStoreWriter {
  /// Writes the row MEGA's answer describes and returns it. nil means the row
  /// is gone: the change feed removed the item while the call was open. A row
  /// that already matches MEGA writes nothing and takes no sequence number.
  @discardableResult
  public func commitItemChange(
    identifier: ItemIdentifier,
    node: MegaNode,
    parent: ItemIdentifier?,
    inTrash: Bool
  ) throws -> StoredItem? {
    try inTransaction { handle in
      let select = try ItemStoreDatabase.prepare(
        handle, "SELECT \(ItemStoreColumns.names) FROM items WHERE identifier = ?")
      defer { sqlite3_finalize(select) }
      ItemStoreDatabase.bind(select, 1, identifier.hex)
      guard try ItemStoreDatabase.step(select, in: handle) else { return nil }
      let existing = try ItemStoreColumns.item(from: select)
      if ItemStoreChangeApplication.matches(
        node, parent: parent, inTrash: inTrash, existing: existing)
      {
        return existing
      }

      let sequence = try sequence(handle) + 1
      try updateRow(
        node,
        parent: parent,
        inTrash: inTrash,
        identifier: identifier,
        sequence: sequence,
        in: handle
      )
      try ItemStoreDatabase.setMetadata(handle, key: "sequence", value: String(sequence))
      guard let stored = try row(identifier, in: handle) else {
        throw ItemStoreError.corruptedRow("changed row \(identifier.hex) vanished")
      }
      return stored
    }
  }

  /// Deletes a row and every descendant from the store for good, writing one
  /// tombstone each so the working set removes them (ADR-0005). Returns false
  /// when no row was left to delete.
  @discardableResult
  public func deleteItemRows(identifier: ItemIdentifier, now: Date) throws -> Bool {
    try inTransaction { handle in
      var pending = [identifier]
      var deleted = false
      var sequence = try sequence(handle)
      let delete = try ItemStoreDatabase.prepare(
        handle, "DELETE FROM items WHERE identifier = ?")
      defer { sqlite3_finalize(delete) }

      while let next = pending.popLast() {
        let children = try childIdentifiers(of: next, in: handle)
        // The row's path goes with its tombstone, so a later create or move
        // into a folder the user deleted from the Trash can re-create it
        // (ADR-0005).
        let row = try row(next, in: handle)
        ItemStoreDatabase.bind(delete, 1, next.hex)
        _ = try ItemStoreDatabase.step(delete, in: handle)
        sqlite3_reset(delete)
        sqlite3_clear_bindings(delete)
        let removed = sqlite3_changes(handle) > 0
        if removed {
          deleted = true
          sequence += 1
          ItemStoreFailedCalls.delete(identifier: next, in: handle)
          try Self.recordTombstone(
            identifier: next, removed: row, sequence: sequence, now: now, in: handle)
        }
        pending.append(contentsOf: children)
      }
      if deleted {
        try ItemStoreDatabase.setMetadata(handle, key: "sequence", value: String(sequence))
      }
      // Nothing of a deleted item waits for a retry: its staged node becomes an
      // orphan the cleanup deletes, and its own Version and pending cloud row go.
      try ItemStoreStagedEdits.deleteAll(identifier: identifier, in: handle)
      return deleted
    }
  }

  /// Writes every row a package's Conflicted copy takes in one journal
  /// transaction (ADR-0005, CONF-9). Each identifier keeps its place and takes
  /// the node the resolution built for it, the package itself takes the copy's
  /// name and mark, and every row's node is recorded as Kumo's own version, so a
  /// save whose base predates the resolution is not a conflict. A row with no
  /// source is tombstoned, the cloud version's row waits for the copy's rename,
  /// and the nodes the build recorded are forgotten in the same transaction.
  @discardableResult
  public func commitPackage(
    _ rows: [PackageCopyRow],
    dropped: [ItemIdentifier] = [],
    pendingCloud: PendingCloudVersion? = nil,
    package: ItemIdentifier,
    now: Date
  ) throws -> [ItemIdentifier: StoredItem] {
    try inTransaction { handle in
      var sequence = try sequence(handle)
      for identifier in dropped where try selectRow(handle, identifier: identifier) != nil {
        sequence += 1
        try removeRow(identifier, sequence: sequence, now: now, in: handle)
      }
      for plan in rows {
        // The feed is held off the build's nodes, but a reload that slipped
        // through before the record owned them could have given one a row.
        if let claimed = try selectRow(handle, handle: plan.node.handle),
          claimed.identifier != plan.identifier
        {
          sequence += 1
          try removeRow(claimed.identifier, sequence: sequence, now: now, in: handle)
        }
        guard let existing = try row(plan.identifier, in: handle) else { continue }
        let matches = ItemStoreChangeApplication.matches(
          plan.node, parent: plan.parent, inTrash: existing.inTrash, existing: existing)
        if !matches || (plan.conflictedCopy && !existing.conflictedCopy) {
          sequence += 1
          try writeRow(
            plan.node, parent: plan.parent, inTrash: existing.inTrash,
            identifier: plan.identifier, sequence: sequence,
            conflictedCopy: plan.conflictedCopy,
            presentedContentVersion: plan.keepsContentVersion
              ? (existing.presentedContentVersion ?? existing.handle) : nil,
            in: handle)
        }
        try ItemStoreStagedEdits.recordOwnVersion(
          identifier: plan.identifier, handle: plan.node.handle, in: handle)
      }
      if let pendingCloud {
        try ItemStoreStagedEdits.recordPending(pendingCloud, in: handle)
      }
      try ItemStorePackageCopies.delete(identifier: package, in: handle)
      try ItemStoreDatabase.setMetadata(handle, key: "sequence", value: String(sequence))
      var stored: [ItemIdentifier: StoredItem] = [:]
      for plan in rows {
        stored[plan.identifier] = try row(plan.identifier, in: handle)
      }
      return stored
    }
  }

  private func updateRow(
    _ node: MegaNode,
    parent: ItemIdentifier?,
    inTrash: Bool,
    identifier: ItemIdentifier,
    sequence: UInt64,
    in handle: OpaquePointer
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
    ItemStoreDatabase.bind(update, 10, Int64(inTrash ? 1 : 0))
    ItemStoreDatabase.bind(update, 11, identifier.hex)
    _ = try ItemStoreDatabase.step(update, in: handle)
  }

  private func row(_ identifier: ItemIdentifier, in handle: OpaquePointer) throws -> StoredItem? {
    let select = try ItemStoreDatabase.prepare(
      handle, "SELECT \(ItemStoreColumns.names) FROM items WHERE identifier = ?")
    defer { sqlite3_finalize(select) }
    ItemStoreDatabase.bind(select, 1, identifier.hex)
    guard try ItemStoreDatabase.step(select, in: handle) else { return nil }
    return try ItemStoreColumns.item(from: select)
  }

  private func childIdentifiers(
    of identifier: ItemIdentifier,
    in handle: OpaquePointer
  ) throws -> [ItemIdentifier] {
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
}
