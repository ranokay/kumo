import Foundation
import KumoLogic
import Testing

/// CONF-12 through the real fileproviderd: an Account's item store is lost while
/// items are on disk, and the rebuild keeps every downloaded and edited file
/// (ADR-0003, ADR-0005).
@Suite("Store rebuild live", .serialized)
struct ReimportLiveTests {
  @Test(
    "CONF-12: a stale file is replaced by the cloud version and an edited one becomes a Conflicted copy",
    .scenario("CONF-12")
  )
  // The scenario reads in order: seed, hold, edit, lose the store, assert.
  // swiftlint:disable:next function_body_length
  func aRebuiltStoreKeepsWhatIsOnDisk() async throws {
    try await withLiveApp { app, email, run, mega in
      let cli = try MegaCLI(service: LiveConfig.load().accountService)
      let drive = try app.driveFolder(for: email)
      let runPath = "/Kumo tests/\(run.name)"
      let runFolderURL = try driveURL(drive, runPath)
      try await app.prepareRun(account: email, runPath: runPath)

      // One store is rebuilt for the whole scenario, so it is lost while all
      // three states are on disk: an unchanged file, a stale one and an edit.
      let keptName = name("kept")
      let keptBytes = Data("the kept cloud version \(UUID())\n".utf8)
      let kept = try await placeDownloaded(
        app, email: email, runPath: runPath, name: keptName, bytes: keptBytes)
      let keptURL = try runURL(drive, runPath, keptName)
      let keptBefore = try app.evaluate(path: keptURL)
      #expect(keptBefore.isDownloaded == true, "the kept file is not on disk")

      // MEGA moves on while Finder keeps the old bytes: no signal reaches
      // fileproviderd, so it never fetches the new Version on its own.
      let staleName = name("stale")
      let staleBytes = Data("the first Version \(UUID())\n".utf8)
      let stale = try await placeDownloaded(
        app, email: email, runPath: runPath, name: staleName, bytes: staleBytes)
      let staleURL = try runURL(drive, runPath, staleName)
      let staleVersion = try app.evaluate(path: staleURL).contentVersion
      try app.holdWorkingSetSignal(account: email)
      let newerBytes = Data("the second Version \(UUID())\n".utf8)
      let newerFile = try temporaryBytes(newerBytes, named: staleName)
      defer { try? FileManager.default.removeItem(at: newerFile.deletingLastPathComponent()) }
      let newer = try await mega.uploadFile(at: newerFile, named: staleName, in: run.handle)
      _ = try await app.waitForRow(account: email, path: "\(runPath)/\(staleName)") {
        $0.handle == newer.handle.hex
      }
      #expect(
        try app.evaluate(path: staleURL).contentVersion == staleVersion,
        "Finder fetched the new Version before the rebuild")

      // The Mac edits a downloaded file while the Account is offline, so the
      // edit is on disk and the system holds it: MEGA never saw it.
      let editedName = name("edited")
      let cloudBytes = Data("the cloud bytes \(UUID())\n".utf8)
      let edited = try await placeDownloaded(
        app, email: email, runPath: runPath, name: editedName, bytes: cloudBytes)
      let editedURL = try runURL(drive, runPath, editedName)
      let editBytes = Data("the Mac's edit \(UUID())\n".utf8)
      try app.setOffline(account: email, offline: true)
      defer { try? app.setOffline(account: email, offline: false) }
      let editSource = try app.placeSource(editBytes, name: editedName)
      defer { try? FileManager.default.removeItem(at: editSource.deletingLastPathComponent()) }
      // The coordinated write lands even when its sync fails retryably, which is
      // the state a user's edit leaves while Kumo cannot reach MEGA.
      try? app.placeItem(
        account: email, path: "\(runPath)/\(editedName)", source: editSource, kind: "file")
      #expect(
        try await app.waitForBytes(editedURL, editBytes),
        "the offline edit never reached the file on disk")

      // The store is lost. Every item on disk is re-offered with the rebuilt
      // identifiers, and the Account comes back online.
      let report = try app.deleteItemStore(account: email)
      #expect(report.itemCount > 0)
      try app.setOffline(account: email, offline: false)
      try app.releaseWorkingSetSignal(account: email)
      // The system imports on-disk items as they are accessed, and a
      // coordination request on a folder makes it process that folder and its
      // direct children (`NSFileProviderReplicatedExtension.h:895-916`).
      try app.readDriveFolder(runFolderURL)

