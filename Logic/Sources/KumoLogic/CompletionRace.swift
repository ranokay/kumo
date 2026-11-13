import Foundation

/// Races an operation that may never call back against a deadline. The caller
/// is resumed exactly once, whichever happens first; a completion that arrives
/// after the deadline is ignored.
public enum CompletionRace {
  public enum Failure: Error, Equatable {
    case timedOut
  }

  public static func wait(
    timeout: TimeInterval,
    _ start: @escaping @Sendable (@escaping @Sendable ((any Error)?) -> Void) -> Void
  ) async throws {
    try await withCheckedThrowingContinuation { continuation in
      let box = ContinuationBox(continuation)
      start { error in
        if let error {
          box.resume(.failure(error))
        } else {
          box.resume(.success(()))
        }
      }
      DispatchQueue.global().asyncAfter(deadline: .now() + max(timeout, 0)) {
        box.resume(.failure(Failure.timedOut))
      }
    }
  }

  /// Races an async operation that may never return against a deadline on the
  /// given clock. The caller resumes exactly once; a completion after the
  /// deadline is ignored. A completion before it cancels the timer, so no task
  /// stays asleep for the rest of the timeout.
  public static func wait(
    timeout: TimeInterval,
    clock: any KumoClock,
    _ operation: @escaping @Sendable () async throws -> Void
  ) async throws {
    try await withCheckedThrowingContinuation { continuation in
      let box = ContinuationBox(continuation)
      let timer = Task {
        do {
          try await clock.sleep(for: max(timeout, 0))
        } catch {
          // Cancelled once the operation finished, so the box already resumed
          // and ignores this. A clock that fails for another reason ends the
          // wait instead of leaving the caller to an operation that may never
          // return.
          box.resume(.failure(error))
          return
        }
        box.resume(.failure(Failure.timedOut))
      }
      Task {
        do {
          try await operation()
          box.resume(.success(()))
        } catch {
          box.resume(.failure(error))
        }
        timer.cancel()
      }
    }
  }
}

private final class ContinuationBox: @unchecked Sendable {
  private let lock = NSLock()
  private var continuation: CheckedContinuation<Void, any Error>?

  init(_ continuation: CheckedContinuation<Void, any Error>) {
    self.continuation = continuation
  }

  func resume(_ result: Result<Void, any Error>) {
    lock.lock()
    guard let continuation else {
      lock.unlock()
      return
    }
    self.continuation = nil
    lock.unlock()
    continuation.resume(with: result)
  }
}
