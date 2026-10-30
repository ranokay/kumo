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

  @Test func aLateCompletionIsResumedOnlyOnce() async throws {
    do {
      try await CompletionRace.wait(timeout: 0.05) { completion in
        Task {
          try? await Task.sleep(for: .milliseconds(200))
          completion(nil)
        }
      }
      Issue.record("the deadline did not win the race")
    } catch {
      #expect(error as? CompletionRace.Failure == .timedOut)
    }
    // Let the late completion arrive. A second resume would trap.
    try await Task.sleep(for: .milliseconds(300))
  }
}
