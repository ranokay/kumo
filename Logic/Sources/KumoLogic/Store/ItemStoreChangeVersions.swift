import Foundation
import SQLite3

/// A new Version's old node and the row that stands for the item. One batch
/// names both nodes (ADR-0003); when MEGA splits the action packets, two
/// callbacks do, and `ItemStoreVersionHalves` carries the first half across.
extension ItemStoreChangeApplication {
  /// Pairs a new Version's nodes before the batch is planned, whichever order
  /// they arrived in. A batch pairs a live old node re-parented under the new
  /// file (versioning on) or a removed node with the same folder and name
  /// (versioning off). Above a file parent no node is ever an item.
  func pairVersions(
    _ order: [MegaHandle],
    final: [MegaHandle: MegaNodeChange],
    accepted: Set<MegaHandle>
  ) {
    var usedOld: Set<MegaHandle> = []
    for newHandle in order {
      guard accepted.contains(newHandle),
        let newChange = final[newHandle],
        !newChange.isRemoved,
        newChange.node.kind == .file,
        changed[newHandle] == nil
      else { continue }
      if let oldHandle = liveOldVersion(
        of: newChange.node, in: order, final: final, used: usedOld)
      {
        adopt(newHandle, from: oldHandle)
        usedOld.insert(oldHandle)
        continue
      }
      if let oldHandle = removedOldVersion(
        of: newChange.node, in: order, final: final, used: usedOld)
      {
        adopt(newHandle, from: oldHandle)
        usedOld.insert(oldHandle)
      }
    }
  }

  /// Versioning on: MEGA keeps the old node and re-parents it under the new
  /// file node, so the old node's parent is a file
  /// (`docs/research/mega-node-handles.md`).
  private func liveOldVersion(
    of new: MegaNode,
    in order: [MegaHandle],
    final: [MegaHandle: MegaNodeChange],
    used: Set<MegaHandle>
  ) -> MegaHandle? {
    order.first { nodeHandle in
      guard !used.contains(nodeHandle), changed[nodeHandle] != nil,
        let change = final[nodeHandle]
      else { return false }
      return !change.isRemoved
        && change.node.kind == .file
        && change.node.parent == new.handle
    }
  }

  /// Versioning off: the old node is removed and a file of the same name is
  /// added in the same folder, in one batch.
  private func removedOldVersion(
    of new: MegaNode,
    in order: [MegaHandle],
    final: [MegaHandle: MegaNodeChange],
    used: Set<MegaHandle>
  ) -> MegaHandle? {
    order.first { nodeHandle in
      guard !used.contains(nodeHandle), changed[nodeHandle] != nil,
        let change = final[nodeHandle]
      else { return false }
      return change.isRemoved
        && change.node.kind == .file
        && change.node.parent == new.parent
        && change.node.name == new.name
    }
  }

  private func adopt(_ newHandle: MegaHandle, from oldHandle: MegaHandle) {
    guard let identity = changed[oldHandle] else { return }
    changed[newHandle] = identity
    existingHandles.insert(newHandle)
    retired.insert(oldHandle)
  }

  /// Merges the temporary row a split Version added beside this one back into
  /// this row, which keeps its identifier. Returns false when there is no
  /// added half, so the caller tombstones the row as a plain removal.
  func mergeVersionHalf(
    identity: RowIdentity,
    operations: inout [Operation]
  ) throws -> Bool {
    guard let old = try? loadItem(identity.identifier),
      old.kind == .file,
      let replacement = try ItemStoreVersionHalves.replacement(
        for: identity.identifier, now: now, in: handle),
      let source = try? loadItem(replacement),
      source.kind == .file,
      source.parent == old.parent,
      source.name == old.name
    else {
      return false
    }
    operations.append(.delete(identifier: replacement, recordsHalf: false))
    operations.append(.updateStored(identifier: identity.identifier, source: source))
    try ItemStoreVersionHalves.delete(for: identity.identifier, in: handle)
    return true
  }
}

/// The half of a new Version that one callback left behind. There is at most
/// one row per old item: a removal (`replacement` nil), or a temporary row
/// added beside it (`replacement` names that row). A new file in the same
/// folder takes a removal half's identifier; a removal merges an added half
/// back into the old row (ADR-0003, ADR-0004).
enum ItemStoreVersionHalves {
  /// How long a half waits for its partner. MEGA delivers a Version's two
  /// nodes in one batch, or in two callbacks when the server splits the action
  /// packets. MEASURE-1 measured 40 uploads with no split and a worst gap of
  /// 0 s (`docs/research/mega-version-batches.md`). The window is twice the
  /// 1-second working-set delay, so a pair that straddles the callback
  /// boundary still merges, while an unrelated later file of the same name
  /// does not inherit the identifier.
  static let lifetime: TimeInterval = 2

  static func prune(now: Date, in handle: OpaquePointer) throws {
    let cutoff = ItemStoreWriter.seconds(now.addingTimeInterval(-lifetime))
    try ItemStoreDatabase.execute(
      handle, "DELETE FROM version_halves WHERE recorded_at < \(cutoff)")
  }

  /// A file row is about to leave the Drive. It keeps its identifier for a
  /// same-folder, same-name file that arrives within the window.
  static func recordRemoval(
    of item: StoredItem,
    now: Date,
    in handle: OpaquePointer
  ) throws {
    guard item.kind == .file else { return }
    try write(
      Half(identifier: item.identifier, parent: item.parent, name: item.name),
      replacement: nil,
      now: now,
      in: handle
    )
  }

