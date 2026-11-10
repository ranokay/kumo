// The upload scenarios share one app and one set of wait helpers.
// swiftlint:disable file_length
import Foundation
import KumoLogic
import Testing

/// The upload scenarios only fileproviderd and MEGA decide: a file and a folder
/// made in the Drive reach MEGA, a saved edit becomes a new Version that keeps
/// the item's identifier, and Finder shows the upload until the call ends
/// (ADR-0012).
@Suite("Uploads live", .serialized)
struct UploadLiveTests {  // swiftlint:disable:this type_body_length
  @Test(
    "UPLOAD-8: a file and a folder created in the Drive upload to MEGA",
    .scenario("UPLOAD-8")
  )
  func aFileAndAFolderUpload() async throws {
    try await withLiveApp { app, email, run, _ in
      let cli = try MegaCLI(service: LiveConfig.load().accountService)
      let drive = try app.driveFolder(for: email)
      let runPath = "/Kumo tests/\(run.name)"
      _ = try await waitForUploadRow(app, account: email, path: runPath)
      let runURL = uploadDriveURL(drive, runPath)
      try await waitForVisiblePath(runURL)

      let name = "created-\(UUID().uuidString.prefix(8)).txt"
      let contents = Data("a file made in Finder \(UUID().uuidString)".utf8)
      let source = try app.placeSource(contents, name: name)
      defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
      try app.placeItem(
        account: email, path: "\(runPath)/\(name)", source: source, kind: "file")
      let fileURL = runURL.appendingPathComponent(name)

      let row = try await waitForUploadRow(
        app, account: email, path: "\(runPath)/\(name)")
      #expect(row.kind == "file")
      #expect(row.size == Int64(contents.count))
      let evaluated = try await waitForUploadedItem(
        app, url: fileURL, identifier: row.identifier, timeout: 60)
      #expect(evaluated.contentVersion == row.handle, "Finder shows another content version")
      let listed = try cli.run(["list", runPath])
      #expect(listed.contains(name), "MEGA does not have the file")
      #expect(listed.contains(row.handle), "MEGA's node has another handle")
      print("UPLOAD-8: file \(name) committed handle \(row.handle)")

      let folderName = "folder-\(UUID().uuidString.prefix(8))"
      let folderURL = runURL.appendingPathComponent(folderName, isDirectory: true)
      try app.placeItem(
        account: email, path: "\(runPath)/\(folderName)", source: nil, kind: "folder")
      let folderRow = try await waitForUploadRow(
        app, account: email, path: "\(runPath)/\(folderName)")
      #expect(folderRow.kind == "folder")
      let folderItem = try await waitForUploadedItem(
        app, url: folderURL, identifier: folderRow.identifier, timeout: 60)
      #expect(folderItem.isFolder == true)
      let folderListed = try cli.run(["list", runPath])
      #expect(folderListed.contains(folderName), "MEGA does not have the folder")
      #expect(folderListed.contains(folderRow.handle), "MEGA's folder has another handle")
      print("UPLOAD-8: folder \(folderName) committed handle \(folderRow.handle)")
    }
  }

