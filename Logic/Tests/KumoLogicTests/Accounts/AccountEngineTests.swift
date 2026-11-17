import Foundation
import KumoLogic
import KumoMegaFake
import Synchronization
import Testing

@Suite("Account engine")
struct AccountEngineTests {
  /// BROWSE-1: the full fetch fills the store before the Drive's domain is added.
  @Test func signInFillsTheStoreBeforeAddingTheDomain() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }

    let record = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )

    #expect(record.email == harness.fixture.account.email)
    #expect(record.userHandle == harness.fixture.account.userHandle)
    #expect(UUID(uuidString: record.domainIdentifier) != nil)

    let adds = harness.manager.adds
    #expect(adds.count == 1)
    #expect(adds.first?.identifier == record.domainIdentifier)
    #expect(adds.first?.displayName == harness.fixture.account.email)
    #expect(adds.first?.itemCountAtAdd == harness.fixture.nodes.count - 1)
    #expect(harness.manager.domains == [record.domainIdentifier])

    let reader = ItemStoreReader(url: harness.engine.storeURL(for: record.domainIdentifier))
    #expect(try reader.itemCount() == harness.fixture.nodes.count - 1)
    #expect(try reader.rootHandle() == harness.fixture.rootHandle)
    #expect(try harness.sessions.token(for: record.userHandle) != nil)
    #expect(try harness.registry.load() == [record])
    #expect(harness.server.sessionCount() == 1)
  }

  @Test func eachSignInMintsANewDomainIdentifierAndStore() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }

    let first = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    let secondDirectory = try makeTemporaryDirectory("engine-second")
    defer { try? FileManager.default.removeItem(at: secondDirectory) }
    let secondHarness = try makeHarness(
      directory: secondDirectory,
      options: HarnessOptions(
        server: harness.server,
      )
    )
    let second = try await secondHarness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )

    #expect(first.domainIdentifier != second.domainIdentifier)
    #expect(harness.manager.adds.count == 1)
    #expect(secondHarness.manager.adds.count == 1)
    #expect(
      FileManager.default.fileExists(
        atPath: harness.engine.storeURL(for: first.domainIdentifier).path))
    #expect(
      FileManager.default.fileExists(
        atPath: secondHarness.engine.storeURL(for: second.domainIdentifier).path))
  }

  @Test func signingInAnExistingAccountKeepsItsState() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }

    let record = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    let token = try #require(
      try harness.sessions.token(for: harness.fixture.account.userHandle))

    let second = try makeHarness(
      directory: harness.directory,
      options: HarnessOptions(
        server: harness.server,
        sessions: harness.sessions,
        manager: harness.manager,
      )
    )
    await #expect(throws: AccountEngine.Failure.accountAlreadyAdded(harness.fixture.account.email))
    {
      _ = try await second.engine.signIn(
        email: harness.fixture.account.email,
        password: MegaFixtures.fakePassword
      )
    }

    #expect(try harness.sessions.token(for: harness.fixture.account.userHandle) == token)
    #expect(try harness.registry.load() == [record])
    #expect(
      FileManager.default.fileExists(
        atPath: harness.engine.storeURL(for: record.domainIdentifier).path))
    #expect(harness.server.sessionCount() == 1)
    #expect(harness.manager.adds.count == 1)
    #expect(second.factory.discardedDomainIdentifiers == second.factory.madeDomainIdentifiers)
  }

  /// BROWSE-1: a failed fetch adds no Drive and logs its Session out.
  @Test func aFailedFetchAddsNoDomainAndLogsOut() async throws {
    let harness = try makeHarness(
      options: HarnessOptions(
        fetchError: .mega(code: -2, message: "network"),
      )
    )
    defer { try? FileManager.default.removeItem(at: harness.directory) }

    await #expect(throws: MegaError.self) {
      _ = try await harness.engine.signIn(
        email: harness.fixture.account.email,
        password: MegaFixtures.fakePassword
      )
    }

    #expect(harness.manager.adds.isEmpty)
    #expect(try harness.registry.load().isEmpty)
    #expect(try harness.sessions.token(for: harness.fixture.account.userHandle) == nil)
    #expect(harness.server.sessionCount() == 0, "the orphan Session was not logged out")
    #expect(try storeFiles(in: harness.directory.appendingPathComponent("ItemStore")).isEmpty)
    #expect(harness.factory.madeDomainIdentifiers.count == 1)
    #expect(harness.factory.discardedDomainIdentifiers == harness.factory.madeDomainIdentifiers)
  }

  /// ACCOUNT-3: a wrong password stores no Session, item store or Drive.
  @Test func aWrongPasswordStoresNothingAndMintsNoSession() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }

    await #expect(throws: MegaError.invalidCredentials) {
      _ = try await harness.engine.signIn(
        email: harness.fixture.account.email,
        password: "not-the-password"
      )
    }

    #expect(harness.server.sessionCount() == 0)
    #expect(harness.manager.adds.isEmpty)
    #expect(try harness.registry.load().isEmpty)
    #expect(try harness.sessions.token(for: harness.fixture.account.userHandle) == nil)
    #expect(try storeFiles(in: harness.directory.appendingPathComponent("ItemStore")).isEmpty)
    #expect(harness.factory.discardedDomainIdentifiers.count == 1)
  }

  /// ACCOUNT-4: a relaunch resumes from the Session without the password.
  @Test func resumeFetchesWithoutRebuildingTheStore() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }

    let record = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    let reader = ItemStoreReader(url: harness.engine.storeURL(for: record.domainIdentifier))
    let before = try reader.allItems(after: nil, limit: 100)
    let anchorBefore = try reader.anchor()

    let resumed = try makeHarness(
      directory: harness.directory,
      domainIdentifier: record.domainIdentifier,
      options: HarnessOptions(
        server: harness.server,
        fetchError: nil,
        sessions: harness.sessions,
        manager: harness.manager,
      )
    )
    try await resumed.engine.resume(record)

    let after = try ItemStoreReader(url: resumed.engine.storeURL(for: record.domainIdentifier))
      .allItems(after: nil, limit: 100)
    #expect(after == before, "resume rewrote rows or minted new identifiers")
    #expect(
      try ItemStoreReader(
        url: resumed.engine.storeURL(for: record.domainIdentifier)
      ).anchor() == anchorBefore, "resume changed the store's epoch or anchor")
    #expect(resumed.factory.madeDomainIdentifiers == [record.domainIdentifier])
    #expect(await resumed.engine.isSignedIn)
    #expect(try await resumed.engine.rootNode().handle == harness.fixture.rootHandle)
    #expect(resumed.manager.adds.count == 1, "resume added an existing domain again")
    #expect(resumed.server.sessionCount() == 1)
  }

  @Test func oneMegaClientServesSignInAndLaterCalls() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }

    let record = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    #expect(harness.factory.madeDomainIdentifiers == [record.domainIdentifier])
    #expect(await harness.engine.isSignedIn)

    let root = try await harness.engine.rootNode()
    #expect(root.handle == harness.fixture.rootHandle)
    #expect(harness.factory.madeDomainIdentifiers.count == 1, "a later call made another client")
  }

  @Test func resumeAddsADomainThatDisappeared() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }

    let record = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    harness.manager.removeDomain(identifier: record.domainIdentifier)

    try await harness.engine.resume(record)

    #expect(harness.manager.domains == [record.domainIdentifier])
    let last = try #require(harness.manager.adds.last)
    #expect(last.identifier == record.domainIdentifier)
    #expect(last.displayName == record.email)
    #expect(last.itemCountAtAdd == harness.fixture.nodes.count - 1)
  }

  @Test func resumeWithoutASessionFails() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let record = AccountRecord(
      userHandle: harness.fixture.account.userHandle,
      email: harness.fixture.account.email,
      domainIdentifier: harness.engine.domainIdentifier
    )

    await #expect(throws: AccountEngine.Failure.sessionMissing(record.userHandle)) {
      try await harness.engine.resume(record)
    }
  }

  /// ACCOUNT-5: a two-factor Account's sign-in without a code reports that a
  /// code is needed and stores no Session, item store or Drive.
  @Test func aTwoFactorSignInWithoutACodeAsksForOneAndStoresNothing() async throws {
    let harness = try makeTwoFactorHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }

    await #expect(throws: MegaError.twoFactorRequired) {
      _ = try await harness.engine.signIn(
        email: harness.fixture.account.email,
        password: MegaFixtures.fakePassword
      )
    }

    #expect(harness.server.sessionCount() == 0)
    #expect(harness.manager.adds.isEmpty)
    #expect(try harness.registry.load().isEmpty)
    #expect(try harness.sessions.token(for: harness.fixture.account.userHandle) == nil)
    #expect(try storeFiles(in: harness.directory.appendingPathComponent("ItemStore")).isEmpty)
    #expect(harness.factory.discardedDomainIdentifiers == harness.factory.madeDomainIdentifiers)
  }

  /// ACCOUNT-6: a wrong two-factor code shows an error and stores nothing.
  @Test func aWrongTwoFactorCodeStoresNothing() async throws {
    let harness = try makeTwoFactorHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }

    await #expect(throws: MegaError.twoFactorCodeIncorrect) {
      _ = try await harness.engine.signIn(
        email: harness.fixture.account.email,
        password: MegaFixtures.fakePassword,
        code: "000000"
      )
    }

    #expect(harness.server.sessionCount() == 0)
    #expect(harness.manager.adds.isEmpty)
    #expect(try harness.registry.load().isEmpty)
    #expect(try harness.sessions.token(for: harness.fixture.account.userHandle) == nil)
    #expect(try storeFiles(in: harness.directory.appendingPathComponent("ItemStore")).isEmpty)
    #expect(harness.factory.discardedDomainIdentifiers == harness.factory.madeDomainIdentifiers)
  }

  /// ACCOUNT-7: the right two-factor code signs in.
  @Test func theRightTwoFactorCodeSignsIn() async throws {
    let harness = try makeTwoFactorHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }

    let record = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword,
      code: twoFactorCode
    )

    #expect(record.userHandle == harness.fixture.account.userHandle)
    #expect(record.email == harness.fixture.account.email)
    #expect(harness.server.sessionCount() == 1)
    #expect(harness.manager.adds.count == 1)
    #expect(harness.manager.adds.last?.identifier == record.domainIdentifier)
    #expect(try harness.registry.load() == [record])
    #expect(try harness.sessions.token(for: record.userHandle) != nil)
    #expect(
      try ItemStoreReader(url: harness.engine.storeURL(for: record.domainIdentifier))
        .itemCount() == harness.fixture.nodes.count - 1
    )
    #expect(try await harness.engine.rootNode().handle == harness.fixture.rootHandle)
    #expect(await harness.engine.isSignedIn)
  }

  /// MEGA checks the password first, so a wrong password never reaches the
  /// code step of a two-factor Account.
  @Test func aTwoFactorAccountRefusesAWrongPasswordBeforeItsCode() async throws {
    let harness = try makeTwoFactorHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }

    await #expect(throws: MegaError.invalidCredentials) {
      _ = try await harness.engine.signIn(
        email: harness.fixture.account.email,
        password: "not-the-password"
      )
    }

    #expect(harness.server.sessionCount() == 0)
  }

  private func makeTwoFactorHarness() throws -> Harness {
    let server = FakeMegaServer(
      accounts: [
        FakeMegaAccount(
          fixture: MegaFixtures.firstAccount,
          password: MegaFixtures.fakePassword,
          twoFactorCode: twoFactorCode
        )
      ])
    return try makeHarness(options: HarnessOptions(server: server))
  }

  private var twoFactorCode: String { "481516" }

  private func storeFiles(in directory: URL) throws -> [String] {
    guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
    return try FileManager.default.contentsOfDirectory(atPath: directory.path)
  }
}

