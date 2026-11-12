import Foundation

extension AccountEngine {
  public enum Failure: Error, Equatable, CustomStringConvertible {
    case sessionMissing(MegaHandle)
    case accountAlreadyAdded(String)
    case domainMismatch(expected: String, found: String)
    case userMismatch(expected: MegaHandle, found: MegaHandle)
    case rootMismatch(expected: MegaHandle, found: MegaHandle)

    public var description: String {
      switch self {
      case .sessionMissing(let handle):
        return "no Session for Account \(handle.hex)"
      case .accountAlreadyAdded(let email):
        return "\(email) is already an Account"
      case .domainMismatch(let expected, let found):
        return "this engine holds \(expected), not \(found)"
      case .userMismatch(let expected, let found):
        return "the Session belongs to \(found.hex), not \(expected.hex)"
      case .rootMismatch(let expected, let found):
        return "the store holds root \(expected.hex), but MEGA reports \(found.hex)"
      }
    }
  }

  /// What waiting for stability found when the system answered.
  public struct StabilityReport: Sendable, Equatable {
    /// How long the system wait and Kumo's pending work took together.
    public let elapsed: TimeInterval

    public init(elapsed: TimeInterval) {
      self.elapsed = elapsed
    }
  }

  public enum StabilityError: Error, Equatable, CustomStringConvertible {
    case driveTurnedOff(displayName: String, finderPath: String?)
    case systemWaitFailed(String)
    case timedOut

    private static let systemWaitTimeoutMessagePrefix =
      "waitForStabilization did not answer for "

    /// The app's manager uses this text when a system wait times out. The
    /// debug socket carries it inside `systemWaitFailed`.
    public static func systemWaitTimeoutMessage(identifier: String) -> String {
      "\(systemWaitTimeoutMessagePrefix)\(identifier) before its timeout"
    }

    /// True for a `StabilityError` description of the system-wait timeout,
    /// false for another `systemWaitFailed` reason.
    public static func isSystemWaitTimeout(_ description: String) -> Bool {
      description.hasPrefix(systemWaitFailedDescription(systemWaitTimeoutMessagePrefix))
    }

    private static func systemWaitFailedDescription(_ reason: String) -> String {
      "waitForStabilization failed: \(reason)"
    }

    public var description: String {
      switch self {
      case .driveTurnedOff(let displayName, let finderPath):
        let folder = finderPath ?? "its Finder window"
        return
          "The Drive \"\(displayName)\" is turned off. Click Enable in its Finder window: \(folder)"
      case .systemWaitFailed(let reason):
        return Self.systemWaitFailedDescription(reason)
      case .timedOut:
        return "Kumo's pending work did not finish before the timeout"
      }
    }
  }

  /// How a catch-up ended. A timeout is expected while MEGA is unreachable;
  /// the next wake or network change retries.
  public enum CatchUpOutcome: Sendable, Equatable {
    case completed
    case timedOut
    case failed(String)
  }

  public enum CatchUpError: Error, Equatable, CustomStringConvertible {
    case timedOut
    case failed(String)

    public var description: String {
      switch self {
      case .timedOut:
        return "MEGA did not catch up before the timeout"
      case .failed(let reason):
        return "MEGA catch-up failed: \(reason)"
      }
    }
  }

  public enum ReloadError: Error, Equatable, CustomStringConvertible {
    case timedOut
    case shutDown

    public var description: String {
      switch self {
      case .timedOut:
        return "MEGA did not finish the reload before the timeout"
      case .shutDown:
        return "Kumo shut down during the reload"
      }
    }
  }

  /// A reload fetches the whole Account again and ends with a `NULL` batch
  /// that nothing guarantees. The wait is long because a large Account's fetch
  /// is, and bounded because every batch is dropped while it lasts.
  public static let reloadTimeout: TimeInterval = 300

  /// The SDK's `catchup` has no timeout of its own
  /// (`docs/research/mega-sdk-resume-and-accounts.md`), so every catch-up is
  /// bounded here and a stuck Account never holds another one.
  public static let catchUpTimeout: TimeInterval = 15
}
