import SQLite3

/// The difference between the tree a full reload reports and the store,
/// expressed as the ordinary change batch that writes it. Rows that are still
/// in the tree keep their identifiers; a Version's old handle pairs with the
/// new one through the same code an `onNodesUpdate` batch uses (ADR-0003,
/// ADR-0004).
enum ItemStoreReload {
  static func changes(
    handle: OpaquePointer,
    root: MegaHandle,
    items: [MegaNode]
  ) throws -> [MegaNodeChange] {
    let stored = try storedItems(handle)
    var byHandle: [MegaHandle: StoredItem] = [:]
    var handlesByIdentifier: [ItemIdentifier: MegaHandle] = [:]
    for row in stored {
      byHandle[row.handle] = row
      handlesByIdentifier[row.identifier] = row.handle
    }

    let treeHandles = Set(items.map(\.handle))
    var changes: [MegaNodeChange] = []
    for row in stored where !treeHandles.contains(row.handle) {
      changes.append(
        MegaNodeChange(
          node: MegaNode(
            handle: row.handle,
            parent: try parentHandle(
              of: row, root: root, handlesByIdentifier: handlesByIdentifier),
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

    for node in items where node.handle != root {
      guard let existing = byHandle[node.handle] else {
        changes.append(MegaNodeChange(node: node, isRemoved: false))
        continue
      }
      var parentIsUnknown = false
      let parent: ItemIdentifier? = node.parent.flatMap { parentHandle in
        guard parentHandle != root else { return nil }
        guard let identifier = byHandle[parentHandle]?.identifier else {
          parentIsUnknown = true
          return nil
        }
        return identifier
      }
      if parentIsUnknown
        || !ItemStoreChangeApplication.matches(node, parent: parent, existing: existing)
      {
        changes.append(MegaNodeChange(node: node, isRemoved: false))
      }
    }
    return changes
  }

  /// A stored row stores its parent as an identifier. A top-level row's parent
  /// is the Cloud Drive root, which no row holds.
  private static func parentHandle(
    of row: StoredItem,
    root: MegaHandle,
    handlesByIdentifier: [ItemIdentifier: MegaHandle]
  ) throws -> MegaHandle {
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
