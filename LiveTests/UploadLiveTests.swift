import Foundation
import KumoLogic
import Testing

/// The upload scenarios only fileproviderd and MEGA decide: a file and a folder
/// made in the Drive reach MEGA, a saved edit becomes a new Version that keeps
/// the item's identifier, and Finder shows the upload until the call ends
/// (ADR-0012).
@Suite("Uploads live", .serialized)
struct UploadLiveTests {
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

}

extension UploadLiveTests {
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
    while Date() < deadline {
      if let item = try? app.evaluate(path: url),
        identifier == nil || item.identifier == identifier,
        uploaded == nil || item.isUploaded == uploaded
      {
        return item
      }
      try await Task.sleep(for: .milliseconds(250))
    }
    throw LiveFailure.unexpected(
      "Finder never showed \(url.path) as uploaded=\(String(describing: uploaded))")
  }

}
