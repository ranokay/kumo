import Foundation

/// Which of the two images MEGA keeps for a file. A thumbnail is a 200 px
/// square crop and a preview fits in 1000 px; ADR-0017 returns the preview and
/// falls back to the thumbnail only when MEGA has no preview.
public enum MegaImageKind: String, Sendable, Equatable, CaseIterable {
  case thumbnail
  case preview
}

/// Kumo's typed view of MEGA's failures. Codes come from `megaapi.h`'s `ErrorCodes`,
/// or from Kumo where the SDK has no code for the state.
public enum MegaError: Error, Sendable, Equatable, CustomStringConvertible {
  /// API_EKEY or API_ENOENT at sign-in.
  case invalidCredentials
  /// API_EMFAREQUIRED at a sign-in that carried no two-factor code: MEGA wants
  /// the code from the Account's authenticator app.
  case twoFactorRequired
  /// MEGA refused the two-factor code. MEGA answers `API_EMFAREQUIRED` again,
  /// and its clients also read `API_EFAILED` and `API_EEXPIRED` after a
  /// two-factor login as a wrong code; this half is untested against a
  /// two-factor Account (`docs/research/mega-two-factor.md`).
  case twoFactorCodeIncorrect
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
  /// MEGA holds no image of the kind Kumo asked for (`API_ENOENT` from
  /// `getPreview` or `getThumbnail`). It is final for that content version.
  case noImage
  /// Every other code, kept with MEGA's text so the app can name the cause.
  case mega(code: Int, message: String)

  public var description: String {
    switch self {
    case .invalidCredentials: return "invalid credentials"
    case .twoFactorRequired: return "MEGA asked for a two-factor code"
    case .twoFactorCodeIncorrect: return "MEGA refused the two-factor code"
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
    case .noImage: return "MEGA has no image for the file"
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
    case .twoFactorRequired: return -26
    /// Kumo's own code: MEGA's answer is `API_EMFAREQUIRED`, which
    /// `.twoFactorRequired` already owns.
    case .twoFactorCodeIncorrect: return -1011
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
    case .noImage: return -9
    case .mega(let code, _): return code
    }
  }
}
