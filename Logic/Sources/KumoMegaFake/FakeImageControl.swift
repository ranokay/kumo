import Foundation
import KumoLogic
import Synchronization

/// Holds an image fetch until a test resumes or cancels it, keyed by node and
/// kind, so THUMB-3 can show the app dropping exactly the fetch the system
/// cancelled. Every transition and continuation registration happens under one
/// lock, so a resume or cancel cannot slip between a check and the park.
public final class FakeImageControl: Sendable {
  private struct Key: Hashable {
    let handle: MegaHandle
    let kind: MegaImageKind
  }

  private struct State {
    var stalled: Set<Key> = []
    var waiters: [Key: CheckedContinuation<Bool, Never>] = [:]
    /// A cancel that arrived before its fetch started. The fetch consumes it
    /// and throws, as a cancel that races the request does.
    var cancelled: Set<Key> = []
    var cancelledKeys: [Key] = []
  }

  private let state = Mutex(State())

  public init() {}

  public func stall(_ handle: MegaHandle, kind: MegaImageKind) {
    let key = Key(handle: handle, kind: kind)
    state.withLock { _ = $0.stalled.insert(key) }
  }

  public func resume(_ handle: MegaHandle, kind: MegaImageKind) {
    let key = Key(handle: handle, kind: kind)
    let waiter = state.withLock { state -> CheckedContinuation<Bool, Never>? in
      state.stalled.remove(key)
      return state.waiters.removeValue(forKey: key)
    }
    waiter?.resume(returning: false)
  }

  /// Records the cancel and wakes a fetch parked on it. `cancelledKeys` keeps
  /// every cancel a test can assert on.
  public func cancel(_ handle: MegaHandle, kind: MegaImageKind) {
    let key = Key(handle: handle, kind: kind)
    let waiter = state.withLock { state -> CheckedContinuation<Bool, Never>? in
      _ = state.cancelled.insert(key)
      state.cancelledKeys.append(key)
      return state.waiters.removeValue(forKey: key)
    }
    waiter?.resume(returning: true)
  }

  /// True when the fetch should stop: the call was cancelled before or while it
  /// ran. The decision and the park are one atomic step against `resume` and
  /// `cancel`.
  func waitIfStalled(_ handle: MegaHandle, kind: MegaImageKind) async -> Bool {
    let key = Key(handle: handle, kind: kind)
    return await withCheckedContinuation { continuation in
      var immediate: Bool?
      state.withLock { state in
        if state.cancelled.contains(key) || state.stalled.contains(key) {
          if state.cancelled.contains(key) {
            immediate = true
          } else {
            state.waiters[key] = continuation
          }
        } else {
          immediate = false
        }
      }
      if let immediate {
        continuation.resume(returning: immediate)
      }
    }
  }

  public func waitUntilStalled(
    _ handle: MegaHandle,
    kind: MegaImageKind,
    timeout: TimeInterval = 10
  ) async -> Bool {
    let key = Key(handle: handle, kind: kind)
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if state.withLock({ $0.waiters[key] != nil }) {
        return true
      }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return false
  }

  /// The image fetches dropped by a cancel, in the order they were cancelled.
  public var cancelledFetches: [MegaHandle] {
    state.withLock { $0.cancelledKeys.map(\.handle) }
  }
}
