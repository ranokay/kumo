import Foundation
import KumoLogic
import os

/// Keeps macOS from app-napping Kumo while an Account is signed in, so MEGA's
/// changes keep reaching Finder (#13).
@MainActor
final class AppNap {
  private var activity: NSObjectProtocol?
  private let logger = Logger(subsystem: Variant.logSubsystem(), category: "app")

  func begin() {
    guard activity == nil else { return }
    activity = ProcessInfo.processInfo.beginActivity(
      options: [.userInitiatedAllowingIdleSystemSleep],
      reason: "Kumo keeps MEGA changes reaching Finder"
    )
    logger.info(
      "app nap activity begun pid=\(ProcessInfo.processInfo.processIdentifier, privacy: .public)")
  }
}
