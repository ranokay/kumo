// The suite covers every CONF and UPLOAD scenario of the ticket together.
// swiftlint:disable file_length

import Foundation
import KumoMegaFake
import Testing

@testable import KumoLogic

/// ADR-0005's name rule and the check every write runs before it touches MEGA
/// (CONF-10, CONF-13, CONF-14, UPLOAD-9, UPLOAD-15, MOVE-2, MOVE-3).
@Suite("Name collisions")
struct NameCollisionTests {  // swiftlint:disable:this type_body_length

  @Test("CONF-10: the Mac's rule folds case, normalisation and the APFS pairs")
  func theMacsNameRule() {
    // `docs/research/apfs-name-folding.md` measured these on this Mac's APFS
    // volume. The rule must agree with the volume, not with `lowercased()`.
    #expect(MacName.isSame("Report.txt", "report.txt"))
    #expect(MacName.isSame("café.txt", "cafe\u{0301}.txt"))
    #expect(MacName.isSame("ß.txt", "ss.txt"))
    #expect(MacName.isSame("ς.txt", "σ.txt"))
    #expect(MacName.isSame("\u{212A}.txt", "k.txt"))
    #expect(MacName.isSame("ﬁ.txt", "fi.txt"))
    #expect(!MacName.isSame("ı.txt", "i.txt"))
    #expect(!MacName.isSame("report.txt", "reports.txt"))
  }

  @Test("CONF-10: a new file whose name MEGA has is refused before any upload")
  func aSameNameFileIsRefused() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let client = try await secondClient(harness)
    defer { Task { try? await client.logout() } }
    let name = "report-\(UUID().uuidString.prefix(8)).pdf"
    let megaContents = Data("MEGA's copy".utf8)
    let mega = try await upload(client, name: name, contents: megaContents, in: context.documents)
    let existing = try #require(await waitForRow(context.reader, ["Documents", name]))
    #expect(existing.handle == mega.handle)

    let (pending, staged) = try await startCreation(
      harness, context: context, name: name, contents: Data("the Mac's longer copy".utf8))
    let before = harness.server.uploads.uploadRequests(named: name)

    let refused = try await refusal {
      try await harness.engine.upload(
        item: pending.identifier,
        template: pending.templateIdentifier,
        parent: context.documents.identifier,
        name: name,
        kind: .file,
        stagedPath: staged
      )
    }

