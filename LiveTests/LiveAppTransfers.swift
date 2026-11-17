import Foundation
import KumoLogic

/// The Transfers surface's debug commands, kept beside `LiveApp` so the class
/// body stays within its lint limit.
extension LiveApp {
  /// Caps the SDK's download speed, so TRANSFER-5 can cancel a running one.
  func setDownloadSpeed(account: String, bytesPerSecond: Int64) throws {
    let answer = try sendDebug(
      .setDownloadSpeed(id: UUID(), account: account, bytesPerSecond: bytesPerSecond),
      timeout: 30
    )
    guard case .downloadSpeedSet(_, let applied) = answer else {
      throw LiveFailure.unexpected("unexpected download-speed answer \(answer)")
    }
    guard applied else {
      throw LiveFailure.unexpected("the SDK refused the download speed limit")
    }
    print("live set download speed to \(bytesPerSecond) bytes/s")
  }

  /// The Transfers tab and window's rows for one Account (TRANSFER-2).
  func transfers(account: String) throws -> DebugTransfers {
    let answer = try sendDebug(.transfers(id: UUID(), account: account), timeout: 30)
    guard case .transfers(_, let transfers) = answer else {
      throw LiveFailure.unexpected("unexpected transfers answer \(answer)")
    }
    return transfers
  }

  /// Cancel from the Transfers UI, by item identifier (TRANSFER-4, TRANSFER-5).
  func cancelTransfer(account: String, item: String, kind: String) throws {
    let answer = try sendDebug(
      .cancelTransfer(id: UUID(), account: account, item: item, kind: kind),
      timeout: 60
    )
    guard case .transferCancelled = answer else {
      throw LiveFailure.unexpected("unexpected cancel answer \(answer)")
    }
    print("live cancelled \(kind) \(item)")
  }

  /// The Drive's Retry (TRANSFER-2).
  @discardableResult
  func retryFailedUploads(account: String) throws -> Int {
    let answer = try sendDebug(
      .retryFailedUploads(id: UUID(), account: account), timeout: 60)
    guard case .uploadsRetried(_, let count) = answer else {
      throw LiveFailure.unexpected("unexpected retry answer \(answer)")
    }
    print("live retried \(count) failed upload(s)")
    return count
  }

  /// Makes the Account answer writes with one File Provider code, for UPLOAD-6.
  func refuseUploads(account: String, code: SocketUploadFailureCode?) throws {
    let answer = try sendDebug(
      .refuseUploads(id: UUID(), account: account, code: code?.rawValue),
      timeout: 30
    )
    guard case .uploadRefusalSet = answer else {
      throw LiveFailure.unexpected("unexpected upload-refusal answer \(answer)")
    }
    print("live set upload refusal: \(code?.rawValue ?? "none")")
  }

}
