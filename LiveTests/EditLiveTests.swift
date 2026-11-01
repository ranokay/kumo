import Foundation
import KumoLogic
import Testing

/// ADR-0005 and ADR-0012 through the real fileproviderd: renames, moves, the
/// Trash, Put Back and permanent deletes reach MEGA, and Finder follows the
/// completion the app returns (MOVE-1 … MOVE-3, UPLOAD-1, UPLOAD-2).
@Suite("Edits live", .serialized)
struct EditLiveTests {
  @Test(
    "MOVE-1: a rename and a move in Finder apply on MEGA",
    .scenario("MOVE-1")
  )
  func aRenameAndAMoveApply() async throws {
    try await withLiveApp { app, email, run, _ in
      let cli = try MegaCLI(service: LiveConfig.load().accountService)
      let drive = try app.driveFolder(for: email)
      let runPath = "/Kumo tests/\(run.name)"
      try await prepareRun(app, account: email, runPath: runPath)
      let row = try await placeFile(app, account: email, runPath: runPath, name: name("rename"))
      let url = try runURL(drive, runPath, row.name)

      let renamed = "\(row.name)-renamed.txt"
      try app.changeItem(
        account: email, operation: "rename", path: "\(runPath)/\(row.name)", destination: renamed)
      let renameRow = try await waitForRow(app, account: email, path: "\(runPath)/\(renamed)")
      #expect(renameRow.identifier == row.identifier, "the rename changed the identifier")
      #expect(renameRow.handle == row.handle, "the rename changed the handle")
      let listed = try cli.run(["list", runPath])
      #expect(listed.contains("name=\(renamed)"))
      #expect(listed.contains("handle=0x\(row.handle)"))
      #expect(!FileManager.default.fileExists(atPath: url.path), "the old name stayed on disk")
      let evaluated = try await waitForVisibleItem(
        app, url: try runURL(drive, runPath, renamed), name: renamed)
      #expect(evaluated.identifier == row.identifier)
      print("MOVE-1: renamed \(row.name) to \(renamed)")

      let folderName = "moved-to-\(UUID().uuidString.prefix(6))"
      try app.placeItem(
        account: email, path: "\(runPath)/\(folderName)", source: nil, kind: "folder")
      let folder = try await waitForRow(
        app, account: email, path: "\(runPath)/\(folderName)")
      try app.changeItem(
        account: email,
        operation: "move",
        path: "\(runPath)/\(renamed)",
        destination: "\(runPath)/\(folderName)/\(renamed)"
      )
      let moved = try await waitForRow(
        app, account: email, path: "\(runPath)/\(folderName)/\(renamed)")
      #expect(moved.identifier == row.identifier)
      #expect(moved.parent == folder.identifier)
      let inFolder = try cli.run(["list", "\(runPath)/\(folderName)"])
      #expect(inFolder.contains("name=\(renamed)"))
      #expect(inFolder.contains("handle=0x\(row.handle)"))
      _ = try await waitForVisibleItem(
        app, url: try runURL(drive, runPath, "\(folderName)/\(renamed)"), name: renamed)
      #expect(!FileManager.default.fileExists(atPath: try runURL(drive, runPath, renamed).path))
      print("MOVE-1: moved \(renamed) into \(folderName)")
    }
  }