    let clash = try #require(collision(in: refused))
    #expect(clash.identifier == existing.identifier)
    #expect(clash.handle == mega.handle)
    #expect(
      harness.server.uploads.uploadRequests(named: name) == before,
      "the refused creation started an upload")
    let children = try await client.children(of: context.documents.handle)
    #expect(children.filter { MacName.isSame($0.name, name) }.count == 1)
    let readBack = try await client.node(mega.handle)
    #expect(readBack.parent == context.documents.handle, "MEGA made a Version of its own file")
  }

  @Test("CONF-10: an item the store has not seen still counts, and the answer carries it")
  func aStoreBlindItemStillCounts() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let name = "blind-\(UUID().uuidString.prefix(8)).txt"
    harness.server.pauseChangeDelivery(for: harness.fixture.account.email)
    let client = try await secondClient(harness)
    defer { Task { try? await client.logout() } }
    let mega = try await upload(
      client, name: name, contents: Data("a file the feed has not delivered".utf8),
      in: context.documents)
    #expect(try context.reader.item(named: name, parent: context.documents.identifier) == nil)

    let (pending, staged) = try await startCreation(
      harness, context: context, name: name, contents: Data("the Mac's copy".utf8))
    let before = harness.server.uploads.uploadRequests(named: name)
    let refused = try await refusal {
      try await harness.engine.upload(
        item: pending.identifier,
        template: pending.templateIdentifier,
        parent: context.documents.identifier,
        name: name,
        kind: .file,
        stagedPath: staged
      )
    }

    let clash = try #require(collision(in: refused))
    #expect(clash.handle == mega.handle)
    #expect(
      try context.reader.item(handle: mega.handle)?.identifier == clash.identifier,
      "the refusal did not carry a real row")
    #expect(harness.server.uploads.uploadRequests(named: name) == before)
  }

  @Test("CONF-10: names differing only in case or normalisation are collisions")
  func caseAndNormalisationCollisions() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let client = try await secondClient(harness)
    defer { Task { try? await client.logout() } }

    let suffix = UUID().uuidString.prefix(6)
    let pairs = [
      ("Case-\(suffix).txt", "case-\(suffix).txt"),
      ("café-\(suffix).txt", "cafe\u{0301}-\(suffix).txt"),
    ]
    for (megaName, macName) in pairs {
      _ = try await upload(
        client, name: megaName, contents: Data("MEGA's bytes".utf8), in: context.documents)
      let existing = try #require(
        await waitForRow(context.reader, ["Documents", megaName]))
      let (pending, staged) = try await startCreation(
        harness, context: context, name: macName, contents: Data("the Mac's bytes".utf8))
      let before = harness.server.uploads.uploadRequests(named: macName)
      let refused = try await refusal {
        try await harness.engine.upload(
          item: pending.identifier,
          template: pending.templateIdentifier,
          parent: context.documents.identifier,
          name: macName,
          kind: .file,
          stagedPath: staged
        )
      }
      let clash = try #require(collision(in: refused))
      #expect(clash.identifier == existing.identifier)
      #expect(harness.server.uploads.uploadRequests(named: macName) == before)
    }
  }

  @Test("CONF-11: two names that clash on the Mac both stay, and a rename keeps the identifier")
  func namesThatClashOnTheMacCoexist() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let client = try await secondClient(harness)
    defer { Task { try? await client.logout() } }
    let suffix = UUID().uuidString.prefix(6)
    let upper = "Case-\(suffix).txt"
    let lower = "case-\(suffix).txt"
    let nfc = "café-\(suffix).txt"
    let nfd = "cafe\u{0301}-\(suffix).txt"

    // The decomposed spelling is made by a rename: an upload under it would be a
    // Version of the composed node, because the SDK's lookup reaches both (CONF-15).
    var rows: [StoredItem] = []
    for name in [upper, lower, nfc] {
      _ = try await upload(
        client, name: name, contents: Data("content of \(name)".utf8),
        in: context.documents)
      rows.append(try #require(await waitForRow(context.reader, ["Documents", name])))
    }
    let temporary = try await upload(
      client, name: "temporary-\(suffix).txt", contents: Data("content of nfd".utf8),
      in: context.documents)
    _ = try await client.rename(temporary.handle, to: nfd)
    rows.append(
      try await rowWaiting(context.reader, handle: temporary.handle))
    #expect(Set(rows.map(\.identifier)).count == 4)
    #expect(Set(rows.map(\.handle)).count == 4)

    // Both names reach Finder's enumeration, even when the Mac's rule folds
    // them to one key.
    let page = try context.reader.page(
      parent: context.documents.identifier, after: nil, limit: 100)
    for row in rows {
      #expect(page.items.contains { $0.identifier == row.identifier })
    }

    // A rename of one item keeps its identifier and handle, leaves the others
    // alone, and does not touch the clashing name on MEGA.
    let renamedName = "renamed-\(suffix).txt"
    let renamed = try await harness.engine.changeItem(
      item: rows[0].identifier, name: renamedName,
      destination: .parent(context.documents.identifier))
    #expect(renamed.identifier == rows[0].identifier)
    #expect(renamed.handle == rows[0].handle)
    #expect(renamed.name == renamedName)
    for row in rows.dropFirst() {
      #expect(try context.reader.item(row.identifier) == row, "another item changed")
    }
    let children = try await client.children(of: context.documents.handle)
    #expect(children.contains { $0.handle == rows[0].handle && $0.name == renamedName })
    #expect(children.contains { $0.handle == rows[1].handle && $0.name == lower })
    #expect(children.contains { $0.handle == rows[2].handle && $0.name == nfc })
    #expect(children.contains { $0.handle == rows[3].handle && $0.name == nfd })
  }

  @Test("CONF-10: a create retry after the collision uploads under the bounced name")
  // swiftlint:disable:next function_body_length
  func aCollisionRetryUsesTheBouncedName() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let client = try await secondClient(harness)
    defer { Task { try? await client.logout() } }
    let name = "report-\(UUID().uuidString.prefix(6)).pdf"
    let mega = try await upload(
      client, name: name, contents: Data("MEGA's report".utf8), in: context.documents)
    let existing = try #require(await waitForRow(context.reader, ["Documents", name]))

    let (pending, staged) = try await startCreation(
      harness, context: context, name: name, contents: Data("the Mac's report".utf8))
    let uploadsBefore = harness.server.uploads.uploadRequests(named: name)

    let refused = try await refusal {
      try await harness.engine.upload(
        item: pending.identifier,
        template: pending.templateIdentifier,
        parent: context.documents.identifier,
        name: name,
        kind: .file,
        stagedPath: staged
      )
    }
    #expect(collision(in: refused)?.identifier == existing.identifier)
    #expect(
      try context.reader.pendingUpload(identifier: pending.identifier)?.collided == true,
      "the collision was not recorded on the pending creation")

    // fileproviderd bounces the Mac's file to the free name, then retries
    // `createItem` with the same template under the name the creation was first
    // asked under (docs/testing.md, CONF-10). Kumo numbers that name itself.
    let bounced = AccountUploads.numbered(name, 2)
    let retried = try await harness.engine.upload(
      item: pending.identifier,
      template: pending.templateIdentifier,
      parent: context.documents.identifier,
      name: name,
      kind: .file,
      stagedPath: staged
    )
    #expect(
      retried.name == bounced,
      "the retry used \(retried.name) instead of the bounced name")
    #expect(retried.identifier == pending.identifier)
    #expect(retried.handle != existing.handle)
    #expect(harness.server.uploads.uploadRequests(named: bounced) == 1)
    #expect(
      harness.server.uploads.uploadRequests(named: name) == uploadsBefore,
      "the retry uploaded under the colliding name")

    // MEGA's item keeps its name and handle, and neither file gains a Version.
    let original = try await client.node(mega.handle)
    #expect(original.name == name, "the retry renamed MEGA's item")
    #expect(original.handle == mega.handle)
    #expect(try context.reader.item(existing.identifier)?.name == name)
    #expect(try context.reader.item(existing.identifier)?.handle == existing.handle)
    let children = try await client.children(of: context.documents.handle)
    #expect(children.filter { MacName.isSame($0.name, name) || $0.name == bounced }.count == 2)
    let readBack = try #require(children.first { $0.handle == retried.handle })
    #expect(readBack.name == bounced)

    // A replay with the committed template answers the same row and uploads nothing.
    // A replay of the bounced creation carries the original name too, and must
    // not rename MEGA's item back to it (CONF-10).
    let replay = try await harness.engine.beginCreation(
      template: try #require(pending.templateIdentifier),
      parent: context.documents.identifier,
      name: name,
      kind: .file
    )
    #expect(replay.identifier == pending.identifier)
    // A nil answer means the replay failed, most likely by renaming MEGA's item
    // back to the original name, which MEGA's own node then refuses.
    let replayed = try? await harness.engine.upload(
      item: replay.identifier,
      template: pending.templateIdentifier,
      parent: context.documents.identifier,
      name: name,
      kind: .file,
      stagedPath: staged
    )
    #expect(
      replayed == retried,
      "a replay of the bounced creation under its original name failed or changed the row")
    #expect(harness.server.uploads.uploadRequests(named: bounced) == 1)
  }

  @Test("UPLOAD-1: a replay of a committed creation applies a name the Mac changed since")
  func aReplayWithANewNameRenamesTheCommittedItem() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let client = try await secondClient(harness)
    defer { Task { try? await client.logout() } }
    let name = "draft-\(UUID().uuidString.prefix(6)).txt"
    let (pending, staged) = try await startCreation(
      harness, context: context, name: name, contents: Data("a draft".utf8))
    let committed = try await harness.engine.upload(
      item: pending.identifier,
      template: pending.templateIdentifier,
      parent: context.documents.identifier,
      name: name,
      kind: .file,
      stagedPath: staged
    )

    // The completion was lost, and the Mac's file was renamed before the
    // system replays the creation with the same template and the new name.
    let renamed = "draft-renamed-\(UUID().uuidString.prefix(6)).txt"
    let replay = try await harness.engine.beginCreation(
      template: try #require(pending.templateIdentifier),
      parent: context.documents.identifier,
      name: renamed,
      kind: .file
    )
    #expect(replay.identifier == committed.identifier)
    let replayed = try await harness.engine.upload(
      item: replay.identifier,
      template: pending.templateIdentifier,
      parent: context.documents.identifier,
      name: renamed,
      kind: .file,
      stagedPath: staged
    )
    #expect(replayed.name == renamed, "the replay ignored the Mac's new name")
    let node = try await client.node(committed.handle)
    #expect(node.name == renamed, "MEGA kept the name the replay did not apply")
    #expect(node.handle == committed.handle)
  }

  @Test("UPLOAD-1: a replay under the same name and a new parent moves the committed item")
  func aReplayWithANewParentMovesTheCommittedItem() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let client = try await secondClient(harness)
    defer { Task { try? await client.logout() } }
    let name = "moved-\(UUID().uuidString.prefix(6)).txt"
    let (pending, staged) = try await startCreation(
      harness, context: context, name: name, contents: Data("a moved draft".utf8))
    let committed = try await harness.engine.upload(
      item: pending.identifier,
      template: pending.templateIdentifier,
      parent: context.documents.identifier,
      name: name,
      kind: .file,
      stagedPath: staged
    )

    // The Mac's file was moved into a folder before the completion was written,
    // so the system replays the creation under its original name and the new parent.
    let folderName = "Moved-\(UUID().uuidString.prefix(6))"
    let folder = try await client.createFolder(named: folderName, in: context.documents.handle)
    let target = try #require(await waitForRow(context.reader, ["Documents", folderName]))
    let replay = try await harness.engine.beginCreation(
      template: try #require(pending.templateIdentifier),
      parent: target.identifier,
      name: name,
      kind: .file
    )
    #expect(replay.identifier == committed.identifier)
    _ = try await harness.engine.upload(
      item: replay.identifier,
      template: pending.templateIdentifier,
      parent: target.identifier,
      name: name,
      kind: .file,
      stagedPath: staged
    )
    let node = try await client.node(committed.handle)
    #expect(
      node.parent == folder.handle, "the replay under the new parent did not move MEGA's item")
    #expect(node.name == name, "the replay under the original name renamed MEGA's item")
  }

  @Test("CONF-10: adopting a node the store lacks signals the working set")
  func anAdoptedClashSignalsTheWorkingSet() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let client = try await secondClient(harness)
    defer { Task { try? await client.logout() } }
    let name = "scan-\(UUID().uuidString.prefix(6)).pdf"
    _ = try await upload(
      client, name: name, contents: Data("MEGA's scan".utf8), in: context.documents)
    _ = try #require(await waitForRow(context.reader, ["Documents", name]))
    // Drain the signal the first row started, so the count below holds only
    // signals the retry causes.
    try await waitForSleeper(harness.clock)
    harness.clock.advance(by: 1)
    #expect(await harness.manager.waitForWorkingSetSignals(1))

    // MEGA holds the bounced name too, but the feed is paused, so the store
    // does not know that node. The retry adopts it while looking for a free name.
    let bounced = AccountUploads.numbered(name, 2)
    harness.server.pauseChangeDelivery(for: harness.fixture.account.email)
    _ = try await upload(
      client, name: bounced, contents: Data("MEGA's second scan".utf8), in: context.documents)
    let (pending, staged) = try await startCreation(
      harness, context: context, name: name, contents: Data("the Mac's scan".utf8))
    _ = try await refusal {
      try await harness.engine.upload(
        item: pending.identifier, template: pending.templateIdentifier,
        parent: context.documents.identifier, name: name, kind: .file, stagedPath: staged)
    }
    let before = harness.manager.workingSetSignals.count

    // Holding the next upload keeps its own commit from signalling, so only the
    // adoption can.
    harness.server.uploads.holdNextUpload()
    let retry = Task {
      try await harness.engine.upload(
        item: pending.identifier, template: pending.templateIdentifier,
        parent: context.documents.identifier, name: name, kind: .file, stagedPath: staged)
    }
    #expect(await harness.server.uploads.waitUntilUploadHeld())
    try await waitForSleeper(harness.clock)
    harness.clock.advance(by: 1)
    #expect(
      await harness.manager.waitForWorkingSetSignals(before + 1),
      "adopting MEGA's node never signalled the working set")

    harness.server.uploads.releaseUploads()
    let uploaded = try await retry.value
    #expect(uploaded.name == AccountUploads.numbered(name, 3))
  }

  @Test("CONF-10: a creation retry skips names the system would try next")
  func aCollisionRetrySkipsTakenBouncedNames() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let client = try await secondClient(harness)
    defer { Task { try? await client.logout() } }
    let name = "budget-\(UUID().uuidString.prefix(6)).txt"
    _ = try await upload(
      client, name: name, contents: Data("MEGA's file".utf8), in: context.documents)
    _ = try await upload(
      client, name: AccountUploads.numbered(name, 2), contents: Data("the second".utf8),
      in: context.documents)
    let (pending, staged) = try await startCreation(
      harness, context: context, name: name, contents: Data("the Mac's file".utf8))
    _ = try await refusal {
      try await harness.engine.upload(
        item: pending.identifier, template: pending.templateIdentifier,
        parent: context.documents.identifier, name: name, kind: .file, stagedPath: staged)
    }

    let retried = try await harness.engine.upload(
      item: pending.identifier,
      template: pending.templateIdentifier,
      parent: context.documents.identifier,
      name: name,
      kind: .file,
      stagedPath: staged
    )
    #expect(retried.name == AccountUploads.numbered(name, 3))
  }

  @Test("CONF-13: a new folder whose name MEGA has merges under its identifier")
  // swiftlint:disable:next function_body_length
  func aSameNameFolderMerges() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let client = try await secondClient(harness)
    defer { Task { try? await client.logout() } }
    let name = "Projects-\(UUID().uuidString.prefix(6))"
    let existing = try await client.createFolder(named: name, in: context.documents.handle)
    let existingRow = try #require(await waitForRow(context.reader, ["Documents", name]))

    let template = UUID().uuidString
    let pending = try await harness.engine.beginCreation(
      template: template,
      parent: context.documents.identifier,
      name: name,
      kind: .folder
    )
    let before = harness.server.uploads.createFolderRequests(named: name)
    let merged = try await harness.engine.upload(
      item: pending.identifier,
      template: template,
      parent: context.documents.identifier,
      name: name,
      kind: .folder,
      stagedPath: nil
    )

    #expect(merged.identifier == existingRow.identifier, "the merge kept the new identifier")
    #expect(merged.handle == existing.handle)
    #expect(
      harness.server.uploads.createFolderRequests(named: name) == before,
      "the merge asked MEGA for a second folder")

    // The merged folder's identifier is the one children land under.
    let childContents = Data("inside the merged folder".utf8)
    let child = try await startCreation(
      harness, context: context, parent: merged.identifier,
      name: "inside.txt", contents: childContents)
    let childRow = try await harness.engine.upload(
      item: child.pending.identifier,
      template: child.pending.templateIdentifier,
      parent: merged.identifier,
      name: "inside.txt",
      kind: .file,
      stagedPath: child.staged
    )
    #expect(childRow.parent == merged.identifier)
    let children = try await client.children(of: existing.handle)
    #expect(children.contains { $0.handle == childRow.handle })

    // A replay with the same template answers the same folder and asks nothing.
    let replay = try await harness.engine.beginCreation(
      template: template,
      parent: context.documents.identifier,
      name: name,
      kind: .folder
    )
    #expect(replay.identifier == existingRow.identifier)
    let replayed = try await harness.engine.upload(
      item: replay.identifier,
      template: template,
      parent: context.documents.identifier,
      name: name,
      kind: .folder,
      stagedPath: nil
    )
    #expect(replayed.identifier == existingRow.identifier)
    #expect(harness.server.uploads.createFolderRequests(named: name) == before)
  }

  @Test("CONF-13: a folder meeting a file and a file meeting a folder are collisions")
  // swiftlint:disable:next function_body_length
  func kindsDoNotMerge() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let client = try await secondClient(harness)
    defer { Task { try? await client.logout() } }

    let fileName = "kind-\(UUID().uuidString.prefix(6)).txt"
    let file = try await upload(
      client, name: fileName, contents: Data("a file".utf8), in: context.documents)
    let fileRow = try #require(await waitForRow(context.reader, ["Documents", fileName]))
    let folderTemplate = UUID().uuidString
    let folder = try await harness.engine.beginCreation(
      template: folderTemplate,
      parent: context.documents.identifier,
      name: fileName,
      kind: .folder
    )
    let foldersBefore = harness.server.uploads.createFolderRequests(named: fileName)
    let folderRefusal = try await refusal {
      try await harness.engine.upload(
        item: folder.identifier,
        template: folderTemplate,
        parent: context.documents.identifier,
        name: fileName,
        kind: .folder,
        stagedPath: nil
      )
    }
    #expect(collision(in: folderRefusal)?.identifier == fileRow.identifier)
    #expect(harness.server.uploads.createFolderRequests(named: fileName) == foldersBefore)
    let children = try await client.children(of: context.documents.handle)
    #expect(children.contains { $0.handle == file.handle && $0.kind == .file })

    let folderName = "kind-\(UUID().uuidString.prefix(6))"
    let existingFolder = try await client.createFolder(
      named: folderName, in: context.documents.handle)
    _ = await waitForRow(context.reader, ["Documents", folderName])
    let fileTemplate = UUID().uuidString
    let filePending = try await harness.engine.beginCreation(
      template: fileTemplate,
      parent: context.documents.identifier,
      name: folderName,
      kind: .file
    )
    let staged = try stageUpload(
      Data("a file where a folder is".utf8), for: filePending.identifier, in: harness)
    let before = harness.server.uploads.uploadRequests(named: folderName)
    let fileRefusal = try await refusal {
      try await harness.engine.upload(
        item: filePending.identifier,
        template: fileTemplate,
        parent: context.documents.identifier,
        name: folderName,
        kind: .file,
        stagedPath: staged
      )
    }
    #expect(collision(in: fileRefusal)?.handle == existingFolder.handle)
    #expect(harness.server.uploads.uploadRequests(named: folderName) == before)
  }

  @Test("CONF-14: a rename or move onto a taken name is refused and MEGA is unchanged")
  func renamesAndMovesAreChecked() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let client = try await secondClient(harness)
    defer { Task { try? await client.logout() } }
    let budget = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let reports = try #require(try context.reader.item(at: ["Documents", "Reports"]))

    let takenName = "invoice-\(UUID().uuidString.prefix(6)).csv"
    let taken = try await upload(
      client, name: takenName, contents: Data("another file".utf8),
      in: context.documents)
    let renameRefusal = try await refusal {
      try await harness.engine.changeItem(
        item: budget.identifier, name: takenName, destination: .parent(budget.parent))
    }
    #expect(collision(in: renameRefusal)?.handle == taken.handle)
    #expect(
      try context.reader.item(budget.identifier) == budget, "the refused rename moved the row")
    let afterRename = try await client.children(of: context.documents.handle)
    #expect(afterRename.contains { $0.handle == budget.handle && $0.name == "budget.csv" })
    #expect(afterRename.contains { $0.handle == taken.handle && $0.name == takenName })

    let occupiedName = "budget.csv"
    let occupant = try await upload(
      client, name: occupiedName, contents: Data("the other budget".utf8),
      in: reports)
    let moveRefusal = try await refusal {
      try await harness.engine.changeItem(
        item: budget.identifier, name: budget.name, destination: .parent(reports.identifier))
    }
    #expect(collision(in: moveRefusal)?.handle == occupant.handle)
    #expect(try context.reader.item(budget.identifier) == budget)
    let inReports = try await client.children(of: reports.handle)
    #expect(inReports.contains { $0.handle == occupant.handle })
    #expect(!inReports.contains { $0.handle == budget.handle })

    // The same name by the Mac's rule is the item itself, not a clash.
    let renamed = try await harness.engine.changeItem(
      item: budget.identifier, name: "BUDGET.csv", destination: .parent(budget.parent))
    #expect(renamed.name == "BUDGET.csv")
    #expect(renamed.identifier == budget.identifier)
    #expect(renamed.handle == budget.handle)
  }

  @Test("CONF-14: a save that also renames onto a taken name uploads nothing")
  func aSaveWithARenameIsCheckedBeforeItsUpload() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let client = try await secondClient(harness)
    defer { Task { try? await client.logout() } }
    let budget = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let takenName = "saved-\(UUID().uuidString.prefix(6)).csv"
    let taken = try await upload(
      client, name: takenName, contents: Data("the other file".utf8),
      in: context.documents)
    let staged = try stageUpload(
      Data("the edit that also renames".utf8), for: budget.identifier, in: harness)
    let before = harness.server.uploads.uploadRequests(named: budget.name)

    let refused = try await refusal {
      try await harness.engine.upload(
        item: budget.identifier,
        template: nil,
        parent: budget.parent,
        name: takenName,
        targetParent: budget.parent,
        targetName: budget.name,
        kind: .file,
        stagedPath: staged
      )
    }

    #expect(collision(in: refused)?.handle == taken.handle)
    #expect(
      harness.server.uploads.uploadRequests(named: budget.name) == before,
      "the refused save created a new Version before the rename check")
    #expect(try context.reader.item(budget.identifier)?.handle == budget.handle)
  }

  @Test("MOVE-2: the Rubbish Bin's names never refuse a trash, rm or a save into the Trash")
  func theBinDoesNotRefuseATrash() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let client = try await secondClient(harness)
    defer { Task { try? await client.logout() } }
    let bin = try await client.rubbishNode()
    let budget = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let documents = context.documents.handle

    // The bin already holds the names the Mac's files have.
    let binBudget = try await placeInBin(
      client, name: "budget.csv", contents: Data("already in the bin".utf8),
      bin: bin.handle, in: documents)

    let trashed = try await harness.engine.changeItem(
      item: budget.identifier, name: budget.name, destination: .trash)
    #expect(trashed.inTrash)
    let afterTrash = try await client.children(of: bin.handle)
    #expect(afterTrash.contains { $0.handle == budget.handle })
    #expect(afterTrash.contains { $0.handle == binBudget.handle })

    let notes = try #require(try context.reader.item(at: ["Documents", "versioned.txt"]))
    _ = try await placeInBin(
      client, name: "versioned.txt", contents: Data("an older note".utf8),
      bin: bin.handle, in: documents)
    try await harness.engine.deleteItem(item: notes.identifier, recursive: false)
    #expect(try context.reader.item(notes.identifier)?.inTrash == true)

    let editName = "edit-\(UUID().uuidString.prefix(6)).txt"
    _ = try await upload(
      client, name: editName, contents: Data("the file the Mac edits".utf8),
      in: context.documents)
    let edit = try #require(await waitForRow(context.reader, ["Documents", editName]))
    _ = try await placeInBin(
      client, name: editName, contents: Data("another file of the same name".utf8),
      bin: bin.handle, in: documents)

    let staged = try stageUpload(
      Data("an edit that is also trashed".utf8), for: edit.identifier, in: harness)
    let saved = try await harness.engine.upload(
      item: edit.identifier,
      template: nil,
      parent: edit.parent,
      name: edit.name,
      destination: .trash,
      kind: .file,
      stagedPath: staged
    )
    #expect(saved.inTrash)
  }

  @Test("MOVE-2: Put Back onto a taken name is refused and leaves MEGA unchanged")
  func putBackOntoATakenNameIsRefused() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let client = try await secondClient(harness)
    defer { Task { try? await client.logout() } }
    let budget = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let original = budget.parent
    _ = try await harness.engine.changeItem(
      item: budget.identifier, name: budget.name, destination: .trash)
    let newcomer = try await upload(
      client, name: budget.name, contents: Data("a new file with the old name".utf8),
      in: context.documents)

    let refused = try await refusal {
      try await harness.engine.changeItem(
        item: budget.identifier, name: budget.name, destination: .parent(original))
    }
    #expect(collision(in: refused)?.handle == newcomer.handle)
    #expect(try context.reader.item(budget.identifier)?.inTrash == true)
    let bin = try await client.rubbishNode()
    let inBin = try await client.children(of: bin.handle)
    #expect(inBin.contains { $0.handle == budget.handle })
    let inDocuments = try await client.children(of: context.documents.handle)
    #expect(inDocuments.contains { $0.handle == newcomer.handle && $0.name == budget.name })

    let restored = try await harness.engine.changeItem(
      item: budget.identifier, name: "restored-budget.csv", destination: .parent(original))
    #expect(restored.inTrash == false)
    #expect(restored.name == "restored-budget.csv")
  }

  @Test("UPLOAD-9: a creation whose own node the store lacks is adopted, not bounced")
  func aStoreBlindOwnCreationIsAdopted() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let name = "own-\(UUID().uuidString.prefix(8)).txt"
    let template = UUID().uuidString
    let pendingID = ItemIdentifier.random()
    // The creation started before MEGA made the node, as it does after a crash.
    _ = try ItemStoreWriter(url: harness.engine.storeURL(for: harness.engine.domainIdentifier))
      .beginUpload(
        identifier: pendingID,
        templateIdentifier: template,
        parent: context.documents.identifier,
        name: name,
        kind: .file,
        now: Date(timeIntervalSince1970: 1_700_000_000)
      )
    let pending = try await harness.engine.beginCreation(
      template: template,
      parent: context.documents.identifier,
      name: name,
      kind: .file
    )
    #expect(pending.identifier == pendingID)
    let staged = try stageUpload(
      Data("the app's own upload".utf8), for: pending.identifier, in: harness)
    harness.server.pauseChangeDelivery(for: harness.fixture.account.email)
    let node = try harness.server.createNodeForResumedUpload(
      path: staged, name: name, in: context.documents.handle)
    #expect(try context.reader.item(named: name, parent: context.documents.identifier) == nil)
    let before = harness.server.uploads.uploadRequests(named: name)

    let row = try await harness.engine.upload(
      item: pending.identifier,
      template: template,
      parent: context.documents.identifier,
      name: name,
      kind: .file,
      stagedPath: staged
    )

    #expect(row.identifier == pending.identifier)
    #expect(row.handle == node.handle)
    #expect(
      harness.server.uploads.uploadRequests(named: name) == before,
      "the retry uploaded its own creation a second time")
    let created = try #require(
      try context.reader.item(named: name, parent: context.documents.identifier))
    #expect(created.identifier == pending.identifier)
    #expect(created.handle == node.handle)
  }

  @Test("CONF-10: a same-name node of another size is not this creation")
  func aStoreBlindCreationOfAnotherSizeIsACollision() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let name = "other-\(UUID().uuidString.prefix(8)).txt"
    let template = UUID().uuidString
    let pendingID = ItemIdentifier.random()
    _ = try ItemStoreWriter(url: harness.engine.storeURL(for: harness.engine.domainIdentifier))
      .beginUpload(
        identifier: pendingID,
        templateIdentifier: template,
        parent: context.documents.identifier,
        name: name,
        kind: .file,
        now: Date(timeIntervalSince1970: 1_700_000_000)
      )
    let pending = try await harness.engine.beginCreation(
      template: template,
      parent: context.documents.identifier,
      name: name,
      kind: .file
    )
    let staged = try stageUpload(
      Data("the Mac's copy, much longer than MEGA's".utf8),
      for: pending.identifier, in: harness)
    harness.server.pauseChangeDelivery(for: harness.fixture.account.email)
    let other = Data("MEGA's".utf8)
    let otherPath = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-other-\(UUID().uuidString)")
    try other.write(to: otherPath)
    defer { try? FileManager.default.removeItem(at: otherPath) }
    let node = try harness.server.createNodeForResumedUpload(
      path: otherPath, name: name, in: context.documents.handle)
    let before = harness.server.uploads.uploadRequests(named: name)

    let refused = try await refusal {
      try await harness.engine.upload(
        item: pending.identifier,
        template: template,
        parent: context.documents.identifier,
        name: name,
        kind: .file,
        stagedPath: staged
      )
    }

    #expect(collision(in: refused)?.handle == node.handle)
    #expect(harness.server.uploads.uploadRequests(named: name) == before)
  }

  @Test("UPLOAD-15: another item's running upload keeps its node out of the way")
  // swiftlint:disable:next function_body_length
  func aRunningUploadsNodeIsNotAClash() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let name = "running-\(UUID().uuidString.prefix(8)).txt"
    let aTemplate = UUID().uuidString
    let aPending = try await harness.engine.beginCreation(
      template: aTemplate,
      parent: context.documents.identifier,
      name: name,
      kind: .file
    )
    let aStaged = try stageUpload(
      Data("A's upload".utf8), for: aPending.identifier, in: harness)
    harness.server.uploads.holdNextUpload()
    let aCall = Task {
      try await harness.engine.upload(
        item: aPending.identifier,
        template: aTemplate,
        parent: context.documents.identifier,
        name: name,
        kind: .file,
        stagedPath: aStaged
      )
    }
    #expect(await harness.server.uploads.waitUntilUploadHeld())
    let client = try await secondClient(harness)
    defer { Task { try? await client.logout() } }
    let aNode = try #require(
      try await client.children(of: context.documents.handle)
        .first { $0.name == name })
    #expect(try context.reader.item(handle: aNode.handle) == nil)

    let (bPending, bStaged) = try await startCreation(
      harness, context: context, name: name, contents: Data("B's upload, longer".utf8))
    let before = harness.server.uploads.uploadRequests(named: name)
    let refused = try await refusal {
      try await harness.engine.upload(
        item: bPending.identifier,
        template: bPending.templateIdentifier,
        parent: context.documents.identifier,
        name: name,
        kind: .file,
        stagedPath: bStaged
      )
    }
    #expect(refused as? UploadFailure == .busy)
    #expect(harness.server.uploads.uploadRequests(named: name) == before)
    #expect(
      try context.reader.item(handle: aNode.handle) == nil,
      "the hidden node was adopted")

    harness.server.uploads.releaseUploads()
    let aRow = try await aCall.value
    let renamed = try await harness.engine.changeItem(
      item: aRow.identifier, name: "renamed-\(name)", destination: .parent(aRow.parent))
    #expect(renamed.name == "renamed-\(name)")

    let bRow = try await harness.engine.upload(
      item: bPending.identifier,
      template: bPending.templateIdentifier,
      parent: context.documents.identifier,
      name: name,
      kind: .file,
      stagedPath: bStaged
    )
    #expect(bRow.identifier == bPending.identifier)
    let children = try await client.children(of: context.documents.handle)
    #expect(children.contains { $0.handle == aRow.handle && $0.name == "renamed-\(name)" })
    #expect(children.contains { $0.handle == bRow.handle && $0.name == name })
  }

  @Test("UPLOAD-15: an unclaimed marker keeps its node out of the way")
  // swiftlint:disable:next function_body_length
  func anUnclaimedNodeIsNotAClash() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let name = "marker-\(UUID().uuidString.prefix(8)).txt"
    let aTemplate = UUID().uuidString
    let aPending = try await harness.engine.beginCreation(
      template: aTemplate,
      parent: context.documents.identifier,
      name: name,
      kind: .file
    )
    let aStaged = try stageUpload(
      Data("A's finished upload".utf8), for: aPending.identifier, in: harness)
    let marker = try await finishWithNoCall(
      harness,
      item: aPending.identifier,
      template: aTemplate,
      parent: context.documents.identifier,
      name: name,
      staged: aStaged
    )
    #expect(try context.reader.item(handle: marker.node.handle) == nil)

    let (bPending, bStaged) = try await startCreation(
      harness, context: context, name: name, contents: Data("B's upload, longer".utf8))
    let before = harness.server.uploads.uploadRequests(named: name)
    let refused = try await refusal {
      try await harness.engine.upload(
        item: bPending.identifier,
        template: bPending.templateIdentifier,
        parent: context.documents.identifier,
        name: name,
        kind: .file,
        stagedPath: bStaged
      )
    }
    #expect(refused as? UploadFailure == .busy)
    #expect(harness.server.uploads.uploadRequests(named: name) == before)
    #expect(
      try context.reader.item(handle: marker.node.handle) == nil,
      "the marker's node was adopted")

    // A's retry claims the marker, then the Mac renames A away.
    let aRow = try await harness.engine.upload(
      item: aPending.identifier,
      template: aTemplate,
      parent: context.documents.identifier,
      name: name,
      kind: .file,
      stagedPath: aStaged
    )
    #expect(aRow.handle == marker.node.handle)
    let renamed = try await harness.engine.changeItem(
      item: aRow.identifier, name: "renamed-\(name)", destination: .parent(aRow.parent))
    #expect(renamed.name == "renamed-\(name)")

    let bRow = try await harness.engine.upload(
      item: bPending.identifier,
      template: bPending.templateIdentifier,
      parent: context.documents.identifier,
      name: name,
      kind: .file,
      stagedPath: bStaged
    )
    #expect(bRow.identifier == bPending.identifier)
    let client = try await secondClient(harness)
    defer { Task { try? await client.logout() } }
    let children = try await client.children(of: context.documents.handle)
    #expect(children.contains { $0.handle == aRow.handle && $0.name == "renamed-\(name)" })
    #expect(children.contains { $0.handle == bRow.handle && $0.name == name })
  }
}

