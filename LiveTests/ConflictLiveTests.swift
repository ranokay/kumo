import Foundation
import KumoLogic
import Testing

/// CONF-1, CONF-2 and UPLOAD-7: a save whose base version MEGA moved past
/// becomes a Conflicted copy in Finder and on MEGA, and the cloud version comes
/// back beside it only once the copy's rename reached the disk.
@Suite("Conflicted copies live", .serialized)
struct ConflictLiveTests {
  @Test(
    "CONF-1: content edited on both sides leaves the Mac's file renamed with its identifier and the cloud version beside it",
    .scenario("CONF-1")
  )
  func contentEditedOnBothSides() async throws {
    try await withLiveApp { app, email, run, mega in
      // The stop point makes the other writer's edit land inside the call, so
      // the conflict is the same one a slower MEGA would produce.
      let result = try await runConflict(
        app, email: email, run: run, mega: mega, holdAtCommit: true)
      let copy = result.copyRow
      let cloud = result.cloudRow
      #expect(copy.identifier == result.originalIdentifier, "the copy changed the identifier")
      #expect(copy.name.contains("(Conflicted copy "), "the copy is named \(copy.name)")
      #expect(copy.name.hasSuffix(".txt"), "the copy lost the extension")
      #expect(cloud.identifier != copy.identifier, "the cloud version kept the copy's identifier")
      #expect(cloud.name == result.originalName, "the cloud version is named \(cloud.name)")
      #expect(
        copy.sequence < cloud.sequence,
        "the cloud row was journaled before the copy's rename")

      let drive = try app.driveFolder(for: email)
      let runURL = try runDirectory(drive, result.runPath)
      let copyURL = runURL.appendingPathComponent(copy.name)
      let cloudURL = runURL.appendingPathComponent(result.originalName)
      let copyItem = try await waitForEvaluated(
        app, url: copyURL, identifier: copy.identifier)
      #expect(copyItem.filename == copy.name)
      #expect(copyItem.isDownloaded == true, "the copy is not on disk")
      let cloudItem = try await waitForEvaluated(
        app, url: cloudURL, identifier: cloud.identifier, timeout: 60)
      #expect(cloudItem.filename == result.originalName)

      // MEGA holds both, and the copy has no earlier Version.
      let copyListed = try result.cli.run(["list", result.runPath])
      #expect(copyListed.contains(copy.name))
      #expect(copyListed.contains(cloud.name))
      let versions = try result.cli.run(["versions", "\(result.runPath)/\(copy.name)"])
      #expect(versions.contains("0x\(copy.handle)"))
      #expect(
        !versions.contains("0x\(result.cloudVersionHandle)"), "the copy holds the cloud version")
      #expect(!versions.contains("0x\(result.originalHandle)"))

      let delivered = try app.deliveredNotifications()
      if delivered.authorization == "authorized" || delivered.authorization == "provisional" {
        let matching = delivered.notifications.filter {
          $0.body.contains("Conflicted copy") && $0.body.contains(copy.name)
        }
        #expect(matching.count == 1, "a Conflicted copy delivered \(matching.count) posts")
      } else {
        print(
          "CONF-1: notifications are \(delivered.authorization); the Logic test covers the post")
      }
      print(
        "CONF-1: \(copy.name) kept identifier \(copy.identifier); cloud \(result.originalName) got \(cloud.identifier)"
      )
    }
  }

  @Test(
    "CONF-2: an edit made on MEGA while the staged upload is held at upload-commit is caught before the copy",
    .scenario("CONF-2")
  )
  func anEditDuringTheHeldUpload() async throws {
    try await withLiveApp { app, email, run, mega in
      let result = try await runConflict(
        app, email: email, run: run, mega: mega, holdAtCommit: true)
      #expect(result.reachedStopPoint, "the staged upload never reached upload-commit")
      #expect(result.copyRow.name.contains("(Conflicted copy "))
      #expect(result.cloudVersionHandle != result.originalHandle, "MEGA never took the held edit")
      print(
        "CONF-2: held at upload-commit, then MEGA's version \(result.cloudVersionHandle) was kept")
    }
  }

  @Test(
    "UPLOAD-7: a cloud version written right after the renaming completion does not collide before Finder renames",
    .scenario("UPLOAD-7")
  )
  func aCloudVersionAfterTheRenamingCompletion() async throws {
    try await withLiveApp { app, email, run, mega in
      let result = try await runConflict(
        app, email: email, run: run, mega: mega, holdAtCommit: true,
        writeCloudVersionAfterCopy: true)
      let drive = try app.driveFolder(for: email)
      let runURL = try runDirectory(drive, result.runPath)
      let names = try FileManager.default.contentsOfDirectory(atPath: runURL.path)
        .filter { $0.hasPrefix(result.baseName) }
      #expect(
        Set(names) == [result.originalName, result.copyRow.name],
        "Finder bounced a name: \(names.sorted())")
      // A Version written at the completion can reach the app a moment after
      // the publication; the row then takes the newest handle through the
      // feed. Wait for that, so the check is about the end state.
      let newest = try await waitForRow(
        app, email: email, path: "\(result.runPath)/\(result.originalName)",
        timeout: 60
      ) { $0.handle == result.cloudVersionHandle }
      #expect(
        newest.handle == result.cloudVersionHandle,
        "the newest cloud version did not reach the row")
      #expect(
        newest.sequence > result.copyRow.sequence,
        "the cloud row was written before the copy's rename")
      print(
        "UPLOAD-7: disk \(result.diskRenameAt?.timeIntervalSince1970 ?? -1), signal \(result.signalAt?.timeIntervalSince1970 ?? -1), row \(result.rowPublishAt?.timeIntervalSince1970 ?? -1); names \(names.sorted())"
      )
      #expect(
        result.signalAt.map { $0 >= (result.diskRenameAt ?? .distantPast) } == true,
        "the name signal changed before Finder's rename")
      #expect(
        result.rowPublishAt.map { $0 >= (result.diskRenameAt ?? .distantPast) } == true,
        "the cloud row was published before Finder's rename")
    }
  }
}

