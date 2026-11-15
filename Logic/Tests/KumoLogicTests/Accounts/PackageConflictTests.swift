import Foundation
import KumoMegaFake
import Testing

@testable import KumoLogic

/// CONF-9: a conflict inside a package copies the whole package, so the
/// document stays intact (ADR-0005). A package is the outermost ancestor folder
/// whose extension conforms to `com.apple.package`.
@Suite("Package conflicts")
struct PackageConflictTests {
  @Test(
    "CONF-9: a conflict inside a package renames the Mac's package whole into the Conflicted copy"
  )
  func thePackageIsRenamedWhole() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let client = try await uploadSecondClient(harness)
    let seeded = try await seedPackage(context, client)
    let cloud = try await uploadVersion(
      client, name: "TXT.rtf", in: seeded.package.handle, contents: "MEGA's text")
    try await waitForHandle(context.reader, seeded.textRow.identifier, cloud.handle)

    let copy = try await save(
      harness, item: seeded.textRow, name: "TXT.rtf", contents: "the Mac's text",
      base: seeded.text.handle)

    // The package keeps its identifier and takes the copy's name; every item
    // inside keeps its identifier and parent, and takes its new node.
    let stamp = ConflictedCopyName.timestamp(harness.clock.now, timeZone: .current)
    let copyName = ConflictedCopyName.name(original: "Notes.rtfd", stamp: stamp)
    let packageRow = try #require(try context.reader.item(seeded.packageRow.identifier))
    #expect(packageRow.name == copyName, "the package is named \(packageRow.name)")
    #expect(packageRow.conflictedCopy, "the package did not take the copy's mark")
    #expect(packageRow.handle != seeded.package.handle, "the package kept the cloud tree")
    let textRow = try #require(try context.reader.item(seeded.textRow.identifier))
    #expect(textRow.name == "TXT.rtf")
    #expect(textRow.parent == seeded.packageRow.identifier)
    #expect(textRow.handle == copy.handle, "the edited file did not take its new node")
    let noteRow = try #require(try context.reader.item(seeded.noteRow.identifier))
    #expect(noteRow.parent == seeded.noteRow.parent, "the attachment left its folder")
    #expect(noteRow.name == "note.txt")

    // The Mac's copy is a new tree beside the cloud one, with the Mac's bytes
    // for the edited file and the unchanged files copied along.
    let packageNode = try await client.node(packageRow.handle)
    #expect(packageNode.kind == .folder)
    #expect(packageNode.name == copyName)
    #expect(packageNode.parent == context.documents.handle)
    #expect(try await packageContents(textRow.handle, client) == "the Mac's text")
    #expect(try await packageContents(noteRow.handle, client) == "the first note")
    let formRow = try #require(try context.reader.item(seeded.formRow.identifier))
    #expect(try await packageContents(formRow.handle, client) == "the first form")

