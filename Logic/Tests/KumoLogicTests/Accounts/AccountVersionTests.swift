import Foundation
import KumoLogic
import KumoMegaFake
import Testing

/// ADR-0003's split case through the fake's two callbacks: one live item with
/// its original identifier, before the 1-second working-set signal (ADR-0004).
@Suite("Account versions")
struct AccountVersionTests {
  @Test(
    "FEED-13: split halves leave one live item with the original identifier",
    arguments: [
      (false, false), (false, true), (true, false), (true, true),
    ]
  )
  func splitHalvesKeepOneItem(versioning: Bool, newFirst: Bool) async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let record = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    let reader = ItemStoreReader(url: harness.engine.storeURL(for: record.domainIdentifier))
    let original = try #require(try reader.item(at: ["Documents", "budget.csv"]))
    let start = try reader.anchor()
    let before = try reader.itemCount()

    let email = harness.fixture.account.email
    harness.server.setSplitVersionChanges(true, newFirst: newFirst, for: email)
    let writer = FakeMega(server: harness.server)
    _ = try await writer.signIn(email: email, password: MegaFixtures.fakePassword)
    try await writer.fetchNodes { _ in }
    try await writer.setFileVersioning(versioning)
    let contents = Data("a second writer's version".utf8)
    let local = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-version-\(UUID().uuidString).txt")
    try contents.write(to: local)
    defer { try? FileManager.default.removeItem(at: local) }

    let new = try await writer.uploadFile(
      at: local,
      named: "budget.csv",
      in: harness.fixture.folderHandle
    )
    #expect(new.handle != original.handle, "the fake kept the handle")

    let row = try #require(try reader.item(original.identifier))
    #expect(row.identifier == original.identifier)
    #expect(row.handle == new.handle, "the row was not re-keyed to the new handle")
    #expect(row.size == Int64(contents.count))
    #expect(try reader.itemCount() == before, "an old Version became an item")
    let page = try reader.changes(
      after: start, current: try reader.anchor(), limit: 10)
    #expect(page.items.count == 1)
    #expect(page.items.first?.identifier == original.identifier)
    #expect(page.items.first?.handle == new.handle)
    #expect(
      !page.deleted.contains(original.identifier),
      "the item took a tombstone instead of keeping its identifier")

    try await waitForSleeper(harness.clock)
    #expect(harness.manager.workingSetSignals.isEmpty, "the signal came before its second")
    harness.clock.advance(by: 1)
    #expect(await harness.manager.waitForWorkingSetSignals(1))
    try? await writer.logout()
  }

  private func waitForSleeper(
    _ clock: ManualKumoClock,
    timeout: TimeInterval = 10
  ) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if clock.sleeperCount > 0 {
        return
      }
      try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("the signal task never slept on the clock")
  }
}