extension ConflictLiveTests {
  struct ConflictResult {
    let runPath: String
    let originalIdentifier: String
    let originalName: String
    let originalHandle: String
    let baseName: String
    let copyRow: DebugRow
    let cloudRow: DebugRow
    let cloudVersionHandle: String
    let reachedStopPoint: Bool
    let diskRenameAt: Date?
    let signalAt: Date?
    let rowPublishAt: Date?
    let cli: MegaCLI
  }

  // The live scenario's steps read in order: seed, hold, edit, publish.
  // swiftlint:disable:next function_body_length
  func runConflict(
    _ app: LiveApp,
    email: String,
    run: MegaNode,
    mega: any MegaProtocol,
    holdAtCommit: Bool,
    writeCloudVersionAfterCopy: Bool = false
  ) async throws -> ConflictResult {
    let wasVersioning = try await mega.fileVersioning()
    if !wasVersioning { try await mega.setFileVersioning(true) }
    do {
      let cli = try MegaCLI(service: LiveConfig.load().accountService)
      let drive = try app.driveFolder(for: email)
      let runPath = "/Kumo tests/\(run.name)"
      _ = try await waitForRow(app, email: email, path: runPath)
      let runURL = try runDirectory(drive, runPath)
      try await waitForVisiblePath(runURL)

      let baseName = "conflict-\(UUID().uuidString.prefix(8))"
      let name = "\(baseName).txt"
      let first = Data("the file before both sides changed \(UUID().uuidString)".utf8)
      let firstSource = try app.placeSource(first, name: name)
      defer { try? FileManager.default.removeItem(at: firstSource.deletingLastPathComponent()) }
      try app.placeItem(
        account: email, path: "\(runPath)/\(name)", source: firstSource, kind: "file")
      let original = try await waitForRow(app, email: email, path: "\(runPath)/\(name)")
      let originalURL = runURL.appendingPathComponent(name)
      _ = try await waitForUploaded(app, url: originalURL, identifier: original.identifier)

      if holdAtCommit {
        try app.armStopPoint(account: email, point: "upload-commit")
      }
      let edit = Data("the Mac's edit \(UUID().uuidString)".utf8)
      let editSource = try app.placeSource(edit, name: name)
      defer { try? FileManager.default.removeItem(at: editSource.deletingLastPathComponent()) }
      try app.placeItem(
        account: email, path: "\(runPath)/\(name)", source: editSource, kind: "file")

      var reached = false
      if holdAtCommit {
        try app.waitForStopPoint(account: email, point: "upload-commit")
        reached = true
      }
      // The other writer's content, while the save is held (or before its copy).
      let cloudLocal = try temporaryFile(name, Data("MEGA's edit \(UUID().uuidString)".utf8))
      defer { try? FileManager.default.removeItem(at: cloudLocal.deletingLastPathComponent()) }
      let cloud = try await mega.uploadFile(at: cloudLocal, named: name, in: run.handle)
      let newHandle = cloud.handle.hex
      _ = try await waitForRow(app, email: email, identifier: original.identifier) {
        $0.handle == newHandle
      }
      if holdAtCommit {
        try app.releaseStopPoint(account: email, point: "upload-commit")
      }

      let copy = try await waitForRow(
        app, email: email, identifier: original.identifier, timeout: 180
      ) {
        $0.name.contains("(Conflicted copy ")
      }
      let copyURL = runURL.appendingPathComponent(copy.name)

      var newestHandle = newHandle
      if writeCloudVersionAfterCopy {
        // A version of the cloud node right after the completion answered, so
        // the publication must wait for the rename and use the newest node.
        let laterLocal = try temporaryFile(
          name, Data("a version after the completion \(UUID().uuidString)".utf8))
        defer { try? FileManager.default.removeItem(at: laterLocal.deletingLastPathComponent()) }
        let later = try await mega.uploadFile(at: laterLocal, named: name, in: run.handle)
        newestHandle = later.handle.hex
      }

      // Sample the disk, the name the system reports, and the cloud row until
      // the publication lands.
      var diskAt: Date?
      var signalAt: Date?
      var rowAt: Date?
      let deadline = Date().addingTimeInterval(180)
      var row: DebugRow?
      while Date() < deadline {
        if diskAt == nil, FileManager.default.fileExists(atPath: copyURL.path) {
          diskAt = Date()
        }
        if signalAt == nil,
          (try? app.localName(account: email, identifier: copy.identifier)) == copy.name
        {
          signalAt = Date()
        }
        if let found = try? app.readRow(account: email, path: "\(runPath)/\(name)"),
          found.identifier != copy.identifier
        {
          rowAt = Date()
          row = found
          break
        }
        try await Task.sleep(for: .milliseconds(100))
      }
      let cloudRow = try #require(
        row, "the cloud version never came back under \(name)")
      #expect(rowAt != nil)
      // A late signal sample: the rename already happened by now.
      if signalAt == nil,
        (try? app.localName(account: email, identifier: copy.identifier)) == copy.name
      {
        signalAt = Date()
      }
      return ConflictResult(
        runPath: runPath,
        originalIdentifier: original.identifier,
        originalName: name,
        originalHandle: original.handle,
        baseName: baseName,
        copyRow: copy,
        cloudRow: cloudRow,
        cloudVersionHandle: newestHandle,
        reachedStopPoint: reached,
        diskRenameAt: diskAt,
        signalAt: signalAt,
        rowPublishAt: rowAt,
        cli: cli
      )
    } catch {
      if !wasVersioning { try? await mega.setFileVersioning(wasVersioning) }
      throw error
    }
  }

  func waitForRow(
    _ app: LiveApp,
    email: String,
    path: String,
    timeout: TimeInterval = 120,
    where predicate: (DebugRow) -> Bool = { _ in true }
  ) async throws -> DebugRow {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let row = try? app.readRow(account: email, path: path), predicate(row) {
        return row
      }
      try await Task.sleep(for: .milliseconds(200))
    }
    throw LiveFailure.unexpected("no item-store row matched at \(path)")
  }

  func waitForRow(
    _ app: LiveApp,
    email: String,
    identifier: String,
    timeout: TimeInterval = 120,
    where predicate: (DebugRow) -> Bool = { _ in true }
  ) async throws -> DebugRow {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let row = try? app.readRow(account: email, identifier: identifier),
        predicate(row)
      {
        return row
      }
      try await Task.sleep(for: .milliseconds(200))
    }
    throw LiveFailure.unexpected("no item-store row matched for \(identifier)")
  }

  func waitForUploaded(
    _ app: LiveApp,
    url: URL,
    identifier: String,
    timeout: TimeInterval = 120
  ) async throws -> EvaluatedItem {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let item = try? app.evaluate(path: url),
        item.identifier == identifier, item.isUploaded == true, item.isDownloaded == true
      {
        return item
      }
      try await Task.sleep(for: .milliseconds(200))
    }
    throw LiveFailure.unexpected("\(url.path) never became a downloaded item")
  }

  /// Waits until `fileproviderctl evaluate` names the item the store's row
  /// does: the system creates the published cloud item a moment after its row.
  func waitForEvaluated(
    _ app: LiveApp,
    url: URL,
    identifier: String,
    timeout: TimeInterval = 120
  ) async throws -> EvaluatedItem {
    let deadline = Date().addingTimeInterval(timeout)
    var last = "no answer"
    while Date() < deadline {
      do {
        let item = try app.evaluate(path: url)
        if item.identifier == identifier {
          return item
        }
        last = "identifier \(item.identifier ?? "nil")"
      } catch {
        last = "evaluate failed: \(error)"
      }
      try await Task.sleep(for: .milliseconds(200))
    }
    throw LiveFailure.unexpected("\(url.path) never showed \(identifier); last answer: \(last)")
  }

  func runDirectory(_ drive: URL, _ runPath: String) throws -> URL {
    var url = drive
    for component in runPath.split(separator: "/", omittingEmptySubsequences: true) {
      url.appendPathComponent(String(component))
    }
    return url
  }

  func temporaryFile(_ name: String, _ contents: Data) throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-conflict-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent(name)
    try contents.write(to: url)
    return url
  }
}
