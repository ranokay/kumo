import KumoLogic
import KumoMega

extension MegaSDKAdapter {
  static func account(_ account: KumoMegaAccount) -> MegaAccount {
    MegaAccount(userHandle: MegaHandle(account.userHandle), email: account.email)
  }

  static func accountDetails(_ details: KumoMegaAccountDetails) -> MegaAccountDetails {
    MegaAccountDetails(
      storageUsed: details.storageUsed,
      storageTotal: details.storageTotal
    )
  }

  static func storageState(_ state: KumoMegaStorageState) -> MegaStorageState {
    switch state {
    case .orange: return .orange
    case .red: return .red
    case .paywall: return .paywall
    case .green: return .green
    @unknown default: return .green
    }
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

  /// What MEGA's answer means for a sign-in, reading the two-factor codes by
  /// whether the call carried one. `API_EMFAREQUIRED` is "the Account needs a
  /// code" only when none was sent; with a code, MEGA refusing it is the same
  /// answer, and its clients also read `API_EFAILED` and `API_EEXPIRED` after a
  /// two-factor login as a refused code (`docs/research/mega-two-factor.md`).
  /// No test account has two-factor on, so that half is untested against MEGA.
  /// `API_ENOENT` is the wrong email or password the `multiFactorAuthLogin`
  /// doc names (`include/megaapi.h:12997-13014`), code or not.
  static func signInError(code: Int, message: String, sentCode: Bool) -> MegaError {
    switch code {
    case MegaAPIError.multiFactorRequired:
      return sentCode ? .twoFactorCodeIncorrect : .twoFactorRequired
    case MegaAPIError.failed, MegaAPIError.expired:
      return sentCode ? .twoFactorCodeIncorrect : generalError(code: code, message: message)
    case MegaAPIError.key, MegaAPIError.notFound:
      return .invalidCredentials
    case MegaAPIError.session:
      return .sessionExpired
    default:
      return generalError(code: code, message: message)
    }
  }

  static func generalError(_ failure: KumoMegaFailure, node: MegaHandle? = nil) -> MegaError {
    generalError(code: failure.code, message: failure.message, node: node)
  }

  static func generalError(code: Int, message: String, node: MegaHandle? = nil) -> MegaError {
    if code == MegaAPIError.session {
      return .sessionExpired
    }
    if let clientCode = KumoMegaClientCode(rawValue: code),
      let error = localError(clientCode, node: node)
    {
      return error
    }
    return .mega(code: code, message: message)
  }

  static func localError(_ code: KumoMegaClientCode, node: MegaHandle?) -> MegaError? {
    if case .nodeNotFound = code {
      return node.map { .nodeNotFound($0) }
    }
    return clientError(code)
  }

  private static let clientErrors: [KumoMegaClientCode: MegaError] = [
    .notSignedIn: .notSignedIn,
    .nodesNotFetched: .nodesNotFetched,
    .missingSessionKey: .missingSessionKey,
    .missingUserHandle: .missingUserHandle,
    .sessionRowMissing: .sessionRowMissing,
    .missingAccountEmail: .missingAccountEmail,
    .missingAccountDetails: .missingAccountDetails,
    .missingUserAgent: .missingUserAgent,
    .cancelled: .cancelled,
  ]

  private static func clientError(_ code: KumoMegaClientCode) -> MegaError? {
    clientErrors[code]
  }
}
