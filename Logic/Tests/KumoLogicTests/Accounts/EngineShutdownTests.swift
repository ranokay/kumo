import Foundation
import Synchronization
import Testing

@testable import KumoLogic

/// Quit waits for every engine: the wait ends only when the slowest shutdown
/// has finished, and a slow one is reported instead of being cut off.
@Suite("Engine shutdown")
struct EngineShutdownTests {
  @Test("termination stays pending until every engine has shut down")
  func waitsForTheSlowestEngine() async throws {
    let gate = Gate()
    let finished = Mutex<[String]>([])
    let returned = Mutex(false)

    let run = Task {
      await EngineShutdown.run(
        [
          { finished.withLock { $0.append("fast") } },
          {
            await gate.wait()
            finished.withLock { $0.append("slow") }
          },
        ],
        clock: ManualKumoClock(),
        overdue: {
          // This test never reaches the warning.
        }
      )
      returned.withLock { $0 = true }
    }

    try await waitUntil("the fast engine did not shut down") {
      finished.withLock { $0 } == ["fast"]
    }
    try await waitUntil("the slow engine never started waiting") { await gate.isWaiting }
    #expect(!returned.withLock { $0 }, "the wait ended while an engine was still shutting down")

    await gate.open()
    await run.value
    #expect(finished.withLock { $0 } == ["fast", "slow"])
  }

  @Test("a shutdown still running after the warning is reported and still waited for")
  func reportsASlowShutdownAndKeepsWaiting() async throws {
    let gate = Gate()
    let clock = ManualKumoClock()
    let reports = Mutex(0)
    let returned = Mutex(false)

    let run = Task {
      await EngineShutdown.run(
        [{ await gate.wait() }],
        warning: 15,
        clock: clock,
        overdue: { reports.withLock { $0 += 1 } }
      )
      returned.withLock { $0 = true }
    }

    try await waitUntil("the warning never started its wait") { clock.sleeperCount == 1 }
    clock.advance(by: 14)
    #expect(reports.withLock { $0 } == 0, "the warning fired early")
    clock.advance(by: 1)
    try await waitUntil("the slow shutdown was not reported") { reports.withLock { $0 } == 1 }
    #expect(!returned.withLock { $0 }, "the warning ended the wait")

    await gate.open()
    await run.value
    #expect(reports.withLock { $0 } == 1)
  }

  @Test("shutdowns that finish in time report nothing")
  func reportsNothingWhenInTime() async {
    let clock = ManualKumoClock()
    let reports = Mutex(0)

    await EngineShutdown.run(
      [
        {
          // An engine with nothing to commit.
        }
      ],
      warning: 15,
      clock: clock,
      overdue: { reports.withLock { $0 += 1 } }
    )
    clock.advance(by: 60)
    try? await Task.sleep(for: .milliseconds(50))

    #expect(reports.withLock { $0 } == 0, "a finished shutdown was reported as slow")
  }

  /// The wall-clock budget for a task to reach its first suspension. It is not
  /// what the test proves: the clock is manual, and only the scheduling of the
  /// task that waits on it needs time. A full parallel suite on a small CI
  /// runner has taken over 5 seconds to start `EngineShutdown`'s watchdog, so
  /// the budget is generous on purpose (the Check run on 2026-11-15 failed both
  /// waits at 5 seconds and passed them alone).
  static let schedulingBudget: TimeInterval = 30

  private func waitUntil(
    _ failure: Comment,
    _ condition: @Sendable () async -> Bool
  ) async throws {
    let deadline = Date().addingTimeInterval(Self.schedulingBudget)
    while Date() < deadline {
      if await condition() { return }
      try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record(failure)
  }
}

/// A shutdown the test holds open.
private actor Gate {
  private var waiter: CheckedContinuation<Void, Never>?
  private var opened = false

  var isWaiting: Bool { waiter != nil }

  func wait() async {
    guard !opened else { return }
    await withCheckedContinuation { waiter = $0 }
  }

  func open() {
    opened = true
    waiter?.resume()
    waiter = nil
  }
}
