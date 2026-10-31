import Foundation

/// The per-Account core. It owns the sign-in and resume order, mints the domain
/// identifier, writes the item store and calls the File Provider manager
/// through its ports. It keeps the MEGA client it signed in or resumed with, so
/// later work for the Account reuses that client. The app builds one engine per
/// Account and forwards events.
public actor AccountEngine {
  public enum Failure: Error, Equatable, CustomStringConvertible {
    case sessionMissing(MegaHandle)
    case accountAlreadyAdded(String)
    case domainMismatch(expected: String, found: String)
    case userMismatch(expected: MegaHandle, found: MegaHandle)
    case rootMismatch(expected: MegaHandle, found: MegaHandle)

    public var description: String {
      switch self {
      case .sessionMissing(let handle):
        return "no Session for Account \(handle.hex)"
      case .accountAlreadyAdded(let email):
        return "\(email) is already an Account"
      case .domainMismatch(let expected, let found):
        return "this engine holds \(expected), not \(found)"
      case .userMismatch(let expected, let found):
        return "the Session belongs to \(found.hex), not \(expected.hex)"
      case .rootMismatch(let expected, let found):
        return "the store holds root \(expected.hex), but MEGA reports \(found.hex)"
      }
    }
  }

  /// What waiting for stability found when the system answered.
  public struct StabilityReport: Sendable, Equatable {
    /// How long the system wait and Kumo's pending work took together.
    public let elapsed: TimeInterval

    public init(elapsed: TimeInterval) {
      self.elapsed = elapsed
    }
  }

  public enum StabilityError: Error, Equatable, CustomStringConvertible {
    case driveTurnedOff(displayName: String, finderPath: String?)
    case systemWaitFailed(String)
    case timedOut

    public var description: String {
      switch self {
      case .driveTurnedOff(let displayName, let finderPath):
        let folder = finderPath ?? "its Finder window"
        return
          "The Drive \"\(displayName)\" is turned off. Click Enable in its Finder window: \(folder)"
      case .systemWaitFailed(let reason):
        return "waitForStabilization failed: \(reason)"
      case .timedOut:
        return "Kumo's pending work did not finish before the timeout"
      }
    }
  }

  public nonisolated let domainIdentifier: String
  private let megaFactory: any MegaFactory
  private let storeDirectory: URL
  private let downloadStagingDirectory: URL
  private let registry: AccountRegistry
  private let sessions: any SessionStore
  let fileProvider: any FileProviderManaging
  let downloads: AccountDownloads
  let pending = PendingWork()
  let clock: any KumoClock
  let logger: KumoLogger?
  var mega: (any MegaProtocol)?
  var record: AccountRecord?
  var downloadObserver: Task<Void, Never>?
  var changeApplier: StoreChangeApplier?
  var signalGeneration = 0
  var signalledGeneration = 0
  var signalStarting = false
  var signalTask: Task<Void, Never>?
  var signalHeld = false
  var signalWaiters: [CheckedContinuation<Void, Never>] = []
  private var storageObserver: Task<Void, Never>?
  private var panelAccount: PanelAccount?
  /// The Account as the panel renders it, republished whenever MEGA's storage
  /// figures or storage state change.
  public nonisolated let panelAccountChanges: AsyncStream<PanelAccount>
  private nonisolated let panelAccountContinuation: AsyncStream<PanelAccount>.Continuation

  /// A new sign-in mints its domain identifier here, at the start of the
  /// Account's life. A resume passes the identifier from its Account record.
  public init(
    domainIdentifier: String? = nil,
    megaFactory: any MegaFactory,
    storeDirectory: URL,
    downloadStagingDirectory: URL,
    registry: AccountRegistry,
    sessions: any SessionStore,
    fileProvider: any FileProviderManaging,
    clock: any KumoClock = SystemKumoClock(),
    logger: KumoLogger? = nil
  ) {
    self.domainIdentifier = domainIdentifier ?? UUID().uuidString.lowercased()
    self.megaFactory = megaFactory
    self.storeDirectory = storeDirectory
    self.downloadStagingDirectory = downloadStagingDirectory
    self.registry = registry
    self.sessions = sessions
    self.fileProvider = fileProvider
    self.clock = clock
    self.logger = logger
    let (panelAccountChanges, panelAccountContinuation) = AsyncStream.makeStream(
      of: PanelAccount.self,
      bufferingPolicy: .unbounded
    )
    self.panelAccountChanges = panelAccountChanges
    self.panelAccountContinuation = panelAccountContinuation
    let domainIdentifier = self.domainIdentifier
    let storeURL = storeDirectory.appendingPathComponent("\(domainIdentifier).sqlite")
    self.downloads = AccountDownloads(
      domainIdentifier: domainIdentifier,
      storeURL: storeURL,
      // Each Account owns its staging folder, so one Account's launch sweep
      // never deletes another Account's completed or partial downloads.
      stagingURL: downloadStagingDirectory.appendingPathComponent(
        domainIdentifier, isDirectory: true),

      fileProvider: fileProvider,
      clock: clock,
      pending: pending
    )
  }

  /// True once this engine holds the client it signed in or resumed with.
  public var isSignedIn: Bool {
    mega != nil && record != nil
  }

  public var accountRecord: AccountRecord? {
    record
  }

  /// The Account as the panel renders it, or nil before sign-in or resume.
  public var currentPanelAccount: PanelAccount? {
    panelAccount
  }

  /// The store is named after the domain identifier, so an Account removed and
  /// added again gets a fresh store (ADR-0010).
  public nonisolated func storeURL(for domainIdentifier: String) -> URL {
    storeDirectory.appendingPathComponent("\(domainIdentifier).sqlite")
  }

  /// Signs in, fetches the whole Cloud Drive, fills the store, then adds the
  /// Drive. Any failure after MEGA minted a Session logs it out and removes
  /// every trace of the attempt.
  public func signIn(
    email: String,
    password: String,
    progress: @escaping @Sendable (MegaFetchProgress) -> Void = { _ in
      // The caller does not need progress.
    }
  ) async throws -> AccountRecord {
    await pending.begin()
    let mega = self.mega ?? megaFactory.makeMega(for: domainIdentifier)
    self.mega = mega
    var session: MegaSession?
    var savedSession = false

    do {
      let signedIn = try await mega.signIn(email: email, password: password)
      session = signedIn
      if try registry.load().contains(where: { $0.userHandle == signedIn.account.userHandle }) {
        throw Failure.accountAlreadyAdded(signedIn.account.email)
      }
      observeChanges(mega, holding: true)
      try await mega.fetchNodes(progress: progress)
      let account = try await mega.account()
      let panelAccount = await loadPanelAccount(mega, email: account.email)
      let root = try await mega.rootNode()
      let nodes = try await cloudDriveNodes(mega, root: root.handle)

      let writer = try ItemStoreWriter(url: storeURL(for: domainIdentifier))
      try writer.writeFullDrive(root: root.handle, items: nodes)
      // Action packets replayed during the fetch were held because the store
      // did not exist yet; apply them now that it does.
      changeApplier?.goLive()

      let record = AccountRecord(
        userHandle: account.userHandle,
        email: account.email,
        domainIdentifier: domainIdentifier
      )
      try sessions.save(token: signedIn.token, for: account.userHandle)
      savedSession = true
      try registry.add(record)
      try await fileProvider.addDomain(
        identifier: domainIdentifier,
        displayName: account.email
      )
      self.record = record
      startPanelAccount(panelAccount, mega: mega)
      await pending.end()
      return record
    } catch {
      await rollbackSignIn(session: session, savedSession: savedSession, mega: mega)
      throw error
    }
  }

  /// A store written before the change journal lacks its tombstones table and
  /// sequence column. The extension only reads, so the app migrates it here,
  /// before fileproviderd can ask the extension to enumerate changes.
  private func migrateStore(at url: URL) throws {
    guard FileManager.default.fileExists(atPath: url.path) else {
      throw ItemStoreError.notInitialized(url.path)
    }
    _ = try ItemStoreWriter(url: url)
  }

  private func rollbackSignIn(
    session: MegaSession?,
    savedSession: Bool,
    mega: any MegaProtocol
  ) async {
    await pending.end()
    if session != nil {
      try? await mega.logout()
    }
    if savedSession, let session {
      try? sessions.delete(for: session.account.userHandle)
    }
    try? registry.remove(domainIdentifier: domainIdentifier)
    discardStore(for: domainIdentifier)
    megaFactory.discardMega(for: domainIdentifier)
    self.mega = nil
    self.record = nil
    self.panelAccount = nil
    changeApplier = nil
  }

  /// Resumes an Account without its password. It migrates an older store,
  /// fetches the nodes and registers the change feed before the fetch, so the
  /// action packets MEGA replayed while Kumo was quit reach the store (ADR-0004).
  public func resume(
    _ record: AccountRecord,
    progress: @escaping @Sendable (MegaFetchProgress) -> Void = { _ in
      // The caller does not need progress.
    }
  ) async throws {
    guard record.domainIdentifier == domainIdentifier else {
      throw Failure.domainMismatch(
        expected: domainIdentifier, found: record.domainIdentifier)
    }
    guard let token = try sessions.token(for: record.userHandle) else {
      throw Failure.sessionMissing(record.userHandle)
    }
    let storeFileURL = storeURL(for: record.domainIdentifier)
    try migrateStore(at: storeFileURL)
    let mega = self.mega ?? megaFactory.makeMega(for: domainIdentifier)
    self.mega = mega
    let session = MegaSession(
      token: token,
      account: MegaAccount(userHandle: record.userHandle, email: record.email)
    )
    await pending.begin()
    do {
      let handle = try await mega.resume(session)
      observeChanges(mega, holding: false)
      try await mega.fetchNodes(progress: progress)
      let panelAccount = await loadPanelAccount(mega, email: record.email)

      let root = try await mega.rootNode()
      let reader = ItemStoreReader(url: storeFileURL)
      guard let storedRoot = try reader.rootHandle() else {
        throw ItemStoreError.notInitialized(reader.url.path)
      }
      guard handle == record.userHandle else {
        throw Failure.userMismatch(expected: record.userHandle, found: handle)
      }
      guard storedRoot == root.handle else {
        throw Failure.rootMismatch(expected: storedRoot, found: root.handle)
      }

      try await ensureDomain(record)
      self.record = record
      startPanelAccount(panelAccount, mega: mega)
      await downloads.sweepStaleFiles()
      await fileProvider.signalErrorResolved(
        driveIdentifier: record.domainIdentifier,
        error: .serverUnreachable
      )
      await pending.end()
    } catch {
      await pending.end()
      throw error
    }
  }

}

