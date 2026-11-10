import Foundation
import KumoLogic
import KumoMegaFake
import Testing

/// FEED-2 at the engine: a wake or a network change runs catch-up on each
/// Account, one catch-up per Account at a time, and a stuck Account does not
/// delay another.
@Suite("Account catch-up")
struct AccountCatchUpTests {
  @Test("FEED-2: a wake catch-up brings in changes made meanwhile")
  func wakeCatchUp() async throws {
    try await runCatchUpScenario(
      .woke,
      name: "after-wake.txt",
      message: "the wake catch-up brought in no row"
    )
  }

  @Test("FEED-2: a network change catch-up brings in changes made meanwhile")
  func networkCatchUp() async throws {
    try await runCatchUpScenario(
      .networkRestored,
      name: "after-network.txt",
      message: "the network catch-up brought in no row"
    )
  }

  private func runCatchUpScenario(
    _ event: MacEvent,
    name: String,
    message: Comment
  ) async throws {
    let mac = FakeMac()
    let (harness, record) = try await signedInHarness(mac)
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let reader = ItemStoreReader(url: harness.engine.storeURL(for: record.domainIdentifier))
    let email = harness.fixture.account.email

    harness.server.pauseChangeDelivery(for: email)
    let writer = try await uploadAsSecondWriter(harness, name: name)
    mac.emit(event)

    let row = try #require(await waitForRow(reader, ["Documents", name]), message)
    #expect(row.handle == writer.handle)
    #expect(harness.server.catchUpCount(for: email) == 1)
  }

  @Test("sign-in and resume run no catch-up by themselves")
  func launchAddsNothingExtra() async throws {
    let mac = FakeMac()
    let (harness, record) = try await signedInHarness(mac)
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    try await Task.sleep(for: .milliseconds(100))
    #expect(harness.server.catchUpCount(for: harness.fixture.account.email) == 0)

    let resumed = try makeHarness(
      directory: harness.directory,
      domainIdentifier: record.domainIdentifier,
      clock: harness.clock,
      options: HarnessOptions(
        server: harness.server,
        sessions: harness.sessions,
        manager: harness.manager,
        macEvents: mac,
      )
    )
    try await resumed.engine.resume(record)
    try await Task.sleep(for: .milliseconds(100))
    #expect(
      harness.server.catchUpCount(for: harness.fixture.account.email) == 0,
      "resume ran a catch-up")
  }

  @Test("one catch-up runs per Account until it times out")
  func catchUpsCoalesce() async throws {
    let mac = FakeMac()
    let (harness, _) = try await signedInHarness(mac)
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let email = harness.fixture.account.email
    harness.server.holdCatchups(for: email)

    mac.emit(.woke)
    try await waitForCatchUps(harness.server, email: email, count: 1)
    mac.emit(.networkRestored)
    mac.emit(.woke)
    try await Task.sleep(for: .milliseconds(100))
    #expect(harness.server.catchUpCount(for: email) == 1, "events stacked catch-ups")

    harness.clock.advance(by: AccountEngine.catchUpTimeout)
    try await Task.sleep(for: .milliseconds(50))
    mac.emit(.networkRestored)
    try await waitForCatchUps(harness.server, email: email, count: 2)
    harness.server.releaseCatchups(for: email)
  }

  @Test("a catch-up that times out on one Account does not delay another")
  func stuckCatchUpDoesNotDelayAnotherAccount() async throws {
    let first = MegaFixtures.firstAccount
    let second = MegaFixtures.secondAccount
    let server = FakeMegaServer(
      accounts: [
        FakeMegaAccount(fixture: first, password: MegaFixtures.fakePassword),
        FakeMegaAccount(fixture: second, password: MegaFixtures.fakePassword),
      ]
    )
    let mac = FakeMac()
    let clock = ManualKumoClock()
    let (firstHarness, _) = try await signedInHarness(
      mac, server: server, clock: clock, fixture: first)
    let (secondHarness, secondRecord) = try await signedInHarness(
      mac, server: server, clock: clock, fixture: second)
    defer {
      try? FileManager.default.removeItem(at: firstHarness.directory)
      try? FileManager.default.removeItem(at: secondHarness.directory)
    }
    try await waitForSubscribers(mac, count: 2)

    server.pauseChangeDelivery(for: second.account.email)
    let writer = try await uploadAsSecondWriter(
      secondHarness, name: "second-account.txt")
    server.holdCatchups(for: first.account.email)

    mac.emit(.woke)
    try await waitForCatchUps(server, email: first.account.email, count: 1)
    try await waitForCatchUps(server, email: second.account.email, count: 1)

    let reader = ItemStoreReader(
      url: secondHarness.engine.storeURL(for: secondRecord.domainIdentifier))
    let folderName = try #require(
      second.nodes.first { $0.handle == second.folderHandle }
    ).name
    let row = try #require(
      await waitForRow(reader, [folderName, "second-account.txt"]),
      "the second Account waited for the first Account's catch-up")
    #expect(row.handle == writer.handle, "the second Account caught up with the wrong change")

    // The first Account still needs its own timeout, and the second Account
    // already finished without the clock moving.
    #expect(clock.sleeperCount >= 1)
    server.releaseCatchups(for: first.account.email)
    clock.advance(by: AccountEngine.catchUpTimeout)
  }
}

extension AccountCatchUpTests {
  func signedInHarness(
    _ mac: FakeMac,
    server: FakeMegaServer? = nil,
    clock: ManualKumoClock? = nil,
    fixture: MegaFixture = MegaFixtures.firstAccount
  ) async throws -> (harness: Harness, record: AccountRecord) {
    let harness = try makeHarness(
      clock: clock,
      fixture: fixture,
      options: HarnessOptions(
        server: server,
        macEvents: mac,
      )
    )
    let record = try await harness.engine.signIn(
      email: fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    try await waitForSubscribers(mac)
    return (harness, record)
  }

  func waitForSubscribers(
    _ mac: FakeMac,
    count: Int = 1,
    timeout: TimeInterval = 10
  ) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if mac.subscriberCount >= count {
        return
      }
      try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("the engine never subscribed to the fake Mac")
  }

  func waitForCatchUps(
    _ server: FakeMegaServer,
    email: String,
    count: Int,
    timeout: TimeInterval = 10
  ) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if server.catchUpCount(for: email) >= count {
        return
      }
      try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("the Account made \(server.catchUpCount(for: email)) catch-up calls, not \(count)")
  }
}
