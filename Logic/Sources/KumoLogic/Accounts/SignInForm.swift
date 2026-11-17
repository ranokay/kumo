import Foundation

/// The sign-in window's state: the credentials step, then MEGA's two-factor
/// step when MEGA asks for a code (ADR-0010, ACCOUNT-5 to ACCOUNT-7). The
/// window renders it and `AppRuntime` runs the attempt it describes, as the
/// panel renders `StatusModel`'s snapshot.
///
/// The password lives here because MEGA's two-factor login takes the email,
/// the password and the code again (`include/megaapi.h:13014`). It is cleared
/// as soon as the attempt ends: a success or a window close resets the form,
/// and a failed credentials attempt clears it at once.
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

  public init() {}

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
    error = nil
    progress = "Signing in…"
    isSigningIn = true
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
    error = nil
    progress = "Signing in…"
    isSigningIn = true
    return Attempt(email: email, password: password, code: trimmedCode)
  }

  /// MEGA asked for its two-factor code: keep the credentials the next call
  /// needs and clear what the user types.
  public mutating func askForCode() {
    step = .code
    code = ""
    error = nil
    progress = nil
    isSigningIn = false
  }

  /// The attempt failed. A wrong password is cleared; while the code step waits
  /// for a retry, the password stays because MEGA's call needs it again.
  public mutating func fail(_ message: String) {
    isSigningIn = false
    progress = nil
    error = message
    if step == .credentials {
      password = ""
    }
  }

  /// Reports how much of the Account MEGA has loaded. A late report after the
  /// attempt ended shows nothing.
  public mutating func setProgress(_ text: String?) {
    guard isSigningIn else { return }
    progress = text
  }

  /// The attempt ended, successfully or because the window closed. Nothing the
  /// user typed stays.
  public mutating func reset() {
    self = SignInForm()
  }
}
