#if KUMO_DEBUG
  import Foundation
  import Synchronization

  /// Kumo Dev's named stop points. The work that reaches an armed point holds
  /// there until a test releases it, so a live scenario can make a change on
  /// MEGA between two steps Kumo would otherwise run back to back. The points
  /// exist only in a debug build.
  public final class DebugStopPoints: @unchecked Sendable {
    /// The staged transfer has finished and the second conflict check has not
    /// run yet: the copy that commits the edit is about to be made (CONF-2).
    public static let uploadCommit = "upload-commit"

    /// One waiter, resumed once.
    private final class Waiter: @unchecked Sendable {
      private let lock = NSLock()
      private var continuation: CheckedContinuation<Bool, Never>?
      private var done = false

      init(_ continuation: CheckedContinuation<Bool, Never>) {
        self.continuation = continuation
      }

      func resume(_ value: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard !done, let continuation else { return }
        done = true
        self.continuation = nil
        continuation.resume(returning: value)
      }
    }

    private struct State {
      var armed: Set<String> = []
      var reached: Set<String> = []
      var reachedWaiters: [String: [Waiter]] = [:]
      var holders: [String: CheckedContinuation<Void, Never>] = [:]
    }

    private let state = Mutex(State())

    public init() {}

    /// Makes the next reach of `point` hold.
    public func arm(_ point: String) {
      state.withLock { _ = $0.armed.insert(point) }
    }

    /// Whether an armed point is holding right now.
    public var reachedPoints: Set<String> {
      state.withLock { $0.reached }
    }

    /// Holds if `point` is armed. The hold resumes on `release(point)` and on
    /// `releaseAll()`, which shutdown calls; a release that lands between the
    /// arm and the hold lets the work pass at once.
    public func reach(_ point: String) async {
      let shouldHold = state.withLock { state -> Bool in
        guard state.armed.contains(point) else { return false }
        state.armed.remove(point)
        state.reached.insert(point)
        for waiter in state.reachedWaiters.removeValue(forKey: point) ?? [] {
          waiter.resume(true)
        }
        return true
      }
      guard shouldHold else { return }
      await withCheckedContinuation { continuation in
        let alreadyReleased = state.withLock { state -> Bool in
          guard state.reached.contains(point) else { return true }
          state.holders[point] = continuation
          return false
        }
        if alreadyReleased {
          continuation.resume()
        }
      }
    }

    /// Waits until the point holds, or the timeout passes first.
    public func waitUntilReached(_ point: String, timeout: TimeInterval) async -> Bool {
      if state.withLock({ $0.reached.contains(point) }) {
        return true
      }
      return await withCheckedContinuation { continuation in
        let waiter = Waiter(continuation)
        let waiting = state.withLock { state -> Bool in
          guard !state.reached.contains(point) else { return false }
          state.reachedWaiters[point, default: []].append(waiter)
          return true
        }
        guard waiting else {
          waiter.resume(true)
          return
        }
        Task { [weak self] in
          try? await Task.sleep(for: .seconds(timeout))
          guard let self else {
            waiter.resume(false)
            return
          }
          let timedOut = self.state.withLock { state -> Bool in
            guard var waiters = state.reachedWaiters[point] else { return false }
            let before = waiters.count
            waiters.removeAll { $0 === waiter }
            state.reachedWaiters[point] = waiters
            return waiters.count != before
          }
          if timedOut {
            waiter.resume(false)
          }
        }
      }
    }

    /// Lets the work held at `point` continue.
    public func release(_ point: String) {
      let holder = state.withLock { state -> CheckedContinuation<Void, Never>? in
        state.armed.remove(point)
        state.reached.remove(point)
        return state.holders.removeValue(forKey: point)
      }
      holder?.resume()
    }

    /// Lets every held point continue and fails the waits, for shutdown.
    public func releaseAll() {
      let (holders, waiters) = state.withLock {
        state -> ([CheckedContinuation<Void, Never>], [Waiter]) in
        let holders = Array(state.holders.values)
        let waiters = state.reachedWaiters.values.flatMap { $0 }
        state.holders.removeAll()
        state.reachedWaiters.removeAll()
        state.armed.removeAll()
        state.reached.removeAll()
        return (holders, waiters)
      }
      for holder in holders {
        holder.resume()
      }
      for waiter in waiters {
        waiter.resume(false)
      }
    }
  }
#endif
