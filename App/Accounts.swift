import KumoLogic

/// Builds the engine's ports and forwards the app's sign-in and resume events.
/// The ordering lives in `AccountEngine`.
@MainActor
final class AccountService {
  let variant: Variant

  private let registry: AccountRegistry
  private let sessions: KeychainSessionStore
  private let fileProvider: KumoFileProviderManager
  private let megaFactory: MegaSDKFactory

  init(variant: Variant) {
    self.variant = variant
    registry = AccountRegistry(url: variant.accountRegistryURL)
    sessions = KeychainSessionStore(service: variant.keychainService)
    fileProvider = KumoFileProviderManager()
    megaFactory = MegaSDKFactory(directory: variant.megaSDKDirectoryURL)
  }

  func accounts() -> [AccountRecord] {
    (try? registry.load()) ?? []
  }

  func signIn(
    email: String,
    password: String,
    progress: @escaping @Sendable (MegaFetchProgress) -> Void
  ) async throws -> AccountRecord {
    try await makeEngine().signIn(email: email, password: password, progress: progress)
  }

  func resume(
    _ record: AccountRecord,
    progress: @escaping @Sendable (MegaFetchProgress) -> Void
  ) async throws {
    try await makeEngine().resume(record, progress: progress)
  }

  private func makeEngine() -> AccountEngine {
    AccountEngine(
      megaFactory: megaFactory,
      storeDirectory: variant.itemStoreURL,
      registry: registry,
      sessions: sessions,
      fileProvider: fileProvider
    )
  }
}
