import Foundation
import KumoLogic
import Testing

/// CONF-7 and CONF-8 through the real fileproviderd: an edit against a
/// permanent deletion survives in both directions, and a recursive `rm` only
/// moves the folder to the Rubbish Bin (ADR-0005).
@Suite("Deletion conflicts live", .serialized)
struct DeletionLiveTests {
  @Test(
    "CONF-7: an edit against a folder MEGA deleted forever comes back at its path with the folder re-created",
    .scenario("CONF-7")
  )
  func anEditAgainstAPermanentDeletion() async throws {
    try await withLiveApp { app, email, run, mega in
      let cli = try MegaCLI(service: LiveConfig.load().accountService)
      let drive = try app.driveFolder(for: email)
      let runPath = "/Kumo tests/\(run.name)"
      try await app.prepareRun(account: email, runPath: runPath)
      let folderName = "deleted-\(UUID().uuidString.prefix(6))"
      let folderPath = "\(runPath)/\(folderName)"
      try app.placeItem(
        account: email, path: folderPath, source: nil, kind: "folder")
      let folder = try await app.waitForRow(account: email, path: folderPath)
      let row = try await app.placeFile(
        account: email, runPath: folderPath, name: name("conf7"))

      // The Mac's edit is held before its copy, so the deletion that follows
      // arrives while the file still has unsynced content.
      let edited = Data("the Mac's edit \(UUID().uuidString)".utf8)
      let folderURL = try driveURL(drive, folderPath)
      let fileURL = folderURL.appendingPathComponent(row.name)
      try await waitForVisiblePath(fileURL)
      let source = try app.placeSource(edited, name: row.name)
      try app.armStopPoint(account: email, point: "upload-commit")
      try app.placeItem(
        account: email, path: "\(folderPath)/\(row.name)", source: source, kind: "file")
      try app.waitForStopPoint(account: email, point: "upload-commit")

      // MEGA deletes the folder and the file for good.
      try cli.run(["remove", folderPath])
      let gone = try await app.waitForMissingRow(account: email, identifier: row.identifier)
      #expect(gone, "the store never applied MEGA's permanent deletion")
      try app.releaseStopPoint(account: email, point: "upload-commit")

      // The system re-creates the edited file, and Kumo re-creates the folder
      // from its tombstone. Both keep the identifiers Finder knew.
      let reuploaded = try await app.waitForRow(
        account: email, path: "\(folderPath)/\(row.name)", timeout: 300)
      let recreated = try await app.waitForRow(
        account: email, path: folderPath, timeout: 300)
      #expect(reuploaded.identifier == row.identifier, "the re-upload changed the identifier")
      #expect(reuploaded.parent == recreated.identifier, "the file is not in the folder")
      #expect(recreated.kind == "folder")
      _ = folder

      // MEGA holds the Mac's bytes at the original path, and the file is a
      // fresh upload, not a Version of the deleted node.
      let listed = try cli.run(["list", folderPath])
      #expect(listed.contains("name=\(row.name)"), "MEGA has no file at the original path")
      let download = FileManager.default.temporaryDirectory
        .appendingPathComponent("conf7-\(UUID().uuidString)")
      defer { try? FileManager.default.removeItem(at: download) }
      _ = try cli.run(["download", "\(folderPath)/\(row.name)", download.path])
      #expect(try Data(contentsOf: download) == edited, "MEGA lost the Mac's bytes")
      let versions = try cli.run(["versions", "\(folderPath)/\(row.name)"])
      #expect(!versions.contains("0x\(row.handle)"), "the re-upload became a Version")
      let reuploadedHandle = try #require(MegaHandle(hex: reuploaded.handle))
      let node = try await mega.node(reuploadedHandle)
      #expect(node.name == row.name)
      print(
        "CONF-7: \(row.name) came back as \(reuploaded.identifier) with \(reuploaded.handle); folder \(recreated.identifier)"
      )
    }
  }

