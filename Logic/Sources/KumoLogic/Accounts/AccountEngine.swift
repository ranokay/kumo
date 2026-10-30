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
  private let fileProvider: any FileProviderManaging
  private let downloads: AccountDownloads
  private let pending = PendingWork()
  private var mega: (any MegaProtocol)?
  private var record: AccountRecord?
  private var downloadObserver: Task<Void, Never>?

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
    clock: any KumoClock = SystemKumoClock()
  ) {
    self.domainIdentifier = domainIdentifier ?? UUID().uuidString.lowercased()
    self.megaFactory = megaFactory
    self.storeDirectory = storeDirectory
    self.downloadStagingDirectory = downloadStagingDirectory
    self.registry = registry
    self.sessions = sessions
    self.fileProvider = fileProvider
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
      try await mega.fetchNodes(progress: progress)
      let account = try await mega.account()
      let root = try await mega.rootNode()
      let nodes = try await cloudDriveNodes(mega, root: root.handle)

      let writer = try ItemStoreWriter(url: storeURL(for: domainIdentifier))
      try writer.writeFullDrive(root: root.handle, items: nodes)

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
      observeDownloads(mega)
      await pending.end()
      return record
    } catch {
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
      throw error
    }
  }

  /// Resumes an Account without its password. It fetches the nodes so the SDK
  /// is usable, but writes no rows: merging MEGA's differences into the store
  /// belongs to the change tickets (ADR-0003).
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
    let mega = self.mega ?? megaFactory.makeMega(for: domainIdentifier)
    self.mega = mega
    let session = MegaSession(
      token: token,
      account: MegaAccount(userHandle: record.userHandle, email: record.email)
    )
    await pending.begin()
    do {
      let handle = try await mega.resume(session)
      try await mega.fetchNodes(progress: progress)

      let root = try await mega.rootNode()
      let reader = ItemStoreReader(url: storeURL(for: record.domainIdentifier))
      guard let storedRoot = try reader.rootHandle() else {
        throw ItemStoreError.notInitialized(reader.url.path)
      }
      guard handle == record.userHandle else {
        throw Failure.userMismatch(expected: record.userHandle, found: handle)
      }
      guard storedRoot == root.handle else {
        throw Failure.rootMismatch(expected: storedRoot, found: root.handle)
      }

      let domains = try await fileProvider.domainIdentifiers()
      if !domains.contains(record.domainIdentifier) {
        try await fileProvider.addDomain(
          identifier: record.domainIdentifier,
          displayName: record.email
        )
      }
      self.record = record
      observeDownloads(mega)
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

  /// Waits for fileproviderd to catch up with the Drive and then for Kumo's own
  /// work. A turned-off Drive never answers `waitForStabilization` (ADR-0015),
  /// so it fails before the call.
  public func waitUntilStable(timeout: TimeInterval) async throws -> StabilityReport {
    let start = Date()
    let deadline = start.addingTimeInterval(max(timeout, 0))

    let states = try await fileProvider.domainStates()
    if let off = states.first(where: {
      $0.identifier == domainIdentifier && !$0.userEnabled
    }) {
      throw StabilityError.driveTurnedOff(
        displayName: off.displayName,
        finderPath: off.finderPath
      )
    }

    let systemTimeout = deadline.timeIntervalSinceNow
    guard systemTimeout > 0 else { throw StabilityError.timedOut }
    do {
      try await fileProvider.waitForStabilization(
        identifier: domainIdentifier,
        timeout: systemTimeout
      )
    } catch {
      throw StabilityError.systemWaitFailed(String(describing: error))
    }

    do {
      try await pending.waitUntilIdle(timeout: max(deadline.timeIntervalSinceNow, 0))
    } catch {
      throw StabilityError.timedOut
    }
    return StabilityReport(elapsed: Date().timeIntervalSince(start))
  }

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

}

extension AccountEngine {
  /// Downloads a file and hands back a clone of the bytes. A call that makes no
  /// progress for 30 seconds fails with `DownloadFailure.noProgress` while the
  /// SDK carries on (ADR-0013).
  public func download(
    item: ItemIdentifier,
    call: UUID,
    progress: @escaping @Sendable (MegaTransferProgress) -> Void
  ) async throws -> DownloadedContents {
    guard let mega, record != nil else {
      throw MegaError.notSignedIn
    }
    let reader = ItemStoreReader(url: storeURL(for: domainIdentifier))
    guard let row = try reader.item(item) else {
      throw DownloadFailure.itemMissing
    }
    return try await downloads.download(
      item: item,
      call: call,
      row: row,
      mega: mega,
      progress: progress
    )
  }

  /// Cancels the download the call `call` is waiting on, throws away its staged
  /// bytes and fails that call with `DownloadFailure.cancelled` (ADR-0013).
  public func cancelDownload(item: ItemIdentifier, call: UUID) async {
    guard let mega else { return }
    await downloads.cancel(item: item, call: call, mega: mega)
  }

  /// Retries MEGA's pending connections. Every extension request calls this
  /// before it answers (#15).
  public func retryPendingConnections() async {
    guard let mega, record != nil else { return }
    try? await mega.retryPendingConnections()
  }

  /// Clears `error` on the Drive. The app calls it once it runs, so the
  /// extension's `serverUnreachable` answers get retried (ADR-0002).
  public func signalErrorResolved(_ error: FileProviderResolvedError) async {
    await fileProvider.signalErrorResolved(
      driveIdentifier: domainIdentifier,
      error: error
    )
  }

  /// Turns a downloaded item back into a Placeholder.
  public func evictItem(_ item: ItemIdentifier) async throws {
    try await fileProvider.evictItem(
      driveIdentifier: domainIdentifier,
      itemIdentifier: item.hex
    )
  }

  private func observeDownloads(_ mega: any MegaProtocol) {
    // The client owns one stream; cancelling its iteration ends it, so reuse it.
    guard downloadObserver == nil else { return }
    downloadObserver = Task { [weak self] in
      for await completion in mega.downloadCompletions() {
        guard let self else { return }
        await self.downloads.landResumed(path: completion.path, handle: completion.handle)
      }
    }
  }

}

extension AccountEngine {
  private func cloudDriveNodes(
    _ mega: any MegaProtocol,
    root: MegaHandle
  ) async throws -> [MegaNode] {
    var nodes: [MegaNode] = []
    var folders: [MegaHandle] = [root]
    var seen: Set<MegaHandle> = [root]

    while let folder = folders.popLast() {
      for child in try await mega.children(of: folder) {
        guard child.handle != root, seen.insert(child.handle).inserted else { continue }
        nodes.append(child)
        if child.kind == .folder {
          folders.append(child.handle)
        }
      }
    }
    return nodes
  }

  private func discardStore(for domainIdentifier: String) {
    let url = storeURL(for: domainIdentifier)
    for suffix in ["", "-wal", "-shm"] {
      try? FileManager.default.removeItem(
        at: URL(fileURLWithPath: url.path + suffix)
      )
    }
  }
}