  @Test(
    "UPLOAD-11: a saved edit uploads a new Version, keeps the identifier, and MEGA keeps the earlier Version",
    .scenario("UPLOAD-11")
  )
  func aSavedEditUploadsANewVersion() async throws {
    try await withLiveApp { app, email, run, mega in
      let wasOn = try await mega.fileVersioning()
      if !wasOn { try await mega.setFileVersioning(true) }
      do {
        let cli = try MegaCLI(service: LiveConfig.load().accountService)
        let drive = try app.driveFolder(for: email)
        let runPath = "/Kumo tests/\(run.name)"
        _ = try await waitForUploadRow(app, account: email, path: runPath)
        let runURL = uploadDriveURL(drive, runPath)
        try await waitForVisiblePath(runURL)

        let name = "edited-\(UUID().uuidString.prefix(8)).txt"
        let first = Data("version one written on the Mac".utf8)
        let source = try app.placeSource(first, name: name)
        defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
        try app.placeItem(
          account: email, path: "\(runPath)/\(name)", source: source, kind: "file")
        let url = runURL.appendingPathComponent(name)
        let before = try await waitForUploadRow(
          app, account: email, path: "\(runPath)/\(name)")
        _ = try await waitForUploadedItem(
          app, url: url, identifier: before.identifier, timeout: 60)

        let second = Data("version two, saved over the first one \(UUID().uuidString)".utf8)
        let secondSource = try app.placeSource(second, name: name)
        try app.placeItem(
          account: email, path: "\(runPath)/\(name)", source: secondSource, kind: "file")
        let after = try await waitForUploadRow(
          app, account: email, path: "\(runPath)/\(name)"
        ) { $0.handle != before.handle }

        #expect(after.identifier == before.identifier, "the new Version changed the identifier")
        #expect(after.size == Int64(second.count))
        let beforeHandle = try #require(MegaHandle(hex: before.handle))
        let old = try await waitForEarlierVersion(mega, handle: beforeHandle, under: after.handle)
        #expect(
          old.parent?.hex == after.handle, "MEGA did not keep the earlier Version")
        let versions = try cli.run(["versions", "\(runPath)/\(name)"])
        #expect(versions.contains("0x\(after.handle)"), "the chain has no current Version")
        #expect(versions.contains("0x\(before.handle)"), "the chain has no earlier Version")
        print(
          "UPLOAD-11: \(name) kept \(after.identifier), now \(after.handle) over \(before.handle)")
      } catch {
        if !wasOn { try? await mega.setFileVersioning(wasOn) }
        throw error
      }
      if !wasOn { try await mega.setFileVersioning(wasOn) }
    }
  }

  @Test(
    "UPLOAD-13: Finder shows the upload with progress and refuses Remove Download until it ends",
    .scenario("UPLOAD-13")
  )
  func anOpenUploadRefusesRemoveDownload() async throws {
    try await withLiveApp { app, email, run, _ in
      let drive = try app.driveFolder(for: email)
      let runPath = "/Kumo tests/\(run.name)"
      _ = try await waitForUploadRow(app, account: email, path: runPath)
      let runURL = uploadDriveURL(drive, runPath)
      try await waitForVisiblePath(runURL)

      // A small file lands first, so the edit below has a row and an item
      // identifier Finder knows.
      let name = "edited-large-\(UUID().uuidString.prefix(8)).txt"
      let small = Data("the file before the large save".utf8)
      let smallSource = try app.placeSource(small, name: name)
      try app.placeItem(
        account: email, path: "\(runPath)/\(name)", source: smallSource, kind: "file")
      let created = try await waitForUploadRow(
        app, account: email, path: "\(runPath)/\(name)")
      let url = runURL.appendingPathComponent(name)
      _ = try await waitForUploadedItem(
        app, url: url, identifier: created.identifier, uploaded: true, timeout: 120)

      let largeSource = try app.placeLargeSource(named: name, megabytes: 128)
      defer {
        try? FileManager.default.removeItem(at: largeSource.deletingLastPathComponent())
      }
      try app.placeItem(
        account: email, path: "\(runPath)/\(name)", source: largeSource, kind: "file")
      let editing = try await waitForUploadedItem(
        app, url: url, uploaded: false, timeout: 60)
      #expect(editing.isUploaded == false, "the edit was uploaded before it was observed")
      var refused = false
      do {
        try app.evict(identifier: created.identifier, account: email)
      } catch {
        refused = true
        print("UPLOAD-13: Remove Download refused: \(error)")
      }
      #expect(refused, "Remove Download succeeded while the call was open")

      let row = try await waitForUploadRow(
        app, account: email, path: "\(runPath)/\(name)"
      ) { $0.handle != created.handle }
      #expect(row.identifier == created.identifier)
      _ = try await waitForUploadedItem(
        app, url: url, identifier: row.identifier, uploaded: true, timeout: 300)
      #expect(
        row.size == Int64(128 * 1_048_576),
        "the row holds \(String(describing: row.size)) bytes")
      print("UPLOAD-13: \(name) committed handle \(row.handle) after refusing eviction")
    }
  }

  @Test(
    "UPLOAD-3: saving a file again during its upload",
    .scenario("UPLOAD-3")
  )
  func savingAgainDuringAnUpload() async throws {
    try await withLiveApp { app, email, run, _ in
      try app.setUploadSpeed(account: email, bytesPerSecond: 1_048_576)
      defer { try? app.setUploadSpeed(account: email, bytesPerSecond: 0) }
      let drive = try app.driveFolder(for: email)
      let runPath = "/Kumo tests/\(run.name)"
      _ = try await waitForUploadRow(app, account: email, path: runPath)
      let runURL = uploadDriveURL(drive, runPath)
      try await waitForVisiblePath(runURL)

      let name = "save-during-\(UUID().uuidString.prefix(8)).txt"
      let first = Data(repeating: 0x41, count: 64 * 1_048_576)
      let firstSource = try app.placeSource(first, name: name)
      defer { try? FileManager.default.removeItem(at: firstSource.deletingLastPathComponent()) }
      try app.placeItem(
        account: email, path: "\(runPath)/\(name)", source: firstSource, kind: "file")
      let url = runURL.appendingPathComponent(name)
      _ = try await waitForUploadedItem(app, url: url, uploaded: false, timeout: 60)
      try app.setUploadSpeed(account: email, bytesPerSecond: 1_048_576)
      _ = try await waitForUploadState(app, account: email, name: name, timeout: 60)
      let started = Date()

      let second = Data("the second save, made while the first was uploading".utf8)
      let secondSource = try app.placeSource(second, name: name)
      defer { try? FileManager.default.removeItem(at: secondSource.deletingLastPathComponent()) }
      var refused: String?
      do {
        try app.placeItem(
          account: email, path: "\(runPath)/\(name)", source: secondSource, kind: "file")
      } catch {
        refused = String(describing: error)
      }

      let observed: String
      if refused != nil {
        let row = try #require(try app.row(account: email, path: "\(runPath)/\(name)"))
        _ = try await waitForUploadedItem(
          app, url: url, identifier: row.identifier, uploaded: true, timeout: 300)
        observed = "the second save was refused while the call was open: \(refused ?? "")"
        #expect(row.size == Int64(first.count))
      } else {
        let row = try await waitForUploadRow(
          app, account: email, path: "\(runPath)/\(name)", timeout: 300
        ) { $0.size == Int64(second.count) }
        _ = try await waitForUploadedItem(
          app, url: url, identifier: row.identifier, uploaded: true, timeout: 300)
        observed = "the second save replaced the content after the first call ended"
      }
      let elapsed = Date().timeIntervalSince(started)
      let cli = try MegaCLI(service: LiveConfig.load().accountService)
      #expect(try cli.run(["list", runPath]).contains(name))
      print("UPLOAD-3: \(name) after \(String(format: "%.1f", elapsed))s: \(observed)")
    }
  }

  @Test(
    "UPLOAD-4: a slow upload that reports progress",
    .tags(.large),
    .enabled(if: LiveConfig.releaseGate),
    .scenario("UPLOAD-4")
  )
  func aSlowUploadThatReportsProgress() async throws {
    try await withLiveApp { app, email, run, _ in
      // 128 KB/s keeps each SDK progress tick well inside Kumo's 30-second
      // stall rule, so this measures fileproviderd's own patience.
      try app.setUploadSpeed(account: email, bytesPerSecond: 128 * 1024)
      defer { try? app.setUploadSpeed(account: email, bytesPerSecond: 0) }
      let drive = try app.driveFolder(for: email)
      let runPath = "/Kumo tests/\(run.name)"
      _ = try await waitForUploadRow(app, account: email, path: runPath)
      let runURL = uploadDriveURL(drive, runPath)
      try await waitForVisiblePath(runURL)

      let name = "slow-\(UUID().uuidString.prefix(8)).bin"
      let source = try app.placeLargeSource(named: name, megabytes: 256)
      defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
      let started = Date()
      try app.placeItem(
        account: email, path: "\(runPath)/\(name)", source: source, kind: "file")
      let url = runURL.appendingPathComponent(name)
      _ = try await waitForUploadedItem(app, url: url, uploaded: false, timeout: 60)
      try app.setUploadSpeed(account: email, bytesPerSecond: 128 * 1024)
      let row = try await waitForUploadRow(
        app, account: email, path: "\(runPath)/\(name)", timeout: 3600)
      let elapsed = Date().timeIntervalSince(started)
      _ = try await waitForUploadedItem(
        app, url: url, identifier: row.identifier, uploaded: true, timeout: 600)
      let cli = try MegaCLI(service: LiveConfig.load().accountService)
      #expect(try cli.run(["list", runPath]).contains(name))
      print(
        "UPLOAD-4: 256 MB at 131072 B/s finished in \(String(format: "%.1f", elapsed))s without an interruption"
      )
    }
  }

  @Test(
    "UPLOAD-18: quitting during an upload restarts Kumo and the SDK resumes it",
    .scenario("UPLOAD-18")
  )
  func quittingDuringAnUploadResumesIt() async throws {
    try await withLiveApp { app, email, run, _ in
      try app.setUploadSpeed(account: email, bytesPerSecond: 1_048_576)
      defer { try? app.setUploadSpeed(account: email, bytesPerSecond: 0) }
      let drive = try app.driveFolder(for: email)
      let runPath = "/Kumo tests/\(run.name)"
      _ = try await waitForUploadRow(app, account: email, path: runPath)
      let runURL = uploadDriveURL(drive, runPath)
      try await waitForVisiblePath(runURL)

      let name = "restarted-\(UUID().uuidString.prefix(8)).bin"
      let source = try app.placeLargeSource(named: name, megabytes: 128)
      defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
      try app.placeItem(
        account: email, path: "\(runPath)/\(name)", source: source, kind: "file")
      let url = runURL.appendingPathComponent(name)
      _ = try await waitForUploadedItem(app, url: url, uploaded: false, timeout: 60)
      // The WS upload engine can be created by the first transfer; apply the
      // cap again now that it exists.
      try app.setUploadSpeed(account: email, bytesPerSecond: 1_048_576)
      // Quit only after the SDK has bytes in its transfer cache; a quit at
      // zero leaves nothing to resume.
      let progressed = try await waitForUploadState(
        app, account: email, name: name, minimumTransferred: 1_048_576, timeout: 120)
      #expect(progressed.transferred > 0)
      let lastSeen = progressed.transferred

      let oldPID = app.runningPID()
      let quitAt = Date()
      try app.terminateForRestart(oldPID: oldPID)
      // The extension, not this runner, starts Kumo again.
      let newPID = try app.waitForRelaunch(after: oldPID, timeout: 15)
      #expect(newPID != oldPID)
      print(
        "UPLOAD-18: Kumo Dev restarted as pid \(newPID) \(String(format: "%.1f", Date().timeIntervalSince(quitAt)))s after quitting"
      )

      let resumed = try await waitForUploadState(
        app, account: email, name: name, minimumResumed: 1, timeout: 120)
      let resumedFrom = resumed.resumedFrom ?? 0
      print(
        "UPLOAD-18: last saw \(lastSeen) bytes before quitting; resumed at \(resumedFrom) of \(resumed.total) bytes"
      )
      #expect(resumedFrom > 0, "the SDK started the upload again from zero")
      // The SDK commits cached transfer bytes in chunks; allow one megabyte
      // that the last progress tick had not reached the cache yet.
      #expect(
        resumedFrom >= lastSeen - 1_048_576,
        "the SDK resumed at \(resumedFrom), behind the \(lastSeen) bytes already seen"
      )

      let row = try await waitForUploadRow(
        app, account: email, path: "\(runPath)/\(name)", timeout: 600)
      _ = try await waitForUploadedItem(
        app, url: url, identifier: row.identifier, uploaded: true, timeout: 600)
      let cli = try MegaCLI(service: LiveConfig.load().accountService)
      #expect(try cli.run(["list", runPath]).contains(name))
      print("UPLOAD-18: \(name) resumed and committed handle \(row.handle)")
    }
  }

}

