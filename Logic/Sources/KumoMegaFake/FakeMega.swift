import Foundation
import KumoLogic
import Synchronization

// MegaProtocol's calls are async; the fake answers without suspension.
// swiftlint:disable async_without_await

/// A client of the fake MEGA. Each client holds the Session it signed in or
/// resumed and whether it has fetched nodes, as one `MegaApi` does.
public final class FakeMega: MegaProtocol, @unchecked Sendable {
  private struct ClientState {
    var session: MegaSession?
    var fetchedNodes = false
    var changeHandler: (@Sendable (MegaNodeEvent) -> Void)?
  }

  let server: FakeMegaServer
  private let fetchError: MegaError?
  private let streamID = UUID()
  private let changeListenerID = UUID()
  private let completions: AsyncStream<MegaDownloadCompletion>
  private let storageChanges: AsyncStream<MegaStorageState>
  let uploadResumptions: AsyncStream<MegaUploadResumption>
  private let resumptionStreamID = UUID()
  private let state = Mutex(ClientState())

  public init(server: FakeMegaServer, fetchError: MegaError? = nil) {
    self.server = server
    self.fetchError = fetchError
    let (stream, continuation) = AsyncStream.makeStream(
      of: MegaDownloadCompletion.self,
      bufferingPolicy: .unbounded
    )
    completions = stream
    server.addCompletionStream(streamID, continuation)
    let (states, stateContinuation) = AsyncStream.makeStream(
      of: MegaStorageState.self,
      bufferingPolicy: .unbounded
    )
    storageChanges = states
    let (resumptions, resumptionContinuation) = AsyncStream.makeStream(
      of: MegaUploadResumption.self,
      bufferingPolicy: .unbounded
    )
    uploadResumptions = resumptions
    server.addUploadResumptionStream(resumptionStreamID, resumptionContinuation)
    // An SDK that resumes at login reports the transfers it restored. A test
    // may register one before this client exists.
    for upload in server.announcedResumedUploads() {
      resumptionContinuation.yield(.started(upload))
    }
    server.addStorageStream(streamID, stateContinuation)
  }

  deinit {
    server.removeCompletionStream(streamID)
    server.removeChangeListener(changeListenerID)
    server.removeStorageStream(streamID)
    server.removeUploadResumptionStream(resumptionStreamID)
  }

  public func signIn(email: String, password: String, code: String?) async throws -> MegaSession {
    let session = try server.signIn(email: email, password: password, code: code)
    state.withLock { state in
      state.session = session
      state.fetchedNodes = false
    }
    rebindChangeListener()
    server.bindStorageStream(streamID, email: session.account.email)
    return session
  }

  public func resume(_ session: MegaSession) async throws -> MegaHandle {
    let account = try server.resume(token: session.token)
    state.withLock { state in
      state.session = MegaSession(token: session.token, account: account)
      state.fetchedNodes = false
    }
    rebindChangeListener()
    server.bindStorageStream(streamID, email: account.email)
    return account.userHandle
  }

  public func fetchNodes(progress: @escaping @Sendable (MegaFetchProgress) -> Void) async throws {
    if let fetchError {
      throw fetchError
    }
    let token = try signedInToken()
    let nodes = try server.nodes(token: token)
    let total = max(Int64(nodes.count), 1)
    progress(MegaFetchProgress(loaded: 0, total: total))
    let step = max(Int64(1), total / 4)
    var loaded: Int64 = 0
    while loaded < min(Int64(nodes.count), total) {
      loaded = min(Int64(nodes.count), loaded + step)
      progress(MegaFetchProgress(loaded: loaded, total: total))
    }
    if loaded < total {
      progress(MegaFetchProgress(loaded: total, total: total))
    }
    // A cache resume replays the action packets missed while Kumo was quit
    // here, before the call reports success (docs/research/mega-sdk-resume-and-accounts.md).
    server.deliverFetchBatches()
    state.withLock { state in
      // A concurrent sign-in may have replaced the Session; only the Session
      // whose nodes were fetched is marked fetched.
      if state.session?.token == token {
        state.fetchedNodes = true
      }
    }
    // Every full fetch ends with the SDK's NULL node batch, including a
    // routine resume's.
    server.send(.batchEnded, listenerID: changeListenerID)
  }

