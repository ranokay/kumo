import Foundation
import Synchronization

/// Applies MEGA's change batches to one Account's item store. MEGA calls the
/// handler synchronously on its SDK thread, so the store transaction commits
/// before MEGA commits its own sequence number (ADR-0004). On sign-in the store
/// does not exist yet, so the applier holds batches until `goLive()` runs just
/// after the full fetch's write; a replay of a held batch is a no-op.
final class StoreChangeApplier: @unchecked Sendable {
  private struct State {
    var holding: Bool
    var held: [MegaNodeChangeBatch] = []
    /// Batches waiting for a store write. A failed batch stays at the head.
    var queue: [MegaNodeChangeBatch] = []
    var writer: ItemStoreWriter?
  }

  private let storeURL: URL
  private let clock: any KumoClock
  private let logger: KumoLogger?
  private let onWrite: @Sendable () -> Void
  private let state: Mutex<State>

  init(
    storeURL: URL,
    clock: any KumoClock,
    logger: KumoLogger?,
    holding: Bool,
    onWrite: @escaping @Sendable () -> Void
  ) {
    self.storeURL = storeURL
    self.clock = clock
    self.logger = logger
    self.onWrite = onWrite
    self.state = Mutex(State(holding: holding))
  }

  /// Called on the SDK thread. While holding, the batch waits; afterwards it is
  /// applied in order with the held batches, so nothing overtakes them.
  func receive(_ batch: MegaNodeChangeBatch) {
    state.withLock { state in
      if state.holding {
        state.held.append(batch)
      } else {
        state.queue.append(batch)
        flush(&state)
      }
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
      } catch {
        logger?.error("failed to apply a MEGA change batch", .error(error))
        return
      }
    }
  }
}
