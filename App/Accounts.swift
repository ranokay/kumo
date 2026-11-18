import Foundation
import KumoLogic

/// Builds the engine's ports, keeps one engine per Account, and forwards the
/// app's sign-in and resume events. The engine owns the ordering and the MEGA
/// client.

@MainActor
final class AccountService {
  let variant: Variant

  private let registry: AccountRegistry
  private let sessions: KeychainSessionStore
  let fileProvider: KumoFileProviderManager
  private let megaFactory: MegaSDKFactory
  private let macEvents: any MacEvents
  private let logger: KumoLogger
  private let sleepPrevention = UploadSleepHolder()
  private let notificationPoster: SystemNotificationPoster
  private let notifier: NotificationCentre
  private var engines: [String: AccountEngine] = [:]
  private var didShutdown = false
  /// Calls waiting for an Account a Drive named but the app doesn't know yet,
  /// keyed by the Drive and the call. A thumbnail request waits this way while
  /// the app starts; `true` means the system cancelled the wait.
  private var driveWaiters: [String: [UUID: CheckedContinuation<Bool, Never>]] = [:]
  /// Cancels for a Drive the app doesn't know yet. Its request can still
  /// arrive, so the cancel is kept until `routerWaiting` consumes it.
  private var cancelledDriveWaits: [String: Set<UUID>] = [:]

  init(variant: Variant, logger: KumoLogger) {
    self.variant = variant
    self.logger = logger
    let log = NotificationLog()
    let poster = SystemNotificationPoster(logger: logger)
    notificationPoster = poster
    notifier = NotificationCentre(
      log: log,
      poster: poster,
      settings: { NotificationSettings(defaults: .standard) }
    )
    registry = AccountRegistry(url: variant.accountRegistryURL)
    sessions = KeychainSessionStore(service: variant.keychainService)
    fileProvider = KumoFileProviderManager(logger: logger)
    megaFactory = MegaSDKFactory(
      directory: variant.megaSDKDirectoryURL,
      uploadStagingDirectory: variant.uploadStagingURL,
      logger: logger
    )
    macEvents = SystemMacEvents(logger: logger)
  }

  /// The Notifications tab's history, and each line as it arrives.
  var notificationEntries: [KumoNotification] {
    notifier.recorded
  }

  var notificationChanges: AsyncStream<KumoNotification> {
    notifier.changes
  }

  func requestNotificationAuthorization() async {
    await notificationPoster.requestAuthorization()
  }

  #if KUMO_DEBUG
    func deliveredNotifications() async -> SystemNotificationPoster.DeliveredNotifications {
      await SystemNotificationPoster.delivered()
    }
  #endif

  func accounts() -> [AccountRecord] {
    (try? registry.load()) ?? []
  }

  /// Every engine's shutdown, which commits its SDK cache. They are handed
  /// out once, for the app's termination to run and wait for.
  ///
  /// The element type says `@concurrent` because `EngineShutdown.run` in the
  /// logic package takes that type. In this target an unmarked async closure
  /// is `nonisolated(nonsending)`, and passing an array of those across makes
  /// Swift cast each element at run time. That cast fails and aborts the app.
  func takeEngineShutdowns() -> [@concurrent @Sendable () async -> Void] {
    guard !didShutdown else { return [] }
    didShutdown = true
    return engines.values.map { engine in
      { await engine.shutdown() }
    }
  }

  /// Uploads not yet on MEGA. A finished-but-unclaimed upload has reached MEGA,
  /// so it does not count toward the Quit dialog's warning.
  func unfinishedUploadCount() -> Int {
    accounts().reduce(into: 0) { count, record in
      let url = variant.storeURL(forDomain: record.domainIdentifier)
      count += (try? ItemStoreReader(url: url).pendingUploadCount()) ?? 0
    }
  }

