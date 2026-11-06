import Foundation
import Synchronization

/// The changes the node feed must not write while Kumo's own upload is open
/// (ADR-0012). Each running upload claims its new node by the folder, name,
/// kind and size it is uploading, and, for a new Version, the handle its item
/// holds now. A matching change is kept here and replays after `commitUpload`
/// wrote the row, so it finds the committed item and writes nothing.
///
/// A newer save supersedes an older run without starting a new claim: the
/// claim and everything it held pass to the newer run, and only that run ends
/// it.
final class UploadClaims: Sendable {
  struct Claim: Sendable, Equatable {
    let item: ItemIdentifier
    /// The generation that owns this claim. A superseded run must not end the
    /// claim a newer run is using.
    let generation: UUID
    /// The item's current handle for a new Version, nil for a creation.
    let oldHandle: MegaHandle?
    let parent: MegaHandle
    let name: String
    let kind: MegaNodeKind
    /// The staged file's size. A file of another size under the same name is
    /// not this upload's node.
    let size: Int64?
    /// A claim started before resume knows whether the SDK resumed the
    /// transfer. It holds feed changes but does not hide a same-name node from
    /// the reload, which could be a foreign creation.
    var tracksReload: Bool = true
    var held: [MegaNodeChange] = []
  }

  private let state = Mutex<[ItemIdentifier: Claim]>([:])

  init() {}

  /// Starts a generation for a claim and returns it. A newer save supersedes
  /// the older attempt, and everything the older claim held passes to the newer
  /// one: a foreign change is never dropped. A change a newer feed event already
  /// replaced is removed by `discard(handle:)`.
  func begin(_ claim: Claim) -> UUID {
    let generation = UUID()
    state.withLock { claims in
      claims[claim.item] = Claim(
        item: claim.item,
        generation: generation,
        oldHandle: claim.oldHandle,
        parent: claim.parent,
        name: claim.name,
        kind: claim.kind,
        size: claim.size,
        tracksReload: claim.tracksReload,
        held: claims[claim.item]?.held ?? []
      )
    }
    return generation
  }

  /// A newer feed event for `handle` replaces anything held for it, so a stale
  /// own-upload change is never replayed after it became an old Version.
  func discard(handle: MegaHandle) {
    state.withLock { claims in
      for (item, var claim) in claims {
        let before = claim.held.count
        claim.held.removeAll { $0.node.handle == handle }
        if claim.held.count != before {
          claims[item] = claim
        }
      }
    }
  }

  /// Holds `change` for the upload it belongs to. Returns false when no upload
  /// claims it, so the caller applies it now. The match and the hold are one
  /// step against `end`.
  func route(_ change: MegaNodeChange) -> Bool {
    state.withLock { claims in
      for (item, claim) in claims where matches(change, claim) {
        var holding = claim
        holding.held.append(change)
        claims[item] = holding
        return true
      }
      return false
    }
  }

  /// Whether a live node belongs to an upload that is still running. A reload
  /// skips it, so the tree it reads cannot publish the upload before its call.
  func matches(node: MegaNode, onlyTrackingReload: Bool = false) -> Bool {
    state.withLock { claims in
      claims.values.contains { claim in
        (!onlyTrackingReload || claim.tracksReload)
          && matches(MegaNodeChange(node: node, isRemoved: false), claim)
      }
    }
  }

  /// Whether `node` is the running upload `item` owns, rather than another
  /// item's. The name check excludes an item's own upload before it decides a
  /// name is taken.
  func matches(node: MegaNode, item: ItemIdentifier) -> Bool {
    state.withLock { claims in
      guard let claim = claims[item] else { return false }
      return matches(MegaNodeChange(node: node, isRemoved: false), claim)
    }
  }

  /// Ends the claim `generation` owns and returns everything it held, in
  /// arrival order. A superseded generation ends nothing.
  func end(_ item: ItemIdentifier, generation: UUID) -> [MegaNodeChange] {
    state.withLock { claims in
      guard claims[item]?.generation == generation else { return [] }
      return claims.removeValue(forKey: item)?.held ?? []
    }
  }

  private func matches(_ change: MegaNodeChange, _ claim: Claim) -> Bool {
    let node = change.node
    if let old = claim.oldHandle, node.handle == old {
      // The node the upload replaces: its removal or re-parenting must not
      // tombstone the row before the upload commits.
      return true
    }
    guard !change.isRemoved else { return false }
    guard node.parent == claim.parent, node.name == claim.name, node.kind == claim.kind else {
      return false
    }
    if claim.kind == .file, let size = claim.size, node.size != size {
      return false
    }
    return true
  }
}