extension UploadLiveTests {
  func uploadDriveURL(_ drive: URL, _ path: String) -> URL {
    var url = drive
    for component in path.split(separator: "/", omittingEmptySubsequences: true) {
      url.appendPathComponent(String(component))
    }
    return url
  }

  func waitForUploadState(
    _ app: LiveApp,
    account: String,
    name: String,
    minimumResumed: Int64 = 0,
    minimumTransferred: Int64 = 0,
    timeout: TimeInterval = 120
  ) async throws -> DebugUpload {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let state = try? app.uploadStates(account: account).first(where: { $0.name == name }),
        (state.resumedFrom ?? 0) >= minimumResumed,
        state.transferred >= minimumTransferred
      {
        return state
      }
      try await Task.sleep(for: .milliseconds(250))
    }
    throw LiveFailure.unexpected("no upload state for \(name) resuming at \(minimumResumed) bytes")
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

  /// The old Version as the runner's own client sees it. That client learns of
  /// the re-parenting from MEGA's feed a moment after Kumo's call completes, so
  /// the read waits for it instead of asserting on a possibly stale tree.
  func waitForEarlierVersion(
    _ mega: any MegaProtocol,
    handle: MegaHandle,
    under newHandle: String,
    timeout: TimeInterval = 30
  ) async throws -> MegaNode {
    let deadline = Date().addingTimeInterval(timeout)
    var node = try await mega.node(handle)
    while node.parent?.hex != newHandle, Date() < deadline {
      try await Task.sleep(for: .milliseconds(250))
      node = try await mega.node(handle)
    }
    return node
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

}
