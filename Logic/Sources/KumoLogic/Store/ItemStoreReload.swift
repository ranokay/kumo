import SQLite3

/// Node handles and live claims a reload must not write: an upload that has
/// finished without a call, or one the SDK is still resuming. Writing either
/// would hand Finder a content version before its call returns (ADR-0012).
public struct HiddenUploads: Sendable {
  public let unclaimed: UnclaimedUploadHandles
  public let isClaimed: @Sendable (MegaNode) -> Bool

  public init(
    unclaimed: UnclaimedUploadHandles,
    isClaimed: @escaping @Sendable (MegaNode) -> Bool
  ) {
    self.unclaimed = unclaimed
    self.isClaimed = isClaimed
  }

  public static let none = HiddenUploads(
    unclaimed: UnclaimedUploadHandles(finished: [], old: []),
    isClaimed: { _ in false }
  )

  public func hides(_ node: MegaNode) -> Bool {
    unclaimed.finished.contains(node.handle)
      || unclaimed.old.contains(node.handle)
      || isClaimed(node)
  }
}

/// The difference between the tree a full reload reports and the store,
/// expressed as the ordinary change batch that writes it. Rows that are still
/// in the tree keep their identifiers; a Version's old handle pairs with the
/// new one through the same code an `onNodesUpdate` batch uses (ADR-0003,
/// ADR-0004).
enum ItemStoreReload {
  static func changes(
    handle: OpaquePointer,
    root: MegaHandle,
    trashRoot: MegaHandle?,
    items: [MegaNode],
    hidden: HiddenUploads = .none
  ) throws -> [MegaNodeChange] {
    let stored = try storedItems(handle)
    var byHandle: [MegaHandle: StoredItem] = [:]
    var handlesByIdentifier: [ItemIdentifier: MegaHandle] = [:]
    for row in stored {
      byHandle[row.handle] = row
      handlesByIdentifier[row.identifier] = row.handle
    }

    let treeHandles = Set(items.map(\.handle))
    var changes = try removals(
      stored, treeHandles: treeHandles, root: root, trashRoot: trashRoot,
      handlesByIdentifier: handlesByIdentifier, hidden: hidden)
    changes += comparisons(
      items, root: root, trashRoot: trashRoot, byHandle: byHandle, hidden: hidden)
    return changes
  }

  // swiftlint:disable function_parameter_count
  /// A stored row the reloaded tree no longer holds leaves the store, unless an
  /// upload still owns its old handle or has finished without a call.
  private static func removals(
    _ stored: [StoredItem],
    treeHandles: Set<MegaHandle>,
    root: MegaHandle,
    trashRoot: MegaHandle?,
    handlesByIdentifier: [ItemIdentifier: MegaHandle],
    hidden: HiddenUploads
  ) throws -> [MegaNodeChange] {
    var changes: [MegaNodeChange] = []
    for row in stored where !treeHandles.contains(row.handle) {
      guard !hidden.unclaimed.old.contains(row.handle),
        !hidden.unclaimed.finished.contains(row.handle)
      else {
        continue
      }
      changes.append(
        MegaNodeChange(
          node: MegaNode(
            handle: row.handle,
            parent: try parentHandle(
              of: row,
              root: root,
              trashRoot: trashRoot,
              handlesByIdentifier: handlesByIdentifier
            ),
            name: row.name,
            kind: row.kind,
            size: row.size,
            creationDate: row.creationDate,
            modificationDate: row.modificationDate,
            fingerprint: row.fingerprint
          ),
          isRemoved: true
        )
      )
    }
    return changes
  }
  // swiftlint:enable function_parameter_count

  /// A node whose stored row differs from the reloaded tree, or has no row, is
  /// written as an ordinary change.
  private static func comparisons(
    _ items: [MegaNode],
    root: MegaHandle,
    trashRoot: MegaHandle?,
    byHandle: [MegaHandle: StoredItem],
    hidden: HiddenUploads
  ) -> [MegaNodeChange] {
    var changes: [MegaNodeChange] = []
    for node in items where node.handle != root && !hidden.hides(node) {
      guard let existing = byHandle[node.handle] else {
        changes.append(MegaNodeChange(node: node, isRemoved: false))
        continue
      }
      var parentIsUnknown = false
      let inTrash = node.parent != nil && node.parent == trashRoot
      let parent: ItemIdentifier? =
        inTrash
        ? nil
        : node.parent.flatMap { parentHandle in
          guard parentHandle != root else { return nil }
          guard let identifier = byHandle[parentHandle]?.identifier else {
            parentIsUnknown = true
            return nil
          }
          return identifier
        }
      if parentIsUnknown
        || !ItemStoreChangeApplication.matches(
          node,
          parent: parent,
          inTrash: inTrash,
          existing: existing
        )
      {
        changes.append(MegaNodeChange(node: node, isRemoved: false))
      }
    }
    return changes
  }

  /// A stored row names its parent as an identifier. A top-level row's parent is
  /// the Cloud Drive root, or the Rubbish Bin root for a trashed one, and
  /// neither is a row.
  private static func parentHandle(
    of row: StoredItem,
    root: MegaHandle,
    trashRoot: MegaHandle?,
    handlesByIdentifier: [ItemIdentifier: MegaHandle]
  ) throws -> MegaHandle {
    if row.inTrash, let trashRoot {
      return trashRoot
    }
    guard let parent = row.parent else { return root }
    guard let handle = handlesByIdentifier[parent] else {
      throw ItemStoreError.invalidTree(root)
    }
    return handle
  }

  private static func storedItems(_ handle: OpaquePointer) throws -> [StoredItem] {
    let statement = try ItemStoreDatabase.prepare(
      handle, "SELECT \(ItemStoreColumns.names) FROM items")
    defer { sqlite3_finalize(statement) }
    var items: [StoredItem] = []
    while try ItemStoreDatabase.step(statement, in: handle) {
      items.append(try ItemStoreColumns.item(from: statement))
    }
    return items
  }
}
