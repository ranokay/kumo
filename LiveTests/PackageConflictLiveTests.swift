import Foundation
import KumoLogic
import Testing

/// CONF-9: a conflict inside a package copies the whole package. The Mac's
/// package keeps its identifiers and takes the Conflicted-copy name, the cloud
/// package comes back under the original name with new identifiers, and both
/// trees hold their own bytes (ADR-0005).
@Suite("Package conflict live", .serialized)
struct PackageConflictLiveTests {
  @Test(
    "CONF-9: a conflict inside an .rtfd package leaves the Mac's package whole and the cloud package beside it",
    .scenario("CONF-9")
  )
  func aConflictInsideAPackage() async throws {
    try await withLiveApp { app, email, run, mega in
      let wasVersioning = try await mega.fileVersioning()
      if !wasVersioning { try await mega.setFileVersioning(true) }
      do {
        try await conflictInsideAPackage(
          app, email: email, run: run, mega: mega, wasVersioning: wasVersioning)
      } catch {
        if !wasVersioning { try? await mega.setFileVersioning(wasVersioning) }
        throw error
      }
    }
  }

  private func conflictInsideAPackage(
    _ app: LiveApp,
    email: String,
    run: MegaNode,
    mega: any MegaProtocol,
    wasVersioning: Bool
  ) async throws {
    let cli = try MegaCLI(service: LiveConfig.load().accountService)
    let runPath = "/Kumo tests/\(run.name)"
    let runURL = try driveURL(try app.driveFolder(for: email), runPath)
    _ = try await app.waitForRow(account: email, path: runPath)
    try await waitForVisiblePath(runURL)

    let seeded = try await seed(
      app, email: email, run: run, runPath: runPath, runURL: runURL, mega: mega)
    // The write below waits for the document to materialize, so read the
    // package first: a slow download must not look like a failed save.
    let packageURL = runURL.appendingPathComponent(seeded.name)
    #expect(try await readText(packageURL.appendingPathComponent("TXT.rtf")) == seeded.text)
    #expect(
      try await readText(packageURL.appendingPathComponent("Attachments/form.txt"))
        == seeded.formText)
    let conflict = try await holdConflict(app, email: email, seeded: seeded, mega: mega)

    // The Mac's package is renamed whole into the Conflicted copy, keeping its
    // identifier; the cloud package comes back under the original name with
    // new identifiers.
    let copyRow = try await waitForRow(app, email: email, identifier: seeded.packageRow) {
      $0.name.contains("(Conflicted copy ")
    }
    let cloudRow = try await app.waitForRow(
      account: email, path: seeded.path, timeout: 180)
    #expect(
      cloudRow.identifier != seeded.packageRow, "the cloud package kept the copy's identifier")
    #expect(cloudRow.name == seeded.name)
    let copyText = try await waitForRow(app, email: email, identifier: seeded.textRow) {
      $0.handle != seeded.textNode.handle.hex
    }
    let copyForm = try await waitForRow(app, email: email, identifier: seeded.formRow) {
      $0.handle != seeded.formNode.handle.hex
    }
    #expect(copyForm.identifier == seeded.formRow, "the attachment lost its identifier")
    let cloudText = try await app.waitForRow(
      account: email, path: "\(seeded.path)/TXT.rtf", timeout: 180)
    #expect(cloudText.identifier != seeded.textRow, "the cloud file kept the copy's identifier")
    #expect(cloudText.handle == conflict.cloud.handle.hex, "the cloud file lost MEGA's Version")

    // Both trees hold their own bytes through the Drive's Finder folder.
    let copyURL = runURL.appendingPathComponent(copyRow.name)
    let cloudURL = packageURL
    try await waitForVisiblePath(copyURL)
    try await waitForVisiblePath(cloudURL)
    let copyBytes = try await readText(copyURL.appendingPathComponent("TXT.rtf"))
    let cloudBytes = try await readText(cloudURL.appendingPathComponent("TXT.rtf"))
    #expect(copyBytes == conflict.macText, "the Mac's package holds \(copyBytes ?? "nothing")")
    #expect(cloudBytes == conflict.megaText, "the cloud package holds \(cloudBytes ?? "nothing")")
    let copyFormBytes = try await readText(
      copyURL.appendingPathComponent("Attachments/form.txt"))
    let cloudFormBytes = try await readText(
      cloudURL.appendingPathComponent("Attachments/form.txt"))
    #expect(copyFormBytes == seeded.formText, "the copy lost the unchanged attachment")
    #expect(cloudFormBytes == seeded.formText, "the cloud package lost it too")

    // MEGA holds both packages, and the Mac's copy has no Version history.
    let listed = try cli.run(["list", runPath])
    #expect(listed.contains(seeded.name), "MEGA does not list the cloud package")
    #expect(listed.contains(copyRow.name), "MEGA does not list the copy")
    let versions = try cli.run(["versions", "\(runPath)/\(copyRow.name)/TXT.rtf"])
    #expect(versions.contains("0x\(copyText.handle)"), "MEGA does not hold the Mac's edit")
    #expect(!versions.contains("0x\(conflict.cloud.handle.hex)"), "the copy holds MEGA's Version")
    let cloudVersions = try cli.run(["versions", "\(seeded.path)/TXT.rtf"])
    #expect(cloudVersions.contains("0x\(conflict.cloud.handle.hex)"), "the cloud Version is gone")
    print(
      "CONF-9: \(seeded.name) kept \(seeded.packageRow) as \(copyRow.name); cloud \(seeded.name) got \(cloudRow.identifier); copy text \(copyText.handle), cloud text \(cloudText.handle)"
    )
    print("CONF-9: MEGA list:\n\(listed)")
    if !wasVersioning { try? await mega.setFileVersioning(wasVersioning) }
  }
}