  @Test(
    "CONF-7: a permanent delete of a file with a newer Version is refused and keeps the bytes",
    .scenario("CONF-7")
  )
  func aStalePermanentDeleteIsRejected() async throws {
    try await withLiveApp { app, email, run, mega in
      let cli = try MegaCLI(service: LiveConfig.load().accountService)
      let runPath = "/Kumo tests/\(run.name)"
      try await app.prepareRun(account: email, runPath: runPath)
      let drive = try app.driveFolder(for: email)
      let row = try await app.placeFile(
        account: email, runPath: runPath, name: name("conf7delete"))

      try app.changeItem(
        account: email, operation: "trash", path: "\(runPath)/\(row.name)")
      let trashed = try await app.waitForTrashRow(
        account: email, identifier: row.identifier)

      // The second writer moves the content version on while Finder still
      // holds the version it deleted. The working-set signal stays held, so
      // Finder's snapshot keeps the stale version.
      try app.holdWorkingSetSignal(account: email)
      let source = try app.placeSource(
        Data("the other writer's edit \(UUID().uuidString)".utf8), name: row.name)
      _ = try cli.run(["version", row.name, source.path, "--rubbish", "--handle", trashed.handle])
      let foreign = try await app.waitForRow(
        account: email, identifier: row.identifier, timeout: 120,
        where: { $0.handle != trashed.handle })

      // `removeItem` returns before fileproviderd's answer, so the refusal is
      // observed on the store: an accepted delete would remove the row at
      // once, and the system retries three times inside the first ten seconds.
      try app.changeItem(
        account: email, operation: "trashRemove", path: row.name)
      try await Task.sleep(for: .seconds(10))
      let after = try app.readRow(account: email, identifier: row.identifier)
      #expect(after.inTrash, "the refused delete took the item out of the Trash")
      #expect(after.handle == foreign.handle, "the refused delete changed the row")

      try app.releaseWorkingSetSignal(account: email)
      // Kumo kept the bytes: MEGA still holds the file's new Version.
      let keptHandle = try #require(MegaHandle(hex: foreign.handle))
      #expect(try await mega.node(keptHandle).name == row.name)

      // The rejection carries the row, so the system puts the item back on
      // disk as a Placeholder from its latest metadata (ADR-0005, CONF-7).
      let trashURL = drive.appendingPathComponent(".Trash", isDirectory: true)
        .appendingPathComponent(row.name)
      let restored = try await waitForPlaceholder(
        app, url: trashURL, identifier: row.identifier)
      #expect(restored.isDownloaded == false, "the item came back downloaded, not as a Placeholder")
      print("CONF-7: \(row.name) came back as a Placeholder at \(trashURL.path)")

      // The restored item carries the new Version, so deleting it from the
      // Trash goes through and the Drive settles.
      try app.changeItem(account: email, operation: "trashRemove", path: row.name)
      let cleared = try await app.waitForMissingRow(
        account: email, identifier: row.identifier, timeout: 120)
      #expect(cleared, "the store kept the item after its second delete")
      let elapsed = try app.waitUntilStable(account: email, timeout: 120)
      print("CONF-7: the Drive answered waitForStabilization in \(elapsed)s after the run")
    }
  }

  @Test(
    "CONF-8: a recursive rm of a folder holding a file the Mac never saw only moves them to the Rubbish Bin",
    .scenario("CONF-8")
  )
  func aRecursiveRemoveOnlyMovesTheFolder() async throws {
    try await withLiveApp { app, email, run, mega in
      let cli = try MegaCLI(service: LiveConfig.load().accountService)
      let runPath = "/Kumo tests/\(run.name)"
      try await app.prepareRun(account: email, runPath: runPath)
      let folderName = "removed-\(UUID().uuidString.prefix(6))"
      let folderPath = "\(runPath)/\(folderName)"
      try app.placeItem(
        account: email, path: folderPath, source: nil, kind: "folder")
      let folder = try await app.waitForRow(account: email, path: folderPath)

      // A second writer puts a file inside, and the Mac never enumerates it.
      let hiddenName = "unseen-\(UUID().uuidString.prefix(6)).txt"
      let source = FileManager.default.temporaryDirectory
        .appendingPathComponent(hiddenName)
      try Data("the other writer's file \(UUID().uuidString)".utf8).write(to: source)
      defer { try? FileManager.default.removeItem(at: source) }
      _ = try cli.run(["add", folderPath, source.path])
      let hidden = try await app.waitForRow(
        account: email, path: "\(folderPath)/\(hiddenName)", timeout: 120)

      try app.changeItem(account: email, operation: "remove", path: folderPath)

      let trashed = try await app.waitForTrashRow(
        account: email, identifier: folder.identifier)
      #expect(trashed.inTrash)
      let bin = try cli.run(["rubbish"])
      #expect(bin.contains("name=\(folder.name)"), "the folder did not reach the Rubbish Bin")
      // Nothing was deleted for good: both nodes still answer under the trash.
      let hiddenHandle = try #require(MegaHandle(hex: hidden.handle))
      let childNode = try await mega.node(hiddenHandle)
      let trashedHandle = try #require(MegaHandle(hex: trashed.handle))
      #expect(childNode.parent == trashedHandle)
      let hiddenRow = try app.readRow(account: email, identifier: hidden.identifier)
      #expect(hiddenRow.parent == folder.identifier, "the unseen file's row was removed")
      print(
        "CONF-8: \(folder.name) and \(hidden.name) are in the Rubbish Bin, nothing deleted for good"
      )

      // Delete the folder from the Trash so the run leaves nothing behind and
      // fileproviderd has no job to settle for the next scenario.
      try app.changeItem(account: email, operation: "trashRemove", path: folder.name)
      _ = try? await app.waitForMissingRow(
        account: email, identifier: folder.identifier, timeout: 60)
    }
  }
}

/// Waits for the system to put a refused delete's item back on disk, which it
/// does from the item the rejection carries (ADR-0005, CONF-7).
func waitForPlaceholder(
  _ app: LiveApp,
  url: URL,
  identifier: String,
  timeout: TimeInterval = 90
) async throws -> EvaluatedItem {
  let deadline = Date().addingTimeInterval(timeout)
  var last = "never appeared"
  while Date() < deadline {
    do {
      let item = try app.evaluate(path: url)
      if item.identifier == identifier {
        return item
      }
      last = "identifier \(String(describing: item.identifier))"
    } catch {
      last = "\(error)"
    }
    try await Task.sleep(for: .seconds(1))
  }
  throw LiveFailure.unexpected("\(url.path) never came back; last answer: \(last)")
}
