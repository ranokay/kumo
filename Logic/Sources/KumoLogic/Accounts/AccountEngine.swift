import Foundation
import Synchronization

/// The per-Account core. It owns the sign-in and resume order, mints the domain
/// identifier, writes the item store and calls the File Provider manager
/// through its ports. It keeps the MEGA client it signed in or resumed with, so
/// later work for the Account reuses that client. The app builds one engine per
/// Account and forwards events.
public actor AccountEngine {
  public nonisolated let domainIdentifier: String
  let megaFactory: any MegaFactory
  private let storeDirectory: URL
  private let downloadStagingDirectory: URL
  let uploadStagingDirectory: URL
  /// The Account's one staging folder for content edits (ADR-0012).
  let staging: AccountStaging
  /// Finished and cancelled transfers, for the window's last 24 hours.
  nonisolated let history = TransferHistory()
  private let registry: AccountRegistry
  let sessions: any SessionStore
  let fileProvider: any FileProviderManaging
  let downloads: AccountDownloads
  let uploads: AccountUploads
  /// The file read-aheads behind `fetchPartialContents` (ADR-0018).
  let streaming: AccountStreaming
  let thumbnails = AccountThumbnails()
  /// The states that hold thumbnail requests. This ticket starts with the app's
  /// start; later Account-state tickets add theirs in `AccountEngineThumbnails`.
  var thumbnailBlocks: Set<ThumbnailBlock> = [.appStarting]
  /// Calls the system cancelled before their request reached the engine. The
  /// gate consumes one without suspending, so a cancel that races the request
  /// can never leave it parked.
  var cancelledThumbnailCalls: Set<UUID> = []
  /// Calls past the gate, whose fetches `AccountThumbnails` owns. A cancel for
  /// one of these goes there instead of the pending set.
  var fetchingThumbnailCalls: Set<UUID> = []
  /// Requests parked at the gate, keyed by call so a system cancel can end just
  /// its own request.
  var thumbnailWaiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
  let edits: AccountEdits
  let uploadClaims = UploadClaims()
  private let uploadCallbacks = AccountWriteCallbacks()
  let sleepPrevention: any UploadSleepPrevention
  let notifier: any Notifying
  let pending = PendingWork()
  let clock: any KumoClock
  #if KUMO_DEBUG
    /// The named stop points Kumo Dev's live tests hold (CONF-2).
    public nonisolated let stopPoints = DebugStopPoints()
  #endif
  let logger: KumoLogger?
  let macEvents: any MacEvents
  /// The mapping each router call's failure produced, keyed by the call
  /// identifier, so the router answers with what this failure mapped to
  /// without re-reading the store.
  let failureMappings = Mutex<[UUID: TransferFailureMapping]>([:])
  var mega: (any MegaProtocol)?
  var record: AccountRecord?
  var downloadObserver: Task<Void, Never>?
  var changeApplier: StoreChangeApplier?
  var macObserver: Task<Void, Never>?
  var catchUpTask: Task<CatchUpOutcome, Never>?
  var reloadInProgress = false
  var reloadWaiters: [CheckedContinuation<Void, any Error>] = []
  /// The retry of a re-import the system refused after a rebuild. It runs with
  /// the rebuild marker up until one attempt succeeds (CONF-12).
  var reimportRetryTask: Task<Void, Never>?
  #if KUMO_DEBUG
    /// The Account answers its extension requests retryably, as if MEGA were
    /// unreachable, so a live test can leave an edit on disk that MEGA has
    /// never seen (CONF-12).
    var offline = false
    /// Answers every write with this code, so UPLOAD-6 can observe what Finder
    /// shows for each File Provider error.
    var refusedUploadCode: SocketUploadFailureCode?
  #endif
  /// Reloads reconciled so far, so a wait that reaches its deadline can tell a
  /// reload that just ended from one another waiter gave up on.
  var reconciledReloads = 0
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

  public struct Paths: Sendable {
    public let store: URL
    public let downloads: URL
    public let uploads: URL?

    public init(store: URL, downloads: URL, uploads: URL? = nil) {
      self.store = store
      self.downloads = downloads
      self.uploads = uploads
    }
  }

  public struct Ports: Sendable {
    public let megaFactory: any MegaFactory
    public let registry: AccountRegistry
    public let sessions: any SessionStore
    public let fileProvider: any FileProviderManaging
    public let sleepPrevention: any UploadSleepPrevention
    public let notifier: any Notifying

    public init(
      megaFactory: any MegaFactory,
      registry: AccountRegistry,
      sessions: any SessionStore,
      fileProvider: any FileProviderManaging,
      sleepPrevention: any UploadSleepPrevention = NoUploadSleepPrevention(),
      notifier: any Notifying = NoNotifications()
    ) {
      self.megaFactory = megaFactory
      self.registry = registry
      self.sessions = sessions
      self.fileProvider = fileProvider
      self.sleepPrevention = sleepPrevention
      self.notifier = notifier
    }
  }

  // One initializer wires every port the Account owns; splitting it would hand
  // the actor state a factory of half-built engines.
  // swiftlint:disable function_body_length
  /// A new sign-in mints its domain identifier here, at the start of the
  /// Account's life. A resume passes the identifier from its Account record.
  public init(
    domainIdentifier: String? = nil,
    paths: Paths,
    ports: Ports,
    clock: any KumoClock = SystemKumoClock(),
    macEvents: any MacEvents = NoMacEvents(),
    logger: KumoLogger? = nil
  ) {
    let storeDirectory = paths.store
    let downloadStagingDirectory = paths.downloads
    let uploadStagingDirectory = paths.uploads
    let megaFactory = ports.megaFactory
    let registry = ports.registry
    let sessions = ports.sessions
    let fileProvider = ports.fileProvider
    self.sleepPrevention = ports.sleepPrevention
    self.notifier = ports.notifier
    self.domainIdentifier = domainIdentifier ?? UUID().uuidString.lowercased()
    self.megaFactory = megaFactory
    self.storeDirectory = storeDirectory
    self.downloadStagingDirectory = downloadStagingDirectory
    // Tests that pass no upload folder keep one beside the download folder.
    let uploadDirectory =
      uploadStagingDirectory
      ?? downloadStagingDirectory.deletingLastPathComponent()
      .appendingPathComponent("Uploads", isDirectory: true)
    self.uploadStagingDirectory = uploadDirectory
    self.registry = registry
    self.sessions = sessions
    self.fileProvider = fileProvider
    self.clock = clock
    self.macEvents = macEvents
    self.logger = logger
    let (panelAccountChanges, panelAccountContinuation) = AsyncStream.makeStream(
      of: PanelAccount.self,
      bufferingPolicy: .unbounded
    )
    self.panelAccountChanges = panelAccountChanges
    self.panelAccountContinuation = panelAccountContinuation
    let domainIdentifier = self.domainIdentifier
    let storeURL = storeDirectory.appendingPathComponent("\(domainIdentifier).sqlite")
    let staging = AccountStaging(storeURL: storeURL, logger: logger)
    self.staging = staging
    self.downloads = AccountDownloads(
      domainIdentifier: domainIdentifier,
      storeURL: storeURL,
      // Each Account owns its staging folder, so one Account's launch sweep
      // never deletes another Account's completed or partial downloads.
      stagingURL: downloadStagingDirectory.appendingPathComponent(
        domainIdentifier, isDirectory: true),

      fileProvider: fileProvider,
      clock: clock,
      pending: pending,
      history: history
    )
    // Streamed ranges and their per-call clones live outside the per-Account
    // download staging folder, so that folder's launch sweep never touches
    // them; `deleteAllCaches` owns their lifetime.
    self.streaming = AccountStreaming(
      domainIdentifier: domainIdentifier,
      cacheDirectory: downloadStagingDirectory.appendingPathComponent(
        "Stream/\(domainIdentifier)", isDirectory: true),
      fileProvider: fileProvider,
      clock: clock,
      logger: logger
    )
    self.uploads = AccountUploads(
      storeURL: storeURL,
      // Each Account owns its staging folder, as downloads do.
      stagingURL: uploadDirectory.appendingPathComponent(
        domainIdentifier, isDirectory: true),
      domainIdentifier: domainIdentifier,
      clock: clock,
      pending: pending,
      claims: uploadClaims,
      logger: logger,
      callbacks: uploadCallbacks,
      sleepPrevention: sleepPrevention,
      notifier: notifier,
      fileProvider: fileProvider,
      staging: staging,
      history: history
    )
    self.edits = AccountEdits(
      storeURL: storeURL,
      clock: clock,
      pending: pending,
      logger: logger,
      uploads: uploads,
      callbacks: uploadCallbacks
    )
    uploadCallbacks.set(
      AccountWriteCallbacks.Handlers(
        storeDidChange: { [weak self] in
          await self?.storeDidChange()
        },
        heldChanges: { [weak self] changes in
          Task { await self?.releaseHeldUploadChanges(changes) }
        }
      )
    )
  }
  // swiftlint:enable function_body_length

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
  /// every trace of the attempt. A `.twoFactorRequired` leaves nothing behind,
  /// so the caller retries the whole attempt with the code MEGA asked for.
  public func signIn(
    email: String,
    password: String,
    code: String? = nil,
    progress: @escaping @Sendable (MegaFetchProgress) -> Void = { _ in
      // The caller does not need progress.
    }
  ) async throws -> AccountRecord {
    await pending.begin()
    // A stream never survives a sign-in: drop what a previous run left.
    await streaming.deleteAllCaches()
    // A failed sign-in releases any thumbnail request that reached the engine,
    // so it fails retryably instead of parking. Success clears the hold in
    // `startPanelAccount`.
    thumbnailBlocks.insert(.appStarting)
    defer { releaseThumbnails(from: .appStarting) }
    let mega = self.mega ?? megaFactory.makeMega(for: domainIdentifier)
    self.mega = mega
    var session: MegaSession?
    var savedSession = false

    do {
      let signedIn = try await mega.signIn(email: email, password: password, code: code)
      session = signedIn
      if try registry.load().contains(where: { $0.userHandle == signedIn.account.userHandle }) {
        throw Failure.accountAlreadyAdded(signedIn.account.email)
      }
      observeChanges(mega, holding: true)
      try await mega.fetchNodes(progress: progress)
      let account = try await mega.account()
      let panelAccount = await loadPanelAccount(mega, email: account.email)
      await uploads.setAccountEmail(account.email)
      await downloads.setAccountEmail(account.email)
      await streaming.setAccountEmail(account.email)
      await uploads.setMega(mega)
      await uploads.observeResumedUploads(mega)
      let root = try await mega.rootNode()
      let rubbish = try await mega.rubbishNode()
      let nodes = try await accountNodes(mega, root: root.handle, rubbish: rubbish.handle)
      let stagingFolder = try await staging.findOrCreate(mega: mega, root: root.handle)

      let writer = try ItemStoreWriter(url: storeURL(for: domainIdentifier))
      let pendingCloud =
        (try? ItemStoreReader(url: storeURL(for: domainIdentifier)).pendingCloudHold())
        ?? PendingCloudHold.none
      let building =
        (try? ItemStoreReader(url: storeURL(for: domainIdentifier)).packageCopyHandles())
        ?? []
      try writer.writeFullDrive(
        root: root.handle, trashRoot: rubbish.handle, items: nodes,
        staging: stagingFolder, pendingCloud: pendingCloud, building: building)
      try writer.setStagingHandle(stagingFolder)
      #if KUMO_DEBUG
        await uploads.setStopPoints(stopPoints)
      #endif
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
      startObservingMacEvents()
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
  func migrateStore(at url: URL) throws {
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
    await streaming.deleteAllCaches()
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

}

extension AccountEngine {
  /// The row at a slash-separated path below the Cloud Drive root. Nothing is
  /// enumerated from File Provider; the lookup walks the item store.
  public func readRow(at path: String) throws -> StoredItem? {
    let components = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    guard !components.isEmpty else { return nil }
    return try ItemStoreReader(url: storeURL(for: domainIdentifier)).item(at: components)
  }

  /// The row for an item identifier, for an item whose path in the Drive no
  /// longer exists because it is in the Trash.
  public nonisolated func readRow(identifier: ItemIdentifier) throws -> StoredItem? {
    try ItemStoreReader(url: storeURL(for: domainIdentifier)).item(identifier)
  }

  /// The Account's current root. Later tickets use the same held client for
  /// downloads, changes and uploads.
  public func rootNode() async throws -> MegaNode {
    guard let mega, record != nil else {
      throw MegaError.notSignedIn
    }
    return try await mega.rootNode()
  }

  func ensureDomain(_ record: AccountRecord) async throws {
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
  func loadPanelAccount(
    _ mega: any MegaProtocol,
    email: String
  ) async -> PanelAccount {
    let details = try? await mega.accountDetails()
    let storageState = try? await mega.storageState()
    return PanelAccount(email: email, storage: details, storageState: storageState)
  }

  func startPanelAccount(_ panelAccount: PanelAccount, mega: any MegaProtocol) {
    self.panelAccount = panelAccount
    observeDownloads(mega)
    observeStorage(mega)
    panelAccountContinuation.yield(panelAccount)
    // The client and the store are ready now, so a thumbnail request that
    // arrived during app start can be answered.
    releaseThumbnails(from: .appStarting)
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