      // A call the system still holds from before the rebuild must fail
      // retryably: `noSuchItem` would make it drop the file on disk, edits
      // included. The runner asks the app over the extension socket, as the
      // extension would forward the call (CONF-12).
      let domainIdentifier = try #require(
        app.driveStates().first { $0.displayName == email }?.identifier)
      let oldModify = try app.sendExtensionRequest(
        .modify(
          id: UUID(), domain: domainIdentifier, item: kept.identifier, parent: nil,
          name: keptName))
      let oldDelete = try app.sendExtensionRequest(
        .delete(
          id: UUID(), domain: domainIdentifier, item: kept.identifier, recursive: false,
          version: nil))
      #expect(
        app.uploadFailureCode(oldModify) == .serverUnreachable,
        "an old identifier answered \(oldModify)")
      #expect(
        app.uploadFailureCode(oldDelete) == .serverUnreachable,
        "an old identifier answered \(oldDelete)")
      print("CONF-12: a call from the old store was refused retryably")

      // An unchanged downloaded file keeps its row, its version and its bytes.
      let keptRow = try await app.waitForRow(account: email, path: "\(runPath)/\(keptName)")
      #expect(keptRow.identifier != kept.identifier, "the rebuild kept the identifier")
      let keptAfter = try await app.waitForMaterialization(url: keptURL, downloaded: true)
      #expect(keptAfter.identifier == keptRow.identifier, "Finder did not adopt the rebuilt row")
      #expect(
        keptAfter.contentVersion == keptBefore.contentVersion,
        "the unchanged file was fetched again")
      #expect(try Data(contentsOf: keptURL) == keptBytes, "the unchanged file's bytes changed")
      print(
        "CONF-12: kept \(keptName) as \(kept.identifier) -> \(keptRow.identifier), still downloaded"
      )

      // A stale file is replaced by the cloud version.
      _ = try await app.waitForFile(staleURL) { try Data(contentsOf: $0) == newerBytes }
      let staleRow = try await app.waitForRow(account: email, path: "\(runPath)/\(staleName)")
      #expect(staleRow.handle == newer.handle.hex, "the row kept the older Version")
      #expect(staleRow.identifier != stale.identifier, "the rebuild kept the identifier")
      let staleEvaluated = try await app.waitForMaterialization(url: staleURL, downloaded: true)
      #expect(
        staleEvaluated.contentVersion == newer.handle.hex,
        "the file kept the older content version")
      print(
        "CONF-12: stale \(staleName) became Version \(newer.handle.hex) at \(staleRow.identifier)")

      // The Mac's bytes keep their own item, renamed into a Conflicted copy, and
      // the cloud version comes back under the item's name (ADR-0005).
      let copyNode = try await app.waitForNode(
        in: run.handle, mega: mega,
        where: { $0.name.contains("(Conflicted copy ") && $0.name.hasSuffix(".txt") })
      let copyName = copyNode.name
      let copyRow = try await app.waitForRow(account: email, path: "\(runPath)/\(copyName)")
      #expect(copyRow.identifier != edited.identifier, "the rebuild kept the identifier")
      let copyURL = try runURL(drive, runPath, copyName)
      let copyItem = try await app.waitForMaterialization(url: copyURL, downloaded: true)
      #expect(copyItem.identifier == copyRow.identifier)
      #expect(try Data(contentsOf: copyURL) == editBytes, "the copy lost the Mac's bytes")
      // The cloud version comes back under the item's name as a Placeholder of
      // its own: a new item, not the copy's bytes.
      let cloudRow = try await app.waitForRow(account: email, path: "\(runPath)/\(editedName)")
      #expect(
        cloudRow.identifier != copyRow.identifier, "the cloud version kept the copy's identifier")
      let cloudItem = try await app.waitForEvaluated(
        url: editedURL, identifier: cloudRow.identifier)
      #expect(
        cloudItem.filename == editedName, "the cloud version is named \(cloudItem.filename ?? "?")")
      #expect(cloudItem.contentVersion == cloudRow.handle)
      let listed = try cli.run(["list", runPath])
      #expect(listed.contains("name=\(copyName)"), "MEGA has no Conflicted copy")
      #expect(listed.contains("name=\(editedName)"), "MEGA lost the cloud version")
      print("CONF-12: edited \(editedName) became \(copyName) and kept the Mac's bytes")
    }
  }
}

extension ReimportLiveTests {
  /// Places a file through the app and waits until it is downloaded on disk.
  func placeDownloaded(
    _ app: LiveApp,
    email: String,
    runPath: String,
    name: String,
    bytes: Data
  ) async throws -> DebugRow {
    let source = try app.placeSource(bytes, name: name)
    defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
    try app.placeItem(account: email, path: "\(runPath)/\(name)", source: source, kind: "file")
    let row = try await app.waitForRow(account: email, path: "\(runPath)/\(name)")
    let drive = try app.driveFolder(for: email)
    _ = try await app.waitForMaterialization(
      url: try runURL(drive, runPath, name), downloaded: true)
    return row
  }

  func temporaryBytes(_ contents: Data, named name: String) throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-live-reimport-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent(name)
    try contents.write(to: url)
    return url
  }
}
