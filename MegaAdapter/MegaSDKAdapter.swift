import Foundation
import KumoLogic
import KumoMega
import Synchronization

/// The MEGA error codes this layer maps, from `include/megaapi.h`'s
/// `ErrorCodes` enum at the pinned SDK (v10.21.0).
nonisolated enum MegaAPIError {
  /// API_ENOENT: resource does not exist.
  static let notFound = -9
  /// API_EEXIST: resource already exists.
  static let exists = -12
  /// API_EKEY: cryptographic error, which MEGA returns for a wrong password.
  static let key = -14
  /// API_ESID: bad session ID.
  static let session = -15
}

/// One row of MEGA's session list, for the SDK suite and the test CLI. It is
/// not part of `MegaProtocol`: the app has no use for other Sessions yet.
public nonisolated struct MegaSDKSession: Sendable, Equatable {
  public let userAgent: String
  public let creationDate: Date
  public let isCurrent: Bool
  public let isAlive: Bool

  public init(
    userAgent: String, creationDate: Date, isCurrent: Bool, isAlive: Bool
  ) {
    self.userAgent = userAgent
    self.creationDate = creationDate
    self.isCurrent = isCurrent
    self.isAlive = isAlive
  }
}

/// Kumo's implementation of `MegaProtocol` over the Objective-C++ layer. One
/// adapter is one Account's `MegaApi`, which the layer constructs itself.
public nonisolated final class MegaSDKAdapter: MegaProtocol, @unchecked Sendable {
  /// `mega::INVALID_HANDLE`, which the layer reports for a root without a parent.
  static let megaInvalidHandle = UInt64.max

  private let client: KumoMegaClient
  private let completions: AsyncStream<MegaDownloadCompletion>
  /// One run's start and cancel state. A run is `pendingStart` from the first
  /// check until the SDK transfer is registered (and until its completion), so
  /// a cancel that lands in that window is remembered and applied once the
  /// transfer exists. Keyed by run, so a stale cancel never fails a newer
  /// download of the same file.
  private struct DownloadState {
    var pendingStart: Set<MegaDownloadToken> = []
    var cancelled: Set<MegaDownloadToken> = []
  }

  private let downloadState = Mutex(DownloadState())

  public init(cacheDirectory: URL, accountLabel: String? = nil) {
    let client = KumoMegaClient(basePath: cacheDirectory.path, accountLabel: accountLabel)
    self.client = client
    let (stream, continuation) = AsyncStream.makeStream(
      of: MegaDownloadCompletion.self,
      bufferingPolicy: .unbounded
    )
    completions = stream
    client.setResumedDownloadHandler { path, handle, size in
      continuation.yield(
        MegaDownloadCompletion(
          path: URL(fileURLWithPath: path),
          handle: MegaHandle(handle),
          size: size
        )
      )
    }
  }

  /// The exact user agent this adapter's client sends, including MEGA's suffix.
  public nonisolated func clientUserAgent() -> String {
    client.clientUserAgent()
  }

  public func signIn(email: String, password: String) async throws -> MegaSession {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<MegaSession, Error>) in
      client.signIn(withEmail: email, password: password) { session, account, failure in
        if let failure {
          continuation.resume(throwing: Self.signInError(failure))
          return
        }
        guard let session else {
          continuation.resume(throwing: MegaError.missingSessionKey)
          return
        }
        guard let account else {
          continuation.resume(throwing: MegaError.missingAccountEmail)
          return
        }
        continuation.resume(
          returning: MegaSession(token: session, account: Self.account(account))
        )
      }
    }
  }

  public func resume(_ session: MegaSession) async throws -> MegaHandle {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<MegaHandle, Error>) in
      client.resume(withSession: session.token) { userHandle, failure in
        if let failure {
          continuation.resume(throwing: Self.generalError(failure))
          return
        }
        guard userHandle != 0, userHandle != Self.megaInvalidHandle else {
          continuation.resume(throwing: MegaError.missingUserHandle)
          return
        }
        continuation.resume(returning: MegaHandle(userHandle))
      }
    }
  }

  public func fetchNodes(progress: @escaping @Sendable (MegaFetchProgress) -> Void) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      client.fetchNodes(
        progress: { layerProgress in
          progress(
            MegaFetchProgress(loaded: layerProgress.loaded, total: layerProgress.total)
          )
        },
        completion: { failure in
          if let failure {
            continuation.resume(throwing: Self.generalError(failure))
          } else {
            continuation.resume()
          }
        }
      )
    }
  }

  public func rootNode() async throws -> MegaNode {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<MegaNode, Error>) in
      client.rootNode { node, failure in
        if let failure {
          continuation.resume(throwing: Self.generalError(failure))
          return
        }
        guard let node else {
          continuation.resume(throwing: MegaError.nodesNotFetched)
          return
        }
        continuation.resume(returning: Self.node(node))
      }
    }
  }

  public func children(of folder: MegaHandle) async throws -> [MegaNode] {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<[MegaNode], Error>) in
      client.childrenOfFolder(withHandle: folder.rawValue) { children, failure in
        if let failure {
          continuation.resume(throwing: Self.generalError(failure, node: folder))
          return
        }
        continuation.resume(returning: (children ?? []).map(Self.node))
      }
    }
  }

  public func node(_ handle: MegaHandle) async throws -> MegaNode {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<MegaNode, Error>) in
      client.node(withHandle: handle.rawValue) { node, failure in
        if let failure {
          continuation.resume(throwing: Self.generalError(failure, node: handle))
          return
        }
        guard let node else {
          continuation.resume(throwing: MegaError.nodeNotFound(handle))
          return
        }
        continuation.resume(returning: Self.node(node))
      }
    }
  }

  public func account() async throws -> MegaAccount {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<MegaAccount, Error>) in
      client.account { account, failure in
        if let failure {
          continuation.resume(throwing: Self.generalError(failure))
          return
        }
        guard let account else {
          continuation.resume(throwing: MegaError.notSignedIn)
          return
        }
        continuation.resume(returning: Self.account(account))
      }
    }
  }

  public func createFolder(named name: String, in parent: MegaHandle) async throws -> MegaNode {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<MegaNode, Error>) in
      client.createFolder(withName: name, parent: parent.rawValue) { folder, failure in
        if let failure {
          if failure.code == MegaAPIError.exists {
            continuation.resume(throwing: MegaError.alreadyExists(name))
          } else {
            continuation.resume(throwing: Self.generalError(failure, node: parent))
          }
          return
        }
        guard let folder else {
          continuation.resume(throwing: MegaError.nodeNotFound(parent))
          return
        }
        continuation.resume(returning: Self.node(folder))
      }
    }
  }

  public func remove(_ handle: MegaHandle) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      client.removeNode(withHandle: handle.rawValue) { failure in
        if let failure {
          continuation.resume(throwing: Self.generalError(failure, node: handle))
        } else {
          continuation.resume()
        }
      }
    }
  }

  public func logout() async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      client.logout { failure in
        if let failure {
          continuation.resume(throwing: Self.generalError(failure))
        } else {
          continuation.resume()
        }
      }
    }
  }

  /// The user agent of this adapter's current session, as MEGA's session list
  /// reports it. Used by the SDK suite to prove ADR-0010's string.
  public func currentSessionUserAgent() async throws -> String {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<String, Error>) in
      client.currentSessionUserAgent { userAgent, failure in
        if let failure {
          continuation.resume(throwing: Self.generalError(failure))
          return
        }
        guard let userAgent else {
          continuation.resume(throwing: MegaError.missingUserAgent)
          return
        }
        continuation.resume(returning: userAgent)
      }
    }
  }

  /// MEGA's session list, including this adapter's session.
  public func sessions() async throws -> [MegaSDKSession] {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<[MegaSDKSession], Error>) in
      client.sessions { sessions, failure in
        if let failure {
          continuation.resume(throwing: Self.generalError(failure))
          return
        }
        let values = (sessions ?? []).map {
          MegaSDKSession(
            userAgent: $0.userAgent,
            creationDate: $0.creationDate,
            isCurrent: $0.current,
            isAlive: $0.alive
          )
        }
        continuation.resume(returning: values)
      }
    }
  }

}

