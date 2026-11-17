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
    /// Rewrites the next change's answer for the item at `path`: another name,
    /// another existing parent, or both. UPLOAD-1 and UPLOAD-2 need a
    /// completion that differs from the call's request.
    func armEdit(
      email: String,
      path: String,
      name: String?,
      parentPath: String?
    ) async throws {
      guard let record = account(email: email) else {
        throw AccountLookupError.missing(email)
      }
      let engine = engine(for: record)
      guard let row = try await engine.readRow(at: path) else {
        throw AccountLookupError.missingItem(path)
      }
      let parent: ItemIdentifier?
      if let parentPath {
        guard let parentRow = try await engine.readRow(at: parentPath) else {
          throw AccountLookupError.missingItem(parentPath)
        }
        parent = parentRow.identifier
      } else {
        parent = nil
      }
      await engine.armNextEdit(item: row.identifier, name: name, parent: parent)
    }

    /// The row for an item identifier, for an item in the Drive's Trash whose
    /// path in the Drive no longer exists.
    func readRow(email: String, identifier: String) throws -> StoredItem? {
      guard let record = account(email: email) else {
        throw AccountLookupError.missing(email)
      }
      guard let parsed = ItemIdentifier(hex: identifier) else {
        throw AccountLookupError.missingItem(identifier)
      }
      return try engine(for: record).readRow(identifier: parsed)
    }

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

    func uploadStates(email: String) async -> [UploadState] {
      guard let record = account(email: email) else { return [] }
      return await engine(for: record).uploadStates()
    }

    /// Makes one Account answer writes with a File Provider code, for UPLOAD-6.
    func setRefusedUploads(email: String, code: SocketUploadFailureCode?) async -> Bool {
      guard let record = account(email: email) else { return false }
      await engine(for: record).setRefusedUploads(code)
      return true
    }

    func setUploadSpeedLimit(email: String, bytesPerSecond: Int64) async -> Bool? {
      guard let record = account(email: email) else { return nil }
      return await engine(for: record).setUploadSpeedLimit(bytesPerSecond)
    }

    func setDownloadSpeedLimit(email: String, bytesPerSecond: Int64) async -> Bool? {
      guard let record = account(email: email) else { return nil }
      return await engine(for: record).setDownloadSpeedLimit(bytesPerSecond)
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

    /// Deletes the Account's item store, rebuilds it from the SDK with new
    /// identifiers and a new epoch, and asks the system to re-import the items
    /// on disk (ADR-0003, CONF-12).
    func deleteItemStore(email: String) async throws -> AccountEngine.RebuildReport {
      guard let record = account(email: email) else {
        throw AccountLookupError.missing(email)
      }
      return try await engine(for: record).rebuildItemStore()
    }

    /// Makes the Account answer its extension requests retryably, so an edit
    /// written to the Drive stays on disk and never reaches MEGA (CONF-12).
    func setOffline(email: String, offline: Bool) async {
      guard let record = account(email: email) else { return }
      await engine(for: record).setOffline(offline)
    }

    /// Arms a named stop point on the Account's engine. The work that reaches
    /// it holds until `releaseStopPoint` (CONF-2).
    func armStopPoint(email: String, point: String) async throws {
      guard let record = account(email: email) else {
        throw AccountLookupError.missing(email)
      }
      await engine(for: record).armStopPoint(point)
    }

    /// Waits until the armed point holds.
    func waitForStopPoint(
      email: String, point: String, timeout: TimeInterval
    ) async throws -> Bool {
      guard let record = account(email: email) else {
        throw AccountLookupError.missing(email)
      }
      return await engine(for: record).waitForStopPoint(point, timeout: timeout)
    }

    /// Lets the work held at the point continue.
    func releaseStopPoint(email: String, point: String) async throws {
      guard let record = account(email: email) else {
        throw AccountLookupError.missing(email)
      }
      await engine(for: record).releaseStopPoint(point)
    }

    /// The name the system reports for the item's user-visible file. UPLOAD-7
    /// samples it against the file on disk.
    func localName(email: String, identifier: String) async throws -> String? {
      guard let record = account(email: email) else {
        throw AccountLookupError.missing(email)
      }
      return await fileProvider.localName(
        driveIdentifier: record.domainIdentifier, itemIdentifier: identifier)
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
      let record = try await signIn(email: email, password: password, code: nil) { _ in
        // The debug socket does not report fetch progress.
      }
      return (record, .signedIn)
    }
  }
#endif
