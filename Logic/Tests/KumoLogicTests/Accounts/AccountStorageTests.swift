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
      domainIdentifier: record.domainIdentifier,
      options: HarnessOptions(
        server: harness.server,
        sessions: harness.sessions,
        manager: harness.manager,
      )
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

  @Test("PANEL-8: sign-in survives a failed storage read and a later event fills it")
  func signInSurvivesStorageFailure() async throws {
    let harness = try makeStorageHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }

    let record = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    #expect(await harness.engine.isSignedIn)
    let current = await harness.engine.currentPanelAccount
    let panelAccount = try #require(current)
    #expect(panelAccount.email == record.email)
    #expect(panelAccount.storage == nil)
    #expect(panelAccount.storageState == nil)

    harness.factory.mega.setStorageReadsFail(false)
    harness.factory.mega.emit(.orange)
    let update = await waitForStorageState(.orange, from: harness.engine)
    #expect(update?.storageState == .orange)
    #expect(update?.storage == harness.fixture.accountDetails)
  }

  @Test("PANEL-8: resume survives a failed storage read and a later event fills it")
  func resumeSurvivesStorageFailure() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let record = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )

    let factory = StorageFailingFactory(server: harness.server)
    let resumed = AccountEngine(
      domainIdentifier: record.domainIdentifier,
      paths: .init(store: harness.storeDirectory, downloads: harness.downloadsBase),
      ports: .init(
        megaFactory: factory,
        registry: harness.registry,
        sessions: harness.sessions,
        fileProvider: harness.manager
      ),
      clock: harness.clock
    )
    try await resumed.resume(record)
    #expect(await resumed.isSignedIn)
    let current = await resumed.currentPanelAccount
    let panelAccount = try #require(current)
    #expect(panelAccount.email == record.email)
    #expect(panelAccount.storage == nil)
    #expect(panelAccount.storageState == nil)

    factory.mega.setStorageReadsFail(false)
    factory.mega.emit(.orange)
    let update = await waitForStorageState(.orange, from: resumed)
    #expect(update?.storageState == .orange)
    #expect(update?.storage == harness.fixture.accountDetails)
  }

  @Test("PANEL-9: an Account has a chip and footer row before resume and after a failed resume")
  func accountWithoutStorageStillAppears() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let record = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )

    assertShownWithoutStorage(PanelAccount(record: record), email: record.email)

    let failed = try makeHarness(
      directory: harness.directory,
      domainIdentifier: record.domainIdentifier,
      options: HarnessOptions(
        server: harness.server,
        fetchError: .mega(code: -2, message: "network"),
        sessions: harness.sessions,
        manager: harness.manager,
      )
    )
    await #expect(throws: MegaError.self) {
      try await failed.engine.resume(record)
    }
    assertShownWithoutStorage(PanelAccount(record: record), email: record.email)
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

private struct StorageHarness {
  let directory: URL
  let fixture: MegaFixture
  let factory: StorageFailingFactory
  let engine: AccountEngine
}

private func makeStorageHarness() throws -> StorageHarness {
  let directory = try makeTemporaryDirectory("storage-failing")
  let fixture = MegaFixtures.firstAccount
  let server = FakeMegaServer(
    accounts: [FakeMegaAccount(fixture: fixture, password: MegaFixtures.fakePassword)]
  )
  let storeDirectory = directory.appendingPathComponent("ItemStore", isDirectory: true)
  let downloads = directory.appendingPathComponent("Downloads", isDirectory: true)
  let factory = StorageFailingFactory(server: server)
  let engine = AccountEngine(
    paths: .init(store: storeDirectory, downloads: downloads),
    ports: .init(
      megaFactory: factory,
      registry: AccountRegistry(url: directory.appendingPathComponent("Accounts.json")),
      sessions: RecordingSessionStore(),
      fileProvider: RecordingFileProviderManager(storeDirectory: storeDirectory)
    ),
    clock: ManualKumoClock()
  )
  return StorageHarness(
    directory: directory,
    fixture: fixture,
    factory: factory,
    engine: engine
  )
}

private func waitForStorageState(
  _ state: MegaStorageState,
  from engine: AccountEngine
) async -> PanelAccount? {
  let changes = engine.panelAccountChanges
  return await withTaskGroup(of: PanelAccount?.self) { group in
    group.addTask {
      var iterator = changes.makeAsyncIterator()
      while let next = await iterator.next() {
        if next.storageState == state {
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
}

private func assertShownWithoutStorage(_ account: PanelAccount, email: String) {
  let snapshot = StatusModel.snapshot(
    PanelInput(
      accounts: [account],
      banners: [],
      paused: false,
      selectedChip: .all,
      showAllBanners: false
    )
  )
  #expect(snapshot.chips.map(\.title) == ["All", email])
  #expect(snapshot.footer.count == 1)
  #expect(snapshot.footer[0].email == email)
  #expect(snapshot.footer[0].storageUsed == nil)
  #expect(snapshot.footer[0].fraction == nil)
  #expect(snapshot.footer[0].tone == .normal)
}

/// Forwards everything to the fake except the storage reads, which fail as a
/// rate limit or transient MEGA error would.
