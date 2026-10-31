import Foundation
import KumoLogic
import KumoMegaFake
import Testing

/// ADR-0004's capture and signal: a batch reaches the store on the SDK thread,
/// and the working-set signal comes one second later with one per Drive.
@Suite("Account change feed")
struct AccountChangeSignalTests {
  @Test("FEED-9: the working-set signal waits one second and coalesces")
  func signalWaitsOneSecond() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let record = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    let reader = ItemStoreReader(url: harness.engine.storeURL(for: record.domainIdentifier))
    let writer = try await secondWriter(harness, name: "first.txt")

    try await waitUntil { (try? reader.item(at: ["Documents", "first.txt"])) != nil }
    #expect(writer.handle != MegaHandle(0))
    try await waitForSleeper(harness.clock)
    #expect(harness.manager.workingSetSignals.isEmpty, "the signal came before its second")

    harness.clock.advance(by: 0.9)
    try await Task.sleep(for: .milliseconds(20))
    #expect(harness.manager.workingSetSignals.isEmpty)

    harness.clock.advance(by: 0.1)
    #expect(await harness.manager.waitForWorkingSetSignals(1))
    #expect(harness.manager.workingSetSignals == [record.domainIdentifier])

    // Two changes inside the next second still make one signal.
    _ = try await secondWriter(harness, name: "second.txt")
    _ = try await secondWriter(harness, name: "third.txt")
    try await Task.sleep(for: .milliseconds(50))
    harness.clock.advance(by: 1)
    #expect(await harness.manager.waitForWorkingSetSignals(2))
    try await Task.sleep(for: .milliseconds(50))
    #expect(harness.manager.workingSetSignals.count == 2, "a burst made more than one signal")
  }

  @Test("FEED-9: at most one working-set signal is in flight")
  func oneSignalInFlight() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    _ = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    harness.manager.holdWorkingSetSignals()

    _ = try await secondWriter(harness, name: "held.txt")
    try await waitForSleeper(harness.clock)
    harness.clock.advance(by: 1)
    #expect(await harness.manager.waitForWorkingSetSignals(1))

    _ = try await secondWriter(harness, name: "during.txt")
    try await Task.sleep(for: .milliseconds(50))
    #expect(harness.manager.maxSignalsInFlight == 1)
    #expect(harness.manager.workingSetSignals.count == 1)

    harness.manager.releaseWorkingSetSignals()
    try await waitForSleeper(harness.clock)
    harness.clock.advance(by: 1)
    #expect(await harness.manager.waitForWorkingSetSignals(2))
    #expect(harness.manager.maxSignalsInFlight == 1, "two signals overlapped")
  }

  @Test("FEED-9: a failed working-set signal retries and keeps the generation")
  func failedSignalRetries() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    _ = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    harness.manager.failSignals = true

    _ = try await secondWriter(harness, name: "retry.txt")
    try await waitForSleeper(harness.clock)
    harness.clock.advance(by: 1)
    #expect(await harness.manager.waitForWorkingSetSignals(1))

    try await waitForSleeper(harness.clock)
    harness.clock.advance(by: 1)
    #expect(await harness.manager.waitForWorkingSetSignals(2))

    try await waitForSleeper(harness.clock)
    harness.manager.failSignals = false
    harness.clock.advance(by: 1)
    #expect(await harness.manager.waitForWorkingSetSignals(3))

    try await Task.sleep(for: .milliseconds(50))
    #expect(
      harness.manager.workingSetSignals.count == 3, "a failed signal was treated as delivered")
  }

  @Test("FEED-9: a failed working-set signal keeps retrying after the fast attempts")
  func failedSignalKeepsRetrying() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    _ = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    harness.manager.failSignals = true

    _ = try await secondWriter(harness, name: "recover.txt")
    for _ in 1...5 {
      try await waitForSleeper(harness.clock)
      harness.clock.advance(by: 1)
    }
    #expect(await harness.manager.waitForWorkingSetSignals(5))

    try await waitForSleeper(harness.clock)
    harness.manager.failSignals = false
    harness.clock.advance(by: 60)
    #expect(
      await harness.manager.waitForWorkingSetSignals(6),
      "the pending generation was abandoned after the fast attempts"
    )
  }

  @Test("FEED-9: waitUntilStable waits for a due working-set signal")
  func stabilityWaitsForSignal() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    _ = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )

    _ = try await secondWriter(harness, name: "stable.txt")
    try await waitForSleeper(harness.clock)

    let stable = Task { try await harness.engine.waitUntilStable(timeout: 30) }
    try await Task.sleep(for: .milliseconds(150))
    #expect(
      harness.manager.stabilizationCalls.isEmpty,
      "the system stabilization wait began before the working-set signal")

    harness.clock.advance(by: 1)
    _ = try await stable.value

    #expect(harness.manager.workingSetSignals.count == 1)
    #expect(harness.manager.stabilizationCalls.count == 1)
    #expect(
      harness.manager.events == ["signal", "stabilize"],
      "the signal and the system wait ran in the wrong order: \(harness.manager.events)")
  }

  @Test("FEED-10: a batch during sign-in's fetch is applied after the store write")
  func batchDuringSignInFetch() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let injected = makeNode(
      MegaHandle(0xD500), parent: harness.fixture.folderHandle,
      name: "during-signin.txt", kind: .file)
    harness.server.deliverDuringNextFetch(
      MegaNodeChangeBatch(changes: [MegaNodeChange(node: injected, isRemoved: false)])
    )

    let record = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )

    let reader = ItemStoreReader(url: harness.engine.storeURL(for: record.domainIdentifier))
    let row = try #require(try reader.item(at: ["Documents", "during-signin.txt"]))
    #expect(row.handle == injected.handle)
    #expect(row.sequence > 1, "the held batch did not take a journal number")
  }

  @Test("FEED-10: a batch during resume's fetch is applied to the existing store")
  func batchDuringResumeFetch() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let record = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )

    let resumed = try makeHarness(
      directory: harness.directory,
      server: harness.server,
      sessions: harness.sessions,
      manager: harness.manager,
      domainIdentifier: record.domainIdentifier,
      clock: harness.clock
    )
    let renamed = makeNode(
      harness.fixture.fileHandle,
      parent: harness.fixture.folderHandle,
      name: "renamed-during-resume.csv",
      kind: .file,
      size: 76
    )
    harness.server.deliverDuringNextFetch(
      MegaNodeChangeBatch(changes: [MegaNodeChange(node: renamed, isRemoved: false)])
    )
    try await resumed.engine.resume(record)

    let reader = ItemStoreReader(url: resumed.engine.storeURL(for: record.domainIdentifier))
    #expect(
      try reader.item(at: ["Documents", "renamed-during-resume.csv"])?.handle
        == harness.fixture.fileHandle)
    #expect(try reader.item(at: ["Documents", "budget.csv"]) == nil)
  }
}

