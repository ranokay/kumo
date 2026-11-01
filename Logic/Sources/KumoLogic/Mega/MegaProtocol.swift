import Foundation

/// A MEGA node's handle. Handles are unique while the node exists and are never reused.
public struct MegaHandle: Hashable, Sendable, Comparable, RawRepresentable, CustomStringConvertible
{
  public let rawValue: UInt64

  public init(rawValue: UInt64) {
    self.rawValue = rawValue
  }

  public init(_ rawValue: UInt64) {
    self.rawValue = rawValue
  }

  /// Reads the 16 hex characters Kumo writes for a handle.
  public init?(hex: String) {
    guard hex.count == 16, let value = UInt64(hex, radix: 16) else { return nil }
    self.rawValue = value
  }

  public static func < (lhs: MegaHandle, rhs: MegaHandle) -> Bool {
    lhs.rawValue < rhs.rawValue
  }

  public var description: String {
    String(rawValue, radix: 16)
  }

  /// The handle as 16 lowercase hex characters. Kumo writes handles and item
  /// identifiers in this form wherever they are stored or compared as text.
  public var hex: String {
    String(format: "%016llx", rawValue)
  }
}

public enum MegaNodeKind: Sendable, Equatable {
  case file
  case folder
}

/// A read-only snapshot of one MEGA node (`include/megaapi.h:543`).
public struct MegaNode: Sendable, Equatable {
  public let handle: MegaHandle
  /// The parent's handle, or nil for the Cloud Drive root.
  public let parent: MegaHandle?
  public let name: String
  public let kind: MegaNodeKind
  /// nil for a folder: MEGA reports no meaningful size for one.
  public let size: Int64?
  public let creationDate: Date
  /// nil for a folder: MEGA reports no meaningful modification date for one.
  public let modificationDate: Date?
  /// MEGA's Base64 fingerprint. Folders and fresh files can have none.
  public let fingerprint: String?

  public init(
    handle: MegaHandle,
    parent: MegaHandle?,
    name: String,
    kind: MegaNodeKind,
    size: Int64?,
    creationDate: Date,
    modificationDate: Date?,
    fingerprint: String?
  ) {
    self.handle = handle
    self.parent = parent
    self.name = name
    self.kind = kind
    self.size = size
    self.creationDate = creationDate
    self.modificationDate = modificationDate
    self.fingerprint = fingerprint
  }
}

/// One node in a `onNodesUpdate` batch. A removed node still carries its
/// handle; the SDK reports every node a deletion or move-out touched.
public struct MegaNodeChange: Sendable, Equatable {
  public let node: MegaNode
  public let isRemoved: Bool

  public init(node: MegaNode, isRemoved: Bool) {
    self.node = node
    self.isRemoved = isRemoved
  }
}

/// One `onNodesUpdate` callback's nodes, in the order MEGA reported them.
public struct MegaNodeChangeBatch: Sendable, Equatable {
  public let changes: [MegaNodeChange]

  public init(changes: [MegaNodeChange]) {
    self.changes = changes
  }
}

/// One event from MEGA's node feed. `reloading` is `EVENT_RELOADING`, which the
/// SDK sends before it reloads the whole tree from the servers. `batchEnded` is
/// the `NULL` node list the SDK sends at the end of every full fetch, including
/// a routine resume and a reload.
public enum MegaNodeEvent: Sendable, Equatable {
  case changes(MegaNodeChangeBatch)
  case reloading
  case batchEnded
}

public struct MegaAccount: Sendable, Equatable {
  public let userHandle: MegaHandle
  public let email: String

  public init(userHandle: MegaHandle, email: String) {
    self.userHandle = userHandle
    self.email = email
  }
}

/// The storage figures MEGA reports for an Account. Kumo computes no threshold
/// of its own; the storage state below says how full MEGA considers it.
public struct MegaAccountDetails: Sendable, Equatable {
  public let storageUsed: Int64
  public let storageTotal: Int64

  public init(storageUsed: Int64, storageTotal: Int64) {
    self.storageUsed = storageUsed
    self.storageTotal = storageTotal
  }
}

/// MEGA's own storage state (`MegaApi::STORAGE_STATE_*`). Green is normal,
/// orange is almost full, red is full and stops uploads, and paywall is a full
/// Account MEGA has put behind its paywall.
public enum MegaStorageState: String, Sendable, Equatable, CaseIterable {
  case green
  case orange
  case red
  case paywall
}

/// What Kumo keeps for an Account instead of its password.
public struct MegaSession: Sendable, Equatable {
  public let token: String
  public let account: MegaAccount

  public init(token: String, account: MegaAccount) {
    self.token = token
    self.account = account
  }
}

/// Counts reported while `fetchNodes` runs. The units are MEGA's own: nodes in the
/// fake, response progress from the SDK. Only the shape is part of the contract.
public struct MegaFetchProgress: Sendable, Equatable {
  public let loaded: Int64
  public let total: Int64

