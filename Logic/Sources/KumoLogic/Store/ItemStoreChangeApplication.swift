import Foundation
import SQLite3

/// One batch's writes, resolved before any row changes. It reads only the rows
/// the batch names, their parents and the descendants it tombstones, through
/// the handle and parent indexes. MEGA's SDK thread waits for this work, so it
/// must never scan the whole store (ADR-0004).
final class ItemStoreChangeApplication {
  let handle: OpaquePointer
  let root: MegaHandle
  /// The Rubbish Bin root, when the store knows it. A node whose parent is this
  /// handle is a direct child of the Trash.
  let trashRoot: MegaHandle?
  let now: Date
  /// The rows the batch names, plus the identifiers minted for its new nodes.
  var changed: [MegaHandle: RowIdentity] = [:]
  /// Rows outside the batch that a parent lookup touched, cached per batch.
  private var parents: [MegaHandle: RowIdentity?] = [:]
  /// Folders accepted in this batch, so a child can follow a new parent.
  private var acceptedFolders: Set<MegaHandle> = []
  /// Handles with a live row before the batch, plus the new halves of a
  /// Version that adopted one.
  var existingHandles: Set<MegaHandle> = []
  /// An old Version's handle, which never becomes a row of its own.
  var retired: Set<MegaHandle> = []
  private let rowLookup: OpaquePointer

  init(handle: OpaquePointer, root: MegaHandle, trashRoot: MegaHandle? = nil, now: Date)
    throws
  {
    self.handle = handle
    self.root = root
    self.trashRoot = trashRoot
    self.now = now
    self.rowLookup = try ItemStoreDatabase.prepare(
      handle, "SELECT identifier, kind FROM items WHERE handle = ?")
  }

  deinit {
    sqlite3_finalize(rowLookup)
  }

  func apply(_ changes: [MegaNodeChange]) throws -> UInt64? {
    let hidden = try ItemStoreUnclaimedUploads.handles(in: handle)
    let staging = try ItemStoreDatabase.metadata(handle, key: "staging_handle")
      .flatMap(MegaHandle.init(hex:))
    let staged = try ItemStoreStagedEdits.handles(in: handle)
    let pendingCloud = try ItemStoreStagedEdits.pending(in: handle)
    let cloudHold = PendingCloudHold(
      handles: Set(pendingCloud.map(\.cloudHandle)),
      versions: pendingCloud.map {
        PendingCloudHold.PendingCloudName(parent: $0.cloudParent, name: $0.cloudName)
      })
    let building = try ItemStorePackageCopies.handles(in: handle)
    let visible = changes.filter { change in
      // A cloud version waiting for its copy's rename never becomes a row yet.
      if cloudHold.holds(change.node) { return false }
      // A package resolution writes its own rows for the nodes it builds.
      if building.contains(change.node.handle) { return false }
      guard
        !hidden.finished.contains(change.node.handle),
        !hidden.old.contains(change.node.handle)
      else {
        return false
      }
      // The staging folder is Kumo's own scratch space: it and everything the
      // app put in it never become items (ADR-0012, UPLOAD-19).
      guard let staging else { return !staged.contains(change.node.handle) }
      guard change.node.handle != staging, change.node.parent != staging else { return false }
      // A recreated staging folder's creation change can arrive before the
      // store records its new handle, so its reserved name keeps it out too.
      if change.node.kind == .folder, AccountStaging.isFolderName(change.node.name),
        change.node.parent == root
      {
        return false
      }
      return !staged.contains(change.node.handle)
    }
    let (order, final) = Self.collapse(visible)
    guard !order.isEmpty else {
      _ = try ItemStoreTombstones.prune(handle, now: now)
      return nil
    }

    changed = try loadChangedRows(order)
    existingHandles = Set(changed.keys)
    retired = []
    acceptedFolders = [root]
    if let trashRoot {
      acceptedFolders.insert(trashRoot)
    }
    let acceptedOrder = try acceptedLiveHandles(order, final: final)
    let accepted = Set(acceptedOrder)
    pairVersions(order, final: final, accepted: accepted)
    try mintIdentifiers(acceptedOrder, final: final)
    let operations = try plan(order, final: final, accepted: accepted)
    _ = try ItemStoreTombstones.prune(handle, now: now)
    guard !operations.isEmpty else { return nil }

    var sequence = try currentSequence()
    for operation in operations {
      sequence += 1
      try perform(operation, sequence: sequence)
    }
    try ItemStoreDatabase.setMetadata(handle, key: "sequence", value: String(sequence))
    return sequence
  }

