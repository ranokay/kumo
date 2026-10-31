import Foundation

/// One Kumo Dev for the whole live run, launched and signed in once. The live
/// suites run one test at a time, so every test borrows the same app. A test
/// that quits Kumo Dev, as OPEN-2 does, leaves the next test to launch it and
/// sign in again.
///
/// Every test first waits until the Drive is stable. A healthy Drive answers
/// in a few seconds, so the run's first wait doubles as its preflight and
/// allows `preflightTimeout`, and later waits allow `stableTimeout`. Once a
/// wait goes unanswered, fileproviderd has stopped answering for the Drive,
/// and every later test fails at once with that reason instead of waiting
/// out its own limit.
final class LiveSession: @unchecked Sendable {
  static let shared = LiveSession()
  static let preflightTimeout: TimeInterval = 90
  static let stableTimeout: TimeInterval = 120

  private let lock = NSLock()
  private var app: LiveApp?
  private var email: String?
  private var settled = false
  private var unanswered: String?

  private init() {
    // Swift Testing has no hook after the last test, so Kumo Dev quits when
    // the test process exits.
    atexit { LiveSession.shared.stop() }
  }

  /// The running, signed-in app with its Drive stable, for one test.
  func ready(config: LiveConfig) throws -> (app: LiveApp, email: String) {
    lock.lock()
    defer { lock.unlock() }
    if let unanswered {
      throw LiveFailure.unexpected(
        "not run: an earlier wait until stable went unanswered: \(unanswered)")
    }
    let app = try self.app ?? LiveApp(config: config)
    self.app = app
    let email: String
    if let signedIn = self.email, app.answers() {
      email = signedIn
    } else {
      try app.launch()
      try app.waitForDebugSocket()
      try app.checkDrives()
      email = try app.signIn(service: config.accountService).email
      self.email = email
    }
    try app.checkDrives()
    do {
      _ = try app.waitUntilStable(
        account: email,
        timeout: settled ? Self.stableTimeout : Self.preflightTimeout
      )
    } catch {
      unanswered = String(describing: error)
      throw error
    }
    settled = true
    return (app, email)
  }

  func stop() {
    lock.lock()
    defer { lock.unlock() }
    app?.stop()
    app = nil
    email = nil
  }
}
