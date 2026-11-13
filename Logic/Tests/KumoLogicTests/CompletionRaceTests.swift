import Foundation
import Synchronization
import Testing

@testable import KumoLogic

@Suite("Completion race")
struct CompletionRaceTests {
  private struct TestError: Error, Equatable {}

  @Test func aCompletionThatNeverFiresTimesOut() async {
    do {
      try await CompletionRace.wait(timeout: 0.1) { _ in }
      Issue.record("an operation that never called back returned")
    } catch {
      #expect(error as? CompletionRace.Failure == .timedOut)
    }
  }

  @Test func aCompletionThatFiresWinsTheRace() async throws {
    try await CompletionRace.wait(timeout: 1) { completion in
      completion(nil)
    }
  }

  @Test func aCompletionErrorIsPassedThrough() async {
    do {
      try await CompletionRace.wait(timeout: 1) { completion in
        completion(TestError())
      }
      Issue.record("a failed operation returned")
    } catch {
      #expect(error as? TestError == TestError())
    }
  }

  @Test func aLateCompletionIsResumedOnlyOnce() async {
    let late = LateCompletion()
    do {
      try await CompletionRace.wait(timeout: 0.05) { completion in
        late.store(completion)
      }
      Issue.record("the deadline did not win the race")
    } catch {
      #expect(error as? CompletionRace.Failure == .timedOut)
    }
    // The deadline already resumed the caller. The box ignores this resume.
    late.fire()
  }

  @Test("an operation that finishes first stops the timer instead of leaving it asleep")
  func aFinishedOperationStopsTheTimer() async throws {
    let clock = ManualKumoClock()
    let gate = AsyncStream<Void>.makeStream()
    let race = Task {
      try await CompletionRace.wait(timeout: 10, clock: clock) {
        for await _ in gate.stream {}
      }
    }
    // The timer is asleep before the operation finishes, so the check below
    // sees cancellation remove it, not a timer that never started.
    try await waitForTimer(clock, of: 10, "the race never started its timer")
    gate.continuation.finish()
    try await race.value
    try await waitUntilNoSleepers(clock)
  }

  @Test("an operation that outlasts the timeout on the clock times out")
  func anOperationThatOutlastsTheClockTimesOut() async throws {
    let clock = ManualKumoClock()
    let gate = AsyncStream<Void>.makeStream()
    let race = Task {
      try await CompletionRace.wait(timeout: 10, clock: clock) {
        for await _ in gate.stream {}
      }
    }
    try await waitForTimer(clock, of: 10, "the race never started its timer")
    clock.advance(by: 10)
    await #expect(throws: CompletionRace.Failure.timedOut) { try await race.value }
    gate.continuation.finish()
  }

  private func waitUntilNoSleepers(_ clock: ManualKumoClock) async throws {
    let deadline = Date().addingTimeInterval(5)
    while clock.sleeperCount > 0, Date() < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(clock.sleeperCount == 0, "the timer is still asleep after the operation finished")
  }
}

private final class LateCompletion: @unchecked Sendable {
  private let completion = Mutex<(@Sendable ((any Error)?) -> Void)?>(nil)

  func store(_ completion: @escaping @Sendable ((any Error)?) -> Void) {
    self.completion.withLock { $0 = completion }
  }

  func fire() {
    let completion = completion.withLock { $0 }
    completion?(nil)
  }
}