    // The cloud package waits for the copy's rename, then comes back under the
    // original name with new identifiers for the same nodes.
    #expect(try context.reader.item(handle: seeded.package.handle) == nil)
    #expect(try context.reader.item(at: ["Documents", "Notes.rtfd"]) == nil)
    let published = try await publishCloudVersion(
      harness, manager: harness.manager, item: packageRow, cloud: seeded.package,
      name: copyName)
    #expect(published.identifier != seeded.packageRow.identifier)
    #expect(published.name == "Notes.rtfd")
    #expect(published.handle == seeded.package.handle)
    let cloudText = try #require(
      await waitForItem(context.reader, at: ["Documents", "Notes.rtfd", "TXT.rtf"]))
    #expect(cloudText.identifier != seeded.textRow.identifier)
    #expect(cloudText.handle == cloud.handle)
    #expect(try await packageContents(cloudText.handle, client) == "MEGA's text")
    let cloudNote = try #require(
      await waitForItem(
        context.reader, at: ["Documents", "Notes.rtfd", "Attachments", "note.txt"]))
    #expect(cloudNote.identifier != seeded.noteRow.identifier)
    #expect(cloudNote.handle == seeded.note.handle)
    #expect(
      await waitForDownloadRequest(harness.manager, cloudText.identifier.hex),
      "the cloud package's files were not requested")
  }

  @Test("CONF-9: a conflict inside nested packages resolves at the outermost one")
  func theOutermostPackageCounts() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let client = try await uploadSecondClient(harness)
    let outer = try await client.createFolder(
      named: "Outer.pages", in: context.documents.handle)
    let inner = try await client.createFolder(named: "Inner.rtfd", in: outer.handle)
    let text = try await uploadVersion(
      client, name: "TXT.rtf", in: inner.handle, contents: "MEGA's first text")
    _ = try await uploadVersion(
      client, name: "page.txt", in: outer.handle, contents: "the page")
    let outerRow = try #require(
      await waitForItem(context.reader, at: ["Documents", "Outer.pages"]))
    let innerRow = try #require(
      await waitForItem(context.reader, at: ["Documents", "Outer.pages", "Inner.rtfd"]))
    let textRow = try #require(
      await waitForItem(
        context.reader, at: ["Documents", "Outer.pages", "Inner.rtfd", "TXT.rtf"]))
    let cloud = try await uploadVersion(
      client, name: "TXT.rtf", in: inner.handle, contents: "MEGA's text")
    try await waitForHandle(context.reader, textRow.identifier, cloud.handle)

    _ = try await save(
      harness, item: textRow, name: "TXT.rtf", contents: "the Mac's text",
      base: text.handle)

    // The outermost package takes the copy's name; the nested one keeps its
    // row and identifier inside it.
    let stamp = ConflictedCopyName.timestamp(harness.clock.now, timeZone: .current)
    let renamed = try #require(try context.reader.item(outerRow.identifier))
    #expect(
      renamed.name == ConflictedCopyName.name(original: "Outer.pages", stamp: stamp),
      "the conflict resolved at \(renamed.name)")
    #expect(renamed.conflictedCopy)
    let innerAfter = try #require(try context.reader.item(innerRow.identifier))
    #expect(innerAfter.name == "Inner.rtfd")
    #expect(innerAfter.parent == outerRow.identifier)
    #expect(try context.reader.item(at: ["Documents", "Outer.pages"]) == nil)
    let published = try await publishCloudVersion(
      harness, manager: harness.manager, item: renamed, cloud: outer, name: renamed.name)
    #expect(published.name == "Outer.pages")
    let cloudText = try #require(
      await waitForItem(
        context.reader, at: ["Documents", "Outer.pages", "Inner.rtfd", "TXT.rtf"]))
    #expect(cloudText.handle == cloud.handle)
  }

  @Test("CONF-9: an unchanged attachment keeps its presented content version across the resolution")
  func theContentVersionSurvives() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let client = try await uploadSecondClient(harness)
    let seeded = try await seedPackage(context, client)
    let before = try #require(try context.reader.item(seeded.noteRow.identifier))
    let textBefore = try #require(try context.reader.item(seeded.textRow.identifier))
    let cloud = try await uploadVersion(
      client, name: "TXT.rtf", in: seeded.package.handle, contents: "MEGA's text")
    try await waitForHandle(context.reader, seeded.textRow.identifier, cloud.handle)

    _ = try await save(
      harness, item: seeded.textRow, name: "TXT.rtf", contents: "the Mac's text",
      base: seeded.text.handle)

    // The attachment moved onto a node of the copy, but its bytes did not
    // change, so Finder keeps the version it holds and never downloads it again.
    let after = try #require(try context.reader.item(seeded.noteRow.identifier))
    #expect(after.handle != before.handle, "the attachment did not move onto the copy")
    #expect(after.presentedContentVersion == before.handle)
    #expect(
      ItemPresentation.present(after).contentVersion
        == ItemPresentation.present(before).contentVersion,
      "the attachment's content version changed under the open document")
    // The edited file's bytes did change, so its version changed with them.
    let textAfter = try #require(try context.reader.item(seeded.textRow.identifier))
    #expect(
      ItemPresentation.present(textAfter).contentVersion
        != ItemPresentation.present(textBefore).contentVersion)

    // A later real edit of the attachment advances the version it presents.
    let saved = try await save(
      harness, item: after, name: "note.txt", contents: "the Mac's note",
      base: after.handle)
    #expect(saved.handle != after.handle)
    #expect(saved.presentedContentVersion == nil)
    #expect(
      ItemPresentation.present(saved).contentVersion
        == Data(saved.handle.hex.utf8))
  }

  @Test(
    "CONF-9: only the edited file uploads and every unchanged file copies from the Mac's content version"
  )
  func onlyTheEditedFilesUpload() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let client = try await uploadSecondClient(harness)
    let seeded = try await seedPackage(context, client)
    let cloud = try await uploadVersion(
      client, name: "TXT.rtf", in: seeded.package.handle, contents: "MEGA's text")
    try await waitForHandle(context.reader, seeded.textRow.identifier, cloud.handle)

    let uploads = harness.server.uploads.uploadNames.count
    let copies = harness.server.uploads.copySourceHandles.count
    _ = try await save(
      harness, item: seeded.textRow, name: "TXT.rtf", contents: "the Mac's text",
      base: seeded.text.handle)

    // One upload: the save's own staged transfer. Every file the copy holds is
    // a server-side copy — the unchanged ones from the nodes their rows hold,
    // the edited one from its staged node, never from MEGA's current node.
    #expect(harness.server.uploads.uploadNames.count - uploads == 1)
    let sources = Array(harness.server.uploads.copySourceHandles.dropFirst(copies))
    #expect(sources.count == 3, "the copy ran \(sources.count) copies")
    #expect(sources.contains(seeded.note.handle), "the attachment was not copied from its row")
    #expect(sources.contains(seeded.form.handle), "the attachment was not copied from its row")
    #expect(!sources.contains(cloud.handle), "the edited file copied MEGA's current node")
    #expect(
      sources.filter { $0 != seeded.note.handle && $0 != seeded.form.handle }.count == 1,
      "the edited file did not come from its own staged node")
    let textRow = try #require(try context.reader.item(seeded.textRow.identifier))
    #expect(try await packageContents(textRow.handle, client) == "the Mac's text")
  }
}
