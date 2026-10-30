import Foundation

public enum PendingWorkError: Error, Equatable {
  case timedOut
}

/// Counts the work one Account is doing and lets a waiter wait for it to finish.
/// The app's sign-in and resume register here; later tickets register uploads,
/// downloads and catch-ups.
public actor PendingWork {
  private var active = 0

  public init() {}

  public func begin() {
    active += 1
  }

  public func end() {
    active = max(0, active - 1)
  }

  public var isIdle: Bool {
    active == 0
  }

  /// Polls a short interval rather than parking a continuation, so a timeout
  /// leaves nothing behind.
  public func waitUntilIdle(timeout: TimeInterval) async throws {
    guard timeout > 0 else {
      if active != 0 { throw PendingWorkError.timedOut }
      return
    }
    let deadline = ContinuousClock.now.advanced(by: .seconds(timeout))
    while active > 0 {
      if ContinuousClock.now >= deadline {
        throw PendingWorkError.timedOut
      }
      try await Task.sleep(for: .milliseconds(100))
    }
  }
}