  func signIn(
    email: String,
    password: String,
    code: String?,
    progress: @escaping @Sendable (MegaFetchProgress) -> Void
  ) async throws -> AccountRecord {
    let engine = makeEngine()
    // Register the engine before the registry record appears, so a request for
    // the new Drive during sign-in reaches this engine and waits for it rather
    // than starting a second one that nothing will sign in.
    engines[engine.domainIdentifier] = engine
    do {
      let record = try await engine.signIn(
        email: email, password: password, code: code, progress: progress)
      driveDidBecomeKnown(record.domainIdentifier)
      return record
    } catch {
      engines.removeValue(forKey: engine.domainIdentifier)
      // A call waiting for this new Drive ends cancelled rather than waiting for
      // an Account that will never arrive.
      failDriveWaits(engine.domainIdentifier)
      throw error
    }
  }

  func resume(
    _ record: AccountRecord,
    progress: @escaping @Sendable (MegaFetchProgress) -> Void
  ) async throws {
    let engine = engine(for: record)
    driveDidBecomeKnown(record.domainIdentifier)
    try await engine.resume(record, progress: progress)
  }

  /// The Account as the panel renders it, after sign-in or resume.
  func panelAccount(for record: AccountRecord) async -> PanelAccount? {
    await engine(for: record).currentPanelAccount
  }

  /// The engine's panel values, republished when MEGA's storage changes.
  func panelAccountChanges(for record: AccountRecord) -> AsyncStream<PanelAccount> {
    engine(for: record).panelAccountChanges
  }

  #if KUMO_DEBUG
    /// Puts a file or folder into the Drive's Finder folder, as the user would.
    /// Kumo Dev's debug socket uses it for upload scenarios, which the sandboxed
    /// test runner cannot write itself. The source lives in the app group.
    func placeItem(
      email: String,
      path: String,
      source: String?,
      kind: String
    ) async throws {
      guard let record = accounts().first(where: { $0.email == email }) else {
        throw AccountServiceError.noAccount(email)
      }
      guard
        let root = await fileProvider.userVisibleRootURL(identifier: record.domainIdentifier)
      else {
        throw AccountServiceError.noDrive(email)
      }
      let access = root.startAccessingSecurityScopedResource()
      defer {
        if access { root.stopAccessingSecurityScopedResource() }
      }
      var url = root
      for component in path.split(separator: "/", omittingEmptySubsequences: true) {
        url.appendPathComponent(String(component))
      }
      let contents: Data?
      if kind == "folder" {
        contents = nil
      } else {
        guard let source else {
          throw AccountServiceError.noAccount("a file needs a source")
        }
        contents = try Data(contentsOf: URL(fileURLWithPath: source))
      }
      // A File Provider folder refuses a plain write: the system only accepts
      // coordinated writes from another process, as Finder makes.
      var coordinationError: NSError?
      var writeError: (any Error)?
      NSFileCoordinator().coordinate(
        writingItemAt: url, options: [], error: &coordinationError
      ) { coordinated in
        do {
          if let contents {
            try contents.write(to: coordinated)
          } else {
            try FileManager.default.createDirectory(
              at: coordinated, withIntermediateDirectories: true)
          }
        } catch {
          writeError = error
        }
      }
      if let coordinationError { throw coordinationError }
      if let writeError { throw writeError }
    }

  #endif

  /// One Account's live transfers, failed calls and history, for the Transfers
  /// tab and window.
  func transfers(email: String) async -> AccountTransfers? {
    guard let record = accounts().first(where: { $0.email == email }) else {
      return nil
    }
    return await engine(for: record).transfers()
  }

  /// Cancel from the Transfers UI, by item identifier (TRANSFER-4, TRANSFER-5).
  func cancelTransfer(email: String, item: String, kind: String) async -> Bool {
    guard let record = accounts().first(where: { $0.email == email }),
      let identifier = ItemIdentifier(hex: item)
    else {
      return false
    }
    let engine = engine(for: record)
    switch kind {
    case "upload":
      return await engine.cancelUpload(item: identifier)
    case "download":
      await engine.cancelTransferDownload(item: identifier)
      return true
    default:
      // The row's direction is the only kind the UI can send.
      return false
    }
  }

