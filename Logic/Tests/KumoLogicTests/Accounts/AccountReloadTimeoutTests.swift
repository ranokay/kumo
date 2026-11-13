import Foundation
import KumoLogic
import KumoMegaFake
import Testing

/// A reload's wait resumes on three paths: its reconciliation, the timeout
/// when the `NULL` never comes, and shutdown. A reload that was given up on,
/// or a change batch that could not be written, leaves the store owing a
/// reconciliation, which the next wake or resume pays.
@Suite("Account reload timeout")
struct AccountReloadTimeoutTests {
  private let reload = AccountReloadTests()

  @Test("a reload whose NULL never comes times out, records the debt and returns to live")
  func aReloadThatNeverEndsTimesOut() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let session = try await reload.signedIn(harness)

    // MEGA starts a reload and its `NULL` never arrives.
    harness.server.beginServerReload(for: session.email)
    try await waitForSleepers(harness.clock, count: 1)
    // The reload supersedes this change, so the applier drops it.
    let writer = try await reload.secondWriter(harness)
    _ = try await writer.rename(harness.fixture.fileHandle, to: "during-reload.csv")

    let forced = Task { try await harness.engine.forceReload() }
    try await waitForSleepers(harness.clock, count: 2)
    harness.clock.advance(by: AccountEngine.reloadTimeout)

    await #expect(throws: AccountEngine.ReloadError.timedOut) {
      try await forced.value
    }
    #expect(owesReconcile(harness, session), "the abandoned reload recorded no debt")
    #expect(
      try session.reader.item(at: ["Documents", "during-reload.csv"]) == nil,
      "the dropped change reached the store without a reconciliation")

    // The feed is live again: a later change is written, not dropped.
    let later = try await uploadAsSecondWriter(harness, name: "after-timeout.txt")
    let row = try await reload.requireRow(
      session.reader, ["Documents", "after-timeout.txt"],
      "a change after the timeout was still dropped")
    #expect(row.handle == later.handle)
  }

  @Test("a wake pays the debt an abandoned reload left")
  func aWakeReconcilesAfterAnAbandonedReload() async throws {
    let mac = FakeMac()
    let harness = try makeHarness(options: HarnessOptions(macEvents: mac))
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let session = try await reload.signedIn(harness)
    try await waitForSubscribers(mac)
    let budget = try #require(try session.reader.item(at: ["Documents", "budget.csv"]))

    harness.server.beginServerReload(for: session.email)
    try await waitForSleepers(harness.clock, count: 1)
    let writer = try await reload.secondWriter(harness)
    _ = try await writer.rename(harness.fixture.fileHandle, to: "during-reload.csv")
    harness.clock.advance(by: AccountEngine.reloadTimeout)
    try await waitUntil("the reload was never abandoned") { owesReconcile(harness, session) }
    #expect(try session.reader.item(at: ["Documents", "during-reload.csv"]) == nil)

    mac.emit(.woke)

    let row = try await reload.requireRow(
      session.reader, ["Documents", "during-reload.csv"],
      "the wake did not reconcile the change the abandoned reload dropped")
    #expect(row.identifier == budget.identifier, "the reconciliation changed the identifier")
    try await waitUntil("the reconciliation left the debt recorded") {
      !owesReconcile(harness, session)
    }
  }

  @Test("a store that owes a reconciliation reconciles on resume")
  func resumePaysARecordedDebt() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let session = try await reload.signedIn(harness)
    let budget = try #require(try session.reader.item(at: ["Documents", "budget.csv"]))

    // The store misses a change, as after a batch whose write failed before a
    // quit, and the last run recorded that.
    try await reload.pausedWriter(harness, email: session.email, renameTo: "missed.csv")
    await harness.engine.shutdown()
    FileManager.default.createFile(atPath: markerPath(harness, session), contents: nil)

    let resumed = try makeHarness(
      directory: harness.directory,
      domainIdentifier: session.record.domainIdentifier,
      clock: harness.clock,
      options: HarnessOptions(
        server: harness.server,
        sessions: harness.sessions,
        manager: harness.manager,
      )
    )
    try await resumed.engine.resume(session.record)

    let row = try #require(
      try session.reader.item(at: ["Documents", "missed.csv"]),
      "resume did not reconcile a store that owed it")
    #expect(row.identifier == budget.identifier)
    #expect(!owesReconcile(harness, session), "the reconciliation left the debt recorded")
  }

  @Test("a shutdown during a reload's wait fails it")
  func shutdownFailsTheWait() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let session = try await reload.signedIn(harness)

    harness.server.beginServerReload(for: session.email)
    try await waitForSleepers(harness.clock, count: 1)
    let forced = Task { try await harness.engine.forceReload() }
    try await waitForSleepers(harness.clock, count: 2)

    await harness.engine.shutdown()

    await #expect(throws: AccountEngine.ReloadError.shutDown) {
      try await forced.value
    }
  }

  private func markerPath(_ harness: Harness, _ session: AccountReloadTests.SignedIn) -> String {
    harness.engine.storeURL(for: session.record.domainIdentifier).path + ".needs-reconcile"
  }

  private func owesReconcile(
    _ harness: Harness, _ session: AccountReloadTests.SignedIn
  ) -> Bool {
    FileManager.default.fileExists(atPath: markerPath(harness, session))
  }

  /// Waits for `count` reload limits. Other timers, such as a change signal's
  /// 1 second, don't count: advancing past the limit before the forced
  /// reload's own wait starts would leave that wait with nothing to end it.
  private func waitForSleepers(_ clock: ManualKumoClock, count: Int) async throws {
    let limit = AccountEngine.reloadTimeout
    try await waitUntil("the clock never reached \(count) reload limits") {
      clock.sleeperCount(wakingAfter: limit) >= count
    }
  }

  private func waitForSubscribers(_ mac: FakeMac) async throws {
    try await waitUntil("the engine never subscribed to the fake Mac") {
      mac.subscriberCount >= 1
    }
  }

  private func waitUntil(_ failure: Comment, _ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record(failure)
  }
}
