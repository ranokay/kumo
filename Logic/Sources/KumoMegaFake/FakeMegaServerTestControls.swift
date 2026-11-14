import Foundation
import KumoLogic

extension FakeMegaServer {
  /// Delivers one node-feed event to the clients signed in to `email`.
  func send(_ event: MegaNodeEvent, to email: String) {
    var handlers: [@Sendable (MegaNodeEvent) -> Void] = []
    state.withLock { state in
      handlers = state.changeListeners.values
        .filter { $0.email == email }
        .map(\.handler)
    }
    for handler in handlers {
      handler(event)
    }
  }

  func send(_ event: MegaNodeEvent, listenerID: UUID) {
    let handler = state.withLock { $0.changeListeners[listenerID]?.handler }
    handler?(event)
  }

  /// Makes the next server-side copy fail, so a test can see what a failed
  /// Conflicted copy upload leaves on the Mac.
  public func failNextCopy(
    _ error: MegaError = .mega(code: -17, message: "MEGA refused the copy")
  ) {
    state.withLock { $0.failNextCopy = error }
  }

  // MARK: Test controls for reconnect and reload scenarios

  /// Stops a client's feed, as an offline Mac's would be. The next catch-up
  /// delivers the batches it missed.
  public func pauseChangeDelivery(for email: String) {
    state.withLock { state in
      for id in Array(state.changeListeners.keys) {
        guard var listener = state.changeListeners[id], listener.email == email else { continue }
        listener.paused = true
        state.changeListeners[id] = listener
      }
    }
  }

  /// A test-only delivery of a batch, without changing the tree.
  public func deliverChange(_ batch: MegaNodeChangeBatch, for email: String) {
    emit(batch, from: email)
  }

  /// The event order a server-forced reload produces: `EVENT_RELOADING` now,
  /// then the `NULL` when the reloaded tree is ready.
  public func beginServerReload(for email: String) {
    var handlers: [@Sendable (MegaNodeEvent) -> Void] = []
    state.withLock { state in
      for id in Array(state.changeListeners.keys) {
        guard var listener = state.changeListeners[id], listener.email == email else { continue }
        listener.paused = false
        listener.pending.removeAll()
        state.changeListeners[id] = listener
        handlers.append(listener.handler)
      }
    }
    for handler in handlers {
      handler(.reloading)
    }
  }

  public func finishServerReload(for email: String) {
    send(.batchEnded, to: email)
  }

  public func forceServerReload(for email: String) {
    beginServerReload(for: email)
    finishServerReload(for: email)
  }

  /// Holds every catch-up for `email` until `releaseCatchups`.
  public func holdCatchups(for email: String) {
    state.withLock { _ = $0.catchUpsHeld.insert(email) }
  }

  public func releaseCatchups(for email: String) {
    let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
      state.catchUpsHeld.remove(email)
      let waiters = state.catchUpWaiters[email] ?? []
      state.catchUpWaiters[email] = nil
      return waiters
    }
    for waiter in waiters {
      waiter.resume()
    }
  }

  public func catchUpCount(for email: String) -> Int {
    state.withLock { $0.catchUpCounts[email] ?? 0 }
  }

  /// Holds tree reads, so a test can put a batch after a reload's `NULL` and
  /// before the reconciliation commits.
  public func holdNodeReads(for email: String) {
    state.withLock { _ = $0.nodeReadsHeld.insert(email) }
  }

  public func releaseNodeReads(for email: String) {
    let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
      state.nodeReadsHeld.remove(email)
      let waiters = state.nodeReadWaiters[email] ?? []
      state.nodeReadWaiters[email] = nil
      return waiters
    }
    for waiter in waiters {
      waiter.resume()
    }
  }

  public func nodeReadsWaiting(for email: String) -> Int {
    state.withLock { $0.nodeReadWaiters[email]?.count ?? 0 }
  }

  public func childrenReadCount(for email: String) -> Int {
    state.withLock { $0.childrenReadCounts[email] ?? 0 }
  }

  func recordCatchUp(email: String) {
    state.withLock { state in
      state.catchUpCounts[email, default: 0] += 1
    }
  }

  /// Makes the Account's next root read fail, so a test can observe a
  /// reconciliation failure.
  public func failRootNodeReads(for email: String, with error: MegaError) {
    state.withLock { $0.rootNodeErrors[email] = error }
  }

  public func clearRootNodeFailure(for email: String) {
    state.withLock { _ = $0.rootNodeErrors.removeValue(forKey: email) }
  }

  func rootNodeError(for email: String) -> MegaError? {
    state.withLock { $0.rootNodeErrors[email] }
  }

  func waitForCatchUp(email: String) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let waiting = state.withLock { state -> Bool in
        guard state.catchUpsHeld.contains(email) else { return false }
        state.catchUpWaiters[email, default: []].append(continuation)
        return true
      }
      if !waiting {
        continuation.resume()
      }
    }
  }

  func waitForNodeReads(email: String) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let waiting = state.withLock { state -> Bool in
        guard state.nodeReadsHeld.contains(email) else { return false }
        state.nodeReadWaiters[email, default: []].append(continuation)
        return true
      }
      if !waiting {
        continuation.resume()
      }
    }
  }

  /// Delivers the batches a paused feed held, as MEGA's action packets do on
  /// the next `catchup`.
  func catchUp(listenerID: UUID) {
    var handler: (@Sendable (MegaNodeEvent) -> Void)?
    var pending: [MegaNodeChangeBatch] = []
    state.withLock { state in
      guard var listener = state.changeListeners[listenerID] else { return }
      listener.paused = false
      pending = listener.pending
      listener.pending.removeAll()
      state.changeListeners[listenerID] = listener
      handler = listener.handler
    }
    guard let handler else { return }
    for batch in pending {
      handler(.changes(batch))
    }
  }

  /// A fetch from the servers clears the batches it supersedes and ends with
  /// the `NULL` batch, as the SDK does.
  func reload(listenerID: UUID) {
    var handler: (@Sendable (MegaNodeEvent) -> Void)?
    state.withLock { state in
      guard var listener = state.changeListeners[listenerID] else { return }
      listener.paused = false
      listener.pending.removeAll()
      state.changeListeners[listenerID] = listener
      handler = listener.handler
    }
    handler?(.batchEnded)
  }

  /// The handles in the Account's Rubbish Bin. `remove` never adds one.
  public func rubbishBinHandles(for email: String) -> [MegaHandle] {
    state.withLock { state in
      state.accounts[email].map { Array($0.rubbishBin) } ?? []
    }
  }

  /// How many Sessions MEGA still accepts. A failed sign-in must leave none.
  public func sessionCount() -> Int {
    state.withLock { $0.sessions.count }
  }

  /// How many times the Account retried its pending connections (#15).
  public func retryCount(for email: String) -> Int {
    state.withLock { $0.retries[email] ?? 0 }
  }

  func recordRetry(email: String) {
    state.withLock { state in
      state.retries[email, default: 0] += 1
    }
  }

}
