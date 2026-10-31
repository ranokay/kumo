import Foundation
import KumoLogic

/// The named stop point and the row lookup FEED's live tests use.
extension LiveApp {
  /// The row, or nil when the store has no item at the path.
  func row(account: String, path: String) throws -> DebugRow? {
    let answer = try DebugSocketClient(path: socketURL, token: token, timeout: 30).send(
      .readRow(id: UUID(), account: account, path: path)
    )
    switch answer {
    case .row(_, let row):
      return row
    case .failure(_, let reason):
      if reason.hasPrefix("no item-store row") {
        return nil
      }
      throw LiveFailure.unexpected("read row failed: \(reason)")
    default:
      throw LiveFailure.unexpected("unexpected row answer \(answer)")
    }
  }

  /// A named stop point: holds the Drive's working-set signal until released.
  func holdWorkingSetSignal(account: String) throws {
    let answer = try DebugSocketClient(path: socketURL, token: token, timeout: 30).send(
      .holdWorkingSetSignal(id: UUID(), account: account)
    )
    guard case .signalHeld = answer else {
      throw LiveFailure.unexpected("unexpected hold answer \(answer)")
    }
    print("live held the working-set signal for \(account)")
  }

  /// `fileproviderctl dump`, which reads fileproviderd's snapshot and job
  /// state without calling the extension.
  func fileProviderStateDump() throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/fileproviderctl")
    process.arguments = ["dump"]
    let output = Pipe()
    let errors = Pipe()
    process.standardOutput = output
    process.standardError = errors
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    let errorData = errors.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let text = String(data: data, encoding: .utf8) ?? ""
    guard process.terminationStatus == 0 else {
      let errorText = String(data: errorData, encoding: .utf8) ?? ""
      throw LiveFailure.commandFailed(
        "fileproviderctl dump failed: \(errorText.trimmingCharacters(in: .whitespacesAndNewlines))"
      )
    }
    return text
  }

  func releaseWorkingSetSignal(account: String) throws {
    let answer = try DebugSocketClient(path: socketURL, token: token, timeout: 30).send(
      .releaseWorkingSetSignal(id: UUID(), account: account)
    )
    guard case .signalReleased = answer else {
      throw LiveFailure.unexpected("unexpected release answer \(answer)")
    }
    print("live released the working-set signal for \(account)")
  }

}
