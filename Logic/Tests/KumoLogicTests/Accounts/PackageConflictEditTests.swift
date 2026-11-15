import Foundation
import KumoMegaFake
import Testing

@testable import KumoLogic

/// CONF-9's harder cases: several files edited at once, a file MEGA changed
/// alone, and what happens after the package conflict (ADR-0005).
@Suite("Package conflicts and later saves")
struct PackageConflictEditTests {
  @Test(
    "CONF-9: two files edited on the Mac, one with its save in flight, both land in the copy"
  )
  func twoEditedFiles() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let client = try await uploadSecondClient(harness)
    let seeded = try await seedPackage(context, client)
    let uploads = harness.server.uploads.uploadNames.count
    let copies = harness.server.uploads.copySourceHandles.count

    // One save is in flight, parked after MEGA took its node and before its
    // call finishes, so the resolution has to wait for its staged bytes.
    harness.server.uploads.holdNextUpload()
    let noteCall = Task {
      try await save(
        harness, item: seeded.noteRow, name: "note.txt",
        contents: "the Mac's note", base: seeded.note.handle)
    }
    #expect(await harness.server.uploads.waitUntilUploadHeld())

    let cloud = try await uploadVersion(
      client, name: "TXT.rtf", in: seeded.package.handle, contents: "MEGA's text")
    try await waitForHandle(context.reader, seeded.textRow.identifier, cloud.handle)
    let textCall = Task {
      try await save(
        harness, item: seeded.textRow, name: "TXT.rtf",
        contents: "the Mac's text", base: seeded.text.handle)
    }
    // The resolution records the copy's name before it takes the saves over.
    let copyName = try #require(
      await waitForRecordedCopyName(context.reader, identifier: seeded.textRow.identifier))
    #expect(copyName.contains(ConflictedCopyName.marker))
    harness.server.uploads.releaseUploads()

    let textRow = try await withAdvancingClock(harness.clock) { try await textCall.value }
    let noteRow = try await noteCall.value
    // Both files hold the Mac's bytes in the copy, and MEGA's content stays in
    // the cloud tree. The unchanged attachment is copied from its row.
    #expect(try await packageContents(textRow.handle, client) == "the Mac's text")
    #expect(try await packageContents(noteRow.handle, client) == "the Mac's note")
    #expect(try await packageContents(cloud.handle, client) == "MEGA's text")
    let formRow = try #require(try context.reader.item(seeded.formRow.identifier))
    #expect(try await packageContents(formRow.handle, client) == "the first form")

    // One staged upload per edited file, and a copy per unchanged file plus the
    // two staged bytes. No save committed into the cloud tree, and Kumo never
    // uploaded a file under its own name.
    let names = Array(harness.server.uploads.uploadNames.dropFirst(uploads))
    #expect(names.filter { $0.hasSuffix(AccountStaging.stagedSuffix) }.count == 2)
    #expect(names.filter { !$0.hasSuffix(AccountStaging.stagedSuffix) } == ["TXT.rtf"])
    let sources = Array(harness.server.uploads.copySourceHandles.dropFirst(copies))
    #expect(sources.count == 3, "the copy ran \(sources.count) copies")
    #expect(sources.contains(seeded.form.handle))
    #expect(!sources.contains(cloud.handle))

    let packageRow = try #require(try context.reader.item(seeded.packageRow.identifier))
    let published = try await publishCloudVersion(
      harness, manager: harness.manager, item: packageRow, cloud: seeded.package,
      name: copyName)
    #expect(published.name == "Notes.rtfd")
    let cloudNote = try #require(
      await waitForItem(
        context.reader, at: ["Documents", "Notes.rtfd", "Attachments", "note.txt"]))
    #expect(try await packageContents(cloudNote.handle, client) == "the first note")
  }

  @Test(
    "CONF-9: a failed build's partial copy is removed when another file's conflict resolves"
  )
  func aFailedBuildIsCleanedUp() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let client = try await uploadSecondClient(harness)
    let seeded = try await seedPackage(context, client)
    let cloud = try await uploadVersion(
      client, name: "TXT.rtf", in: seeded.package.handle, contents: "MEGA's text")
    try await waitForHandle(context.reader, seeded.textRow.identifier, cloud.handle)

    // A's resolution fails partway: its copy's root is on MEGA, recorded under
    // the package, and no row took it.
    harness.server.failNextCopy()
    var failed: (any Error)?
    do {
      _ = try await save(
        harness, item: seeded.textRow, name: "TXT.rtf", contents: "the Mac's text",
        base: seeded.text.handle)
    } catch {
      failed = error
    }
    #expect(failed != nil, "the failed copy completed the call")
    let recorded = try context.reader.packageCopyNodes(identifier: seeded.packageRow.identifier)
    let partial = try #require(recorded.first, "the failed build recorded no node")
    _ = try await client.node(partial.handle)
    #expect(try context.reader.item(seeded.packageRow.identifier)?.name == "Notes.rtfd")

    // Another file's conflict resolves the same package. It deletes A's partial
    // tree first, so MEGA ends with exactly one Conflicted copy.
    let cloudNote = try await uploadVersion(
      client, name: "note.txt", in: seeded.attachments.handle, contents: "MEGA's note")
    try await waitForHandle(context.reader, seeded.noteRow.identifier, cloudNote.handle)
    let saved = try await save(
      harness, item: seeded.noteRow, name: "note.txt", contents: "the Mac's note",
      base: seeded.note.handle)
    #expect(saved.handle != cloudNote.handle)

    #expect(try context.reader.packageCopyNodes(identifier: seeded.packageRow.identifier).isEmpty)
    var gone = false
    do {
      _ = try await client.node(partial.handle)
    } catch {
      gone = true
    }
    #expect(gone, "the failed build's node survived another resolution")
    let children = try await client.children(of: context.documents.handle)
    #expect(
      children.count {
        $0.kind == .folder && $0.name.contains(ConflictedCopyName.marker)
      } == 1, "MEGA holds more than one Conflicted copy")
    #expect(
      children.contains { $0.name == "Notes.rtfd" && $0.handle == seeded.package.handle },
      "the cloud package is not beside the copy")
  }

  @Test(
    "CONF-9: a file edited only on MEGA keeps the Mac's content version in the Mac's package"
  )
  func aFileEditedOnlyOnMega() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let client = try await uploadSecondClient(harness)
    let seeded = try await seedPackage(context, client)

    // The feed is paused, as a Mac whose store has not caught up yet: the row
    // still holds the version the Mac's file has, while MEGA moved on.
    harness.server.pauseChangeDelivery(for: harness.fixture.account.email)
    let megaForm = try await uploadVersion(
      client, name: "form.txt", in: seeded.attachments.handle, contents: "MEGA's form")
    #expect(
      try context.reader.item(seeded.formRow.identifier)?.handle == seeded.form.handle,
      "the paused feed still moved the row")

    let cloud = try await uploadVersion(
      client, name: "TXT.rtf", in: seeded.package.handle, contents: "MEGA's text")
    let copy = try await save(
      harness, item: seeded.textRow, name: "TXT.rtf", contents: "the Mac's text",
      base: seeded.text.handle)
    #expect(copy.handle != cloud.handle)

    // The Mac's package keeps the version its row holds; the cloud package has
    // MEGA's newer one.
    let copyForm = try #require(try context.reader.item(seeded.formRow.identifier))
    #expect(copyForm.handle != megaForm.handle, "the copy took MEGA's newer version")
    #expect(try await packageContents(copyForm.handle, client) == "the first form")
    let packageRow = try #require(try context.reader.item(seeded.packageRow.identifier))
    let copyName = try #require(try context.reader.item(seeded.packageRow.identifier)?.name)
    let published = try await publishCloudVersion(
      harness, manager: harness.manager, item: packageRow, cloud: seeded.package,
      name: copyName)
    #expect(published.name == "Notes.rtfd")
    let cloudForm = try #require(
      await waitForItem(
        context.reader, at: ["Documents", "Notes.rtfd", "Attachments", "form.txt"]))
    #expect(cloudForm.handle == megaForm.handle)
    #expect(try await packageContents(cloudForm.handle, client) == "MEGA's form")
  }

  @Test(
    "CONF-9: an unchanged file whose node was replaced with versioning off falls back to MEGA's")
  func aReplacedNodeFallsBack() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let client = try await uploadSecondClient(harness)
    let seeded = try await seedPackage(context, client)

    // Versioning off removes the node the row holds when MEGA takes a Version.
    // The paused feed leaves the row naming the deleted node, and the copy has
    // to fall back to the file of that name rather than drop it.
    try await client.setFileVersioning(false)
    harness.server.pauseChangeDelivery(for: harness.fixture.account.email)
    let replacement = try await uploadVersion(
      client, name: "form.txt", in: seeded.attachments.handle,
      contents: "MEGA's replacement")
    #expect(
      try context.reader.item(seeded.formRow.identifier)?.handle == seeded.form.handle,
      "the paused feed still moved the row")

    let cloud = try await uploadVersion(
      client, name: "TXT.rtf", in: seeded.package.handle, contents: "MEGA's text")
    let copy = try await save(
      harness, item: seeded.textRow, name: "TXT.rtf", contents: "the Mac's text",
      base: seeded.text.handle)
    #expect(copy.handle != cloud.handle)

    let copyForm = try #require(try context.reader.item(seeded.formRow.identifier))
    #expect(copyForm.handle != seeded.form.handle, "the copy kept the deleted node")
    #expect(try await packageContents(copyForm.handle, client) == "MEGA's replacement")
    let packageRow = try #require(try context.reader.item(seeded.packageRow.identifier))
    #expect(packageRow.name.contains(ConflictedCopyName.marker))
  }

  @Test("CONF-9: a lingering committed record does not override the row's content version")
  func aCommittedRecordIsSkipped() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let client = try await uploadSecondClient(harness)
    let seeded = try await seedPackage(context, client)

    // A committed record whose node delete failed stays in the store, naming a
    // node of its own rather than the attachment's.
    let staleNode = try await uploadVersion(
      client, name: "stale-\(UUID().uuidString.prefix(8)).txt",
      in: context.documents.handle, contents: "stale bytes")
    let writer = try ItemStoreWriter(
      url: harness.engine.storeURL(for: context.record.domainIdentifier))
    let stale = StagedEdit(
      identifier: seeded.noteRow.identifier,
      name: "\(UUID().uuidString.lowercased()).kumo-staging",
      stamp: UploadStamp(size: 13, modified: nil),
      createdAt: harness.clock.now.addingTimeInterval(-60))
    try writer.beginStagedEdit(stale)
    try writer.setStagedHandle(name: stale.name, handle: staleNode.handle)
    try writer.markStagedCommitted(name: stale.name)

    // MEGA versions the attachment, so the row holds a node the record does not.
    let cloudNote = try await uploadVersion(
      client, name: "note.txt", in: seeded.attachments.handle, contents: "MEGA's note")
    try await waitForHandle(context.reader, seeded.noteRow.identifier, cloudNote.handle)

    let cloud = try await uploadVersion(
      client, name: "TXT.rtf", in: seeded.package.handle, contents: "MEGA's text")
    try await waitForHandle(context.reader, seeded.textRow.identifier, cloud.handle)
    _ = try await save(
      harness, item: seeded.textRow, name: "TXT.rtf", contents: "the Mac's text",
      base: seeded.text.handle)

    // The copy holds the row's content version, not the committed record's node.
    let copyNote = try #require(try context.reader.item(seeded.noteRow.identifier))
    #expect(copyNote.handle != staleNode.handle)
    #expect(try await packageContents(copyNote.handle, client) == "MEGA's note")
    #expect(try context.reader.stagedEdit(name: stale.name)?.committed == true)
  }

  @Test("CONF-9: a save after the package conflict uploads into the Conflicted copy")
  func aLaterSaveUploadsIntoTheCopy() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let client = try await uploadSecondClient(harness)
    let seeded = try await seedPackage(context, client)
    let cloud = try await uploadVersion(
      client, name: "TXT.rtf", in: seeded.package.handle, contents: "MEGA's text")
    try await waitForHandle(context.reader, seeded.textRow.identifier, cloud.handle)
    _ = try await save(
      harness, item: seeded.textRow, name: "TXT.rtf", contents: "the Mac's text",
      base: seeded.text.handle)
    let packageRow = try #require(try context.reader.item(seeded.packageRow.identifier))
    let copyName = packageRow.name
    _ = try await publishCloudVersion(
      harness, manager: harness.manager, item: packageRow, cloud: seeded.package,
      name: copyName)
    let cloudNote = try #require(
      await waitForItem(
        context.reader, at: ["Documents", "Notes.rtfd", "Attachments", "note.txt"]))

    // The copy's rows are Kumo's own versions, so the Mac's next save is an
    // ordinary Version inside the copy and the cloud package keeps its bytes.
    let copyNote = try #require(try context.reader.item(seeded.noteRow.identifier))
    let saved = try await save(
      harness, item: copyNote, name: "note.txt", contents: "the Mac's note",
      base: copyNote.handle)
    #expect(saved.handle != copyNote.handle, "the save did not make a Version in the copy")
    #expect(saved.parent == seeded.noteRow.parent, "the save left its folder")
    #expect(try await packageContents(saved.handle, client) == "the Mac's note")
    #expect(try await packageContents(cloudNote.handle, client) == "the first note")

    // An edit made on MEGA to a file in the copy, then a Mac save of that file,
    // still makes a Conflicted copy: the copy's own nodes are Kumo's versions,
    // but another writer's Version is not.
    let copyPackage = try #require(try context.reader.item(seeded.packageRow.identifier))
    let copyText = try #require(try context.reader.item(seeded.textRow.identifier))
    let megaEdit = try await uploadVersion(
      client, name: "TXT.rtf", in: copyPackage.handle, contents: "MEGA's edit of the copy")
    try await waitForHandle(context.reader, seeded.textRow.identifier, megaEdit.handle)
    let second = try await save(
      harness, item: seeded.textRow, name: "TXT.rtf", contents: "the Mac's second text",
      base: copyText.handle)
    #expect(second.handle != megaEdit.handle, "the Mac's second save took MEGA's node")
    let renamed = try #require(try context.reader.item(seeded.packageRow.identifier))
    #expect(renamed.name != copyName, "the copy package kept its name")
    #expect(renamed.conflictedCopy)
    #expect(try await packageContents(second.handle, client) == "the Mac's second text")
    // The cloud version of that conflict comes back beside it with MEGA's edit.
    _ = try await publishCloudVersion(
      harness, manager: harness.manager, item: renamed,
      cloud: try await client.node(copyPackage.handle), name: renamed.name)
    let cloudCopy = try #require(try context.reader.item(handle: copyPackage.handle))
    #expect(cloudCopy.name == copyName)
    let cloudCopyText = try #require(
      await waitForItem(context.reader, at: ["Documents", copyName, "TXT.rtf"]))
    #expect(cloudCopyText.handle == megaEdit.handle)
    #expect(try await packageContents(cloudCopyText.handle, client) == "MEGA's edit of the copy")
  }
}