  public init(loaded: Int64, total: Int64) {
    self.loaded = loaded
    self.total = total
  }

  public var isComplete: Bool {
    total > 0 && loaded >= total
  }
}

/// Bytes a file download has written and the size it is heading for.
public struct MegaTransferProgress: Sendable, Equatable {
  public let transferred: Int64
  public let total: Int64

  public init(transferred: Int64, total: Int64) {
    self.transferred = transferred
    self.total = total
  }
}

/// A download the SDK finished without Kumo asking in this run: one it resumed
/// from its transfer cache after a restart (ADR-0013). The path is the file the
/// SDK wrote, named after the item identifier, so the app can land it.
public struct MegaDownloadCompletion: Sendable, Equatable {
  public let path: URL
  public let handle: MegaHandle
  public let size: Int64

  public init(path: URL, handle: MegaHandle, size: Int64) {
    self.path = path
    self.handle = handle
    self.size = size
  }
}

/// Kumo's typed view of MEGA's failures. Codes come from `megaapi.h`'s `ErrorCodes`,
/// or from Kumo where the SDK has no code for the state.
public enum MegaError: Error, Sendable, Equatable, CustomStringConvertible {
  /// API_EKEY or API_ENOENT at sign-in.
  case invalidCredentials
  /// API_ESID, or a Session MEGA no longer accepts.
  case sessionExpired
  /// Kumo asked before a Session was established.
  case notSignedIn
  /// Kumo read nodes before `fetchNodes` completed; the SDK answers NULL there.
  case nodesNotFetched
  case nodeNotFound(MegaHandle)
  /// API_EEXIST when MEGA refuses a second folder of the same name.
  case alreadyExists(String)
  /// MEGA's login completed but returned no Session string.
  case missingSessionKey
  /// A resumed Session left no user handle.
  case missingUserHandle
  /// MEGA's session list has no row for the client that asked.
  case sessionRowMissing
  /// MEGA has no email for the Account after `fetchNodes`.
  case missingAccountEmail
  /// MEGA's account-details request returned no details.
  case missingAccountDetails
  /// A session-list row carried no user agent.
  case missingUserAgent
  /// A download or upload was cancelled, either by the user or by Kumo.
  case cancelled
  /// Every other code, kept with MEGA's text so the app can name the cause.
  case mega(code: Int, message: String)

  public var description: String {
    switch self {
    case .invalidCredentials: return "invalid credentials"
    case .sessionExpired: return "session expired"
    case .notSignedIn: return "not signed in"
    case .nodesNotFetched: return "nodes not fetched"
    case .nodeNotFound(let handle): return "node \(handle) not found"
    case .alreadyExists(let name): return "already exists: \(name)"
    case .missingSessionKey: return "MEGA returned no Session string"
    case .missingUserHandle: return "MEGA returned no user handle"
    case .sessionRowMissing: return "MEGA's session list has no current row"
    case .missingAccountEmail: return "MEGA has no email for the Account"
    case .missingAccountDetails: return "MEGA returned no account details"
    case .missingUserAgent: return "the session row has no user agent"
    case .cancelled: return "cancelled"
    case .mega(let code, let message): return "MEGA error \(code): \(message)"
    }
  }
}

extension MegaError: CustomNSError {
  public static var errorDomain: String {
    "dev.ranokay.kumo.mega"
  }

  public var errorCode: Int {
    switch self {
    case .invalidCredentials: return -14
    case .sessionExpired: return -15
    case .notSignedIn: return -1000
    case .nodesNotFetched: return -1001
    case .nodeNotFound: return -1002
    case .alreadyExists: return -12
    case .missingSessionKey: return -1003
    case .missingUserHandle: return -1004
    case .sessionRowMissing: return -1005
    case .missingAccountEmail: return -1006
    case .missingAccountDetails: return -1010
    case .missingUserAgent: return -1007
    case .cancelled: return -1008
    case .mega(let code, _): return code
    }
  }
}

