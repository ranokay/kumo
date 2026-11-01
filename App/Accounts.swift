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
      uploadStagingDirectory: variant.uploadStagingURL,
      registry: registry,
      sessions: sessions,
      fileProvider: fileProvider,
      macEvents: macEvents,
      logger: logger
    )
  }
}
