import Foundation
import KumoLogic
import Testing

/// Hands the body the run's Kumo Dev, signed in with every Drive on and
/// stable (`LiveSession`). The MEGA test run wraps the body so its folder is
/// created and deleted for good on every exit.
func withLiveApp<T>(
  _ body: (LiveApp, _ email: String, _ run: MegaNode, any MegaProtocol) async throws -> T
) async throws -> T {
  let config = try LiveConfig.load()

  return try await LiveSession.shared.withApp(config: config) { app, email in
    try await withTestRun(
      service: config.accountService,
      runID: config.runID
    ) { mega, run in
      _ = try await mega.createFolder(named: "marker", in: run.handle)
      return try await body(app, email, run, mega)
    }
  }
}

/// A MEGA session of the runner's own, separate from Kumo Dev's. It prunes old
/// run folders, creates `/Kumo tests/<run id>/`, and deletes it for good.
func withTestRun<T>(
  service: String,
  runID: String,
  _ body: (any MegaProtocol, MegaNode) async throws -> T
) async throws -> T {
  let account = try TestAccountKeychain.read(service: service)
  let cache = FileManager.default.temporaryDirectory
    .appendingPathComponent("kumo-live-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: cache) }

  let mega = MegaSDKAdapter(cacheDirectory: cache)
  do {
    _ = try await mega.signIn(email: account.email, password: account.password)
    try await mega.fetchNodes { _ in }
    let root = try await mega.rootNode()
    let tests = try await MegaTestRun.ensureTestsFolder(mega, root: root)
    let value = try await MegaTestRun.withRun(
      mega,
      testsFolder: tests,
      runID: runID
    ) { run in
      try await body(mega, run)
    }
    try await mega.logout()
    return value
  } catch {
    try? await mega.logout()
    throw error
  }
}

/// The system creates a placeholder for a working-set item lazily. Waiting is
/// part of the fixture; nothing is asserted and no failed call is retried.
func waitForVisiblePath(_ url: URL, timeout: TimeInterval = 120) async throws {
  let deadline = Date().addingTimeInterval(timeout)
  while Date() < deadline {
    if FileManager.default.fileExists(atPath: url.path) {
      return
    }
    try await Task.sleep(for: .seconds(1))
  }
  throw LiveFailure.unexpected("the system never materialized \(url.path)")
}

/// The row and `fileproviderctl evaluate` must describe the same item.
func assertRow(_ row: DebugRow, matches item: EvaluatedItem) throws {
  #expect(
    row.identifier == item.identifier,
    "identifier \(row.identifier) != \(item.identifier ?? "nil")"
  )
  #expect(row.name == item.filename, "name \(row.name) != \(item.filename ?? "nil")")
  #expect(
    (row.kind == "folder") == item.isFolder,
    "kind \(row.kind) != isFolder \(String(describing: item.isFolder))"
  )
  #expect(
    row.size == item.size,
    "size \(String(describing: row.size)) != \(String(describing: item.size))"
  )
  #expect(
    row.parent == item.parentIdentifier,
    "parent \(row.parent ?? "nil") != \(item.parentIdentifier ?? "nil")"
  )
  #expect(
    row.handle == item.contentVersion,
    "handle \(row.handle) != content version \(item.contentVersion ?? "nil")"
  )
  if let date = item.creationDate {
    #expect(
      abs(row.creationDate.timeIntervalSince(date)) <= 2,
      "creation date \(row.creationDate) != \(date)"
    )
  }
  if let date = item.modificationDate {
    #expect(
      row.modificationDate.map { abs($0.timeIntervalSince(date)) <= 2 } == true,
      "modification date \(String(describing: row.modificationDate)) != \(date)"
    )
  }
}

func writeEvidence(_ row: DebugRow, item: EvaluatedItem, to directory: URL) throws {
  let object: [String: Any] = [
    "row": [
      "identifier": row.identifier,
      "handle": row.handle,
      "parent": row.parent ?? "",
      "name": row.name,
      "kind": row.kind,
      "size": row.size ?? -1,
      "creationDate": row.creationDate.timeIntervalSince1970,
      "modificationDate": row.modificationDate?.timeIntervalSince1970 ?? -1,
      "fingerprint": row.fingerprint ?? "",
      "sequence": row.sequence,
    ],
    "evaluate": item.fields,
  ]
  let data = try JSONSerialization.data(
    withJSONObject: object,
    options: [.prettyPrinted, .sortedKeys]
  )
  try data.write(
    to: directory.appendingPathComponent("row-vs-evaluate.json"),
    options: .atomic
  )
}

/// The Drive folder for a slash-separated run path.
func uploadDriveURL(_ drive: URL, _ path: String) -> URL {
  var url = drive
  for component in path.split(separator: "/", omittingEmptySubsequences: true) {
    url.appendPathComponent(String(component))
  }
  return url
}

func waitForUploadRow(
  _ app: LiveApp,
  account: String,
  path: String,
  timeout: TimeInterval = 120,
  where predicate: (DebugRow) -> Bool = { _ in true }
) async throws -> DebugRow {
  let deadline = Date().addingTimeInterval(timeout)
  while Date() < deadline {
    if let row = try app.row(account: account, path: path), predicate(row) {
      return row
    }
    try await Task.sleep(for: .milliseconds(250))
  }
  throw LiveFailure.unexpected("the upload of \(path) never reached the store")
}

func waitForUploadedItem(
  _ app: LiveApp,
  url: URL,
  identifier: String? = nil,
  uploaded: Bool? = nil,
  timeout: TimeInterval
) async throws -> EvaluatedItem {
  let deadline = Date().addingTimeInterval(timeout)
  // The last answer of `fileproviderctl evaluate`, so a timeout says what Finder
  // reported instead of only that it never matched.
  var last = "no answer"
  while Date() < deadline {
    do {
      let item = try app.evaluate(path: url)
      if identifier == nil || item.identifier == identifier,
        uploaded == nil || item.isUploaded == uploaded
      {
        return item
      }
      let identifierSeen = String(describing: item.identifier)
      last = "itemIdentifier \(identifierSeen), isUploaded \(String(describing: item.isUploaded))"
    } catch {
      last = "evaluate failed: \(error)"
    }
    try await Task.sleep(for: .milliseconds(250))
  }
  throw LiveFailure.unexpected(
    "Finder never showed \(url.path) as uploaded=\(String(describing: uploaded)); last answer: \(last)"
  )
}
