import Foundation
import KumoLogic
import Testing

/// The change-feed scenarios only fileproviderd decides: a second writer's
/// changes reach Finder, a child may arrive before its parent's change, and a
/// rename or move keeps a downloaded file's bytes (ADR-0004).
@Suite("Feed live", .serialized)
struct FeedLiveTests {
  @Test(
    "FEED-1: a child that arrives before its parent's change is accepted",
    .scenario("FEED-1")
  )
  func childBeforeParentChange() async throws {
    try await withLiveApp { app, email, run, _ in
      let cli = try MegaCLI(service: LiveConfig.load().accountService)
      let drive = try app.driveFolder(for: email)
      let runPath = "/Kumo tests/\(run.name)"
      _ = try await waitForRow(app, account: email, path: runPath)
      let runURL = driveURL(drive, path: runPath)
      try await waitForVisiblePath(runURL)
      let local = try temporaryFile(named: "child.txt", contents: Data("a child".utf8))
      defer { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }

      try app.holdWorkingSetSignal(account: email)
      var released = false
      defer {
        if !released {
          try? app.releaseWorkingSetSignal(account: email)
        }
      }

      try cli.run(["mkdir", runPath, "parent"])
      let created = try await waitForRow(
        app, account: email, path: "\(runPath)/parent")
      try cli.run(["add", "\(runPath)/parent", local.path])
      let child = try await waitForRow(
        app, account: email, path: "\(runPath)/parent/\(local.lastPathComponent)")
      try cli.run(["rename", "\(runPath)/parent", "renamed"])
      let renamed = try await waitForRow(
        app, account: email, path: "\(runPath)/renamed")

      #expect(renamed.identifier == created.identifier, "the rename changed the identifier")
      #expect(
        child.sequence < renamed.sequence,
        "the child did not arrive before the parent's change")
      #expect(child.parent == renamed.identifier, "the child's parent moved")

      try app.releaseWorkingSetSignal(account: email)
      released = true

      // Read fileproviderd's snapshot, which the working-set change wrote,
      // without listing the run folder or the renamed parent. A folder
      // listing would materialize the child through a folder enumerator and
      // could hide a rejected working-set change.
      try await waitForSnapshotItem(
        app,
        identifier: child.identifier,
        parent: renamed.identifier,
        timeout: 60
      )
      let childURL = runURL.appendingPathComponent("renamed", isDirectory: true)
        .appendingPathComponent(local.lastPathComponent)
      let evaluated = try await waitForEvaluate(
        app, url: childURL, identifier: child.identifier, timeout: 30)
      #expect(
        evaluated.parentIdentifier == renamed.identifier,
        "Finder put the child under \(evaluated.parentIdentifier ?? "nil")")
      print("FEED-1: \(childURL.path) accepted after its parent changed")
    }
  }

  @Test(
    "FEED-4: CLI changes reach Finder within five seconds of the store row",
    .scenario("FEED-4")
  )
  func cliChangesReachFinder() async throws {
    try await withLiveApp { app, email, run, _ in
      let cli = try MegaCLI(service: LiveConfig.load().accountService)
      let drive = try app.driveFolder(for: email)
      let runPath = "/Kumo tests/\(run.name)"
      _ = try await waitForRow(app, account: email, path: runPath)
      let local = try temporaryFile(
        named: "feed-\(UUID().uuidString.prefix(8)).txt",
        contents: Data("first".utf8)
      )
      defer { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }
      let name = local.lastPathComponent
      let renamed = "renamed-\(name)"

      try cli.run(["add", runPath, local.path])
      let added = try await waitForRow(
        app, account: email, path: "\(runPath)/\(name)")
      let addedAt = Date()
      _ = try await waitForEvaluate(
        app, url: driveURL(drive, path: "\(runPath)/\(name)"),
        identifier: added.identifier, timeout: 5)
      print("FEED-4: add reached Finder in \(Date().timeIntervalSince(addedAt))s")

      try cli.run(["rename", "\(runPath)/\(name)", renamed])
      let renamedRow = try await waitForRow(
        app, account: email, path: "\(runPath)/\(renamed)")
      #expect(renamedRow.identifier == added.identifier)
      let renamedAt = Date()
      _ = try await waitForEvaluate(
        app, url: driveURL(drive, path: "\(runPath)/\(renamed)"),
        identifier: added.identifier, timeout: 5)
      print("FEED-4: rename reached Finder in \(Date().timeIntervalSince(renamedAt))s")

      try cli.run(["mkdir", runPath, "moved"])
      _ = try await waitForRow(app, account: email, path: "\(runPath)/moved")
      try cli.run(["move", "\(runPath)/\(renamed)", "\(runPath)/moved"])
      let moved = try await waitForRow(
        app, account: email, path: "\(runPath)/moved/\(renamed)")
      #expect(moved.identifier == added.identifier)
      let movedAt = Date()
      let movedURL = driveURL(drive, path: "\(runPath)/moved/\(renamed)")
      _ = try await waitForEvaluate(
        app, url: movedURL, identifier: added.identifier, timeout: 5)
      print("FEED-4: move reached Finder in \(Date().timeIntervalSince(movedAt))s")

      try cli.run(["remove", "\(runPath)/moved/\(renamed)"])
      try await waitForRowGone(
        app, account: email, path: "\(runPath)/moved/\(renamed)")
      let removedAt = Date()
      try await waitForGone(app, url: movedURL, timeout: 5)
      print("FEED-4: removal reached Finder in \(Date().timeIntervalSince(removedAt))s")
    }
  }

  @Test(
    "FEED-5: a rename or move keeps downloaded bytes without a second download",
    .scenario("FEED-5")
  )
  func downloadedFileSurvivesRenameAndMove() async throws {
    try await withLiveApp { app, email, run, _ in
      let cli = try MegaCLI(service: LiveConfig.load().accountService)
      let drive = try app.driveFolder(for: email)
      let runPath = "/Kumo tests/\(run.name)"
      _ = try await waitForRow(app, account: email, path: runPath)
      let contents = Data("downloaded once \(UUID().uuidString)".utf8)
      let local = try temporaryFile(
        named: "keep-\(UUID().uuidString.prefix(8)).txt", contents: contents)
      defer { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }
      let name = local.lastPathComponent
      let renamed = "renamed-\(name)"

      try cli.run(["add", runPath, local.path])
      let added = try await waitForRow(
        app, account: email, path: "\(runPath)/\(name)")
      let url = driveURL(drive, path: "\(runPath)/\(name)")
      try await waitForVisiblePath(url)
      #expect(try Data(contentsOf: url) == contents, "the first read returned other bytes")
      let downloaded = try await waitForEvaluate(
        app, url: url, identifier: added.identifier, downloaded: true, timeout: 120)
      let version = try #require(downloaded.contentVersion)

      try cli.run(["rename", "\(runPath)/\(name)", renamed])
      let renamedRow = try await waitForRow(
        app, account: email, path: "\(runPath)/\(renamed)")
      #expect(renamedRow.identifier == added.identifier)
      let renamedURL = driveURL(drive, path: "\(runPath)/\(renamed)")
      let afterRename = try await waitForEvaluate(
        app, url: renamedURL, identifier: added.identifier, downloaded: true, timeout: 30)
      #expect(
        afterRename.contentVersion == version,
        "the rename changed the content version")
      #expect(try Data(contentsOf: renamedURL) == contents)

      try cli.run(["mkdir", runPath, "kept"])
      _ = try await waitForRow(app, account: email, path: "\(runPath)/kept")
      try cli.run(["move", "\(runPath)/\(renamed)", "\(runPath)/kept"])
      let moved = try await waitForRow(
        app, account: email, path: "\(runPath)/kept/\(renamed)")
      #expect(moved.identifier == added.identifier)
      let movedURL = driveURL(drive, path: "\(runPath)/kept/\(renamed)")
      let afterMove = try await waitForEvaluate(
        app, url: movedURL, identifier: added.identifier, downloaded: true, timeout: 30)
      #expect(afterMove.contentVersion == version, "the move changed the content version")
      #expect(try Data(contentsOf: movedURL) == contents)
      print("FEED-5: \(movedURL.path) stayed downloaded through a rename and a move")
    }
  }

  @Test(
    "FEED-14: a downloaded file given a new Version keeps its identifier",
    .scenario("FEED-14")
  )
  func newVersionKeepsIdentifier() async throws {
    try await withLiveApp { app, email, run, _ in
      let cli = try MegaCLI(service: LiveConfig.load().accountService)
      let drive = try app.driveFolder(for: email)
      let runPath = "/Kumo tests/\(run.name)"
      _ = try await waitForRow(app, account: email, path: runPath)
      let first = Data("version one \(UUID().uuidString)".utf8)
      let local = try temporaryFile(
        named: "version-\(UUID().uuidString.prefix(8)).txt", contents: first)
      defer { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }
      let name = local.lastPathComponent
      let path = "\(runPath)/\(name)"

      try cli.run(["add", runPath, local.path])
      let added = try await waitForRow(app, account: email, path: path)
      let url = driveURL(drive, path: path)
      try await waitForVisiblePath(url)
      #expect(try Data(contentsOf: url) == first, "the first read returned other bytes")
      _ = try await waitForEvaluate(
        app, url: url, identifier: added.identifier, downloaded: true, timeout: 120)

      let second = Data(
        "version two, a noticeably longer replacement \(UUID().uuidString)".utf8)
      let source = try temporaryFile(
        named: "new-\(UUID().uuidString.prefix(8)).txt", contents: second)
      defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
      let output = try cli.run(["version", path, source.path])
      let reported = try #require(handle(inCLIOutput: output))

      let updated = try await waitForRowMatching(
        app, account: email, path: path
      ) { $0.handle != added.handle }
      #expect(updated.identifier == added.identifier, "the new Version changed the identifier")
      #expect(
        updated.handle == reported,
        "the row's handle \(updated.handle) is not the CLI's new handle \(reported)")
      #expect(updated.size == Int64(second.count))
      #expect(updated.sequence > added.sequence)
      print("FEED-14: \(path) kept \(updated.identifier) with handle \(updated.handle)")
    }
  }
}

