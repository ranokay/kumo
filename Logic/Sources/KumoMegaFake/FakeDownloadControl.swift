import Foundation
import KumoLogic
import Synchronization

/// Holds a download at its first progress tick until a test resumes or cancels
/// it, so the engine's 30-second rule is deterministic.
public final class FakeDownloadControl: Sendable {
  private struct State {
    var stalled: Set<MegaHandle> = []
    /// Handles whose download is parked at the stall, so a test knows the
    /// transfer really started before it advances its clock.
    var parked: Set<MegaHandle> = []
    var waiters: [MegaHandle: [CheckedContinuation<Bool, Never>]] = [:]
    var cancelled: Set<MegaHandle> = []
  }

  private let state = Mutex(State())

  public init() {}

  public func stall(_ handle: MegaHandle) {
    state.withLock { _ = $0.stalled.insert(handle) }
  }

  public func isStalled(_ handle: MegaHandle) -> Bool {
    state.withLock { $0.stalled.contains(handle) }
  }

  public func isCancelled(_ handle: MegaHandle) -> Bool {
    state.withLock { $0.cancelled.contains(handle) }
  }

  /// A new download clears the previous cancel, so a retry after a cancel runs.
  public func begin(_ handle: MegaHandle) {
    _ = state.withLock { $0.cancelled.remove(handle) }
  }

  public func resume(_ handle: MegaHandle) {
    let waiters = state.withLock { state -> [CheckedContinuation<Bool, Never>] in
      state.stalled.remove(handle)
      state.parked.remove(handle)
      return state.waiters.removeValue(forKey: handle) ?? []
    }
    for waiter in waiters {
      waiter.resume(returning: false)
    }
  }

  public func cancel(_ handle: MegaHandle) {
    let waiters = state.withLock { state -> [CheckedContinuation<Bool, Never>] in
      state.cancelled.insert(handle)
      state.parked.remove(handle)
      return state.waiters.removeValue(forKey: handle) ?? []
    }
    for waiter in waiters {
      waiter.resume(returning: true)
    }
  }

  /// True when the download should stop.
  func waitIfStalled(_ handle: MegaHandle) async -> Bool {
    let stalled = state.withLock { $0.stalled.contains(handle) }
    guard stalled else {
      return state.withLock { $0.cancelled.contains(handle) }
    }
    return await withCheckedContinuation { continuation in
      state.withLock {
        $0.parked.insert(handle)
        $0.waiters[handle, default: []].append(continuation)
      }
    }
  }

  public func waitUntilStalled(_ handle: MegaHandle, timeout: TimeInterval = 10) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if state.withLock({ $0.parked.contains(handle) }) { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return false
  }
}