struct Harness {
  let directory: URL
  let fixture: MegaFixture
  let server: FakeMegaServer
  let factory: RecordingMegaFactory
  let manager: RecordingFileProviderManager
  let sessions: RecordingSessionStore
  let registry: AccountRegistry
  let engine: AccountEngine
  let clock: ManualKumoClock
  let downloadsDirectory: URL
  let downloadsBase: URL
  let uploadsDirectory: URL
  let uploadsBase: URL
  let storeDirectory: URL
  let sleepPrevention: any UploadSleepPrevention
  let notifier: any Notifying

  var sleepPreventionActive: Int {
    (sleepPrevention as? RecordingUploadSleepPrevention)?.activeCount ?? 0
  }
}

struct HarnessOptions {
  var server: FakeMegaServer?
  var fetchError: MegaError?
  var sessions: RecordingSessionStore?
  var manager: RecordingFileProviderManager?
  var macEvents: any MacEvents = NoMacEvents()
  var sleepPrevention: RecordingUploadSleepPrevention?
  var notifier: RecordingNotifier?
}

/// Records the upload sleep assertion's active count.
final class RecordingUploadSleepPrevention: UploadSleepPrevention, @unchecked Sendable {
  private let lock = NSLock()
  private var active = 0
  private(set) var started = 0
  private(set) var finished = 0

