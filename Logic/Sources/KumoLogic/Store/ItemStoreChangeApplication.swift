import Foundation
import SQLite3

/// One batch's writes, resolved before any row changes.
struct ItemStoreChangeApplication {
  struct RowIdentity {
    let identifier: ItemIdentifier
    let kind: MegaNodeKind
  }

  enum Operation {
    case insert(node: MegaNode, parent: ItemIdentifier?, identifier: ItemIdentifier)
    case update(
      node: MegaNode, parent: ItemIdentifier?, identifier: ItemIdentifier)
    case delete(identifier: ItemIdentifier)
  }

  let handle: OpaquePointer
  let root: MegaHandle
  let now: Date

  func apply(_ changes: [MegaNodeChange]) throws -> UInt64? {
    let (order, final) = Self.collapse(changes)
    guard !order.isEmpty else {
      _ = try ItemStoreTombstones.prune(handle, now: now)
      return nil
    }

    var identities = try loadIdentities()
    let existingHandles = Set(identities.keys)
    let accepted = acceptedLiveHandles(order, final: final, identities: identities)
    try mintIdentifiers(
      accepted, order: order, final: final, identities: &identities)
    let operations = try plan(
      order,
      final: final,
      accepted: accepted,
      existingHandles: existingHandles,
      identities: identities
    )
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

  /// One final intent per handle; the last report in the batch wins, and a
  /// replayed batch collapses to the same intents.
  static func collapse(
    _ changes: [MegaNodeChange]
  ) -> (order: [MegaHandle], final: [MegaHandle: MegaNodeChange]) {
    var order: [MegaHandle] = []
    var final: [MegaHandle: MegaNodeChange] = [:]
    for change in changes {
      let nodeHandle = change.node.handle
      if final[nodeHandle] == nil {
        order.append(nodeHandle)
      }
      final[nodeHandle] = change
    }
    return (order, final)
  }

  /// A live node belongs to the Drive when its parent is the Cloud Drive root
  /// or a folder the store already knows, or a folder accepted earlier in this
  /// same batch. A nil parent is another root (Rubbish Bin, Vault, a share's
  /// top folder), never a top-level Drive item. A folder restored from outside
  /// brings no subtree until the Rubbish Bin is in the store (#65).
  func acceptedLiveHandles(
    _ order: [MegaHandle],
    final: [MegaHandle: MegaNodeChange],
    identities: [MegaHandle: RowIdentity]
  ) -> Set<MegaHandle> {
    var folders: Set<MegaHandle> = [root]
    for (nodeHandle, identity) in identities where identity.kind == .folder {
      // A folder the batch removes is not a parent a live child may stay in.
      if final[nodeHandle]?.isRemoved == true {
        continue
      }
      folders.insert(nodeHandle)
    }

    var accepted: Set<MegaHandle> = []
    let pending = order.filter { handle in
      guard let change = final[handle] else { return false }
      return !change.isRemoved && handle != root
    }
    var progressed = true
    while progressed {
      progressed = false
      for nodeHandle in pending where !accepted.contains(nodeHandle) {
        guard let change = final[nodeHandle] else { continue }
        guard let parent = change.node.parent, parent == root || folders.contains(parent)
        else { continue }
        accepted.insert(nodeHandle)
        if change.node.kind == .folder {
          folders.insert(nodeHandle)
        }
        progressed = true
      }
    }
    return accepted
  }

  func mintIdentifiers(
    _ accepted: Set<MegaHandle>,
    order: [MegaHandle],
    final: [MegaHandle: MegaNodeChange],
    identities: inout [MegaHandle: RowIdentity]
  ) throws {
    let mint = try ItemStoreDatabase.prepare(
      handle, "INSERT OR IGNORE INTO used_identifiers (identifier) VALUES (?)")
    defer { sqlite3_finalize(mint) }
    for nodeHandle in order where accepted.contains(nodeHandle) {
      guard identities[nodeHandle] == nil, let change = final[nodeHandle] else { continue }
      let identifier = try mintIdentifier(mint)
      identities[nodeHandle] = RowIdentity(identifier: identifier, kind: change.node.kind)
    }
  }

  struct PlanContext {
    let accepted: Set<MegaHandle>
    let existingHandles: Set<MegaHandle>
    let identities: [MegaHandle: RowIdentity]
    let keep: Set<ItemIdentifier>
  }

  func plan(
    _ order: [MegaHandle],
    final: [MegaHandle: MegaNodeChange],
    accepted: Set<MegaHandle>,
    existingHandles: Set<MegaHandle>,
    identities: [MegaHandle: RowIdentity]
  ) throws -> [Operation] {
    let context = PlanContext(
      accepted: accepted,
      existingHandles: existingHandles,
      identities: identities,
      keep: Set(accepted.compactMap { identities[$0]?.identifier })
    )
    var tombstoned: Set<ItemIdentifier> = []
    var operations: [Operation] = []
    for nodeHandle in order {
      guard nodeHandle != root, let change = final[nodeHandle] else { continue }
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

  func appendPlan(
    for change: MegaNodeChange,
    handle nodeHandle: MegaHandle,
    context: PlanContext,
    tombstoned: inout Set<ItemIdentifier>,
    operations: inout [Operation]
  ) throws {
    if change.isRemoved || !context.accepted.contains(nodeHandle) {
      guard let identity = context.identities[nodeHandle] else { return }
      try appendDeletions(
        of: identity.identifier,
        keep: context.keep,
        tombstoned: &tombstoned,
        operations: &operations
      )
      return
    }

    let parent = try parentIdentifier(change.node.parent, identities: context.identities)
    if context.existingHandles.contains(nodeHandle),
      let identity = context.identities[nodeHandle]
    {
      let existing = try loadItem(identity.identifier)
      if !Self.matches(change.node, parent: parent, existing: existing) {
        operations.append(
          .update(node: change.node, parent: parent, identifier: identity.identifier))
      }
      return
    }
    guard let identity = context.identities[nodeHandle] else { return }
    operations.append(
      .insert(node: change.node, parent: parent, identifier: identity.identifier))
  }

  /// Tombstones a row and every descendant still in the store. A descendant
  /// that is itself accepted live in this batch stays put.
  func appendDeletions(
    of identifier: ItemIdentifier,
    keep: Set<ItemIdentifier>,
    tombstoned: inout Set<ItemIdentifier>,
    operations: inout [Operation]
  ) throws {
    var pending = [identifier]
    while let next = pending.popLast() {
      guard !keep.contains(next), tombstoned.insert(next).inserted else { continue }
      operations.append(.delete(identifier: next))
      pending.append(contentsOf: try childIdentifiers(of: next))
    }
  }

}