  @Test(
    "UPLOAD-1: a completion that returns another name moves the file on disk",
    .scenario("UPLOAD-1")
  )
  func aCompletionWithAnotherNameMovesTheFile() async throws {
    try await withLiveApp { app, email, run, _ in
      let cli = try MegaCLI(service: LiveConfig.load().accountService)
      let drive = try app.driveFolder(for: email)
      let runPath = "/Kumo tests/\(run.name)"
      try await prepareRun(app, account: email, runPath: runPath)
      let row = try await placeFile(app, account: email, runPath: runPath, name: name("upload1"))

      let asked = "\(row.name)-asked.txt"
      let returned = "\(row.name)-returned.txt"
      try app.armEdit(account: email, path: "\(runPath)/\(row.name)", name: returned)
      try app.changeItem(
        account: email, operation: "rename", path: "\(runPath)/\(row.name)", destination: asked)

      let changed = try await waitForRow(
        app, account: email, path: "\(runPath)/\(returned)")
      #expect(changed.identifier == row.identifier)
      #expect(changed.name == returned)
      let listed = try cli.run(["list", runPath])
      #expect(listed.contains("name=\(returned)"), "MEGA does not hold the returned name")
      #expect(!listed.contains("name=\(asked)"), "MEGA holds the name the call asked for")
      let evaluated = try await waitForVisibleItem(
        app, url: try runURL(drive, runPath, returned), name: returned)
      #expect(evaluated.identifier == row.identifier)
      #expect(
        !FileManager.default.fileExists(
          atPath: try runURL(drive, runPath, asked).path),
        "Finder kept the name the call asked for instead of the returned one")
      print("UPLOAD-1: asked \(asked), returned \(returned), Finder followed the answer")
    }
  }

  @Test(
    "UPLOAD-2: a completion that returns a never-enumerated parent moves the file on disk",
    .scenario("UPLOAD-2")
  )
  func aCompletionWithAnUnenumeratedParentMovesTheFile() async throws {
    try await withLiveApp { app, email, run, _ in
      let cli = try MegaCLI(service: LiveConfig.load().accountService)
      let drive = try app.driveFolder(for: email)
      let runPath = "/Kumo tests/\(run.name)"
      try await prepareRun(app, account: email, runPath: runPath)
      let row = try await placeFile(app, account: email, runPath: runPath, name: name("upload2"))

      // Finder knows the folder it is asked to move into; the returned folder
      // is created behind it and no enumeration has ever seen it.
      let askedFolder = "asked-\(UUID().uuidString.prefix(6))"
      try app.placeItem(
        account: email, path: "\(runPath)/\(askedFolder)", source: nil, kind: "folder")
      _ = try await waitForRow(app, account: email, path: "\(runPath)/\(askedFolder)")

      let hidden = "hidden-\(UUID().uuidString.prefix(6))"
      _ = try cli.run(["mkdir", runPath, hidden])
      let target = "target-\(UUID().uuidString.prefix(6))"
      _ = try cli.run(["mkdir", "\(runPath)/\(hidden)", target])
      let targetPath = "\(runPath)/\(hidden)/\(target)"
      let targetRow = try await waitForRow(app, account: email, path: targetPath)

      try app.armEdit(account: email, path: "\(runPath)/\(row.name)", parentPath: targetPath)
      try app.changeItem(
        account: email,
        operation: "move",
        path: "\(runPath)/\(row.name)",
        destination: "\(runPath)/\(askedFolder)/\(row.name)"
      )

      let moved = try await waitForRow(
        app, account: email, path: "\(targetPath)/\(row.name)")
      #expect(moved.identifier == row.identifier)
      #expect(moved.parent == targetRow.identifier)
      let listed = try cli.run(["list", targetPath])
      #expect(listed.contains("name=\(row.name)"), "MEGA does not hold the returned parent")
      #expect(
        !FileManager.default.fileExists(
          atPath: try runURL(drive, runPath, "\(askedFolder)/\(row.name)").path),
        "Finder kept the file in the folder the call asked for")
      let onDisk = try await waitForVisibleItem(
        app, url: try runURL(drive, runPath, "\(hidden)/\(target)/\(row.name)"), name: row.name)
      #expect(onDisk.identifier == row.identifier)
      print("UPLOAD-2: the file followed the returned parent \(targetPath)")
    }
  }

  @Test(
    "MOVE-2: moving to the Trash reaches the Rubbish Bin, and Put Back restores the item",
    .scenario("MOVE-2")
  )
  func aMoveToTheTrashAndPutBack() async throws {
    try await withLiveApp { app, email, run, _ in
      let cli = try MegaCLI(service: LiveConfig.load().accountService)
      let drive = try app.driveFolder(for: email)
      let runPath = "/Kumo tests/\(run.name)"
      try await prepareRun(app, account: email, runPath: runPath)
      let row = try await placeFile(app, account: email, runPath: runPath, name: name("trash"))

      try app.changeItem(
        account: email, operation: "trash", path: "\(runPath)/\(row.name)")
      let trashed = try await waitForTrashRow(app, account: email, identifier: row.identifier)
      #expect(trashed.inTrash)
      #expect(trashed.parent == nil)
      #expect(trashed.identifier == row.identifier)
      let bin = try cli.run(["rubbish"])
      #expect(bin.contains("name=\(row.name)"), "MEGA's Rubbish Bin does not hold the item")
      #expect(bin.contains("handle=0x\(row.handle)"))
      #expect(!FileManager.default.fileExists(atPath: try runURL(drive, runPath, row.name).path))
      print("MOVE-2: \(row.name) reached the Rubbish Bin")

      try app.changeItem(
        account: email,
        operation: "restore",
        path: row.name,
        destination: "\(runPath)/\(row.name)"
      )
      let restored = try await waitForRow(app, account: email, path: "\(runPath)/\(row.name)")
      #expect(restored.inTrash == false)
      #expect(restored.identifier == row.identifier)
      #expect(restored.handle == row.handle)
      let listed = try cli.run(["list", runPath])
      #expect(listed.contains("name=\(row.name)"), "MEGA does not hold the restored item")
      let after = try cli.run(["rubbish"])
      #expect(!after.contains("name=\(row.name)"), "the Rubbish Bin still holds the item")
      _ = try await waitForVisibleItem(
        app, url: try runURL(drive, runPath, row.name), name: row.name)
      print("MOVE-2: Put Back restored \(row.name)")
    }
  }

  @Test(
    "MOVE-3: rm reaches the Rubbish Bin, and a delete from the Trash deletes for good",
    .scenario("MOVE-3")
  )
  func removingAndDeletingFromTheTrash() async throws {
    try await withLiveApp { app, email, run, mega in
      let cli = try MegaCLI(service: LiveConfig.load().accountService)
      let drive = try app.driveFolder(for: email)
      let runPath = "/Kumo tests/\(run.name)"
      try await prepareRun(app, account: email, runPath: runPath)
      let row = try await placeFile(app, account: email, runPath: runPath, name: name("rm"))

      // Delete Immediately and `rm` both arrive as deleteItem; outside the
      // Trash that moves the item to the Rubbish Bin.
      try app.changeItem(account: email, operation: "remove", path: "\(runPath)/\(row.name)")
      let trashed = try await waitForTrashRow(app, account: email, identifier: row.identifier)
      #expect(trashed.inTrash)
      let bin = try cli.run(["rubbish"])
      #expect(bin.contains("name=\(row.name)"), "deleteItem deleted it instead of trashing it")
      #expect(!FileManager.default.fileExists(atPath: try runURL(drive, runPath, row.name).path))
      print("MOVE-3: rm moved \(row.name) to the Rubbish Bin")

      try app.changeItem(account: email, operation: "trashRemove", path: row.name)
      let gone = try await waitForMissingRow(
        app, account: email, identifier: row.identifier)
      #expect(gone)
      let after = try cli.run(["rubbish"])
      #expect(!after.contains("name=\(row.name)"), "the Rubbish Bin still holds the item")
      let handle = try #require(MegaHandle(hex: row.handle))
      await #expect(throws: MegaError.nodeNotFound(handle)) {
        _ = try await mega.node(handle)
      }
      print("MOVE-3: deleting from the Trash deleted \(row.name) for good")
    }
  }
}
