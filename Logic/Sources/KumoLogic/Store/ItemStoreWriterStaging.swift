import Foundation
import SQLite3

/// The staging folder and the Conflicted-copy mark at the store's edge: the
/// full fetch skips Kumo's scratch space and keeps the mark on the node.
extension ItemStoreWriter {
  /// The nodes of a fetch outside the staging folder and its descendants. The
  /// staging folder is Kumo's own scratch space, so nothing under it is an item
  /// of the Drive (ADR-0012).
  public static func tree(
    _ items: [MegaNode],
    excluding staging: MegaHandle?,
    pendingCloud: PendingCloudHold = .none,
    building: Set<MegaHandle> = []
  ) -> [MegaNode] {
    var items = pendingCloud.isEmpty ? items : items.filter { !pendingCloud.holds($0) }
    if !building.isEmpty {
      // A package resolution's nodes get their rows from the resolution, so no
      // fetch or reload publishes one before them (ADR-0005, CONF-9).
      items = items.filter { !building.contains($0.handle) }
    }
    guard let staging else { return items }
    var hidden: Set<MegaHandle> = [staging]
    var changed = true
    while changed {
      changed = false
      for item in items where !hidden.contains(item.handle) {
        if let parent = item.parent, hidden.contains(parent) {
          hidden.insert(item.handle)
          changed = true
        }
      }
    }
    return items.filter { !hidden.contains($0.handle) }
  }

  /// The handles whose rows carry the Conflicted-copy mark.
  static func conflictedHandles(_ handle: OpaquePointer) throws -> Set<MegaHandle> {
    let select = try ItemStoreDatabase.prepare(
      handle, "SELECT handle FROM items WHERE conflicted_copy = 1")
    defer { sqlite3_finalize(select) }
    var handles: Set<MegaHandle> = []
    while try ItemStoreDatabase.step(select, in: handle) {
      if let text = ItemStoreDatabase.text(select, 0), let value = MegaHandle(hex: text) {
        handles.insert(value)
      }
    }
    return handles
  }

  /// The same mark on the rebuilt row with the same node.
  static func restoreConflictedHandles(
    _ handles: Set<MegaHandle>,
    _ handle: OpaquePointer
  ) throws {
    guard !handles.isEmpty else { return }
    let update = try ItemStoreDatabase.prepare(
      handle, "UPDATE items SET conflicted_copy = 1 WHERE handle = ?")
    defer { sqlite3_finalize(update) }
    for nodeHandle in handles {
      ItemStoreDatabase.bind(update, 1, nodeHandle.hex)
      _ = try ItemStoreDatabase.step(update, in: handle)
      sqlite3_reset(update)
      sqlite3_clear_bindings(update)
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
    staging: MegaHandle? = nil,
    pendingCloud: PendingCloudHold = .none,
    building: Set<MegaHandle> = [],
    now: Date,
    hidden: HiddenUploads = .none
  ) throws -> UInt64? {
    let items = Self.tree(
      items, excluding: staging, pendingCloud: pendingCloud, building: building)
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

  func createMetadataIfNeeded(_ handle: OpaquePointer) throws {
    if try ItemStoreDatabase.metadata(handle, key: "epoch") == nil {
      try ItemStoreDatabase.setMetadata(handle, key: "epoch", value: Minter.epoch())
    }
    if try ItemStoreDatabase.metadata(handle, key: "sequence") == nil {
      try ItemStoreDatabase.setMetadata(handle, key: "sequence", value: "0")
    }
    if try ItemStoreDatabase.metadata(handle, key: "tombstone_floor") == nil {
      try ItemStoreDatabase.setMetadata(handle, key: "tombstone_floor", value: "0")
    }
    if try ItemStoreDatabase.metadata(handle, key: "staging_handle") == nil {
      try ItemStoreDatabase.setMetadata(handle, key: "staging_handle", value: "")
    }
  }

  /// The Kumo staging folder's MEGA handle, once sign-in or resume found it.
  public func setStagingHandle(_ value: MegaHandle?) throws {
    try inTransaction { handle in
      try ItemStoreDatabase.setMetadata(
        handle, key: "staging_handle", value: value?.hex ?? "")
    }
  }

  func rootHandle(_ handle: OpaquePointer) throws -> MegaHandle {
    guard let root = try metadataHandle("root_handle", in: handle) else {
      throw ItemStoreError.notInitialized(url.path)
    }
    return root
  }

  func metadataHandle(_ key: String, in handle: OpaquePointer) throws -> MegaHandle? {
    guard let text = try ItemStoreDatabase.metadata(handle, key: key),
      let raw = UInt64(text, radix: 16)
    else {
      return nil
    }
    return MegaHandle(raw)
  }

}

private enum Minter {
  static func epoch() -> String {
    String(format: "%016llx", UInt64.random(in: 1...UInt64.max))
  }
}
