import Foundation
import SQLite3

/// The upload side of the store: the pending creation, and the one transaction
/// that writes the row MEGA's answer produced (ADR-0003, ADR-0012).
extension ItemStoreWriter {
  /// Records a creation before MEGA answers. A replay with the same template
  /// identifier returns the row already recorded (ADR-0003).
  public func beginUpload(
    identifier: ItemIdentifier,
    templateIdentifier: String?,
    parent: ItemIdentifier?,
    name: String,
    kind: MegaNodeKind,
    stamp: UploadStamp? = nil,
    now: Date
  ) throws -> PendingUpload {
    let upload = PendingUpload(
      identifier: identifier,
      templateIdentifier: templateIdentifier,
      parent: parent,
      name: name,
      kind: kind,
      stamp: stamp,
      createdAt: now
    )
    return try inTransaction { handle in
      // The identifier is minted for this store, so it joins the used set now:
      // a rebuilt store must not read it as one the store it replaced issued
      // (CONF-12).
      let used = try ItemStoreDatabase.prepare(
        handle, "INSERT OR IGNORE INTO used_identifiers (identifier) VALUES (?)")
      defer { sqlite3_finalize(used) }
      ItemStoreDatabase.bind(used, 1, identifier.hex)
      _ = try ItemStoreDatabase.step(used, in: handle)
      return try ItemStorePendingUploads.record(upload, in: handle)
    }
  }

  /// The parts of the row an upload commits beside its node: the creation it
  /// echoes, the Trash mark, the conflict flag, own-version recording, and the
  /// cloud version a conflict keeps.
  public struct UploadCommit: Sendable {
    public var templateIdentifier: String?
    public var inTrash: Bool
    public var conflictedCopy: Bool
    public var own: Bool
    public var pendingCloud: PendingCloudVersion?

    public init(
      templateIdentifier: String? = nil,
      inTrash: Bool = false,
      conflictedCopy: Bool = false,
      own: Bool = true,
      pendingCloud: PendingCloudVersion? = nil
    ) {
      self.templateIdentifier = templateIdentifier
      self.inTrash = inTrash
      self.conflictedCopy = conflictedCopy
      self.own = own
      self.pendingCloud = pendingCloud
    }
  }