extension FeedLiveTests {
  func driveURL(_ drive: URL, path: String) -> URL {
    var url = drive
    for component in path.split(separator: "/", omittingEmptySubsequences: true) {
      url.appendPathComponent(String(component))
    }
    return url
  }

  func temporaryFile(named name: String, contents: Data) throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-feed-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent(name)
    try contents.write(to: url)
    return url
  }

  func waitForRow(
    _ app: LiveApp,
    account: String,
    path: String,
    timeout: TimeInterval = 60
  ) async throws -> DebugRow {
    try await waitForRowMatching(app, account: account, path: path, timeout: timeout) { _ in
      true
    }
  }

  func waitForRowMatching(
    _ app: LiveApp,
    account: String,
    path: String,
    timeout: TimeInterval = 60,
    where predicate: (DebugRow) -> Bool
  ) async throws -> DebugRow {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let row = try app.row(account: account, path: path), predicate(row) {
        return row
      }
      try await Task.sleep(for: .milliseconds(250))
    }
    throw LiveFailure.unexpected("the row at \(path) never matched")
  }

  /// The handle the test CLI printed in its `NODE handle=0x…` line.
  func handle(inCLIOutput text: String) -> String? {
    guard let range = text.range(of: "NODE handle=0x") else { return nil }
    let hex = text[range.upperBound...].prefix(16)
    guard hex.count == 16 else { return nil }
    return String(hex)
  }

  func waitForRowGone(
    _ app: LiveApp,
    account: String,
    path: String,
    timeout: TimeInterval = 60
  ) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if try app.row(account: account, path: path) == nil {
        return
      }
      try await Task.sleep(for: .milliseconds(250))
    }
    throw LiveFailure.unexpected("the store kept a row at \(path)")
  }

  func waitForEvaluate(
    _ app: LiveApp,
    url: URL,
    identifier: String,
    downloaded: Bool? = nil,
    timeout: TimeInterval
  ) async throws -> EvaluatedItem {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let item = try? app.evaluate(path: url),
        item.identifier == identifier,
        downloaded == nil || item.isDownloaded == downloaded
      {
        return item
      }
      try await Task.sleep(for: .milliseconds(250))
    }
    throw LiveFailure.unexpected(
      "Finder never showed \(url.path) as \(identifier)"
        + (downloaded.map { " downloaded=\($0)" } ?? "")
    )
  }

  /// fileproviderd's snapshot tree names each item's identifier and parent
  /// identifier. It is the daemon's own state, not a folder enumeration.
  func waitForSnapshotItem(
    _ app: LiveApp,
    identifier: String,
    parent: String,
    timeout: TimeInterval
  ) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      let dump = try? app.fileProviderStateDump()
      if let dump, dump.contains("s:\(identifier) p:\(parent)") {
        return
      }
      try await Task.sleep(for: .milliseconds(500))
    }
    throw LiveFailure.unexpected(
      "fileproviderd never placed \(identifier) under \(parent) in its snapshot")
  }

  func waitForGone(_ app: LiveApp, url: URL, timeout: TimeInterval) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if !FileManager.default.fileExists(atPath: url.path),
        (try? app.evaluate(path: url)) == nil
      {
        return
      }
      try await Task.sleep(for: .milliseconds(250))
    }
    throw LiveFailure.unexpected("Finder kept \(url.path) after its removal")
  }
}
