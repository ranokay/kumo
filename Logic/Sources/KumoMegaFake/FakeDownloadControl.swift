import Foundation
import KumoLogic
import Synchronization

/// Holds a download at its first progress tick until a test resumes or cancels
/// it, so the engine's 30-second rule is deterministic. Cancels carry the run's
/// token, so an old run's cancel never stops a newer run.
public final class FakeDownloadControl: Sendable {
  private struct Waiter {
    let handle: MegaHandle
    let continuation: CheckedContinuation<Bool, Never>
  }

  private struct State {
    var stalled: Set<MegaHandle> = []
    var waiters: [MegaDownloadToken: Waiter] = [:]
    var cancelled: Set<MegaDownloadToken> = []
    /// When set, the next cancel parks until the test releases it, so a test
    /// can start a new fetch before the old run's cancel completes.
    var holdNextCancel = false
    var cancelParked = false
    var cancelWaiters: [CheckedContinuation<Void, Never>] = []
  }

  private let state = Mutex(State())

  public init() {}

  public func stall(_ handle: MegaHandle) {
    state.withLock { _ = $0.stalled.insert(handle) }
  }

  public func resume(_ handle: MegaHandle) {
    let waiters = state.withLock { state -> [CheckedContinuation<Bool, Never>] in
      state.stalled.remove(handle)
      let ready = state.waiters.filter { $0.value.handle == handle }
      for token in ready.keys {
        state.waiters.removeValue(forKey: token)
      }
      return ready.values.map(\.continuation)
    }
    for waiter in waiters {
      waiter.resume(returning: false)
    }
  }

  /// Parks the next cancel until `releaseCancel()`.
  public func holdNextCancel() {
    state.withLock { $0.holdNextCancel = true }
  }

  public func waitUntilCancelParked(timeout: TimeInterval = 10) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if state.withLock({ $0.cancelParked }) { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return false
  }

  public func releaseCancel() {
    let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
      state.cancelParked = false
      return state.cancelWaiters
    }
    for waiter in waiters {
      waiter.resume()
    }
  }

  public func cancel(_ handle: MegaHandle, token: MegaDownloadToken) async {
    _ = handle
    let park = state.withLock { state -> Bool in
      state.cancelled.insert(token)
      if let waiter = state.waiters.removeValue(forKey: token) {
        waiter.continuation.resume(returning: true)
      }
      let hold = state.holdNextCancel
      state.holdNextCancel = false
      state.cancelParked = hold
      return hold
    }
    guard park else { return }
    await withCheckedContinuation { continuation in
      state.withLock { $0.cancelWaiters.append(continuation) }
    }
    state.withLock { $0.cancelParked = false }
  }

  /// True when the run should stop.
  func waitIfStalled(_ handle: MegaHandle, token: MegaDownloadToken) async -> Bool {
    let stalled = state.withLock { $0.stalled.contains(handle) }
    guard stalled else {
      return state.withLock { $0.cancelled.contains(token) }
    }
    return await withCheckedContinuation { continuation in
      state.withLock {
        $0.waiters[token] = Waiter(handle: handle, continuation: continuation)
      }
    }
  }

  public func waitUntilStalled(_ handle: MegaHandle, timeout: TimeInterval = 10) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if state.withLock({ state in
        state.waiters.values.contains { $0.handle == handle }
      }) {
        return true
      }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return false
  }

  /// A new run starts with a clean token.
  public func begin(_ token: MegaDownloadToken) {
    _ = state.withLock { $0.cancelled.remove(token) }
  }

  public func isCancelled(_ token: MegaDownloadToken) -> Bool {
    state.withLock { $0.cancelled.contains(token) }
  }
}
