import Foundation

/// The sign-in window's state: the credentials step, then MEGA's two-factor
/// step when MEGA asks for a code (ADR-0010, ACCOUNT-5 to ACCOUNT-7). The
/// window renders it and `AppRuntime` runs the attempt it describes, as the
/// panel renders `StatusModel`'s snapshot.
///
/// The password lives here because MEGA's two-factor login takes the email,
/// the password and the code again (`include/megaapi.h:13014`). The form drops
/// it whenever an attempt ends: success or a window close resets the form, a
/// failure in the credentials step clears it, and a refused pair in the code
/// step clears it too. A wrong code keeps it, because the retry MEGA's call
/// takes needs it again, and `AppRuntime`'s in-flight call keeps its own copy
/// until MEGA answers.
public struct SignInForm: Sendable, Equatable {
  public enum Step: Sendable, Equatable {
    case credentials
    case code
  }

  /// One complete call to the engine. The code step repeats the email and
  /// password the user typed in the credentials step; the window never asks
  /// for them again.
  public struct Attempt: Sendable, Equatable {
    public let email: String
    public let password: String
    public let code: String?

    public init(email: String, password: String, code: String?) {
      self.email = email
      self.password = password
      self.code = code
    }
  }

  public var email = ""
  public var password = ""
  public var code = ""
  public private(set) var step: Step = .credentials
  public private(set) var error: String?
  public private(set) var progress: String?
  public private(set) var isSigningIn = false
  /// The number of the attempt the form is on. `AppRuntime` passes the number
  /// its attempt started with back with every result, and one that arrives
  /// after the form moved on (the window closed, a new try began) changes
  /// nothing.
  public private(set) var attemptNumber: UInt64 = 0

  public init() {}

  /// Whether `attemptNumber` is the attempt the form is still on.
  public func isCurrent(attemptNumber: UInt64) -> Bool {
    attemptNumber == self.attemptNumber
  }

  /// Starts the credentials attempt, or answers nil with the error the window
  /// shows. A second click while a call runs does nothing.
  public mutating func beginSignIn() -> Attempt? {
    guard !isSigningIn, step == .credentials else { return nil }
    let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedEmail.isEmpty, !password.isEmpty else {
      error = "Enter your MEGA email and password."
      return nil
    }
    email = trimmedEmail
    start()
    return Attempt(email: trimmedEmail, password: password, code: nil)
  }

  /// Starts the attempt that carries the code, with the credentials MEGA's
  /// two-factor login takes again.
  public mutating func beginCodeSignIn() -> Attempt? {
    guard !isSigningIn, step == .code else { return nil }
    let trimmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedCode.isEmpty else {
      error = "Enter the code from your authenticator app."
      return nil
    }
    guard !email.isEmpty, !password.isEmpty else {
      // The form lost the credentials the retry needs, so ask for them again
      // rather than send a call MEGA would refuse.
      step = .credentials
      error = "Enter your MEGA email and password."
      return nil
    }
    code = trimmedCode
    start()
    return Attempt(email: email, password: password, code: trimmedCode)
  }

  /// MEGA asked for its two-factor code: keep the credentials the next call
  /// needs and clear what the user types. `attemptNumber` is the attempt the
  /// answer belongs to; nil means the form's current one.
  public mutating func askForCode(attemptNumber: UInt64? = nil) {
    guard matches(attemptNumber) else { return }
    end(error: nil)
    step = .code
    code = ""
  }

  /// The attempt failed. A wrong password is cleared; while the code step waits
  /// for a retry, the password stays because MEGA's call needs it again.
  public mutating func fail(_ message: String, attemptNumber: UInt64? = nil) {
    guard matches(attemptNumber) else { return }
    end(error: message)
    if step == .credentials {
      password = ""
    }
  }

  /// MEGA refused the email or password while the code step waited, so the
  /// window has no way forward with the code alone: ask for the credentials
  /// again and drop the one it held.
  public mutating func askForCredentials(
    _ message: String,
    attemptNumber: UInt64? = nil
  ) {
    guard matches(attemptNumber) else { return }
    end(error: message)
    step = .credentials
    password = ""
    code = ""
  }

  /// Reports how much of the Account MEGA has loaded. A late report after the
  /// attempt ended shows nothing.
  public mutating func applyProgress(_ text: String?, attemptNumber: UInt64? = nil) {
    guard matches(attemptNumber), isSigningIn else { return }
    progress = text
  }

  /// The attempt ended, successfully or because the window closed. Nothing the
  /// user typed stays, and a result still in flight for the old attempt no
  /// longer matches `isCurrent(attemptNumber:)`.
  public mutating func reset() {
    let next = attemptNumber &+ 1
    self = SignInForm()
    attemptNumber = next
  }

  /// Whether a result for `attemptNumber` belongs to this form. A nil number
  /// means the caller is the current attempt.
  private func matches(_ attemptNumber: UInt64?) -> Bool {
    attemptNumber.map(isCurrent(attemptNumber:)) ?? true
  }

  private mutating func start() {
    error = nil
    progress = "Signing in…"
    isSigningIn = true
    attemptNumber &+= 1
  }

  private mutating func end(error message: String?) {
    isSigningIn = false
    progress = nil
    error = message
    attemptNumber &+= 1
  }
}
