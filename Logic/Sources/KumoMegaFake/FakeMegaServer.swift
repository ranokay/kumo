import Foundation
import KumoLogic
import Synchronization

/// One Account the fake MEGA knows: its tree, its user handle and the password
/// its sign-in checks. Test data only; no app or extension links this target.
public struct FakeMegaAccount: Sendable {
  public let fixture: MegaFixture
  public let password: String

  public init(fixture: MegaFixture, password: String) {
    self.fixture = fixture
    self.password = password
  }
}

/// The fake MEGA's server side: accounts, Sessions and the node tree. Every
/// `FakeMega` client talks to one server, so a Session minted on one client can
/// be resumed on another, as it can on MEGA. A mutation made by one client
/// reaches every listening client as one change batch.
public final class FakeMegaServer: Sendable {
  struct Account {
    let password: String
    let userHandle: MegaHandle
    /// The Cloud Drive root and the Rubbish Bin root; neither is a row's parent
    /// handle in the change feed.
    let rootHandle: MegaHandle
    let rubbishHandle: MegaHandle
    var nodes: [MegaHandle: MegaNode]
    var contents: [MegaHandle: Data]
    var images: [MegaHandle: MegaFileImages]
    /// A failure a test makes one node's image fetch end with, such as MEGA
    /// refusing an image for a file. It is reported after the fetch starts.
    var imageErrors: [MegaHandle: MegaError] = [:]
    var rubbishBin: Set<MegaHandle>
    var nextHandle: UInt64
    var details: MegaAccountDetails
    var storageState: MegaStorageState
    /// MEGA's account-wide file versioning, on until someone turns it off.
    var versioningEnabled = true
    /// A test delivers a new Version's two halves as separate callbacks.
    var splitsVersionChanges = false
    /// With the split on, deliver the new node before the old node's change.
    var deliversNewVersionFirst = false
  }

  struct State {
    var accounts: [String: Account]
    /// Session token to the email it belongs to, until logout.
    var sessions: [String: String]
    var retries: [String: Int] = [:]
    /// A root read the test makes fail, so the engine's reconciliation error
    /// path can be observed.
    var rootNodeErrors: [String: MegaError] = [:]
    var completionStreams: [UUID: AsyncStream<MegaDownloadCompletion>.Continuation] = [:]
    /// Resumed upload events each client receives.
    var uploadResumptionStreams: [UUID: AsyncStream<MegaUploadResumption>.Continuation] = [:]
    /// Uploads the fake reports as SDK-resumed, by their staged path.
    var resumedUploads: [String: FakeResumedUpload] = [:]
    /// A test holds a cancelled transfer's `.finished` event after the
    /// transfer stopped being active, as the SDK reports it later.
    var resumeCancelHeld = false
    var resumeCancelReached = false
    var resumeCancelWaiters: [CheckedContinuation<Void, Never>] = []
    /// The cap Kumo Dev's debug command would set in the SDK.
    var uploadSpeedLimit: Int64 = 0
    var changeListeners: [UUID: ChangeListener] = [:]
    /// Batches a test delivers while the next `fetchNodes` runs, the moment the
    /// SDK replays action packets before it reports the fetch complete.
    var fetchBatches: [MegaNodeChangeBatch] = []
    var storageStreams: [UUID: AsyncStream<MegaStorageState>.Continuation] = [:]
    /// The Account each storage stream belongs to, while that client is signed
    /// in. MEGA pushes a storage change only to that Account's session.
    var storageEmails: [UUID: String] = [:]
    /// Catch-ups a test holds, and the calls waiting on each Account.
    var catchUpCounts: [String: Int] = [:]
    var catchUpsHeld: Set<String> = []
    var catchUpWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    /// Tree reads a test holds, so it can put a batch after a reload's NULL
    /// and before the reconciliation commits.
    var childrenReadCounts: [String: Int] = [:]
    var nodeReadsHeld: Set<String> = []
    var nodeReadWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    /// A failure the next server-side copy ends with, so a test can see what a
    /// failed Conflicted copy upload leaves on the Mac.
    var failNextCopy: MegaError?
    /// One node read a test makes fail, as a transient server error does.
    var failNextNode: MegaError?
    /// Version-chain reads a test makes fail, by node, as a transient server
    /// error does (CONF-12).
    var versionFailures: [MegaHandle: MegaError] = [:]
  }

