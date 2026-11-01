import Foundation
import Synchronization

/// Holds a rename or a move so the ten-second rule takes no wall time. A test
/// parks MEGA's answer, advances its clock past the call's deadline, and
/// releases the answer to show the request carried on (ADR-0012).
public final class FakeEditControl: Sendable {
  public enum Kind: String, Sendable {
    case rename
    case move
    case remove
  }

  private struct State {
    var held: Set<String> = []
    var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    var requests: [String: Int] = [:]
  }

  private let state = Mutex(State())

  public init() {}

  /// Parks every later rename of `name` until `releaseAll`.
  public func holdRename(named name: String) {
    state.withLock { _ = $0.held.insert(Self.key(.rename, name)) }
  }

  /// Parks every later move of `name` until `releaseAll`.
  public func holdMove(named name: String) {
    state.withLock { _ = $0.held.insert(Self.key(.move, name)) }
  }

  /// Parks every later permanent delete of `name` until `releaseAll`.
  public func holdRemove(named name: String) {
    state.withLock { _ = $0.held.insert(Self.key(.remove, name)) }
  }

  /// Waits, on wall time, until a parked request of `kind` is waiting.
  public func waitUntilHeld(
    _ kind: Kind,
    named name: String,
    timeout: TimeInterval = 10
  ) async -> Bool {
    let key = Self.key(kind, name)
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if state.withLock({ $0.waiters[key]?.isEmpty == false }) {
        return true
      }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return false
  }

  public func requestCount(_ kind: Kind, named name: String) -> Int {
    state.withLock { $0.requests[Self.key(kind, name)] ?? 0 }
  }

  public func releaseAll() {
    let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
      state.held.removeAll()
      defer { state.waiters.removeAll() }
      return state.waiters.values.flatMap { $0 }
    }
    for waiter in waiters {
      waiter.resume()
    }
  }

  func waitIfHeld(_ kind: Kind, named name: String) async {
    let key = Self.key(kind, name)
    await withCheckedContinuation { continuation in
      let held = state.withLock { state -> Bool in
        state.requests[key, default: 0] += 1
        guard state.held.contains(key) else { return false }
        state.waiters[key, default: []].append(continuation)
        return true
      }
      if !held {
        continuation.resume()
      }
    }
  }

  private static func key(_ kind: Kind, _ name: String) -> String {
    "\(kind.rawValue):\(name)"
  }
}
