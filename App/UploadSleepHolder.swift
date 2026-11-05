import Foundation
import KumoLogic

/// Holds one `PreventUserIdleSystemSleep` assertion while any Account's upload
/// runs. The count spans every engine, so one Account finishing does not release
/// it while another still uploads (ADR-0013).
final class UploadSleepHolder: UploadSleepPrevention, @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  private var activity: NSObjectProtocol?

  func uploadStarted() {
    lock.lock()
    defer { lock.unlock() }
    count += 1
    guard count == 1 else { return }
    activity = ProcessInfo.processInfo.beginActivity(
      options: [.userInitiated, .idleSystemSleepDisabled],
      reason: "Kumo is uploading a file to MEGA"
    )
  }

  func uploadFinished() {
    lock.lock()
    defer { lock.unlock() }
    count = max(0, count - 1)
    guard count == 0, let activity else { return }
    ProcessInfo.processInfo.endActivity(activity)
    self.activity = nil
  }
}