  let state: Mutex<State>

  /// Downloads a test can hold, resume or cancel.
  public let downloads = FakeDownloadControl()

  /// Image fetches a test can hold, resume or cancel.
  public let images = FakeImageControl()

  /// Uploads and folder requests a test can hold.
  public let uploads = FakeUploadControl()

  /// Renames and moves a test can hold, so the ten-second rule takes no time.
  public let edits = FakeEditControl()

  public init(accounts: [FakeMegaAccount]) {
    var accountsByEmail: [String: Account] = [:]
    for account in accounts {
      let fixture = account.fixture
      var nodes: [MegaHandle: MegaNode] = [:]
      for node in fixture.nodes {
        nodes[node.handle] = node
      }
      nodes[fixture.rubbishNode.handle] = fixture.rubbishNode
      let highestHandle = max(
        (fixture.nodes + [fixture.rubbishNode]).map(\.handle.rawValue).max() ?? 0,
        fixture.account.userHandle.rawValue
      )
      accountsByEmail[fixture.account.email] = Account(
        password: account.password,
        userHandle: fixture.account.userHandle,
        rootHandle: fixture.rootHandle,
        rubbishHandle: fixture.rubbishNode.handle,
        nodes: nodes,
        contents: fixture.fileContents,
        images: fixture.images,
        rubbishBin: [],
        nextHandle: highestHandle + 1,
        details: fixture.accountDetails,
        storageState: fixture.storageState
      )
    }
    state = Mutex(State(accounts: accountsByEmail, sessions: [:]))
  }

  /// Delivers a download completion to every live client, as the SDK does for a
  /// transfer it resumed from its cache after a restart.
  public func emitDownloadCompletion(path: URL, handle: MegaHandle, size: Int64) {
    let completion = MegaDownloadCompletion(path: path, handle: handle, size: size)
    let streams = state.withLock { Array($0.completionStreams.values) }
    for stream in streams {
      stream.yield(completion)
    }
  }

  func addCompletionStream(
    _ id: UUID,
    _ continuation: AsyncStream<MegaDownloadCompletion>.Continuation
  ) {
    state.withLock { $0.completionStreams[id] = continuation }
  }

  func removeCompletionStream(_ id: UUID) {
    state.withLock { _ = $0.completionStreams.removeValue(forKey: id) }
  }

  func addUploadResumptionStream(
    _ id: UUID,
    _ continuation: AsyncStream<MegaUploadResumption>.Continuation
  ) {
    state.withLock { $0.uploadResumptionStreams[id] = continuation }
  }

  func removeUploadResumptionStream(_ id: UUID) {
    state.withLock { _ = $0.uploadResumptionStreams.removeValue(forKey: id) }
  }

  /// Puts the Account in a storage state and tells every client already signed
  /// in, as MEGA's `EVENT_STORAGE` does.
  public func setStorageState(_ newState: MegaStorageState, for email: String) {
    let streams = state.withLock { state -> [AsyncStream<MegaStorageState>.Continuation] in
      state.accounts[email]?.storageState = newState
      return state.storageStreams.compactMap { id, stream in
        state.storageEmails[id] == email ? stream : nil
      }
    }
    for stream in streams {
      stream.yield(newState)
    }
  }

  /// Makes one later node read fail, as a transient server error does.
  public func failNextNodeRead(_ error: MegaError) {
    state.withLock { $0.failNextNode = error }
  }

  /// Removes a node without a change event, as another client's deletion does
  /// before the feed reaches Kumo.
  public func forgetNode(_ handle: MegaHandle, for email: String) {
    state.withLock { state in
      state.accounts[email]?.nodes.removeValue(forKey: handle)
      state.accounts[email]?.contents.removeValue(forKey: handle)
    }
  }

  /// Splits each later new Version's change into two callbacks. `newFirst`
  /// delivers the added node first; the default delivers the old node's change
  /// first, as MEGA's `d` packet does (`docs/research/mega-node-handles.md`).
  public func setSplitVersionChanges(
    _ enabled: Bool,
    newFirst: Bool = false,
    for email: String
  ) {
    state.withLock { state in
      state.accounts[email]?.splitsVersionChanges = enabled
      state.accounts[email]?.deliversNewVersionFirst = newFirst
    }
  }

