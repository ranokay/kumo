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

  private struct State {
    var claims: [ItemIdentifier: Claim] = [:]
    /// Holds that are not an upload's own node: a cloud version a conflict kept
    /// stays out of the feed until its row may be published (UPLOAD-7).
    var holds: [UUID: Claim] = [:]
  }

  private let state = Mutex(State())

  init() {}

  /// Holds the feed's changes for one cloud version and its next Version until
  /// the publisher releases them. Unlike a claim, nothing commits them: the
  /// publisher re-reads MEGA and writes the row itself.
  func beginHold(
    item: ItemIdentifier,
    oldHandle: MegaHandle?,
    parent: MegaHandle,
    name: String,
    kind: MegaNodeKind
  ) -> UUID {
    let generation = UUID()
    state.withLock { state in
      state.holds[generation] = Claim(
        item: item,
        generation: generation,
        oldHandle: oldHandle,
        parent: parent,
        name: name,
        kind: kind,
        size: nil
      )
    }
    return generation
  }

  /// Ends a hold and returns everything it kept, for the caller to drop: its
  /// fresh MEGA read is the authority.
  func endHold(_ generation: UUID) -> [MegaNodeChange] {
    state.withLock { state in
      state.holds.removeValue(forKey: generation)?.held ?? []
    }
  }

  /// Starts a generation for a claim and returns it. A newer save supersedes
  /// the older attempt, and everything the older claim held passes to the newer
  /// one: a foreign change is never dropped. A change a newer feed event already
  /// replaced is removed by `discard(handle:)`.
  func begin(_ claim: Claim) -> UUID {
    let generation = UUID()
    state.withLock { state in
      state.claims[claim.item] = Claim(
        item: claim.item,
        generation: generation,
        oldHandle: claim.oldHandle,
        parent: claim.parent,
        name: claim.name,
        kind: claim.kind,
        size: claim.size,
        tracksReload: claim.tracksReload,
        held: state.claims[claim.item]?.held ?? []
      )
    }
    return generation
  }

  /// A newer feed event for `handle` replaces anything held for it, so a stale
  /// own-upload change is never replayed after it became an old Version.
  func discard(handle: MegaHandle) {
    state.withLock { state in
      for (item, var claim) in state.claims {
        let before = claim.held.count
        claim.held.removeAll { $0.node.handle == handle }
        if claim.held.count != before {
          state.claims[item] = claim
        }
      }
      for (id, var hold) in state.holds {
        hold.held.removeAll { $0.node.handle == handle }
        state.holds[id] = hold
      }
    }
  }

  /// Holds `change` for the upload or hold it belongs to. Returns false when
  /// neither claims it, so the caller applies it now. The match and the hold are
  /// one step against `end`.
  func route(_ change: MegaNodeChange) -> Bool {
    state.withLock { state in
      for (item, claim) in state.claims where matches(change, claim) {
        var holding = claim
        holding.held.append(change)
        state.claims[item] = holding
        return true
      }
      for (id, hold) in state.holds where matches(change, hold) {
        var holding = hold
        holding.held.append(change)
        state.holds[id] = holding
        return true
      }
      return false
    }
  }

  /// Whether a live node belongs to an upload or a conflict publication that
  /// is still running. A reload skips it, so the tree it reads cannot publish
  /// the node before its call or its copy's rename.
  func matches(node: MegaNode, onlyTrackingReload: Bool = false) -> Bool {
    state.withLock { state in
      let claimed = state.claims.values.contains { claim in
        (!onlyTrackingReload || claim.tracksReload)
          && matches(MegaNodeChange(node: node, isRemoved: false), claim)
      }
      if claimed { return true }
      return state.holds.values.contains {
        matches(MegaNodeChange(node: node, isRemoved: false), $0)
      }
    }
  }

  /// Whether `node` is the running upload `item` owns, rather than another
  /// item's. The name check excludes an item's own upload before it decides a
  /// name is taken.
  func matches(node: MegaNode, item: ItemIdentifier) -> Bool {
    state.withLock { state in
      guard let claim = state.claims[item] else { return false }
      return matches(MegaNodeChange(node: node, isRemoved: false), claim)
    }
  }

  /// Ends the claim `generation` owns and returns everything it held, in
  /// arrival order. A superseded generation ends nothing.
  func end(_ item: ItemIdentifier, generation: UUID) -> [MegaNodeChange] {
    state.withLock { state in
      guard state.claims[item]?.generation == generation else { return [] }
      return state.claims.removeValue(forKey: item)?.held ?? []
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