  /// Writes the row an upload produced and drops its pending creation. It is
  /// the only writer of an upload's journal entry (ADR-0012): a row already
  /// matching the node needs no sequence, and a row another path wrote for the
  /// same handle is re-keyed to the identifier `createItem` minted.
  @discardableResult
  public func commitUpload(
    identifier: ItemIdentifier,
    node: MegaNode,
    parent: ItemIdentifier?,
    commit: UploadCommit,
    now: Date
  ) throws -> StoredItem {
    let templateIdentifier = commit.templateIdentifier
    let inTrash = commit.inTrash
    let conflictedCopy = commit.conflictedCopy
    let own = commit.own
    let pendingCloud = commit.pendingCloud
    return try inTransaction { handle in
      let hadUnclaimed =
        (try? ItemStoreUnclaimedUploads.find(identifier: identifier, in: handle)) != nil
      // The pending row's name is the name the system asked the creation under.
      let originalName = try ItemStorePendingUploads.find(identifier: identifier, in: handle)?
        .name
      try ItemStoreUnclaimedUploads.delete(identifier: identifier, in: handle)
      try ItemStorePendingUploads.delete(identifier: identifier, in: handle)
      if let templateIdentifier {
        try ItemStorePendingUploads.recordCreated(
          template: templateIdentifier,
          identifier: identifier,
          originalName: originalName,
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
        if hadUnclaimed
          || conflictedCopy
          || !ItemStoreChangeApplication.matches(node, parent: parent, existing: existing)
        {
          sequence += 1
          try writeRow(
            node, parent: parent, inTrash: inTrash, identifier: identifier,
            sequence: sequence, conflictedCopy: conflictedCopy, in: handle)
          try ItemStoreDatabase.setMetadata(handle, key: "sequence", value: String(sequence))
        }
        if own {
          try ItemStoreStagedEdits.recordOwnVersion(
            identifier: identifier, handle: node.handle, in: handle)
        }
        if let pendingCloud {
          try recordPendingCloudIfNeeded(pendingCloud, in: handle)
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
      try insertRow(
        node, parent: parent, inTrash: inTrash, identifier: identifier,
        sequence: sequence, conflictedCopy: conflictedCopy, in: handle)
      try ItemStoreDatabase.setMetadata(handle, key: "sequence", value: String(sequence))
      if own {
        try ItemStoreStagedEdits.recordOwnVersion(
          identifier: identifier, handle: node.handle, in: handle)
      }
      if let pendingCloud {
        try recordPendingCloudIfNeeded(pendingCloud, in: handle)
      }
      guard let stored = try selectRow(handle, identifier: identifier) else {
        throw ItemStoreError.corruptedRow("uploaded row \(identifier.hex) vanished")
      }
      return stored
    }
  }

  public func recordUnclaimed(  // NOSONAR: the marker's columns travel together.
    identifier: ItemIdentifier,
    templateIdentifier: String?,
    parent: ItemIdentifier?,
    node: MegaNode,
    oldHandle: MegaHandle?,
    stamp: UploadStamp?,
    inTrash: Bool = false,
    now: Date
  ) throws {
    try inTransaction { handle in
      try ItemStorePendingUploads.delete(identifier: identifier, in: handle)
      try ItemStoreUnclaimedUploads.record(
        UnclaimedUpload(
          identifier: identifier,
          templateIdentifier: templateIdentifier,
          parent: parent,
          node: node,
          oldHandle: oldHandle,
          stamp: stamp,
          inTrash: inTrash,
          completedAt: now
        ),
        in: handle
      )
    }
  }

  /// Turns a finished upload into an item and gives it one journal entry. The
  /// call that picked it up gets the row; nil means the marker was already
  /// claimed or removed. `inTrash` writes the row as a direct child of the
  /// Rubbish Bin, for a delete or the 24-hour sweep.
  @discardableResult
  public func claimUnclaimedUpload(
    identifier: ItemIdentifier,
    node overrideNode: MegaNode? = nil,
    parent overrideParent: ItemIdentifier? = nil,
    inTrash: Bool = false,
    now: Date
  ) throws -> StoredItem? {
    try inTransaction { handle in
      guard
        let upload = try ItemStoreUnclaimedUploads.find(identifier: identifier, in: handle)
      else {
        return nil
      }
      var sequence = try sequence(handle)
      let used = try ItemStoreDatabase.prepare(
        handle, "INSERT OR IGNORE INTO used_identifiers (identifier) VALUES (?)")
      defer { sqlite3_finalize(used) }
      ItemStoreDatabase.bind(used, 1, identifier.hex)
      _ = try ItemStoreDatabase.step(used, in: handle)
      if let template = upload.templateIdentifier {
        try ItemStorePendingUploads.recordCreated(
          template: template, identifier: identifier, now: now, in: handle)
      }
      let node = overrideNode ?? upload.node
      let parent = inTrash ? nil : (overrideParent ?? upload.parent)
      if try selectRow(handle, identifier: identifier) != nil {
        sequence += 1
        try writeRow(
          node, parent: parent, inTrash: inTrash, identifier: identifier,
          sequence: sequence, conflictedCopy: false, in: handle)
      } else {
        if let claimed = try selectRow(handle, handle: node.handle) {
          sequence += 1
          try removeRow(claimed.identifier, sequence: sequence, now: now, in: handle)
        }
        sequence += 1
        try insertRow(
          node, parent: parent, inTrash: inTrash, identifier: identifier,
          sequence: sequence, conflictedCopy: false, in: handle)
      }
      try ItemStoreDatabase.setMetadata(handle, key: "sequence", value: String(sequence))
      try ItemStoreStagedEdits.recordOwnVersion(
        identifier: identifier, handle: node.handle, in: handle)
      try ItemStoreUnclaimedUploads.delete(identifier: identifier, in: handle)
      guard let stored = try selectRow(handle, identifier: identifier) else {
        throw ItemStoreError.corruptedRow("claimed upload \(identifier.hex) vanished")
      }
      return stored
    }
  }

  /// Drops a marker whose node no longer exists.
  public func deleteUnclaimedUpload(identifier: ItemIdentifier) throws {
    try inTransaction { handle in
      try ItemStoreUnclaimedUploads.delete(identifier: identifier, in: handle)
      try ItemStorePendingUploads.delete(identifier: identifier, in: handle)
    }
  }

  /// Drops the markers a new Version's upload leaves. Resume calls it once the
  /// reconcile has recovered everything they held, keeping the markers of
  /// uploads the SDK is still resuming.
  public func clearEditMarkers(keeping: Set<ItemIdentifier> = []) throws {
    try inTransaction { handle in
      for upload in try ItemStorePendingUploads.all(in: handle)
      where upload.templateIdentifier == nil && !keeping.contains(upload.identifier) {
        try ItemStorePendingUploads.delete(identifier: upload.identifier, in: handle)
      }
    }
  }

  /// Forgets a creation's committed identifier when its row no longer exists.
  public func deleteCreatedItem(templateIdentifier: String) throws {
    try inTransaction { handle in
      try ItemStorePendingUploads.deleteCreated(template: templateIdentifier, in: handle)
    }
  }

  /// Writes the row for one MEGA node the store has not seen, so a name clash
  /// can answer with a real item (ADR-0005). The next change batch pairs the
  /// row by handle, so the node keeps this identifier when the feed reports it.
  @discardableResult
  public func adoptNode(
    _ node: MegaNode,
    parent: ItemIdentifier?,
    inTrash: Bool = false
  ) throws -> StoredItem {
    try inTransaction { handle in
      if let existing = try selectRow(handle, handle: node.handle) {
        return existing
      }
      let mint = try ItemStoreDatabase.prepare(
        handle, "INSERT OR IGNORE INTO used_identifiers (identifier) VALUES (?)")
      defer { sqlite3_finalize(mint) }
      let identifier = try mintIdentifier(mint, handle)
      let sequence = try sequence(handle) + 1
      try insertRow(
        node, parent: parent, inTrash: inTrash, identifier: identifier,
        sequence: sequence, in: handle)
      try ItemStoreDatabase.setMetadata(handle, key: "sequence", value: String(sequence))
      guard let stored = try selectRow(handle, identifier: identifier) else {
        throw ItemStoreError.corruptedRow("adopted node \(node.handle.hex) vanished")
      }
      return stored
    }
  }

  /// Records that a create already answered a name collision, so its retry
  /// uploads under the free name the system chose.
  public func markPendingCollision(identifier: ItemIdentifier) throws {
    try inTransaction { handle in
      try ItemStorePendingUploads.markCollided(identifier: identifier, in: handle)
    }
  }

  /// Drops a pending creation without writing an item. A failed call keeps its
  /// row for the system's retry; this is for a call that never reached MEGA.
  public func discardPendingUpload(identifier: ItemIdentifier) throws {
    try inTransaction { handle in
      try ItemStorePendingUploads.delete(identifier: identifier, in: handle)
    }
  }

  /// The publication's row travels in the copy's transaction, so a crash
  /// between the copy and the rename never loses the cloud version.
  private func recordPendingCloudIfNeeded(
    _ pending: PendingCloudVersion,
    in handle: OpaquePointer
  ) throws {
    try ItemStoreStagedEdits.deletePending(identifier: pending.identifier, in: handle)
    try ItemStoreStagedEdits.recordPending(pending, in: handle)
  }

  func selectRow(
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

  func selectRow(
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
    inTrash: Bool = false,
    identifier: ItemIdentifier,
    sequence: UInt64,
    conflictedCopy: Bool = false,
    presentedContentVersion: MegaHandle? = nil,
    in handle: OpaquePointer
  ) throws {
    // A creation may reuse the identifier of a row MEGA deleted, so its
    // tombstone goes with the new row (ADR-0005, CONF-7).
    let tombstone = try ItemStoreDatabase.prepare(
      handle, "DELETE FROM tombstones WHERE identifier = ?")
    defer { sqlite3_finalize(tombstone) }
    ItemStoreDatabase.bind(tombstone, 1, identifier.hex)
    _ = try ItemStoreDatabase.step(tombstone, in: handle)
    let insert = try ItemStoreDatabase.prepare(
      handle,
      """
      INSERT INTO items (
        identifier, handle, parent_identifier, name, kind, size,
        creation_date, modification_date, fingerprint, sequence, in_trash,
        conflicted_copy, presented_content_version
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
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
    ItemStoreDatabase.bind(insert, 11, Int64(inTrash ? 1 : 0))
    ItemStoreDatabase.bind(insert, 12, Int64(conflictedCopy ? 1 : 0))
    ItemStoreDatabase.bindOptional(insert, 13, presentedContentVersion?.hex)
    _ = try ItemStoreDatabase.step(insert, in: handle)
  }

  func writeRow(
    _ node: MegaNode,
    parent: ItemIdentifier?,
    inTrash: Bool = false,
    identifier: ItemIdentifier,
    sequence: UInt64,
    conflictedCopy: Bool = false,
    presentedContentVersion: MegaHandle? = nil,
    in handle: OpaquePointer
  ) throws {
    let update = try ItemStoreDatabase.prepare(
      handle,
      """
      UPDATE items SET
        handle = ?, parent_identifier = ?, name = ?, kind = ?, size = ?,
        creation_date = ?, modification_date = ?, fingerprint = ?, sequence = ?,
        in_trash = ?, conflicted_copy = conflicted_copy OR ?,
        presented_content_version = CASE WHEN handle = ? THEN COALESCE(?, presented_content_version) ELSE ? END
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
    ItemStoreDatabase.bind(update, 11, Int64(conflictedCopy ? 1 : 0))
    ItemStoreDatabase.bind(update, 12, node.handle.hex)
    ItemStoreDatabase.bindOptional(update, 13, presentedContentVersion?.hex)
    ItemStoreDatabase.bindOptional(update, 14, presentedContentVersion?.hex)
    ItemStoreDatabase.bind(update, 15, identifier.hex)
    _ = try ItemStoreDatabase.step(update, in: handle)
  }

  func removeRow(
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
    ItemStoreFailedCalls.delete(identifier: identifier, in: handle)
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
