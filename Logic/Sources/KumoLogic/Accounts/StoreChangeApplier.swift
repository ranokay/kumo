import Foundation
import Synchronization

/// Applies MEGA's node events to one Account's item store. MEGA calls the
/// handler synchronously on its SDK thread, so the store transaction commits
/// before MEGA commits its own sequence number (ADR-0004). On sign-in the store
/// does not exist yet, so the applier holds batches until `goLive()` runs just
/// after the full fetch's write; a replay of a held batch is a no-op.
///
/// A reload has two phases. A batch between `EVENT_RELOADING` (or a reload
/// Kumo asked for) and the `NULL` that ends its fetch is superseded by the
/// reloaded tree, so it is dropped. A batch after the `NULL` but before the
/// reconciliation commits waits and is applied in order afterwards, so it can
/// never be overwritten by the older tree.
///
/// MEGA commits its sequence number whether or not the store write succeeded,
/// so a failed batch exists only in this queue. The applier retries it for as
/// long as it fails and sets the store's reconcile marker, so a quit with the
/// queue still full is made good by the next resume's reconciliation.
final class StoreChangeApplier: @unchecked Sendable {
  private struct State {
    /// The store does not exist yet, or the sign-in full fetch has not written it.
    var holding: Bool
    var held: [MegaNodeChangeBatch] = []
    /// A full reload is in progress; its `NULL` has not arrived.
    var reloadBeforeEnd = false
    /// The `NULL` arrived; batches wait for the reconciliation to commit.
    var reloadAfterEnd = false
    var afterReload: [MegaNodeChangeBatch] = []
    /// Batches waiting for a store write. A failed batch stays at the head.
    var queue: [MegaNodeChangeBatch] = []
    var writer: ItemStoreWriter?
    var retryScheduled = false
    var retryAttempts = 0
  }

  /// A transient store failure retries every second. After this many attempts
  /// the failure is persistent, such as a full disk, and the retry slows to
  /// once a minute. It never stops: nothing else would apply the batch.
  private static let fastRetries = 5
  private static let fastRetryDelay: TimeInterval = 1
  private static let slowRetryDelay: TimeInterval = 60

  private let storeURL: URL
  private let marker: ReconcileMarker
  private let clock: any KumoClock
  private let logger: KumoLogger?
  private let claims: UploadClaims
  private let onWrite: @Sendable () -> Void
  private let onReloadBegan: @Sendable () -> Void
  private let onReload: @Sendable () -> Void
  private let state: Mutex<State>

  init(
    storeURL: URL,
    clock: any KumoClock,
    logger: KumoLogger?,
    holding: Bool,
    claims: UploadClaims = UploadClaims(),
    onWrite: @escaping @Sendable () -> Void,
    onReloadBegan: @escaping @Sendable () -> Void = {
      // The caller does not bound the reloads MEGA starts.
    },
    onReload: @escaping @Sendable () -> Void
  ) {
    self.storeURL = storeURL
    self.marker = ReconcileMarker(storeURL: storeURL)
    self.clock = clock
    self.logger = logger
    self.claims = claims
    self.onWrite = onWrite
    self.onReloadBegan = onReloadBegan
    self.onReload = onReload
    self.state = Mutex(State(holding: holding))
  }

  /// Called on the SDK thread. While the store is being written for sign-in,
  /// batches wait; while a reload runs, batches before its `NULL` are dropped
  /// and batches after it wait for the reconciliation.
  func receive(_ event: MegaNodeEvent) {
    var dropped = false
    var reloadBegan = false
    var reloadEnded = false
    state.withLock { state in
      switch event {
      case .changes(let batch):
        handle(batch, state: &state, dropped: &dropped)
      case .reloading:
        guard !state.holding, !state.reloadBeforeEnd, !state.reloadAfterEnd else { return }
        state.reloadBeforeEnd = true
        reloadBegan = true
      case .batchEnded:
        guard !state.holding, state.reloadBeforeEnd else { return }
        state.reloadBeforeEnd = false
        state.reloadAfterEnd = true
        reloadEnded = true
      }
    }
    if dropped {
      logger?.info("dropped a change batch superseded by a reload")
    }
    if reloadBegan {
      onReloadBegan()
    }
    if reloadEnded {
      onReload()
    }
  }

  /// Places one batch in the queue its phase calls for, and keeps an upload's
  /// own nodes out of the journal until its claim ends.
  private func handle(
    _ batch: MegaNodeChangeBatch,
    state: inout State,
    dropped: inout Bool
  ) {
    if state.holding {
      state.held.append(batch)
    } else if state.reloadBeforeEnd {
      dropped = true
    } else if state.reloadAfterEnd {
      state.afterReload.append(batch)
    } else {
      let kept = batch.changes.filter { !claims.route($0) }
      for change in kept {
        // A newer state for this node makes anything held for it stale.
        claims.discard(handle: change.node.handle)
      }
      if !kept.isEmpty {
        state.queue.append(MegaNodeChangeBatch(changes: kept))
        flush(&state)
      }
    }
  }

