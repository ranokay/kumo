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
    let mac = FakeMac()
    let harness = try makeHarness(macEvents: mac)
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let record = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    try await waitForSubscribers(mac)
    let reader = ItemStoreReader(url: harness.engine.storeURL(for: record.domainIdentifier))

    harness.server.pauseChangeDelivery(for: harness.fixture.account.email)
    let writer = try await secondWriter(harness, name: "after-wake.txt")
    mac.emit(.woke)

    let row = try #require(
      await waitForRow(reader, ["Documents", "after-wake.txt"]),
      "the wake catch-up brought in no row")
    #expect(row.handle == writer.handle)
    #expect(harness.server.catchUpCount(for: harness.fixture.account.email) == 1)
  }

  @Test("FEED-2: a network change catch-up brings in changes made meanwhile")
  func networkCatchUp() async throws {
    let mac = FakeMac()
    let harness = try makeHarness(macEvents: mac)
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let record = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    try await waitForSubscribers(mac)
    let reader = ItemStoreReader(url: harness.engine.storeURL(for: record.domainIdentifier))

    harness.server.pauseChangeDelivery(for: harness.fixture.account.email)
    let writer = try await secondWriter(harness, name: "after-network.txt")
    mac.emit(.networkRestored)

    let row = try #require(
      await waitForRow(reader, ["Documents", "after-network.txt"]),
      "the network catch-up brought in no row")
    #expect(row.handle == writer.handle)
    #expect(harness.server.catchUpCount(for: harness.fixture.account.email) == 1)
  }

  @Test("sign-in and resume run no catch-up by themselves")
  func launchAddsNothingExtra() async throws {
    let mac = FakeMac()
    let harness = try makeHarness(macEvents: mac)
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let record = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    try await waitForSubscribers(mac)
    try await Task.sleep(for: .milliseconds(100))
    #expect(harness.server.catchUpCount(for: harness.fixture.account.email) == 0)

    let resumed = try makeHarness(
      directory: harness.directory,
      server: harness.server,
      sessions: harness.sessions,
      manager: harness.manager,
      domainIdentifier: record.domainIdentifier,
      clock: harness.clock,
      macEvents: mac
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
    let harness = try makeHarness(macEvents: mac)
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    _ = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    try await waitForSubscribers(mac)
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
    let firstHarness = try makeHarness(
      server: server, clock: clock, fixture: first, macEvents: mac)
    let secondHarness = try makeHarness(
      server: server, clock: clock, fixture: second, macEvents: mac)
    defer {
      try? FileManager.default.removeItem(at: firstHarness.directory)
      try? FileManager.default.removeItem(at: secondHarness.directory)
    }
    _ = try await firstHarness.engine.signIn(
      email: first.account.email, password: MegaFixtures.fakePassword)
    let secondRecord = try await secondHarness.engine.signIn(
      email: second.account.email, password: MegaFixtures.fakePassword)
    try await waitForSubscribers(mac, count: 2)

    server.pauseChangeDelivery(for: second.account.email)
    let writer = try await secondWriter(secondHarness, name: "second-account.txt")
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
  func waitForSubscribers(
    _ mac: FakeMac,
    count: Int = 1,
    timeout: TimeInterval = 2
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
    timeout: TimeInterval = 2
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

  func waitForRow(
    _ reader: ItemStoreReader,
    _ path: [String],
    timeout: TimeInterval = 2
  ) async -> StoredItem? {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let row = try? reader.item(at: path) {
        return row
      }
      try? await Task.sleep(for: .milliseconds(5))
    }
    return nil
  }

  /// A second client of the same fake server, signed in and fetched, so its
  /// writes arrive as another device's change.
  func secondWriter(_ harness: Harness, name: String) async throws -> MegaNode {
    let client = FakeMega(server: harness.server)
    _ = try await client.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    try await client.fetchNodes { _ in
      // The test does not need fetch progress.
    }
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-catchup-\(UUID().uuidString)")
    try Data("change".utf8).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let node = try await client.uploadFile(
      at: url,
      named: name,
      in: harness.fixture.folderHandle
    )
    try? await client.logout()
    return node
  }
}