  public func rootNode() async throws -> MegaNode {
    let email = try fetchedEmail()
    if let error = server.rootNodeError(for: email) {
      throw error
    }
    return try server.rootNode(email: email)
  }

  public func rubbishNode() async throws -> MegaNode {
    try server.rubbishNode(email: try fetchedEmail())
  }

  public func children(of folder: MegaHandle) async throws -> [MegaNode] {
    let email = try fetchedEmail()
    await server.waitForNodeReads(email: email)
    return try server.children(of: folder, email: email)
  }

  public func node(_ handle: MegaHandle) async throws -> MegaNode {
    try server.node(handle, email: try fetchedEmail())
  }

  public func account() async throws -> MegaAccount {
    try state.withLock { state in
      guard let session = state.session else {
        throw MegaError.notSignedIn
      }
      guard state.fetchedNodes else {
        throw MegaError.nodesNotFetched
      }
      return session.account
    }
  }

  public func fileVersioning() async throws -> Bool {
    try server.fileVersioning(token: try signedInToken())
  }

  public func setFileVersioning(_ enabled: Bool) async throws {
    try server.setFileVersioning(enabled, token: try signedInToken())
  }

  public func rename(_ handle: MegaHandle, to name: String) async throws -> MegaNode {
    _ = try fetchedEmail()
    return try await server.rename(handle, to: name, token: try signedInToken())
  }

  public func move(_ handle: MegaHandle, to parent: MegaHandle) async throws -> MegaNode {
    _ = try fetchedEmail()
    return try await server.move(handle, to: parent, token: try signedInToken())
  }

  public func remove(_ handle: MegaHandle) async throws {
    _ = try fetchedEmail()
    try await server.remove(handle, token: try signedInToken())
  }

  public func fingerprint(of url: URL) async throws -> String {
    _ = try fetchedEmail()
    guard let value = FakeFingerprint.of(fileAt: url) else {
      throw MegaError.mega(code: -2, message: "could not fingerprint \(url.path)")
    }
    return value
  }

  public func versions(of handle: MegaHandle) async throws -> [MegaNode] {
    try server.versions(of: handle, email: try fetchedEmail())
  }

  public func copy(
    _ handle: MegaHandle,
    to parent: MegaHandle,
    as name: String
  ) async throws -> MegaNode {
    _ = try fetchedEmail()
    return try await server.copyFile(
      handle, to: parent, named: name, token: try signedInToken())
  }
  public func observeNodeEvents(
    _ handler: @escaping @Sendable (MegaNodeEvent) -> Void
  ) {
    state.withLock { $0.changeHandler = handler }
    rebindChangeListener()
  }

  /// The server registration follows the current Session, so logout stops
  /// deliveries and a later sign-in starts them for the new Account.
  private func rebindChangeListener() {
    let (email, handler) = state.withLock { state in
      (state.session?.account.email, state.changeHandler)
    }
    guard let handler else { return }
    server.addChangeListener(changeListenerID, email: email, handler)
  }

  public func download(
    _ handle: MegaHandle,
    as token: MegaDownloadToken,
    to url: URL,
    progress: @escaping @Sendable (MegaTransferProgress) -> Void
  ) async throws {
    let email = try fetchedEmail()
    let node = try server.node(handle, email: email)
    guard node.kind == .file else { throw MegaError.nodeNotFound(handle) }
    let total = node.size ?? 0
    progress(MegaTransferProgress(transferred: 0, total: total))
    if await server.downloads.waitIfStalled(handle, token: token) {
      throw MegaError.cancelled
    }

    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
      throw MegaError.mega(code: -22, message: "could not create \(url.path)")
    }
    let file = try FileHandle(forWritingTo: url)
    defer { try? file.close() }