extension AccountChangeSignalTests {
  /// A second client of the same fake server, signed in and fetched, so its
  /// writes arrive as another device's change.
  func secondWriter(_ harness: Harness, name: String) async throws -> MegaNode {
    let client = FakeMega(server: harness.server)
    _ = try await client.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    try await client.fetchNodes { _ in }
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-change-\(UUID().uuidString)")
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

  func waitUntil(
    timeout: TimeInterval = 2,
    _ condition: () -> Bool
  ) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if condition() {
        return
      }
      try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("condition never became true")
  }

  func waitForSleeper(_ clock: ManualKumoClock, timeout: TimeInterval = 2) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if clock.sleeperCount > 0 {
        return
      }
      try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("the signal task never slept on the clock")
  }

  func makeNode(
    _ handle: MegaHandle,
    parent: MegaHandle?,
    name: String,
    kind: MegaNodeKind,
    size: Int64 = 76
  ) -> MegaNode {
    MegaNode(
      handle: handle,
      parent: parent,
      name: name,
      kind: kind,
      size: kind == .file ? size : nil,
      creationDate: Date(timeIntervalSince1970: 1_792_118_600),
      modificationDate: kind == .file
        ? Date(timeIntervalSince1970: 1_792_118_600) : nil,
      fingerprint: nil
    )
  }
}
