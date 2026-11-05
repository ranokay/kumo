/// Kumo holds a PreventUserIdleSystemSleep assertion while any upload runs
/// (ADR-0013). The app implements this over `ProcessInfo`; logic tests record
/// the calls.
public protocol UploadSleepPrevention: Sendable {
  func uploadStarted()
  func uploadFinished()
}

public struct NoUploadSleepPrevention: UploadSleepPrevention {
  public init() {}

  public func uploadStarted() {
    // The default implementation holds no sleep assertion.
  }

  public func uploadFinished() {
    // The default implementation releases no sleep assertion.
  }
}