  var activeCount: Int {
    lock.lock()
    defer { lock.unlock() }
    return active
  }

  func uploadStarted() {
    lock.lock()
    active += 1
    started += 1
    lock.unlock()
  }

  func uploadFinished() {
    lock.lock()
    active = max(0, active - 1)
    finished += 1
    lock.unlock()
  }
}

/// Records the notification events the engine sends.
final class RecordingNotifier: Notifying, @unchecked Sendable {
  private let storage = Mutex<[NotificationEvent]>([])

  var events: [NotificationEvent] {
    storage.withLock { $0 }
  }

  // swiftlint:disable:next async_without_await
  func notify(_ event: NotificationEvent) async {
    storage.withLock { $0.append(event) }
  }
}

func makeHarness(
  directory: URL? = nil,
  domainIdentifier: String? = nil,
  clock: ManualKumoClock? = nil,
  fixture: MegaFixture = MegaFixtures.firstAccount,
  options: HarnessOptions = HarnessOptions()
) throws -> Harness {
  let root = try directory ?? makeTemporaryDirectory("engine")
  let server =
    options.server
    ?? FakeMegaServer(
      accounts: [
        FakeMegaAccount(fixture: fixture, password: MegaFixtures.fakePassword)
      ])
  let factory = RecordingMegaFactory(server: server, fetchError: options.fetchError)
  let storeDirectory = root.appendingPathComponent("ItemStore", isDirectory: true)
  let downloadsBase = root.appendingPathComponent("Downloads", isDirectory: true)
  let uploadsBase = root.appendingPathComponent("Uploads", isDirectory: true)
  let manager =
    options.manager ?? RecordingFileProviderManager(storeDirectory: storeDirectory)
  let sessions = options.sessions ?? RecordingSessionStore()
  let registry = AccountRegistry(url: root.appendingPathComponent("Accounts.json"))
  let clock = clock ?? ManualKumoClock()
  let sleepPrevention =
    options.sleepPrevention ?? RecordingUploadSleepPrevention()
  let notifier = options.notifier ?? RecordingNotifier()
  let engine = AccountEngine(
    domainIdentifier: domainIdentifier,
    paths: .init(
      store: storeDirectory, downloads: downloadsBase, uploads: uploadsBase),
    ports: .init(
      megaFactory: factory,
      registry: registry,
      sessions: sessions,
      fileProvider: manager,
      sleepPrevention: sleepPrevention,
      notifier: notifier
    ),
    clock: clock,
    macEvents: options.macEvents
  )
  return Harness(
    directory: root,
    fixture: fixture,
    server: server,
    factory: factory,
    manager: manager,
    sessions: sessions,
    registry: registry,
    engine: engine,
    clock: clock,
    downloadsDirectory: downloadsBase.appendingPathComponent(
      engine.domainIdentifier, isDirectory: true),
    downloadsBase: downloadsBase,
    uploadsDirectory: uploadsBase.appendingPathComponent(
      engine.domainIdentifier, isDirectory: true),
    uploadsBase: uploadsBase,
    storeDirectory: storeDirectory,
    sleepPrevention: sleepPrevention,
    notifier: notifier
  )
}

/// A Mac a logic test drives by hand. The engine subscribes after sign-in or
/// resume, as it does to `SystemMacEvents`.
final class FakeMac: MacEvents, @unchecked Sendable {
  private let broadcaster = MacEventBroadcaster()

  func events() -> AsyncStream<MacEvent> {
    broadcaster.events()
  }

  func emit(_ event: MacEvent) {
    broadcaster.send(event)
  }

  var subscriberCount: Int {
    broadcaster.subscriberCount
  }
}
