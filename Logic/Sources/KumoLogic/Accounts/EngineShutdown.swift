import Foundation
import Synchronization

/// Ends every Account's engine before the process exits. Termination waits for
/// all of them: an engine still joining its SDK thread or committing its
/// transfer cache must not be cut off, or the next start resumes from an older
/// checkpoint.
public enum EngineShutdown {
  /// How long the shutdowns may run before `overdue` reports them.
  public static let warningDelay: TimeInterval = 15

  /// Runs the shutdowns side by side and returns once every one has finished.
  /// The wait has no deadline. `overdue` runs once if any shutdown is still
  /// going after `warning` seconds, so a slow quit is reported and still
  /// completes.
  public static func run(
    _ shutdowns: [@concurrent @Sendable () async -> Void],
    warning: TimeInterval = warningDelay,
    clock: any KumoClock = SystemKumoClock(),
    overdue: @escaping @Sendable () -> Void
  ) async {
    let finished = Mutex(false)
    let watchdog = Task {
      do {
        try await clock.sleep(for: warning)
      } catch {
        return
      }
      if !finished.withLock({ $0 }) {
        overdue()
      }
    }
    await withTaskGroup(of: Void.self) { group in
      for shutdown in shutdowns {
        group.addTask { await shutdown() }
      }
    }
    finished.withLock { $0 = true }
    watchdog.cancel()
  }
}
