import Foundation
import KumoLogic
import Synchronization

// MegaProtocol's calls are async; the fake answers without suspension.
// swiftlint:disable async_without_await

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
/// be resumed on another, as it can on MEGA.
public final class FakeMegaServer: Sendable {
  private struct Account {
    let password: String
    let userHandle: MegaHandle
    var nodes: [MegaHandle: MegaNode]
    var rubbishBin: Set<MegaHandle>
    var nextHandle: UInt64
  }

  private struct State {
    var accounts: [String: Account]
    /// Session token to the email it belongs to, until logout.
    var sessions: [String: String]
  }

  private let state: Mutex<State>

  public init(accounts: [FakeMegaAccount]) {
    var accountsByEmail: [String: Account] = [:]
    for account in accounts {
      let fixture = account.fixture
      var nodes: [MegaHandle: MegaNode] = [:]
      for node in fixture.nodes {
        nodes[node.handle] = node
      }
      let highestHandle = max(
        fixture.nodes.map(\.handle.rawValue).max() ?? 0,
        fixture.account.userHandle.rawValue
      )
      accountsByEmail[fixture.account.email] = Account(
        password: account.password,
        userHandle: fixture.account.userHandle,
        nodes: nodes,
        rubbishBin: [],
        nextHandle: highestHandle + 1
      )
    }
    state = Mutex(State(accounts: accountsByEmail, sessions: [:]))
  }

  /// The handles in the Account's Rubbish Bin. `remove` never adds one.
  public func rubbishBinHandles(for email: String) -> [MegaHandle] {
    state.withLock { state in
      state.accounts[email].map { Array($0.rubbishBin) } ?? []
    }
  }

  /// How many Sessions MEGA still accepts. A failed sign-in must leave none.
  public func sessionCount() -> Int {
    state.withLock { $0.sessions.count }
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
      guard let root = account.nodes.values.first(where: { $0.parent == nil }) else {
        throw MegaError.nodesNotFetched
      }
      return root
    }
  }

  func node(_ handle: MegaHandle, email: String) throws -> MegaNode {
    try state.withLock { state in
      guard let account = state.accounts[email] else {
        throw MegaError.sessionExpired
      }
      guard let node = account.nodes[handle] else {
        throw MegaError.nodeNotFound(handle)
      }
      return node
    }
  }

  func children(of folder: MegaHandle, email: String) throws -> [MegaNode] {
    try state.withLock { state in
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

  func createFolder(named name: String, in parent: MegaHandle, token: String) throws -> MegaNode {
    try state.withLock { state in
      guard let email = state.sessions[token], var account = state.accounts[email] else {
        throw MegaError.sessionExpired
      }
      guard let parentNode = account.nodes[parent] else {
        throw MegaError.nodeNotFound(parent)
      }
      guard parentNode.kind == .folder else {
        throw MegaError.nodeNotFound(parent)
      }
      if account.nodes.values.contains(where: { $0.parent == parent && $0.name == name }) {
        throw MegaError.alreadyExists(name)
      }
      var handle = account.nextHandle
      while handle == account.userHandle.rawValue || account.nodes[MegaHandle(handle)] != nil {
        handle += 1
      }
      account.nextHandle = handle + 1
      let node = MegaNode(
        handle: MegaHandle(handle),
        parent: parent,
        name: name,
        kind: .folder,
        size: nil,
        creationDate: Date(),
        modificationDate: nil,
        fingerprint: nil
      )
      account.nodes[node.handle] = node
      state.accounts[email] = account
      return node
    }
  }

  func remove(_ handle: MegaHandle, token: String) throws {
    try state.withLock { state in
      guard let email = state.sessions[token], var account = state.accounts[email] else {
        throw MegaError.sessionExpired
      }
      guard account.nodes[handle] != nil else {
        throw MegaError.nodeNotFound(handle)
      }
      var removed: Set<MegaHandle> = [handle]
      var pending: [MegaHandle] = [handle]
      while let next = pending.popLast() {
        for node in account.nodes.values where node.parent == next && !removed.contains(node.handle)
        {
          removed.insert(node.handle)
          pending.append(node.handle)
        }
      }
      for handle in removed {
        account.nodes.removeValue(forKey: handle)
      }
      state.accounts[email] = account
    }
  }

  private static func account(email: String, account: Account) -> MegaAccount {
    MegaAccount(userHandle: account.userHandle, email: email)
  }
}

/// A client of the fake MEGA. Each client holds the Session it signed in or
/// resumed and whether it has fetched nodes, as one `MegaApi` does.
public final class FakeMega: MegaProtocol, @unchecked Sendable {
  private struct ClientState {
    var session: MegaSession?
    var fetchedNodes = false
  }

  private let server: FakeMegaServer
  private let fetchError: MegaError?
  private let state = Mutex(ClientState())

  public init(server: FakeMegaServer, fetchError: MegaError? = nil) {
    self.server = server
    self.fetchError = fetchError
  }

  public func signIn(email: String, password: String) async throws -> MegaSession {
    let session = try server.signIn(email: email, password: password)
    state.withLock { state in
      state = ClientState(session: session)
    }
    return session
  }

  public func resume(_ session: MegaSession) async throws -> MegaHandle {
    let account = try server.resume(token: session.token)
    state.withLock { state in
      state = ClientState(session: MegaSession(token: session.token, account: account))
    }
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
    state.withLock { state in
      // A concurrent sign-in may have replaced the Session; only the Session
      // whose nodes were fetched is marked fetched.
      if state.session?.token == token {
        state.fetchedNodes = true
      }
    }
  }

  public func rootNode() async throws -> MegaNode {
    try server.rootNode(email: try fetchedEmail())
  }

  public func children(of folder: MegaHandle) async throws -> [MegaNode] {
    try server.children(of: folder, email: try fetchedEmail())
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

  public func createFolder(named name: String, in parent: MegaHandle) async throws -> MegaNode {
    _ = try fetchedEmail()
    return try server.createFolder(named: name, in: parent, token: try signedInToken())
  }

  public func remove(_ handle: MegaHandle) async throws {
    _ = try fetchedEmail()
    try server.remove(handle, token: try signedInToken())
  }

  public func logout() async throws {
    let token = try state.withLock { state -> String in
      guard let session = state.session else {
        throw MegaError.notSignedIn
      }
      return session.token
    }
    let wasValid = server.logout(token: token)
    state.withLock { state in
      // A concurrent sign-in may have started a newer Session; keep it.
      if state.session?.token == token {
        state = ClientState()
      }
    }
    if !wasValid {
      throw MegaError.sessionExpired
    }
  }

  private func signedInToken() throws -> String {
    try state.withLock { state in
      guard let session = state.session else {
        throw MegaError.notSignedIn
      }
      return session.token
    }
  }

  private func fetchedEmail() throws -> String {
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

// swiftlint:enable async_without_await