  /// The Drive's Retry: clears this Account's final failed uploads and signals
  /// its Drive alone.
  func retryFailedUploads(email: String) async -> Int? {
    guard let record = accounts().first(where: { $0.email == email }) else {
      return nil
    }
    return await engine(for: record).retryFailedUploads()
  }

  func hasSignedInEngine() async -> Bool {
    for engine in engines.values {
      guard await engine.isSignedIn else { continue }
      return true
    }
    return false
  }

  func engine(for record: AccountRecord) -> AccountEngine {
    if let engine = engines[record.domainIdentifier] {
      return engine
    }
    let engine = makeEngine(domainIdentifier: record.domainIdentifier)
    engines[record.domainIdentifier] = engine
    return engine
  }

  /// The router for a Drive, or nil when the app knows no such Account.
  func router(forDomain identifier: String, appDescription: String) -> ExtensionRequestRouter? {
    guard
      let record = accounts().first(where: { $0.domainIdentifier == identifier })
    else {
      return nil
    }
    return ExtensionRequestRouter(
      engine: engine(for: record),
      appDescription: appDescription
    )
  }

  /// The router for a Drive, waiting until the app knows the Account. A
  /// thumbnail request that arrives while the app starts waits here rather than
  /// failing; ADR-0017 answers it once Kumo can fetch, and the system's cancel
  /// ends the wait.
  func routerWaiting(
    forDomain identifier: String,
    appDescription: String,
    call: UUID
  ) async -> ExtensionRequestRouter? {
    if consumeCancelledDriveWait(call: call, domain: identifier) {
      return nil
    }
    while router(forDomain: identifier, appDescription: appDescription) == nil {
      // The cancel check and the park are one actor step: a cancel either finds
      // the waiter or leaves its id for this check.
      let cancelled = await withCheckedContinuation {
        (continuation: CheckedContinuation<Bool, Never>) in
        if consumeCancelledDriveWait(call: call, domain: identifier) {
          continuation.resume(returning: true)
          return
        }
        driveWaiters[identifier, default: [:]][call] = continuation
      }
      if cancelled { return nil }
    }
    return router(forDomain: identifier, appDescription: appDescription)
  }

  /// Ends a thumbnail request's wait for its Account, for a system cancel that
  /// arrives before the Account exists.
  func cancelThumbnailWait(call: UUID, domain: String) {
    if let waiter = driveWaiters[domain]?.removeValue(forKey: call) {
      if driveWaiters[domain]?.isEmpty == true {
        driveWaiters[domain] = nil
      }
      waiter.resume(returning: true)
      return
    }
    // The app doesn't know this Account yet, so the request may still arrive.
    guard !accounts().contains(where: { $0.domainIdentifier == domain }) else { return }
    cancelledDriveWaits[domain, default: []].insert(call)
  }

  private func consumeCancelledDriveWait(call: UUID, domain: String) -> Bool {
    guard var waits = cancelledDriveWaits[domain], waits.remove(call) != nil else {
      return false
    }
    cancelledDriveWaits[domain] = waits.isEmpty ? nil : waits
    return true
  }

  private func driveDidBecomeKnown(_ identifier: String) {
    guard let waiters = driveWaiters.removeValue(forKey: identifier) else { return }
    for waiter in waiters.values {
      waiter.resume(returning: false)
    }
  }

  private func failDriveWaits(_ identifier: String) {
    guard let waiters = driveWaiters.removeValue(forKey: identifier) else { return }
    for waiter in waiters.values {
      waiter.resume(returning: true)
    }
  }

  private func makeEngine(domainIdentifier: String? = nil) -> AccountEngine {
    AccountEngine(
      domainIdentifier: domainIdentifier,
      paths: .init(
        store: variant.itemStoreURL,
        downloads: variant.downloadStagingURL,
        uploads: variant.uploadStagingURL
      ),
      ports: .init(
        megaFactory: megaFactory,
        registry: registry,
        sessions: sessions,
        fileProvider: fileProvider,
        sleepPrevention: sleepPrevention,
        notifier: notifier
      ),
      macEvents: macEvents,
      logger: logger
    )
  }
}