extension PackageConflictLiveTests {
  /// The package the test conflicts inside, and the rows the Mac sees.
  struct Seeded {
    let name: String
    let path: String
    let package: MegaNode
    let text: String
    let textNode: MegaNode
    let formNode: MegaNode
    let packageRow: String
    let textRow: String
    let formRow: String
    let formText: String
  }

  struct Conflict {
    let cloud: MegaNode
    let macText: String
    let megaText: String
  }

  /// Seeds the package on MEGA, so the Mac sees the cloud's version: TextEdit's
  /// document file and an unchanged attachment below the folder.
  func seed(
    _ app: LiveApp,
    email: String,
    run: MegaNode,
    runPath: String,
    runURL: URL,
    mega: any MegaProtocol
  ) async throws -> Seeded {
    let name = "notes-\(UUID().uuidString.prefix(8)).rtfd"
    let path = "\(runPath)/\(name)"
    let package = try await mega.createFolder(named: name, in: run.handle)
    let attachments = try await mega.createFolder(named: "Attachments", in: package.handle)
    let text = rtf("the first text \(UUID().uuidString)")
    let formText = "the first form \(UUID().uuidString)"
    let textNode = try await uploadText(
      mega, name: "TXT.rtf", in: package.handle, text: text)
    let formNode = try await uploadText(
      mega, name: "form.txt", in: attachments.handle, text: formText)
    let packageRow = try await app.waitForRow(account: email, path: path)
    let textRow = try await app.waitForRow(account: email, path: "\(path)/TXT.rtf")
    let formRow = try await app.waitForRow(
      account: email, path: "\(path)/Attachments/form.txt")
    #expect(formRow.handle == formNode.handle.hex)
    // The package is a working-set item; the system materializes it when the
    // Drive's Finder folder is read, as Finder does.
    _ = try? FileManager.default.contentsOfDirectory(atPath: runURL.path)
    try await waitForVisiblePath(runURL.appendingPathComponent(name), timeout: 180)
    return Seeded(
      name: name, path: path, package: package, text: text, textNode: textNode,
      formNode: formNode,
      packageRow: packageRow.identifier, textRow: textRow.identifier,
      formRow: formRow.identifier, formText: formText)
  }

  /// Holds the Mac's save at upload-commit and lands MEGA's version while it is
  /// held, so the conflict is the one a slower MEGA produces.
  func holdConflict(
    _ app: LiveApp,
    email: String,
    seeded: Seeded,
    mega: any MegaProtocol
  ) async throws -> Conflict {
    try app.armStopPoint(account: email, point: "upload-commit")
    let macText = rtf("the Mac's text \(UUID().uuidString)")
    let source = try app.placeSource(Data(macText.utf8), name: "TXT.rtf")
    defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
    try app.placeItem(
      account: email, path: "\(seeded.path)/TXT.rtf", source: source, kind: "file")
    try app.waitForStopPoint(account: email, point: "upload-commit")
    let megaText = rtf("MEGA's text \(UUID().uuidString)")
    let cloud = try await uploadText(
      mega, name: "TXT.rtf", in: seeded.package.handle, text: megaText)
    _ = try await waitForRow(app, email: email, identifier: seeded.textRow) {
      $0.handle == cloud.handle.hex
    }
    try app.releaseStopPoint(account: email, point: "upload-commit")
    return Conflict(cloud: cloud, macText: macText, megaText: megaText)
  }

  /// A TextEdit document's bytes: plain text wrapped in RTF, so the package
  /// opens in the app as a real .rtfd document.
  func rtf(_ text: String) -> String {
    "{\\rtf1\\ansi\\deff0{\\fonttbl{\\f0 Helvetica;}}\\f0\\fs24 \(text)}"
  }

  func uploadText(
    _ mega: any MegaProtocol,
    name: String,
    in folder: MegaHandle,
    text: String
  ) async throws -> MegaNode {
    let url = try temporaryText(name, text)
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    return try await mega.uploadFile(at: url, named: name, in: folder)
  }

  func temporaryText(_ name: String, _ text: String) throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-package-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent(name)
    try Data(text.utf8).write(to: url)
    return url
  }

  /// Reads a file through the Drive's Finder folder, waiting while the system
  /// downloads it.
  func readText(_ url: URL, timeout: TimeInterval = 180) async throws -> String? {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let data = try? Data(contentsOf: url),
        let text = String(data: data, encoding: .utf8)
      {
        return text
      }
      try await Task.sleep(for: .milliseconds(200))
    }
    return nil
  }

  func waitForRow(
    _ app: LiveApp,
    email: String,
    identifier: String,
    timeout: TimeInterval = 180,
    where predicate: (DebugRow) -> Bool
  ) async throws -> DebugRow {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let row = try? app.readRow(account: email, identifier: identifier), predicate(row) {
        return row
      }
      try await Task.sleep(for: .milliseconds(200))
    }
    throw LiveFailure.unexpected("the row for \(identifier) never matched")
  }
}
