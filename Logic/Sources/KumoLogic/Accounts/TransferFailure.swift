import Foundation

/// Why a call failed, as ADR-0012 sorts it: a known state Kumo can name and
/// signal clear of, a final error that carries Kumo's reason, or an error Kumo
/// does not recognise, which becomes final on the fifth failure of one item in
/// a row.
public enum TransferFailureKind: Sendable, Equatable {
  /// A state Kumo knows, such as MEGA being unreachable. It never counts
  /// toward the unknown-error limit, however often it repeats.
  case known
  /// A final error: `cannotSynchronize` with the reason Kumo gives.
  case final
  /// An error Kumo does not recognise. The system retries it until the same
  /// item has failed this way five times in a row.
  case unknown
}

/// One failure's File Provider answer.
public struct TransferFailureMapping: Sendable, Equatable {
  public let code: SocketUploadFailureCode
  public let kind: TransferFailureKind
  public let reason: String
  /// True for an upload the user cancelled.
  public let cancelled: Bool
  /// The unknown-error count this failure leaves behind. A known or final
  /// failure resets it to zero.
  public let consecutiveUnknown: Int

  public init(
    code: SocketUploadFailureCode,
    kind: TransferFailureKind,
    reason: String,
    cancelled: Bool = false,
    consecutiveUnknown: Int = 0
  ) {
    self.code = code
    self.kind = kind
    self.reason = reason
    self.cancelled = cancelled
    self.consecutiveUnknown = consecutiveUnknown
  }
}

extension SocketUploadFailureCode {
  /// The File Provider error a Drive's signal can clear for this code. A
  /// cancelled Waiting row keeps the code it answered before Cancel, so the
  /// Retry signals that code and the system retries.
  var resolvedError: FileProviderResolvedError? {
    switch self {
    case .serverUnreachable: return .serverUnreachable
    case .cannotSynchronize: return .cannotSynchronize
    case .notAuthenticated: return .notAuthenticated
    case .insufficientQuota: return .insufficientQuota
    case .directoryNotEmpty, .noSuchItem, .deletionRejected: return nil
    }
  }
}

/// ADR-0012's one answer per failure. The known codes never become
/// `cannotSynchronize`, however often they repeat. An unknown error does on its
/// fifth failure in a row, and only then.
public enum TransferFailure {
  /// The number of unknown failures of one item that makes the error final.
  public static let unknownFailureLimit = 5
  /// The reason a cancelled upload's call and retries carry.
  public static let uploadCancelledReason = "Upload cancelled"

  /// What `error` answers, given how many unknown failures the same item had
  /// before this one. A known failure resets that count.
  public static func mapping(
    for error: any Error,
    previousUnknown: Int = 0
  ) -> TransferFailureMapping {
    if let upload = error as? UploadFailure, upload == .cancelledByUser {
      return TransferFailureMapping(
        code: .cannotSynchronize,
        kind: .final,
        reason: uploadCancelledReason,
        cancelled: true
      )
    }
    switch kind(of: error) {
    case .final(let code):
      return TransferFailureMapping(
        code: code, kind: .final, reason: String(describing: error))
    case .known(let code):
      return TransferFailureMapping(
        code: code, kind: .known, reason: String(describing: error))
    case .unknown:
      let count = previousUnknown + 1
      guard count >= unknownFailureLimit else {
        return TransferFailureMapping(
          code: .serverUnreachable,
          kind: .unknown,
          reason: String(describing: error),
          consecutiveUnknown: count
        )
      }
      return TransferFailureMapping(
        code: .cannotSynchronize,
        kind: .final,
        reason: String(describing: error),
        consecutiveUnknown: count
      )
    }
  }

  /// The code the written record already decided, so the router and the engine
  /// never classify the same failure twice.
  public static func mapping(for record: FailedCall) -> TransferFailureMapping {
    TransferFailureMapping(
      code: record.code,
      kind: record.code == .cannotSynchronize ? .final : .known,
      reason: record.reason,
      cancelled: record.cancelled,
      consecutiveUnknown: record.consecutiveUnknown
    )
  }

  private enum Classification {
    case known(SocketUploadFailureCode)
    case final(SocketUploadFailureCode)
    case unknown
  }

  // The codes below cite MEGA's own numbers: API_EARGS -2, API_EKEY -14 and
  // API_EREAD -21 (include/mega/types.h:195, 208, 215), and API_EAGAIN -3 at
  // :196, which is a retry and never a final error.
  private static func kind(of error: any Error) -> Classification {
    if let upload = error as? UploadFailure {
      return kind(of: upload)
    }
    if let mega = error as? MegaError {
      return kind(of: mega)
    }
    let nsError = error as NSError
    if nsError.domain == NSCocoaErrorDomain {
      switch CocoaError.Code(rawValue: nsError.code) {
      case .fileReadNoPermission, .fileReadNoSuchFile, .fileReadUnknown,
        .fileReadCorruptFile, .fileReadInapplicableStringEncoding:
        return .final(.cannotSynchronize)
      default:
        break
      }
    }
    if nsError.domain == NSPOSIXErrorDomain {
      switch Int32(nsError.code) {
      case EACCES, ENOENT, EIO, EISDIR:
        return .final(.cannotSynchronize)
      default:
        break
      }
    }
    return .unknown
  }

  private static func kind(of failure: UploadFailure) -> Classification {
    switch failure {
    case .serverUnreachable, .superseded, .trashUnavailable, .busy:
      return .known(.serverUnreachable)
    case .notSignedIn:
      return .known(.notAuthenticated)
    case .itemMissing, .notAFolder, .invalidStagingPath:
      return .final(.cannotSynchronize)
    case .directoryNotEmpty:
      return .known(.directoryNotEmpty)
    case .collision:
      return .final(.cannotSynchronize)
    case .noSuchItem:
      return .known(.noSuchItem)
    case .deletionRejected:
      return .known(.deletionRejected)
    case .cancelledByUser:
      return .final(.cannotSynchronize)
    }
  }

  private static func kind(of error: MegaError) -> Classification {
    switch error {
    case .invalidCredentials, .twoFactorRequired, .twoFactorCodeIncorrect, .sessionExpired,
      .notSignedIn, .missingSessionKey,
      .missingUserHandle, .sessionRowMissing, .missingAccountEmail,
      .missingAccountDetails, .missingUserAgent:
      return .known(.notAuthenticated)
    case .nodesNotFetched, .cancelled:
      return .known(.serverUnreachable)
    case .nodeNotFound:
      return .known(.noSuchItem)
    case .alreadyExists, .noImage:
      return .final(.cannotSynchronize)
    case .mega(let code, _):
      switch code {
      // API_EAGAIN: the request failed and retries with backoff. It is never
      // final, however often it repeats.
      case -3:
        return .known(.serverUnreachable)
      // API_EARGS, API_EKEY and API_EREAD are final. The adapter's local
      // fingerprint failure uses -2 as well, and an unreadable file is final.
      case -2, -14, -21:
        return .final(.cannotSynchronize)
      // API_EOVERQUOTA.
      case -17:
        return .known(.insufficientQuota)
      default:
        return .unknown
      }
    }
  }
}