extension MegaSDKAdapter {
  public func download(
    _ handle: MegaHandle,
    as token: MegaDownloadToken,
    to url: URL,
    progress: @escaping @Sendable (MegaTransferProgress) -> Void
  ) async throws {
    let cancelled = downloadState.withLock { state -> Bool in
      if state.cancelled.remove(token) != nil {
        return true
      }
      state.pendingStart.insert(token)
      return false
    }
    if cancelled {
      throw MegaError.cancelled
    }
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      client.startDownload(
        ofNode: handle.rawValue,
        identifier: token.rawValue.uuidString,
        destination: url.path,
        progress: { value in
          progress(
            MegaTransferProgress(transferred: value.transferred, total: value.total)
          )
        },
        completion: { failure in
          _ = self.downloadState.withLock {
            $0.pendingStart.remove(token)
            $0.cancelled.remove(token)
          }
          if let failure {
            continuation.resume(throwing: Self.generalError(failure, node: handle))
          } else {
            continuation.resume()
          }
        }
      )
      // The transfer is registered now. A cancel that landed while it was
      // starting is remembered in the state; apply it before anything reads the
      // staged file.
      let cancelledDuringStart = downloadState.withLock { state -> Bool in
        guard state.pendingStart.contains(token) else { return true }
        return state.cancelled.remove(token) != nil
      }
      if cancelledDuringStart {
        client.cancelDownload(withIdentifier: token.rawValue.uuidString)
      }
    }
  }

  // The protocol requires an async call; the SDK cancel is synchronous.
  // swiftlint:disable:next async_without_await
  public func cancelDownload(_ handle: MegaHandle, as token: MegaDownloadToken) async {
    // Remember the cancel only while the run is starting; afterwards the SDK
    // transfer exists and the identifier cancel reaches it. A cancel after the
    // run ended leaves no state behind.
    _ = downloadState.withLock { state in
      if state.pendingStart.contains(token) {
        state.cancelled.insert(token)
      }
    }
    client.cancelDownload(withIdentifier: token.rawValue.uuidString)
  }

  public func downloadCompletions() -> AsyncStream<MegaDownloadCompletion> {
    completions
  }

  public func retryPendingConnections() async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      client.retryPendingConnections { failure in
        if let failure {
          continuation.resume(throwing: Self.generalError(failure))
        } else {
          continuation.resume()
        }
      }
    }
  }

}