  struct ChangeListener {
    let email: String?
    let handler: @Sendable (MegaNodeEvent) -> Void
    /// While paused, batches wait here as they do on a disconnected channel.
    var paused = false
    var pending: [MegaNodeChangeBatch] = []
  }

  /// Registers a client's node-feed handler for the Account it signed in to. A
  /// client that has not signed in receives no changes.
  func addChangeListener(
    _ id: UUID,
    email: String?,
    _ handler: @escaping @Sendable (MegaNodeEvent) -> Void
  ) {
    state.withLock {
      $0.changeListeners[id] = ChangeListener(email: email, handler: handler)
    }
  }

  func removeChangeListener(_ id: UUID) {
    state.withLock { _ = $0.changeListeners.removeValue(forKey: id) }
  }

  func emit(_ batch: MegaNodeChangeBatch, from email: String) {
    deliver(batch) { $0.email == email }
  }

  /// A test-only delivery, such as the action packets a resume replays. It has
  /// no Account of its own, so every live client sees it.
  func emitToAll(_ batch: MegaNodeChangeBatch) {
    deliver(batch) { _ in true }
  }

  /// Delivers a batch to the listeners `matches` selects. A paused listener
  /// keeps it for its next catch-up.
  private func deliver(
    _ batch: MegaNodeChangeBatch,
    where matches: (ChangeListener) -> Bool
  ) {
    guard !batch.changes.isEmpty else { return }
    var deliveries: [(handler: @Sendable (MegaNodeEvent) -> Void, event: MegaNodeEvent)] = []
    state.withLock { state in
      for id in Array(state.changeListeners.keys) {
        guard var listener = state.changeListeners[id], matches(listener) else { continue }
        if listener.paused {
          listener.pending.append(batch)
          state.changeListeners[id] = listener
        } else {
          deliveries.append((listener.handler, .changes(batch)))
        }
      }
    }
    for delivery in deliveries {
      delivery.handler(delivery.event)
    }
  }

  /// A test schedules a batch here so it reaches the next `fetchNodes` while
  /// that call is running, before it returns.
  public func deliverDuringNextFetch(_ batch: MegaNodeChangeBatch) {
    state.withLock { $0.fetchBatches.append(batch) }
  }

  /// Called by `FakeMega.fetchNodes` before it reports success, standing in for
  /// the action packets the SDK replays during a resume.
  func deliverFetchBatches() {
    let batches = state.withLock { state -> [MegaNodeChangeBatch] in
      let batches = state.fetchBatches
      state.fetchBatches.removeAll()
      return batches
    }
    for batch in batches {
      emitToAll(batch)
    }
  }

  func signIn(email: String, password: String) throws -> MegaSession {
    try state.withLock { state in
      guard let account = state.accounts[email], account.password == password else {
        throw MegaError.invalidCredentials
      }
      let token = UUID().uuidString
      state.sessions[token] = email
      return MegaSession(token: token, account: Self.account(email: email, account: account))
    }
  }

  func resume(token: String) throws -> MegaAccount {
    try state.withLock { state in
      guard let email = state.sessions[token], let account = state.accounts[email] else {
        throw MegaError.sessionExpired
      }
      return Self.account(email: email, account: account)
    }
  }

  @discardableResult
  func logout(token: String) -> Bool {
    state.withLock { state in
      state.sessions.removeValue(forKey: token) != nil
    }
  }

  /// A server read of the whole tree, authorized by the Session token.
  func nodes(token: String) throws -> [MegaNode] {
    try state.withLock { state in
      guard let email = state.sessions[token], let account = state.accounts[email] else {
        throw MegaError.sessionExpired
      }
      return Array(account.nodes.values)
    }
  }

  func rootNode(email: String) throws -> MegaNode {
    try state.withLock { state in
      guard let account = state.accounts[email] else {
        throw MegaError.sessionExpired
      }
      guard let root = account.nodes[account.rootHandle] else {
        throw MegaError.nodesNotFetched
      }
      return root
    }
  }

  func rubbishNode(email: String) throws -> MegaNode {
    try state.withLock { state in
      guard let account = state.accounts[email] else {
        throw MegaError.sessionExpired
      }
      guard let bin = account.nodes[account.rubbishHandle] else {
        throw MegaError.nodesNotFetched
      }
      return bin
    }
  }

