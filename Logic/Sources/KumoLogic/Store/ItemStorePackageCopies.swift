import SQLite3

/// One node a package's Conflicted copy is being built from, and how far below
/// the copy's root it sits. The resolution records each node as MEGA answers,
/// so a retry deletes exactly the nodes it made and nothing else, and the store
/// keeps them out of Finder until the rows are written (ADR-0005, CONF-9).
public struct PackageCopyNode: Sendable, Equatable {
  public let handle: MegaHandle
  public let depth: Int

  public init(handle: MegaHandle, depth: Int) {
    self.handle = handle
    self.depth = depth
  }
}

/// One row a package's Conflicted copy takes: the Mac's identifier keeps its
/// place and takes the node the resolution built for it (ADR-0005, CONF-9).
public struct PackageCopyRow: Sendable, Equatable {
  public let identifier: ItemIdentifier
  public let node: MegaNode
  public let parent: ItemIdentifier?
  /// Set on the package itself, the item that kept the Mac's edit.
  public let conflictedCopy: Bool
  /// Set when the node holds the file's bytes unchanged, so Finder keeps the
  /// content version it already has instead of downloading the file again.
  public let keepsContentVersion: Bool

  public init(
    identifier: ItemIdentifier,
    node: MegaNode,
    parent: ItemIdentifier?,
    conflictedCopy: Bool = false,
    keepsContentVersion: Bool = false
  ) {
    self.identifier = identifier
    self.node = node
    self.parent = parent
    self.conflictedCopy = conflictedCopy
    self.keepsContentVersion = keepsContentVersion
  }
}

/// The `package_copy_nodes` table: the nodes a package resolution is building.
/// Only the app writes it.
enum ItemStorePackageCopies {
  static func record(
    identifier: ItemIdentifier,
    node: PackageCopyNode,
    in handle: OpaquePointer
  ) throws {
    let insert = try ItemStoreDatabase.prepare(
      handle,
      """
      INSERT INTO package_copy_nodes (identifier, handle, depth) VALUES (?, ?, ?)
      ON CONFLICT(identifier, handle) DO UPDATE SET depth = excluded.depth
      """
    )
    defer { sqlite3_finalize(insert) }
    ItemStoreDatabase.bind(insert, 1, identifier.hex)
    ItemStoreDatabase.bind(insert, 2, node.handle.hex)
    ItemStoreDatabase.bind(insert, 3, Int64(node.depth))
    _ = try ItemStoreDatabase.step(insert, in: handle)
  }

  static func nodes(
    identifier: ItemIdentifier,
    in handle: OpaquePointer
  ) throws -> [PackageCopyNode] {
    let select = try ItemStoreDatabase.prepare(
      handle,
      "SELECT handle, depth FROM package_copy_nodes WHERE identifier = ? ORDER BY depth DESC")
    defer { sqlite3_finalize(select) }
    ItemStoreDatabase.bind(select, 1, identifier.hex)
    var nodes: [PackageCopyNode] = []
    while try ItemStoreDatabase.step(select, in: handle) {
      guard let text = ItemStoreDatabase.text(select, 0),
        let nodeHandle = MegaHandle(hex: text)
      else {
        throw ItemStoreError.corruptedRow("a package copy node is corrupt")
      }
      nodes.append(
        PackageCopyNode(
          handle: nodeHandle, depth: Int(ItemStoreDatabase.int64(select, 1))))
    }
    return nodes
  }

  /// Every node a resolution is building, for the change feed and the reloads
  /// that must not publish one before its row.
  static func handles(in handle: OpaquePointer) throws -> Set<MegaHandle> {
    let select = try ItemStoreDatabase.prepare(
      handle, "SELECT handle FROM package_copy_nodes")
    defer { sqlite3_finalize(select) }
    var handles: Set<MegaHandle> = []
    while try ItemStoreDatabase.step(select, in: handle) {
      if let text = ItemStoreDatabase.text(select, 0), let value = MegaHandle(hex: text) {
        handles.insert(value)
      }
    }
    return handles
  }

  static func delete(identifier: ItemIdentifier, in handle: OpaquePointer) throws {
    let delete = try ItemStoreDatabase.prepare(
      handle, "DELETE FROM package_copy_nodes WHERE identifier = ?")
    defer { sqlite3_finalize(delete) }
    ItemStoreDatabase.bind(delete, 1, identifier.hex)
    _ = try ItemStoreDatabase.step(delete, in: handle)
  }
}

extension ItemStoreReader {
  /// The nodes a package resolution recorded, deepest first, so a retry deletes
  /// each one before the folder that holds it.
  public func packageCopyNodes(identifier: ItemIdentifier) throws -> [PackageCopyNode] {
    let handle = try open()
    defer { ItemStoreDatabase.close(handle) }
    return try ItemStorePackageCopies.nodes(identifier: identifier, in: handle)
  }

  /// Every node a running package resolution is building.
  public func packageCopyHandles() throws -> Set<MegaHandle> {
    let handle = try open()
    defer { ItemStoreDatabase.close(handle) }
    return try ItemStorePackageCopies.handles(in: handle)
  }
}

extension ItemStoreWriter {
  /// Records one node a package resolution made, before its row exists.
  public func recordPackageCopy(
    identifier: ItemIdentifier,
    node: PackageCopyNode
  ) throws {
    try inTransaction { handle in
      try ItemStorePackageCopies.record(identifier: identifier, node: node, in: handle)
    }
  }

  /// Forgets the recorded nodes, once the rows are written or a retry deleted
  /// them.
  public func clearPackageCopy(identifier: ItemIdentifier) throws {
    try inTransaction { handle in
      try ItemStorePackageCopies.delete(identifier: identifier, in: handle)
    }
  }
}
