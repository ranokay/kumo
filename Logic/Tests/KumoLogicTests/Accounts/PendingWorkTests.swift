import Testing

@testable import KumoLogic

@Suite("Pending work")
struct PendingWorkTests {
  @Test func idleWorkReturnsAtOnce() async throws {
    let work = PendingWork()
    #expect(await work.isIdle)
    try await work.waitUntilIdle(timeout: 0.2)
  }

  @Test func workThatEndsLetsTheWaiterThrough() async throws {
    let work = PendingWork()
    await work.begin()
    #expect(!(await work.isIdle))

    let release = Task {
      try await Task.sleep(for: .milliseconds(100))
      await work.end()
    }
    try await work.waitUntilIdle(timeout: 10)
    try await release.value
    #expect(await work.isIdle)
  }

  @Test func workThatNeverEndsTimesOut() async throws {
    let work = PendingWork()
    await work.begin()
    do {
      try await work.waitUntilIdle(timeout: 0.2)
      Issue.record("pending work did not time out")
    } catch {
      #expect(error as? PendingWorkError == .timedOut)
    }
  }
}
