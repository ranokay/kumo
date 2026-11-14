import Foundation

/// Re-creates a folder MEGA or the user deleted, from the path its tombstone
/// remembers, so a create or a move into it keeps the identifier Finder holds
/// (ADR-0005). The tombstone is the only place the folder's name survives once
/// its row is gone, because `createItem` names only the new item.
enum AccountRemovedItems {
  /// The folder's row, restoring it and every missing ancestor when the store
  /// still remembers where they lived. nil when nothing remembers the folder.
  /// A folder MEGA already has under the same parent is adopted rather than
  /// created twice.
  static func restoreFolder(
    _ identifier: ItemIdentifier,
    storeURL: URL,
    mega: any MegaProtocol,
    now: Date
  ) async throws -> StoredItem? {
    let reader = ItemStoreReader(url: storeURL)
    if let row = try reader.item(identifier) {
      return row.kind == .folder ? row : nil
    }
    guard let removed = try reader.removedItem(identifier), removed.kind == .folder else {
      return nil
    }
    let parentHandle: MegaHandle
    let parent: ItemIdentifier?
    if let removedParent = removed.parent {
      guard
        let restored = try await restoreFolder(
          removedParent, storeURL: storeURL, mega: mega, now: now)
      else {
        return nil
      }
      parentHandle = restored.handle
      parent = restored.identifier
    } else {
      guard let root = try reader.rootHandle() else { return nil }
      parentHandle = root
      parent = nil
    }
    let node = try await folderNode(
      named: removed.name, in: parentHandle, mega: mega)
    // A row the change feed already wrote for this folder is the folder: use
    // it rather than write a second row for the same handle, which Finder
    // would show as two folders (ADR-0005, CONF-7).
    if let claimed = try ItemStoreReader(url: storeURL).item(handle: node.handle),
      claimed.kind == .folder
    {
      return claimed
    }
    let row = try ItemStoreWriter(url: storeURL).commitUpload(
      identifier: identifier,
      node: node,
      parent: parent,
      // A restored folder is not an upload of the item's content, so it never
      // counts as one of Kumo's own Versions (ADR-0005).
      commit: .init(own: false),
      now: now
    )
    return row
  }

  /// The folder another restore or a second writer already made under the
  /// parent, so a create cannot make a duplicate beside it.
  private static func existingFolder(
    named name: String,
    in parent: MegaHandle,
    mega: any MegaProtocol
  ) async throws -> MegaNode? {
    let children = try await mega.children(of: parent)
    return children.first { $0.kind == .folder && $0.name == name }
  }

  /// The folder at that path, adopting one MEGA already has before creating a
  /// new one.
  private static func folderNode(
    named name: String,
    in parent: MegaHandle,
    mega: any MegaProtocol
  ) async throws -> MegaNode {
    if let existing = try await existingFolder(named: name, in: parent, mega: mega) {
      return existing
    }
    do {
      return try await mega.createFolder(named: name, in: parent)
    } catch MegaError.alreadyExists {
      guard
        let existing = try await existingFolder(named: name, in: parent, mega: mega)
      else {
        throw MegaError.alreadyExists(name)
      }
      return existing
    }
  }
}
