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

  /// A transient store failure retries for a few seconds without waiting for
  /// another batch. A persistent one stops retrying and leaves the queue for
  /// the next change or the reload ticket's reconciliation.
  private static let maximumRetries = 5

  private let storeURL: URL
  private let clock: any KumoClock
  private let logger: KumoLogger?
  private let onWrite: @Sendable () -> Void
  private let onReload: @Sendable () -> Void
  private let state: Mutex<State>

  init(
    storeURL: URL,
    clock: any KumoClock,
    logger: KumoLogger?,
    holding: Bool,
    onWrite: @escaping @Sendable () -> Void,
    onReload: @escaping @Sendable () -> Void
  ) {
    self.storeURL = storeURL
    self.clock = clock
    self.logger = logger
    self.onWrite = onWrite
    self.onReload = onReload
    self.state = Mutex(State(holding: holding))
  }

  /// Called on the SDK thread. While the store is being written for sign-in,
  /// batches wait; while a reload runs, batches before its `NULL` are dropped
  /// and batches after it wait for the reconciliation.
  func receive(_ event: MegaNodeEvent) {
    var dropped = false
    var reloadEnded = false
    state.withLock { state in
      switch event {
      case .changes(let batch):
        if state.holding {
          state.held.append(batch)
        } else if state.reloadBeforeEnd {
          dropped = true
        } else if state.reloadAfterEnd {
          state.afterReload.append(batch)
        } else {
          state.queue.append(batch)
          flush(&state)
        }
      case .reloading:
        guard !state.holding, !state.reloadBeforeEnd, !state.reloadAfterEnd else { return }
        state.reloadBeforeEnd = true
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
    if reloadEnded {
      onReload()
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
        scheduleRetry(&state)
        return
      }
    }
  }

  private func scheduleRetry(_ state: inout State) {
    guard !state.retryScheduled, state.retryAttempts < Self.maximumRetries else { return }
    state.retryAttempts += 1
    state.retryScheduled = true
    Task { [weak self] in
      guard let self else { return }
      try? await self.clock.sleep(for: 1)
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
