import Foundation
import KumoLogic
import KumoMega

/// The MEGA error codes this layer maps, from `include/megaapi.h`'s
/// `ErrorCodes` enum at the pinned SDK (v10.21.0).
private enum MegaAPIError {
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
public struct MegaSDKSession: Sendable, Equatable {
  public let handle: MegaHandle
  public let userAgent: String
  public let creationDate: Date
  public let isCurrent: Bool
  public let isAlive: Bool

  public init(
    handle: MegaHandle, userAgent: String, creationDate: Date, isCurrent: Bool, isAlive: Bool
  ) {
    self.handle = handle
    self.userAgent = userAgent
    self.creationDate = creationDate
    self.isCurrent = isCurrent
    self.isAlive = isAlive
  }
}

/// Kumo's implementation of `MegaProtocol` over the Objective-C++ layer. One
/// adapter is one Account's `MegaApi`, which the layer constructs itself.
public final class MegaSDKAdapter: MegaProtocol, @unchecked Sendable {
  private let client: KumoMegaClient

  public init(cacheDirectory: URL) {
    client = KumoMegaClient(basePath: cacheDirectory.path)
  }

  public func signIn(email: String, password: String) async throws -> MegaSession {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<MegaSession, Error>) in
      client.signIn(withEmail: email, password: password) { session, account, failure in
        if let failure {
          continuation.resume(throwing: Self.signInError(failure))
          return
        }
        guard let session, let account else {
          continuation.resume(throwing: MegaError.invalidCredentials)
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
          continuation.resume(throwing: Self.resumeError(failure))
          return
        }
        guard userHandle != 0, userHandle != UInt64.max else {
          continuation.resume(throwing: MegaError.sessionExpired)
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
          if failure.code == MegaAPIError.session {
            continuation.resume(throwing: MegaError.sessionExpired)
          } else {
            continuation.resume(throwing: Self.generalError(failure))
          }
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
          continuation.resume(throwing: MegaError.sessionExpired)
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
            handle: MegaHandle($0.handle),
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

  /// Closes one Session from `sessions()`. Test tooling uses it to clean up
  /// Sessions failed runs left behind.
  public func killSession(_ handle: MegaHandle) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      client.killSession(withHandle: handle.rawValue) { failure in
        if let failure {
          continuation.resume(throwing: Self.generalError(failure))
        } else {
          continuation.resume()
        }
      }
    }
  }
}

extension MegaSDKAdapter {
  private static func account(_ account: KumoMegaAccount) -> MegaAccount {
    MegaAccount(userHandle: MegaHandle(account.userHandle), email: account.email)
  }

  private static func node(_ node: KumoMegaNode) -> MegaNode {
    MegaNode(
      handle: MegaHandle(node.handle),
      parent: node.parentHandle == UInt64.max ? nil : MegaHandle(node.parentHandle),
      name: node.name,
      kind: node.kind == .folder ? .folder : .file,
      size: node.size,
      creationDate: node.creationDate,
      modificationDate: node.modificationDate,
      fingerprint: node.fingerprint
    )
  }

  private static func signInError(_ failure: KumoMegaFailure) -> MegaError {
    switch failure.code {
    case MegaAPIError.key, MegaAPIError.notFound: return .invalidCredentials
    case MegaAPIError.session: return .sessionExpired
    default: return generalError(failure)
    }
  }

  private static func resumeError(_ failure: KumoMegaFailure) -> MegaError {
    switch failure.code {
    case MegaAPIError.key, MegaAPIError.session, MegaAPIError.notFound: return .sessionExpired
    default: return generalError(failure)
    }
  }

  private static func generalError(_ failure: KumoMegaFailure, node: MegaHandle? = nil) -> MegaError
  {
    if let node, failure.code == KumoMegaClientCode.nodeNotFound.rawValue {
      return .nodeNotFound(node)
    }
    if let code = KumoMegaClientCode(rawValue: failure.code) {
      switch code {
      case .notSignedIn: return .notSignedIn
      case .nodesNotFetched: return .nodesNotFetched
      case .nodeNotFound:
        guard let node else {
          return .mega(code: failure.code, message: failure.message)
        }
        return .nodeNotFound(node)
      case .sessionNotFound: return .sessionExpired
      @unknown default: return .mega(code: failure.code, message: failure.message)
      }
    }
    return .mega(code: failure.code, message: failure.message)
  }
}
