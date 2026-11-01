#if KUMO_DEBUG
  import Foundation
  import KumoLogic

  enum AccountServiceError: Error, CustomStringConvertible {
    case noAccount(String)
    case noDrive(String)

    var description: String {
      switch self {
      case .noAccount(let email): return "no Account for \(email)"
      case .noDrive(let email): return "no Drive for \(email)"
      }
    }
  }

  enum AccountLookupError: Error, CustomStringConvertible {
    case missing(String)
    case missingItem(String)

    var description: String {
      switch self {
      case .missing(let email): return "no Account for \(email)"
      case .missingItem(let path): return "no item at \(path)"
      }
    }
  }

  extension AccountService {
    /// Finder's Remove Download, driven by a live test through the debug
    /// socket. Release Kumo never asks: the system evicts on its own.
    func evictItem(email: String, path: String) async throws {
      guard let record = account(email: email) else {
        throw AccountLookupError.missing(email)
      }
      let engine = engine(for: record)
      guard let row = try await engine.readRow(at: path) else {
        throw AccountLookupError.missingItem(path)
      }
      try await engine.evictItem(row.identifier)
    }

    func evictItem(email: String, identifier: String) async throws {
      guard let record = account(email: email) else {
        throw AccountLookupError.missing(email)
      }
      guard let item = ItemIdentifier(hex: identifier) else {
        throw AccountLookupError.missingItem(identifier)
      }
      try await engine(for: record).evictItem(item)
    }

    func account(email: String) -> AccountRecord? {
      accounts().first { $0.email == email }
    }

    func isSignedIn(email: String) async -> Bool {
      guard let record = account(email: email) else { return false }
      return await engine(for: record).isSignedIn
    }

    func domainStates() async throws -> [FileProviderDomainState] {
      try await fileProvider.domainStates()
    }

    func waitUntilStable(email: String, timeout: TimeInterval) async throws
      -> AccountEngine.StabilityReport
    {
      guard let record = account(email: email) else {
        throw AccountLookupError.missing(email)
      }
      return try await engine(for: record).waitUntilStable(timeout: timeout)
    }

    func readRow(email: String, path: String) async throws -> StoredItem? {
      guard let record = account(email: email) else {
        throw AccountLookupError.missing(email)
      }
      return try await engine(for: record).readRow(at: path)
    }

    /// Runs the production wake/network catch-up for one Account.
    func catchUp(email: String) async throws {
      guard let record = account(email: email) else {
        throw AccountLookupError.missing(email)
      }
      try await engine(for: record).forceCatchUp()
    }

    /// Re-reads the tree and reconciles the store, as a server-forced reload
    /// does.
    func reload(email: String) async throws {
      guard let record = account(email: email) else {
        throw AccountLookupError.missing(email)
      }
      try await engine(for: record).forceReload()
    }

    /// Holds or releases the Drive's working-set signal. A live test uses it as
    /// a named stop point while it makes several changes.
    func setWorkingSetSignalHeld(email: String, held: Bool) async throws {
      guard let record = account(email: email) else {
        throw AccountLookupError.missing(email)
      }
      let engine = engine(for: record)
      if held {
        await engine.holdWorkingSetSignal()
      } else {
        await engine.releaseWorkingSetSignal()
      }
    }

    /// Signs the Account in or resumes the one the registry already holds. The
    /// password is used only for a new sign-in and is never stored.
    func debugSignIn(email: String, password: String) async throws -> (
      record: AccountRecord, path: DebugSignInPath
    ) {
      if let record = account(email: email) {
        if await isSignedIn(email: email) {
          return (record, .resumed)
        }
        try await resume(record) { _ in
          // The debug socket does not report fetch progress.
        }
        return (record, .resumed)
      }
      let record = try await signIn(email: email, password: password) { _ in
        // The debug socket does not report fetch progress.
      }
      return (record, .signedIn)
    }
  }
#endif
