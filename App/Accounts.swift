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
  private var engines: [String: AccountEngine] = [:]

  init(variant: Variant, logger: KumoLogger) {
    self.variant = variant
    self.logger = logger
    registry = AccountRegistry(url: variant.accountRegistryURL)
    sessions = KeychainSessionStore(service: variant.keychainService)
    fileProvider = KumoFileProviderManager(logger: logger)
    megaFactory = MegaSDKFactory(directory: variant.megaSDKDirectoryURL)
    macEvents = SystemMacEvents(logger: logger)
  }

  func accounts() -> [AccountRecord] {
    (try? registry.load()) ?? []
  }

  func signIn(
    email: String,
    password: String,
    progress: @escaping @Sendable (MegaFetchProgress) -> Void
  ) async throws -> AccountRecord {
    let engine = makeEngine()
    let record = try await engine.signIn(email: email, password: password, progress: progress)
    engines[record.domainIdentifier] = engine
    return record
  }

  func resume(
    _ record: AccountRecord,
    progress: @escaping @Sendable (MegaFetchProgress) -> Void
  ) async throws {
    try await engine(for: record).resume(record, progress: progress)
  }

  /// The Account as the panel renders it, after sign-in or resume.
  func panelAccount(for record: AccountRecord) async -> PanelAccount? {
    await engine(for: record).currentPanelAccount
  }

  /// The engine's panel values, republished when MEGA's storage changes.
  func panelAccountChanges(for record: AccountRecord) -> AsyncStream<PanelAccount> {
    engine(for: record).panelAccountChanges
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

  private func makeEngine(domainIdentifier: String? = nil) -> AccountEngine {
    AccountEngine(
      domainIdentifier: domainIdentifier,
      megaFactory: megaFactory,
      storeDirectory: variant.itemStoreURL,
      downloadStagingDirectory: variant.downloadStagingURL,
      registry: registry,
      sessions: sessions,
      fileProvider: fileProvider,
      macEvents: macEvents,
      logger: logger
    )
  }
}
