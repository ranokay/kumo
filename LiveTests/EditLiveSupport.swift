import Foundation
import KumoLogic

/// The helpers `EditLiveTests` uses to read the store and Finder between calls.
extension EditLiveTests {
  /// Waits until the run folder is a store row and exists in Finder, so a
  /// place-item call has a folder to write into.
  func prepareRun(_ app: LiveApp, account: String, runPath: String) async throws {
    _ = try await waitForRow(app, account: account, path: runPath)
    let drive = try app.driveFolder(for: account)
    try await waitForVisiblePath(try driveURL(drive, runPath))
  }

  func driveURL(_ drive: URL, _ path: String) throws -> URL {
    var url = drive
    for component in path.split(separator: "/", omittingEmptySubsequences: true) {
      url.appendPathComponent(String(component))
    }
    return url
  }

  func name(_ prefix: String) -> String {
    "\(prefix)-\(UUID().uuidString.prefix(8)).txt"
  }

  func runURL(_ drive: URL, _ runPath: String, _ name: String) throws -> URL {
    try driveURL(drive, "\(runPath)/\(name)")
  }

  func placeFile(
    _ app: LiveApp,
    account: String,
    runPath: String,
    name: String
  ) async throws -> DebugRow {
    let source = try app.placeSource(
      Data("a file the user renamed \(UUID().uuidString)".utf8), name: name)
    try app.placeItem(
      account: account, path: "\(runPath)/\(name)", source: source, kind: "file")
    let row = try await waitForRow(app, account: account, path: "\(runPath)/\(name)")
    try await waitForVisiblePath(try runURL(try app.driveFolder(for: account), runPath, name))
    return row
  }

  func waitForRow(
    _ app: LiveApp,
    account: String,
    path: String,
    timeout: TimeInterval = 120
  ) async throws -> DebugRow {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let row = try? app.readRow(account: account, path: path) {
        return row
      }
      try await Task.sleep(for: .milliseconds(250))
    }
    throw LiveFailure.unexpected("no item-store row at \(path)")
  }

  func waitForTrashRow(
    _ app: LiveApp,
    account: String,
    identifier: String,
    timeout: TimeInterval = 120
  ) async throws -> DebugRow {
    let deadline = Date().addingTimeInterval(timeout)
    // The last answer, so a timeout says what the row was doing instead of only
    // that it was not in the Trash.
    var last = "no answer"
    while Date() < deadline {
      do {
        let row = try app.readRow(account: account, identifier: identifier)
        if row.inTrash {
          return row
        }
        last = "inTrash false, parent \(row.parent ?? "nil"), name \(row.name)"
      } catch {
        last = "readRow failed: \(error)"
      }
      try await Task.sleep(for: .milliseconds(250))
    }
    throw LiveFailure.unexpected("\(identifier) never reached the Trash; last answer: \(last)")
  }

  func waitForMissingRow(
    _ app: LiveApp,
    account: String,
    identifier: String,
    timeout: TimeInterval = 120
  ) async throws -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if (try? app.readRow(account: account, identifier: identifier)) == nil {
        return true
      }
      try await Task.sleep(for: .milliseconds(250))
    }
    return false
  }

  func waitForVisibleItem(
    _ app: LiveApp,
    url: URL,
    name: String,
    timeout: TimeInterval = 120
  ) async throws -> EvaluatedItem {
    try await waitForVisiblePath(url, timeout: timeout)
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let item = try? app.evaluate(path: url), item.filename == name {
        return item
      }
      try await Task.sleep(for: .milliseconds(250))
    }
    throw LiveFailure.unexpected("Finder never showed \(url.path) as \(name)")
  }
}