  func node(_ handle: MegaHandle, email: String) throws -> MegaNode {
    try state.withLock { state in
      if let failure = state.failNextNode {
        state.failNextNode = nil
        throw failure
      }
      guard let account = state.accounts[email] else {
        throw MegaError.sessionExpired
      }
      guard let node = account.nodes[handle] else {
        throw MegaError.nodeNotFound(handle)
      }
      return node
    }
  }

  /// The bytes the fake serves for a file, or nil for a file the fixture has no
  /// content for (a large sample the tests only cancel).
  func content(for handle: MegaHandle, email: String) -> Data? {
    state.withLock { state in
      state.accounts[email]?.contents[handle]
    }
  }

  func children(of folder: MegaHandle, email: String) throws -> [MegaNode] {
    state.withLock { state in
      state.childrenReadCounts[email, default: 0] += 1
    }
    return try state.withLock { state in
      guard let account = state.accounts[email] else {
        throw MegaError.sessionExpired
      }
      guard let parent = account.nodes[folder] else {
        throw MegaError.nodeNotFound(folder)
      }
      guard parent.kind == .folder else {
        return []
      }
      return account.nodes.values
        .filter { $0.parent == folder }
        .sorted { $0.name < $1.name }
    }
  }

  /// Makes every Version-chain read of the node fail, so a test can see what a
  /// transient error leaves behind (CONF-12).
  public func failVersions(of handle: MegaHandle, with error: MegaError) {
    state.withLock { $0.versionFailures[handle] = error }
  }

  public func clearVersionFailure(of handle: MegaHandle) {
    state.withLock { $0.versionFailures[handle] = nil }
  }

  /// Every Version of a file, current first. MEGA re-parents an older node under
  /// the node that replaced it, so the chain is the current node followed by its
  /// file children (`docs/research/mega-node-handles.md`).
  func versions(of handle: MegaHandle, email: String) throws -> [MegaNode] {
    try state.withLock { state in
      if let failure = state.versionFailures[handle] {
        throw failure
      }
      guard let account = state.accounts[email] else {
        throw MegaError.sessionExpired
      }
      guard let current = account.nodes[handle] else {
        throw MegaError.nodeNotFound(handle)
      }
      guard current.kind == .file else { return [] }
      var versions = [current]
      var seen: Set<MegaHandle> = [handle]
      var next: MegaHandle? = handle
      while let parent = next {
        next = nil
        let candidates = account.nodes.values.filter {
          $0.kind == .file && $0.parent == parent && !seen.contains($0.handle)
        }
        guard let older = candidates.max(by: { $0.handle < $1.handle }) else {
          continue
        }
        versions.append(older)
        seen.insert(older.handle)
        next = older.handle
      }
      return versions
    }
  }

}

extension FakeMegaServer {
  func storageState(for email: String) throws -> MegaStorageState {
    try state.withLock { state in
      guard let account = state.accounts[email] else {
        throw MegaError.notSignedIn
      }
      return account.storageState
    }
  }

  func fileVersioning(token: String) throws -> Bool {
    try state.withLock { state in
      guard let email = state.sessions[token], let account = state.accounts[email] else {
        throw MegaError.sessionExpired
      }
      return account.versioningEnabled
    }
  }

  func setFileVersioning(_ enabled: Bool, token: String) throws {
    try state.withLock { state in
      guard let email = state.sessions[token], var account = state.accounts[email] else {
        throw MegaError.sessionExpired
      }
      account.versioningEnabled = enabled
      state.accounts[email] = account
    }
  }

  func accountDetails(for email: String) throws -> MegaAccountDetails {
    try state.withLock { state in
      guard let account = state.accounts[email] else {
        throw MegaError.notSignedIn
      }
      return account.details
    }
  }

  func addStorageStream(
    _ id: UUID,
    _ continuation: AsyncStream<MegaStorageState>.Continuation
  ) {
    state.withLock { $0.storageStreams[id] = continuation }
  }

  func removeStorageStream(_ id: UUID) {
    state.withLock { state in
      _ = state.storageStreams.removeValue(forKey: id)
      _ = state.storageEmails.removeValue(forKey: id)
    }
  }

  func bindStorageStream(_ id: UUID, email: String) {
    state.withLock { $0.storageEmails[id] = email }
  }

  func unbindStorageStream(_ id: UUID) {
    state.withLock { _ = $0.storageEmails.removeValue(forKey: id) }
  }
}