// MARK: - Helpers

extension NameCollisionTests {
  private func secondClient(_ harness: Harness) async throws -> FakeMega {
    let client = FakeMega(server: harness.server)
    _ = try await client.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    try await client.fetchNodes { _ in
      // The tests need the tree, not fetch progress.
    }
    return client
  }

  private func upload(
    _ client: FakeMega,
    name: String,
    contents: Data,
    in folder: StoredItem
  ) async throws -> MegaNode {
    try await upload(client, name: name, contents: contents, in: folder.handle)
  }

  private func upload(
    _ client: FakeMega,
    name: String,
    contents: Data,
    in folder: MegaHandle
  ) async throws -> MegaNode {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-clash-\(UUID().uuidString)")
    try contents.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    return try await client.uploadFile(at: url, named: name, in: folder)
  }

  /// One item already in the Rubbish Bin under `name`. A same-name upload in a
  /// Drive folder would make a Version, so the item goes to the bin under a free
  /// name and is renamed there.
  private func placeInBin(
    _ client: FakeMega,
    name: String,
    contents: Data,
    bin: MegaHandle,
    in folder: MegaHandle
  ) async throws -> MegaNode {
    let temporary = "bin-\(UUID().uuidString.prefix(8)).txt"
    let node = try await upload(client, name: temporary, contents: contents, in: folder)
    _ = try await client.move(node.handle, to: bin)
    return try await client.rename(node.handle, to: name)
  }