  private func loadChangedRows(_ order: [MegaHandle]) throws -> [MegaHandle: RowIdentity] {
    var rows: [MegaHandle: RowIdentity] = [:]
    for nodeHandle in order where nodeHandle != root {
      if let identity = try queryIdentity(nodeHandle) {
        rows[nodeHandle] = identity
      }
    }
    return rows
  }

  /// A live node belongs to the Drive when its parent is the Cloud Drive root,
  /// the Rubbish Bin root, or a folder the store already knows, or a folder
  /// accepted earlier in this same batch. A changed folder that this batch
  /// moves outside the Drive or removes cannot parent anything, even though a
  /// row for it still exists. A nil parent is another root the Drive does not
  /// sync (the Vault, a share's top folder), never a top-level Drive item.
  ///
  /// The result is in acceptance order, so a new parent is minted before its
  /// children. A node whose parent is a file is an older Version and is never
  /// accepted (ADR-0003).
  private func acceptedLiveHandles(
    _ order: [MegaHandle],
    final: [MegaHandle: MegaNodeChange]
  ) throws -> [MegaHandle] {
    let pending = order.filter { nodeHandle in
      guard let change = final[nodeHandle] else { return false }
      return !change.isRemoved && nodeHandle != root
    }
    var accepted: Set<MegaHandle> = []
    var acceptedOrder: [MegaHandle] = []
    var progressed = true
    while progressed {
      progressed = false
      for nodeHandle in pending where !accepted.contains(nodeHandle) {
        guard let change = final[nodeHandle], let parent = change.node.parent else {
          continue
        }
        guard try isKnownFolder(parent, final: final) else { continue }
        accepted.insert(nodeHandle)
        acceptedOrder.append(nodeHandle)
        if change.node.kind == .folder {
          acceptedFolders.insert(nodeHandle)
        }
        progressed = true
      }
    }
    return acceptedOrder
  }

  private func isKnownFolder(
    _ nodeHandle: MegaHandle,
    final: [MegaHandle: MegaNodeChange]
  ) throws -> Bool {
    if nodeHandle == root || nodeHandle == trashRoot || acceptedFolders.contains(nodeHandle) {
      return true
    }
    if final[nodeHandle] != nil {
      // A changed folder that is not accepted yet cannot parent a node.
      return false
    }
    return try knownIdentity(nodeHandle)?.kind == .folder
  }

  struct PlanContext {
    let accepted: Set<MegaHandle>
    let keep: Set<ItemIdentifier>
  }

  private func plan(
    _ order: [MegaHandle],
    final: [MegaHandle: MegaNodeChange],
    accepted: Set<MegaHandle>
  ) throws -> [Operation] {
    let context = PlanContext(
      accepted: accepted,
      keep: Set(accepted.compactMap { changed[$0]?.identifier })
    )
    var tombstoned: Set<ItemIdentifier> = []
    var operations: [Operation] = []
    for nodeHandle in order {
      guard nodeHandle != root, !retired.contains(nodeHandle), let change = final[nodeHandle]
      else { continue }
      try appendPlan(
        for: change,
        handle: nodeHandle,
        context: context,
        tombstoned: &tombstoned,
        operations: &operations
      )
    }
    return operations
  }

  private func appendPlan(
    for change: MegaNodeChange,
    handle nodeHandle: MegaHandle,
    context: PlanContext,
    tombstoned: inout Set<ItemIdentifier>,
    operations: inout [Operation]
  ) throws {
    if change.isRemoved || !context.accepted.contains(nodeHandle) {
      guard let identity = changed[nodeHandle] else { return }
      if try mergeVersionHalf(identity: identity, operations: &operations) {
        return
      }
      try appendDeletions(
        of: identity.identifier,
        keep: context.keep,
        tombstoned: &tombstoned,
        operations: &operations
      )
      return
    }

    let stored = try storedParent(change.node.parent)
    if existingHandles.contains(nodeHandle),
      let identity = changed[nodeHandle]
    {
      let existing = try loadItem(identity.identifier)
      if !Self.matches(
        change.node,
        parent: stored.identifier,
        inTrash: stored.inTrash,
        existing: existing
      ) {
        operations.append(
          .update(
            node: change.node,
            parent: stored.identifier,
            inTrash: stored.inTrash,
            identifier: identity.identifier))
      }
      return
    }
    guard let identity = changed[nodeHandle] else { return }
    operations.append(
      .insert(
        node: change.node,
        parent: stored.identifier,
        inTrash: stored.inTrash,
        identifier: identity.identifier))
  }

