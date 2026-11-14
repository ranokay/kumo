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

extension LiveApp {
  /// Arms a named stop point. The engine holds the work that reaches it until
  /// `releaseStopPoint` (CONF-2).
  func armStopPoint(account: String, point: String) throws {
    let answer = try sendDebug(
      .armStopPoint(id: UUID(), account: account, point: point), timeout: 30)
    guard case .stopArmed = answer else {
      throw LiveFailure.unexpected("unexpected arm-stop answer \(answer)")
    }
    print("live armed the stop point \(point)")
  }

  /// Waits until the armed point holds.
  func waitForStopPoint(account: String, point: String, timeout: TimeInterval = 120) throws {
    let answer = try sendDebug(
      .waitForStopPoint(
        id: UUID(), account: account, point: point, timeout: timeout),
      timeout: timeout + 60)
    guard case .stopped = answer else {
      throw LiveFailure.unexpected("unexpected wait-for-stop answer \(answer)")
    }
    print("live reached the stop point \(point)")
  }

  /// Lets the work held at the point continue.
  func releaseStopPoint(account: String, point: String) throws {
    let answer = try sendDebug(
      .releaseStopPoint(id: UUID(), account: account, point: point), timeout: 30)
    guard case .stopReleased = answer else {
      throw LiveFailure.unexpected("unexpected release-stop answer \(answer)")
    }
    print("live released the stop point \(point)")
  }

  /// The name the system reports for the item's user-visible file.
  func localName(account: String, identifier: String) throws -> String? {
    let answer = try sendDebug(
      .readLocalName(id: UUID(), account: account, identifier: identifier), timeout: 30)
    guard case .localName(_, let name) = answer else {
      throw LiveFailure.unexpected("unexpected local-name answer \(answer)")
    }
    return name
  }
}