  private func startCreation(
    _ harness: Harness,
    context: UploadTestContext,
    parent: ItemIdentifier? = nil,
    name: String,
    contents: Data
  ) async throws -> (pending: PendingUpload, staged: URL) {
    let template = UUID().uuidString
    let pending = try await harness.engine.beginCreation(
      template: template,
      parent: parent ?? context.documents.identifier,
      name: name,
      kind: .file
    )
    let staged = try stageUpload(contents, for: pending.identifier, in: harness)
    return (pending, staged)
  }

  /// A row for the MEGA handle, waited for while the change feed delivers it.
  /// Path lookups compare with Swift's `==`, which NFC and NFD spellings pass.
  private func rowWaiting(_ reader: ItemStoreReader, handle: MegaHandle) async throws -> StoredItem
  {
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline {
      if let row = try reader.item(handle: handle) {
        return row
      }
      try await Task.sleep(for: .milliseconds(5))
    }
    throw UploadFailure.itemMissing
  }

  /// Waits until the working-set signal task sleeps on the manual clock.
  private func waitForSleeper(_ clock: ManualKumoClock, timeout: TimeInterval = 10) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if clock.sleeperCount > 0 {
        return
      }
      try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("the signal task never slept on the clock")
  }

  private func refusal(_ body: () async throws -> StoredItem) async throws -> (any Error)? {
    do {
      _ = try await body()
      return nil
    } catch {
      return error
    }
  }

  private func collision(in error: (any Error)?) -> StoredItem? {
    guard let failure = error as? UploadFailure, case .collision(let item) = failure else {
      return nil
    }
    return item
  }
}