extension AccountEngine {
  /// The row at a slash-separated path below the Cloud Drive root. Nothing is
  /// enumerated from File Provider; the lookup walks the item store.
  public func readRow(at path: String) throws -> StoredItem? {
    let components = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    guard !components.isEmpty else { return nil }
    return try ItemStoreReader(url: storeURL(for: domainIdentifier)).item(at: components)
  }

  /// The Account's current root. Later tickets use the same held client for
  /// downloads, changes and uploads.
  public func rootNode() async throws -> MegaNode {
    guard let mega, record != nil else {
      throw MegaError.notSignedIn
    }
    return try await mega.rootNode()
  }

  private func ensureDomain(_ record: AccountRecord) async throws {
    let domains = try await fileProvider.domainIdentifiers()
    if !domains.contains(record.domainIdentifier) {
      try await fileProvider.addDomain(
        identifier: record.domainIdentifier,
        displayName: record.email
      )
    }
  }

  /// Storage figures are a footer detail, not a condition of the Account
  /// working. A failed read leaves them unknown, and the next storage event
  /// fills them in.
  private func loadPanelAccount(
    _ mega: any MegaProtocol,
    email: String
  ) async -> PanelAccount {
    let details = try? await mega.accountDetails()
    let storageState = try? await mega.storageState()
    return PanelAccount(email: email, storage: details, storageState: storageState)
  }

  private func startPanelAccount(_ panelAccount: PanelAccount, mega: any MegaProtocol) {
    self.panelAccount = panelAccount
    observeDownloads(mega)
    observeStorage(mega)
    panelAccountContinuation.yield(panelAccount)
  }

  /// Watches MEGA's pushed storage changes. Each one refreshes the Account's
  /// details, so the footer follows an upgrade or a freed-up Account without
  /// polling (ADR-0014).
  private func observeStorage(_ mega: any MegaProtocol) {
    guard storageObserver == nil else { return }
    storageObserver = Task { [weak self] in
      for await state in mega.storageStateChanges() {
        guard let self else { return }
        let details = try? await mega.accountDetails()
        await self.recordStorageChange(details: details, state: state)
      }
    }
  }

  private func recordStorageChange(details: MegaAccountDetails?, state: MegaStorageState) {
    guard let panelAccount else { return }
    let updated = PanelAccount(
      email: panelAccount.email,
      storage: details ?? panelAccount.storage,
      storageState: state
    )
    self.panelAccount = updated
    panelAccountContinuation.yield(updated)
  }

}