  /// Applies the changes an upload claimed, after its row is committed or its
  /// call failed. A reload in flight supersedes them, because the tree it reads
  /// already holds the result; one that has passed its `NULL` waits for the
  /// reconciliation, like any other batch.
  func releaseHeld(_ changes: [MegaNodeChange]) {
    guard !changes.isEmpty else { return }
    let batch = MegaNodeChangeBatch(changes: changes)
    state.withLock { state in
      guard !state.holding, !state.reloadBeforeEnd else { return }
      if state.reloadAfterEnd {
        state.afterReload.append(batch)
        return
      }
      state.queue.append(batch)
      flush(&state)
    }
  }

  /// Arms the reload phases for a reload Kumo asks for itself. Returns false
  /// when one is already in flight or the sign-in hold is on.
  func expectReload() -> Bool {
    state.withLock { state in
      guard !state.holding, !state.reloadBeforeEnd, !state.reloadAfterEnd else {
        return false
      }
      state.reloadBeforeEnd = true
      return true
    }
  }

  var isReloading: Bool {
    state.withLock { $0.reloadBeforeEnd || $0.reloadAfterEnd }
  }

  /// Gives up on a reload whose `NULL` has not arrived, and returns to live.
  /// Returns false when the `NULL` did arrive: the reconciliation is then under
  /// way and ends the reload itself, and letting batches past it would let the
  /// older tree overwrite them. The batches dropped so far are lost, so the
  /// caller records that the store owes a reconciliation.
  func abandonReload() -> Bool {
    state.withLock { state in
      guard state.reloadBeforeEnd else { return false }
      state.reloadBeforeEnd = false
      return true
    }
  }

  /// Releases a reload whose fetch failed, applying any batch that arrived
  /// after its `NULL`.
  func cancelReload() {
    state.withLock { state in
      guard state.reloadBeforeEnd || state.reloadAfterEnd else { return }
      state.reloadBeforeEnd = false
      state.reloadAfterEnd = false
      state.queue.append(contentsOf: state.afterReload)
      state.afterReload.removeAll()
      flush(&state)
    }
  }

  /// Ends a reload after its reconciliation commit, applying the batches that
  /// arrived after the `NULL` in order.
  func resumeAfterReload() {
    state.withLock { state in
      guard state.reloadAfterEnd else { return }
      state.reloadAfterEnd = false
      state.queue.append(contentsOf: state.afterReload)
      state.afterReload.removeAll()
      flush(&state)
    }
  }

  /// Applies everything held so far and switches to live. A crash before this
  /// discards the whole sign-in, so the held batches need no durability.
  func goLive() {
    state.withLock { state in
      guard state.holding else { return }
      state.holding = false
      state.queue.append(contentsOf: state.held)
      state.held.removeAll()
      flush(&state)
    }
  }

  /// Holds every batch while the store is rebuilt, then `goLive` applies them
  /// against the new store. A batch arriving in the window cannot be written
  /// against a store that is being replaced (ADR-0003, CONF-12).
  func hold() {
    state.withLock { $0.holding = true }
  }

  /// Applies the queue in order. A failed batch stays at the head and blocks
  /// newer batches, so a transient write failure can neither drop a change nor
  /// reorder the journal; the next batch retries the head first.
  private func flush(_ state: inout State) {
    while let batch = state.queue.first {
      do {
        if state.writer == nil {
          state.writer = try ItemStoreWriter(url: storeURL)
        }
        guard let writer = state.writer else { return }
        if try writer.applyChanges(batch.changes, now: clock.now) != nil {
          onWrite()
        }
        state.queue.removeFirst()
        state.retryAttempts = 0
      } catch {
        logger?.error("failed to apply a MEGA change batch", .error(error))
        marker.set()
        scheduleRetry(&state)
        return
      }
    }
  }

  private func scheduleRetry(_ state: inout State) {
    guard !state.retryScheduled else { return }
    let delay =
      state.retryAttempts < Self.fastRetries ? Self.fastRetryDelay : Self.slowRetryDelay
    state.retryAttempts += 1
    state.retryScheduled = true
    Task { [weak self] in
      guard let self else { return }
      try? await self.clock.sleep(for: delay)
      self.retryQueue()
    }
  }

  private func retryQueue() {
    state.withLock { state in
      state.retryScheduled = false
      flush(&state)
    }
  }
}
