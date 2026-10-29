import Foundation

/// The per-Account core. It owns the sign-in and resume order, mints the domain
/// identifier, writes the item store and calls the File Provider manager
/// through its ports. The app only builds the ports and forwards events.
public struct AccountEngine: Sendable {
  public enum Failure: Error, Equatable, CustomStringConvertible {
    case sessionMissing(MegaHandle)
    case userMismatch(expected: MegaHandle, found: MegaHandle)
    case rootMismatch(expected: MegaHandle, found: MegaHandle)

    public var description: String {
      switch self {
      case .sessionMissing(let handle):
        return "no Session for Account \(handle.hex)"
      case .userMismatch(let expected, let found):
        return "the Session belongs to \(found.hex), not \(expected.hex)"
      case .rootMismatch(let expected, let found):
        return "the store holds root \(expected.hex), but MEGA reports \(found.hex)"
      }
    }
  }

  public let megaFactory: any MegaFactory
  public let storeDirectory: URL
  public let registry: AccountRegistry
  public let sessions: any SessionStore
  public let fileProvider: any FileProviderManaging

  public init(
    megaFactory: any MegaFactory,
    storeDirectory: URL,
    registry: AccountRegistry,
    sessions: any SessionStore,
    fileProvider: any FileProviderManaging
  ) {
    self.megaFactory = megaFactory
    self.storeDirectory = storeDirectory
    self.registry = registry
    self.sessions = sessions
    self.fileProvider = fileProvider
  }

  /// The store is named after the domain identifier, so an Account removed and
  /// added again gets a fresh store (ADR-0010).
  public func storeURL(for domainIdentifier: String) -> URL {
    storeDirectory.appendingPathComponent("\(domainIdentifier).sqlite")
  }

  /// Signs in, fetches the whole Cloud Drive, fills the store, then adds the
  /// Drive. Any failure after MEGA minted a Session logs it out and removes
  /// every trace of the attempt.
  public func signIn(
    email: String,
    password: String,
    progress: @escaping @Sendable (MegaFetchProgress) -> Void = { _ in }
  ) async throws -> AccountRecord {
    let domainIdentifier = UUID().uuidString.lowercased()
    let mega = megaFactory.makeMega(for: domainIdentifier)
    var session: MegaSession?

    do {
      let signedIn = try await mega.signIn(email: email, password: password)
      session = signedIn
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
      try registry.add(record)
      try await fileProvider.addDomain(
        identifier: domainIdentifier,
        displayName: account.email
      )
      return record
    } catch {
      if session != nil {
        try? await mega.logout()
      }
      if let session {
        try? sessions.delete(for: session.account.userHandle)
      }
      try? registry.remove(domainIdentifier: domainIdentifier)
      discardStore(for: domainIdentifier)
      megaFactory.discardMega(for: domainIdentifier)
      throw error
    }
  }

  /// Resumes an Account without its password. It fetches the nodes so the SDK
  /// is usable, but writes no rows: merging MEGA's differences into the store
  /// belongs to the change tickets (ADR-0003).
  public func resume(
    _ record: AccountRecord,
    progress: @escaping @Sendable (MegaFetchProgress) -> Void = { _ in }
  ) async throws {
    guard let token = try sessions.token(for: record.userHandle) else {
      throw Failure.sessionMissing(record.userHandle)
    }
    let mega = megaFactory.makeMega(for: record.domainIdentifier)
    let session = MegaSession(
      token: token,
      account: MegaAccount(userHandle: record.userHandle, email: record.email)
    )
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
  }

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