/// Every call Kumo makes to MEGA goes through this protocol (ADR-0007). The SDK
/// adapter and the fake implement it, and one contract suite runs against both.
public protocol MegaProtocol: Sendable {
  func signIn(email: String, password: String) async throws -> MegaSession
  /// Resumes a Session and returns its user handle. `account()` supplies the
  /// email and handle once `fetchNodes` has loaded the Account.
  func resume(_ session: MegaSession) async throws -> MegaHandle
  func fetchNodes(progress: @escaping @Sendable (MegaFetchProgress) -> Void) async throws
  func rootNode() async throws -> MegaNode
  func children(of folder: MegaHandle) async throws -> [MegaNode]
  func node(_ handle: MegaHandle) async throws -> MegaNode
  /// The Account's user handle and email. MEGA loads the email with
  /// `fetchNodes` (`src/megaapi_impl.cpp:7447-7457`), so before a fetch this
  /// throws `.nodesNotFetched`; a signed-in client never reports `.notSignedIn`.
  func account() async throws -> MegaAccount
  /// MEGA's storage figures for the Account. It requests them from MEGA; Kumo
  /// never infers a threshold from them.
  func accountDetails() async throws -> MegaAccountDetails
  /// The storage state MEGA last reported for the Account.
  func storageState() async throws -> MegaStorageState
  /// Storage states MEGA pushes while this client is signed in.
  func storageStateChanges() -> AsyncStream<MegaStorageState>
  /// Whether the Account keeps a file's earlier Versions. The setting is
  /// account-wide, and it is on when MEGA has never stored it
  /// (`docs/research/mega-node-handles.md`).
  func fileVersioning() async throws -> Bool
  /// Sets the Account-wide versioning option. A test that changes it restores
  /// the Account's original value, even when it fails.
  func setFileVersioning(_ enabled: Bool) async throws
  func createFolder(named name: String, in parent: MegaHandle) async throws -> MegaNode
  /// Uploads a local file under `parent`, reporting the bytes MEGA has taken.
  /// A file of the same name in `parent` becomes the first Version of the new
  /// node, or is replaced when versioning is off (ADR-0003). The returned node
  /// is MEGA's new node; its handle is the new content version.
  func uploadFile(
    at url: URL,
    named name: String,
    in parent: MegaHandle,
    as token: MegaUploadToken,
    progress: @escaping @Sendable (MegaTransferProgress) -> Void
  ) async throws -> MegaNode
  /// Stops the upload run `token` identifies. A transfer that already finished
  /// is left alone.
  func cancelUpload(as token: MegaUploadToken) async
  /// Renames a node in place. MEGA keeps its handle (ADR-0003).
  func rename(_ handle: MegaHandle, to name: String) async throws -> MegaNode
  /// Moves a node inside the Account's own trees. MEGA keeps its handle
  /// (ADR-0003).
  func move(_ handle: MegaHandle, to parent: MegaHandle) async throws -> MegaNode
  /// Deletes a node and its descendants for good. It never moves them to the Rubbish Bin.
  func remove(_ handle: MegaHandle) async throws
  /// Receives each node-feed event synchronously on the SDK thread: change
  /// batches, the start of a full reload, and the `NULL` batch that ends a full
  /// fetch. The handler must commit everything it writes before it returns, so
  /// the app's journal is durable before the SDK commits its sequence number
  /// (ADR-0004).
  func observeNodeEvents(_ handler: @escaping @Sendable (MegaNodeEvent) -> Void)
  /// Asks MEGA to deliver pending action packets. The SDK's `catchup` has no
  /// timeout and no failure path: offline it stays pending
  /// (`docs/research/mega-sdk-resume-and-accounts.md`), so the caller applies
  /// its own.
  func catchup() async throws
  /// Re-reads the whole Account tree from the servers. The client reports a
  /// `batchEnded` event when the reload's fetch finishes; the engine
  /// reconciles its store then.
  func reload() async throws
  /// Downloads the file to `url`, reporting the bytes it writes. The bytes land
  /// in the file the caller names, so a restart can resume from it (ADR-0013).
  func download(
    _ handle: MegaHandle,
    as token: MegaDownloadToken,
    to url: URL,
    progress: @escaping @Sendable (MegaTransferProgress) -> Void
  ) async throws
  /// Stops the download run `token` identifies. It does nothing when that run
  /// already ended.
  func cancelDownload(_ handle: MegaHandle, as token: MegaDownloadToken) async
  /// Downloads that finished without a call in this run, because the SDK
  /// resumed them from its transfer cache after Kumo restarted.
  func downloadCompletions() -> AsyncStream<MegaDownloadCompletion>
  /// Retries MEGA's pending connections. Every extension request does this
  /// before it answers (#15).
  func retryPendingConnections() async throws
  func logout() async throws
}

extension MegaProtocol {
  /// An upload whose caller does not need its byte counts, such as the test
  /// CLI's second-writer writes.
  public func uploadFile(at url: URL, named name: String, in parent: MegaHandle) async throws
    -> MegaNode
  {
    try await uploadFile(at: url, named: name, in: parent) { _ in }
  }

  public func uploadFile(
    at url: URL,
    named name: String,
    in parent: MegaHandle,
    progress: @escaping @Sendable (MegaTransferProgress) -> Void
  ) async throws -> MegaNode {
    try await uploadFile(
      at: url,
      named: name,
      in: parent,
      as: MegaUploadToken(),
      progress: progress
    )
  }

  /// Change batches only, for callers that do not need the reload markers.
  public func observeNodeChanges(
    _ handler: @escaping @Sendable (MegaNodeChangeBatch) -> Void
  ) {
    observeNodeEvents { event in
      if case .changes(let batch) = event {
        handler(batch)
      }
    }
  }
}
