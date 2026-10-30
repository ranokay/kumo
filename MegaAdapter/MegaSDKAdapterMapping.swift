import Foundation
import KumoLogic
import KumoMega

extension MegaSDKAdapter {
  static func account(_ account: KumoMegaAccount) -> MegaAccount {
    MegaAccount(userHandle: MegaHandle(account.userHandle), email: account.email)
  }

  static func node(_ node: KumoMegaNode) -> MegaNode {
    let kind: MegaNodeKind = node.kind == .folder ? .folder : .file
    return MegaNode(
      handle: MegaHandle(node.handle),
      parent: node.parentHandle == Self.megaInvalidHandle ? nil : MegaHandle(node.parentHandle),
      name: node.name,
      kind: kind,
      size: kind == .folder ? nil : node.size,
      creationDate: node.creationDate,
      modificationDate: kind == .folder ? nil : node.modificationDate,
      fingerprint: node.fingerprint
    )
  }

  static func signInError(_ failure: KumoMegaFailure) -> MegaError {
    switch failure.code {
    case MegaAPIError.key, MegaAPIError.notFound: return .invalidCredentials
    case MegaAPIError.session: return .sessionExpired
    default: return generalError(failure)
    }
  }

  static func generalError(_ failure: KumoMegaFailure, node: MegaHandle? = nil) -> MegaError {
    if failure.code == MegaAPIError.session {
      return .sessionExpired
    }
    if let code = KumoMegaClientCode(rawValue: failure.code),
      let error = localError(code, node: node)
    {
      return error
    }
    return .mega(code: failure.code, message: failure.message)
  }

  static func localError(_ code: KumoMegaClientCode, node: MegaHandle?) -> MegaError? {
    switch code {
    case .notSignedIn: return .notSignedIn
    case .nodesNotFetched: return .nodesNotFetched
    case .nodeNotFound: return node.map { .nodeNotFound($0) }
    case .missingSessionKey: return .missingSessionKey
    case .missingUserHandle: return .missingUserHandle
    case .sessionRowMissing: return .sessionRowMissing
    case .missingAccountEmail: return .missingAccountEmail
    case .missingUserAgent: return .missingUserAgent
    case .cancelled: return .cancelled
    @unknown default: return nil
    }
  }
}