  /// Tombstones a row and every descendant still in the store. A descendant
  /// that is itself accepted live in this batch stays put.
  private func appendDeletions(
    of identifier: ItemIdentifier,
    keep: Set<ItemIdentifier>,
    tombstoned: inout Set<ItemIdentifier>,
    operations: inout [Operation]
  ) throws {
    var pending = [identifier]
    while let next = pending.popLast() {
      guard !keep.contains(next), tombstoned.insert(next).inserted else { continue }
      operations.append(.delete(identifier: next, recordsHalf: true))
      pending.append(contentsOf: try childIdentifiers(of: next))
    }
  }

  private func queryIdentity(_ nodeHandle: MegaHandle) throws -> RowIdentity? {
    ItemStoreDatabase.bind(rowLookup, 1, nodeHandle.hex)
    defer {
      sqlite3_reset(rowLookup)
      sqlite3_clear_bindings(rowLookup)
    }
    guard try ItemStoreDatabase.step(rowLookup, in: handle) else { return nil }
    guard
      let identifierText = ItemStoreDatabase.text(rowLookup, 0),
      let identifier = ItemIdentifier(hex: identifierText),
      let kindText = ItemStoreDatabase.text(rowLookup, 1)
    else {
      throw ItemStoreError.corruptedRow("a row for handle \(nodeHandle.hex) is corrupt")
    }
    return RowIdentity(
      identifier: identifier,
      kind: kindText == "folder" ? .folder : .file
    )
  }

  /// A row that is not in this batch, cached so a repeated parent lookup costs
  /// nothing. The batch's own rows come from `changed`.
  private func knownIdentity(_ nodeHandle: MegaHandle) throws -> RowIdentity? {
    if let identity = changed[nodeHandle] {
      return identity
    }
    if let cached = parents[nodeHandle] {
      return cached
    }
    let identity = try queryIdentity(nodeHandle)
    parents[nodeHandle] = identity
    return identity
  }

  /// resolves the MEGA parent handle to a stored parent and whether MEGA keeps
  /// the row in the Rubbish Bin.
  private func storedParent(_ parent: MegaHandle?) throws -> StoredParent {
    guard let parent else {
      throw ItemStoreError.invalidTree(root)
    }
    if parent == root {
      return StoredParent(identifier: nil, inTrash: false)
    }
    if parent == trashRoot {
      return StoredParent(identifier: nil, inTrash: true)
    }
    guard let identity = try knownIdentity(parent) else {
      throw ItemStoreError.invalidTree(parent)
    }
    return StoredParent(identifier: identity.identifier, inTrash: false)
  }
}

extension ItemStoreChangeApplication {
  private func mintIdentifiers(
    _ acceptedOrder: [MegaHandle],
    final: [MegaHandle: MegaNodeChange]
  ) throws {
    let mint = try ItemStoreDatabase.prepare(
      handle, "INSERT OR IGNORE INTO used_identifiers (identifier) VALUES (?)")
    defer { sqlite3_finalize(mint) }
    for nodeHandle in acceptedOrder where changed[nodeHandle] == nil {
      guard let change = final[nodeHandle] else { continue }
      if change.node.kind == .file {
        let parent = try storedParent(change.node.parent).identifier
        if let identifier = try ItemStoreVersionHalves.takeRemoval(
          parent: parent,
          name: change.node.name,
          now: now,
          in: handle
        ) {
          changed[nodeHandle] = RowIdentity(identifier: identifier, kind: .file)
          continue
        }
      }
      let identifier = try mintIdentifier(mint)
      changed[nodeHandle] = RowIdentity(identifier: identifier, kind: change.node.kind)
    }
  }
}

/// One row's identity in the store, as the batch's lookups report it.
struct RowIdentity {
  let identifier: ItemIdentifier
  let kind: MegaNodeKind
}

/// One batch's resolved write.
enum Operation {
  case insert(
    node: MegaNode, parent: ItemIdentifier?, inTrash: Bool, identifier: ItemIdentifier)
  case update(
    node: MegaNode, parent: ItemIdentifier?, inTrash: Bool, identifier: ItemIdentifier)
  /// Copies another row's stored values onto `identifier`. A split Version's
  /// temporary row hands its data to the original identifier this way.
  case updateStored(identifier: ItemIdentifier, source: StoredItem)
  /// `recordsHalf` is false for that temporary row, which is not a file leaving
  /// the Drive (ADR-0003).
  case delete(identifier: ItemIdentifier, recordsHalf: Bool)
}

/// A row's parent in the store, and whether MEGA keeps the row in the Rubbish
/// Bin. Only the bin's direct children carry `inTrash`; a descendant of a
/// trashed folder keeps its folder as its parent.
struct StoredParent {
  let identifier: ItemIdentifier?
  let inTrash: Bool
}