  /// A temporary row is added beside `identifier`. If the old row is removed
  /// within the window, the merge gives it this row's content and keeps the
  /// old identifier.
  static func recordAddition(
    identifier: ItemIdentifier,
    parent: ItemIdentifier?,
    name: String,
    now: Date,
    in handle: OpaquePointer
  ) throws {
    guard
      let sibling = try liveSibling(
        parent: parent, name: name, excluding: identifier, in: handle)
    else {
      return
    }
    try write(
      Half(identifier: sibling, parent: parent, name: name),
      replacement: identifier,
      now: now,
      in: handle
    )
  }

  /// The identifier of a removed file in this folder with this name, when its
  /// half is still inside the window and no live row uses the identifier.
  static func takeRemoval(
    parent: ItemIdentifier?,
    name: String,
    now: Date,
    in handle: OpaquePointer
  ) throws -> ItemIdentifier? {
    let statement = try ItemStoreDatabase.prepare(
      handle,
      """
      SELECT identifier FROM version_halves
      WHERE replacement IS NULL AND parent_identifier IS ? AND name = ?
        AND recorded_at >= ?
        AND NOT EXISTS (SELECT 1 FROM items WHERE items.identifier = version_halves.identifier)
      ORDER BY recorded_at DESC LIMIT 1
      """
    )
    defer { sqlite3_finalize(statement) }
    bindParent(parent, to: statement, at: 1)
    ItemStoreDatabase.bind(statement, 2, name)
    ItemStoreDatabase.bind(statement, 3, cutoff(now))
    guard try ItemStoreDatabase.step(statement, in: handle) else { return nil }
    guard
      let text = ItemStoreDatabase.text(statement, 0),
      let identifier = ItemIdentifier(hex: text)
    else {
      throw ItemStoreError.corruptedRow("a version half has no identifier")
    }
    try delete(for: identifier, in: handle)
    return identifier
  }

  /// The temporary row an added half names, when it is still inside the
  /// window.
  static func replacement(
    for identifier: ItemIdentifier,
    now: Date,
    in handle: OpaquePointer
  ) throws -> ItemIdentifier? {
    let statement = try ItemStoreDatabase.prepare(
      handle,
      """
      SELECT replacement FROM version_halves
      WHERE identifier = ? AND replacement IS NOT NULL AND recorded_at >= ?
      """
    )
    defer { sqlite3_finalize(statement) }
    ItemStoreDatabase.bind(statement, 1, identifier.hex)
    ItemStoreDatabase.bind(statement, 2, cutoff(now))
    guard try ItemStoreDatabase.step(statement, in: handle),
      let text = ItemStoreDatabase.text(statement, 0)
    else {
      return nil
    }
    return ItemIdentifier(hex: text)
  }

  static func delete(for identifier: ItemIdentifier, in handle: OpaquePointer) throws {
    try ItemStoreDatabase.execute(
      handle,
      "DELETE FROM version_halves WHERE identifier = \(ItemStoreChangeApplication.quoted(identifier.hex))"
    )
  }

  private struct Half {
    let identifier: ItemIdentifier
    let parent: ItemIdentifier?
    let name: String
  }

  private static func write(
    _ half: Half,
    replacement: ItemIdentifier?,
    now: Date,
    in handle: OpaquePointer
  ) throws {
    let statement = try ItemStoreDatabase.prepare(
      handle,
      """
      INSERT INTO version_halves (identifier, parent_identifier, name, replacement, recorded_at)
      VALUES (?, ?, ?, ?, ?)
      ON CONFLICT(identifier) DO UPDATE SET
        parent_identifier = excluded.parent_identifier,
        name = excluded.name,
        replacement = excluded.replacement,
        recorded_at = excluded.recorded_at
      """
    )
    defer { sqlite3_finalize(statement) }
    ItemStoreDatabase.bind(statement, 1, half.identifier.hex)
    bindParent(half.parent, to: statement, at: 2)
    ItemStoreDatabase.bind(statement, 3, half.name)
    if let replacement {
      ItemStoreDatabase.bind(statement, 4, replacement.hex)
    } else {
      ItemStoreDatabase.bindNull(statement, 4)
    }
    ItemStoreDatabase.bind(statement, 5, ItemStoreWriter.seconds(now))
    _ = try ItemStoreDatabase.step(statement, in: handle)
  }

  private static func liveSibling(
    parent: ItemIdentifier?,
    name: String,
    excluding identifier: ItemIdentifier,
    in handle: OpaquePointer
  ) throws -> ItemIdentifier? {
    let statement = try ItemStoreDatabase.prepare(
      handle,
      """
      SELECT identifier FROM items
      WHERE parent_identifier IS ? AND name = ? AND kind = 'file' AND identifier != ?
      LIMIT 1
      """
    )
    defer { sqlite3_finalize(statement) }
    bindParent(parent, to: statement, at: 1)
    ItemStoreDatabase.bind(statement, 2, name)
    ItemStoreDatabase.bind(statement, 3, identifier.hex)
    guard try ItemStoreDatabase.step(statement, in: handle),
      let text = ItemStoreDatabase.text(statement, 0)
    else {
      return nil
    }
    return ItemIdentifier(hex: text)
  }

  private static func bindParent(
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

  private static func cutoff(_ now: Date) -> Int64 {
    ItemStoreWriter.seconds(now.addingTimeInterval(-lifetime))
  }
}
