import Foundation
import KumoLogic

/// Keeps macOS from app-napping Kumo while an Account is signed in, so MEGA's
/// changes keep reaching Finder (#13).
@MainActor
final class AppNap {
  private var activity: NSObjectProtocol?
  private let logger: KumoLogger

  init(logger: KumoLogger) {
    self.logger = logger
  }

  func begin() {
    guard activity == nil else { return }
    activity = ProcessInfo.processInfo.beginActivity(
      options: [.userInitiatedAllowingIdleSystemSleep],
      reason: "Kumo keeps MEGA changes reaching Finder"
    )
    logger.info("app nap activity begun")
  }
}
