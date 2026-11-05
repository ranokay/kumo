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