    if let content = server.content(for: handle, email: email) {
      var offset = 0
      let chunk = 1 << 16
      while offset < content.count {
        if server.downloads.isCancelled(token) { throw MegaError.cancelled }
        let end = min(offset + chunk, content.count)
        try file.write(contentsOf: content[offset..<end])
        offset = end
        progress(MegaTransferProgress(transferred: Int64(offset), total: total))
      }
      return
    }

    // A large sample with no fixture bytes: write zeroes slowly enough for a
    // cancel to arrive first.
    var written: Int64 = 0
    while written < total {
      if server.downloads.isCancelled(token) { throw MegaError.cancelled }
      let step = min(Int64(1 << 20), total - written)
      try file.write(contentsOf: Data(repeating: 0, count: Int(step)))
      written += step
      progress(MegaTransferProgress(transferred: written, total: total))
      if total > 8 << 20 {
        try await Task.sleep(for: .milliseconds(2))
      }
    }
  }

  public func cancelDownload(_ handle: MegaHandle, as token: MegaDownloadToken) async {
    await server.downloads.cancel(handle, token: token)
  }

  public func downloadCompletions() -> AsyncStream<MegaDownloadCompletion> {
    completions
  }

  public func logout() async throws {
    let token = try state.withLock { state -> String in
      guard let session = state.session else {
        throw MegaError.notSignedIn
      }
      return session.token
    }
    let wasValid = server.logout(token: token)
    let remainingEmail = state.withLock { state -> String? in
      // A concurrent sign-in may have started a newer Session; keep it.
      if state.session?.token == token {
        state.session = nil
        state.fetchedNodes = false
        return nil
      }
      return state.session?.account.email
    }
    if let remainingEmail {
      server.bindStorageStream(streamID, email: remainingEmail)
    } else {
      server.unbindStorageStream(streamID)
      server.removeChangeListener(changeListenerID)
    }
    if !wasValid {
      throw MegaError.sessionExpired
    }
  }

  func signedInToken() throws -> String {
    try state.withLock { state in
      guard let session = state.session else {
        throw MegaError.notSignedIn
      }
      return session.token
    }
  }

  func fetchedEmail() throws -> String {
    try state.withLock { state in
      guard let session = state.session else {
        throw MegaError.notSignedIn
      }
      guard state.fetchedNodes else {
        throw MegaError.nodesNotFetched
      }
      return session.account.email
    }
  }
}

extension FakeMega {
  public func accountDetails() async throws -> MegaAccountDetails {
    try server.accountDetails(for: try fetchedEmail())
  }

  public func storageState() async throws -> MegaStorageState {
    try server.storageState(for: try fetchedEmail())
  }

  public func storageStateChanges() -> AsyncStream<MegaStorageState> {
    storageChanges
  }
}

extension FakeMega {
  public func retryPendingConnections() async throws {
    guard let email = state.withLock({ $0.session?.account.email }) else {
      throw MegaError.notSignedIn
    }
    server.recordRetry(email: email)
  }

  public func catchup() async throws {
    let email = try state.withLock { state -> String in
      guard let session = state.session else {
        throw MegaError.notSignedIn
      }
      return session.account.email
    }
    server.recordCatchUp(email: email)
    await server.waitForCatchUp(email: email)
    server.catchUp(listenerID: changeListenerID)
  }

  /// A forced reload reads the whole tree from the servers and ends with the
  /// SDK's NULL batch. It sends no `EVENT_RELOADING`, which only API_ETOOMANY
  /// produces (`src/megaclient.cpp:26177-26197`).
  public func reload() async throws {
    _ = try fetchedEmail()
    server.reload(listenerID: changeListenerID)
  }

}
// swiftlint:enable async_without_await
