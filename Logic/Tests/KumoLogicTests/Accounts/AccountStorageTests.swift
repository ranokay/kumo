import Foundation
import KumoLogic
import KumoMegaFake
import Testing

@Suite("Account panel values")
struct AccountStorageTests {
  @Test("PANEL-8: sign-in publishes the Account's details and storage state")
  func signInPublishesStorage() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }

    let record = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    let current = await harness.engine.currentPanelAccount
    let panelAccount = try #require(current)
    #expect(
      panelAccount
        == PanelAccount(
          email: record.email,
          storage: harness.fixture.accountDetails,
          storageState: harness.fixture.storageState
        )
    )

    let snapshot = StatusModel.snapshot(
      PanelInput(
        accounts: [panelAccount],
        banners: [],
        paused: false,
        selectedChip: .all,
        showAllBanners: false
      )
    )
    let footer = try #require(snapshot.footer.first)
    #expect(footer.email == record.email)
    #expect(footer.storageUsed == harness.fixture.accountDetails.storageUsed)
    #expect(footer.storageTotal == harness.fixture.accountDetails.storageTotal)
  }

  @Test("PANEL-8: resume publishes the Account's details and storage state")
  func resumePublishesStorage() async throws {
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
      domainIdentifier: record.domainIdentifier
    )
    try await resumed.engine.resume(record)

    let current = await resumed.engine.currentPanelAccount
    let panelAccount = try #require(current)
    #expect(
      panelAccount
        == PanelAccount(
          email: record.email,
          storage: harness.fixture.accountDetails,
          storageState: harness.fixture.storageState
        )
    )
  }

  @Test("PANEL-8: a storage-state change republishes the Account")
  func storageStateChangeRepublishes() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    _ = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    let changes = harness.engine.panelAccountChanges
    harness.server.setStorageState(.orange, for: harness.fixture.account.email)

    let update = await withTaskGroup(of: PanelAccount?.self) { group in
      group.addTask {
        var iterator = changes.makeAsyncIterator()
        while let next = await iterator.next() {
          if next.storageState == .orange {
            return next
          }
        }
        return nil
      }
      group.addTask {
        try? await Task.sleep(for: .seconds(2))
        return nil
      }
      let value = await group.next() ?? nil
      group.cancelAll()
      return value
    }

    #expect(update?.storageState == .orange)
    #expect(update?.storage == harness.fixture.accountDetails)
    #expect(await harness.engine.currentPanelAccount?.storageState == .orange)
  }
}
