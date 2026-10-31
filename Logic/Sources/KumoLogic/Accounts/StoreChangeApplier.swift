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
        apply(batch, state: &state)
      }
    }
  }

  /// Applies everything held so far and switches to live. A crash before this
  /// discards the whole sign-in, so the held batches need no durability.
  func goLive() {
    state.withLock { state in
      guard state.holding else { return }
      for batch in state.held {
        apply(batch, state: &state)
      }
      state.held.removeAll()
      state.holding = false
    }
  }

  private func apply(_ batch: MegaNodeChangeBatch, state: inout State) {
    do {
      if state.writer == nil {
        state.writer = try ItemStoreWriter(url: storeURL)
      }
      guard let writer = state.writer else { return }
      if try writer.applyChanges(batch.changes, now: clock.now) != nil {
        onWrite()
      }
    } catch {
      logger?.error("failed to apply a MEGA change batch", .error(error))
    }
  }
}
