import Foundation
import KumoMegaFake
import Testing

@testable import KumoLogic

/// ADR-0012's create path: a new file or folder uploads, a creation replayed
/// with its template keeps its identifier, and a content-less change times out
/// at ten seconds while its request carries on (UPLOAD-8, UPLOAD-9, UPLOAD-11,
/// UPLOAD-12).
@Suite("Account uploads")
struct AccountUploadTests {

  @Test("UPLOAD-8: a new file uploads, its row holds MEGA's handle, and it reports progress")
  func aNewFileUploads() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let record = context.record
    let reader = context.reader
    let documents = context.documents
    let template = UUID().uuidString
    let pending = try await harness.engine.beginCreation(
      template: template,
      parent: documents.identifier,
      name: "notes.txt",
      kind: .file
    )
    let contents = Data("a new file from the Mac".utf8)
    let staged = try stageUpload(contents, for: pending.identifier, in: harness)
    let progress = UploadProgressRecorder()

    let row = try await harness.engine.upload(
      item: pending.identifier,
      template: template,
      parent: documents.identifier,
      name: "notes.txt",
      kind: .file,
      stagedPath: staged,
      options: .init(progress: progress.record)
    )

    #expect(row.identifier == pending.identifier)
    #expect(row.name == "notes.txt")
    #expect(row.parent == documents.identifier)
    #expect(row.kind == .file)
    #expect(row.size == Int64(contents.count))
    #expect(try reader.item(pending.identifier) == row)
    #expect(try reader.pendingUpload(templateIdentifier: template) == nil)
    #expect(!FileManager.default.fileExists(atPath: staged.path), "the staged clone survived")

    let client = try await uploadSecondClient(harness)
    let children = try await client.children(of: documents.handle)
    let node = try #require(children.first { $0.handle == row.handle })
    #expect(node.size == Int64(contents.count))
    #expect(node.name == "notes.txt")
    #expect(
      progress.events.map(\.transferred) == progress.events.map(\.transferred).sorted(),
      "upload progress went backwards")
    #expect(progress.events.last?.transferred == Int64(contents.count))
    #expect(progress.events.last?.total == Int64(contents.count))
    try? await client.logout()
    _ = record
  }

  @Test("UPLOAD-9: a creation replayed with the same template finds the same row")
  func aReplayedCreationKeepsItsIdentifier() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let record = context.record
    let reader = context.reader
    let documents = context.documents
    let template = UUID().uuidString

    let first = try await harness.engine.beginCreation(
      template: template,
      parent: documents.identifier,
      name: "replayed.txt",
      kind: .file
    )
    let second = try await harness.engine.beginCreation(
      template: template,
      parent: documents.identifier,
      name: "replayed.txt",
      kind: .file
    )
    #expect(first.identifier == second.identifier)
    #expect(
      try reader.pendingUpload(templateIdentifier: template)?.identifier == first.identifier)

    // A crash restarts the app: the row lives in the store, not in memory.
    let restarted = try makeHarness(
      directory: harness.directory,
      domainIdentifier: harness.engine.domainIdentifier,
      options: HarnessOptions(
        server: harness.server,
        sessions: harness.sessions,
        manager: harness.manager,
      )
    )
    try await restarted.engine.resume(record)
    let third = try await restarted.engine.beginCreation(
      template: template,
      parent: documents.identifier,
      name: "replayed.txt",
      kind: .file
    )
    #expect(third.identifier == first.identifier)
    #expect(third.templateIdentifier == template)
  }

  @Test("UPLOAD-11: a saved edit uploads a new Version and keeps the identifier")
  func aSavedEditUploadsANewVersion() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let record = context.record
    let reader = context.reader
    let original = try #require(try reader.item(at: ["Documents", "budget.csv"]))
    let contents = Data("an edit saved over the old version".utf8)
    let staged = try stageUpload(contents, for: original.identifier, in: harness)

    let row = try await harness.engine.upload(
      item: original.identifier,
      template: nil,
      parent: original.parent,
      name: original.name,
      kind: .file,
      stagedPath: staged
    )

    #expect(row.identifier == original.identifier)
    #expect(row.handle != original.handle, "the new Version kept its handle")
    #expect(row.size == Int64(contents.count))
    #expect(try reader.item(original.identifier)?.handle == row.handle)

    let client = try await uploadSecondClient(harness)
    let documents = try #require(try reader.item(named: "Documents", parent: nil))
    let versions = try await client.children(of: documents.handle)
    let current = try #require(versions.first { $0.name == "budget.csv" })
    #expect(current.handle == row.handle, "MEGA has another current Version")
    let old = try await client.node(original.handle)
    #expect(old.parent == row.handle, "MEGA did not keep the earlier Version")
    try? await client.logout()
    _ = record
  }

  @Test("UPLOAD-12: a new folder uploads")
  func aNewFolderUploads() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let record = context.record
    let reader = context.reader
    let documents = context.documents
    let template = UUID().uuidString
    let pending = try await harness.engine.beginCreation(
      template: template,
      parent: documents.identifier,
      name: "New Folder",
      kind: .folder
    )

    let row = try await harness.engine.upload(
      item: pending.identifier,
      template: template,
      parent: documents.identifier,
      name: "New Folder",
      kind: .folder,
      stagedPath: nil
    )

    #expect(row.identifier == pending.identifier)
    #expect(row.kind == .folder)
    #expect(row.name == "New Folder")
    #expect(try reader.item(pending.identifier) == row)
    #expect(try reader.pendingUpload(templateIdentifier: template) == nil)

    let client = try await uploadSecondClient(harness)
    let children = try await client.children(of: documents.handle)
    #expect(children.contains { $0.handle == row.handle && $0.kind == .folder })
    try? await client.logout()
    _ = record
  }

  @Test(
    "UPLOAD-12: a folder MEGA hasn't answered in ten seconds fails its call while the request carries on, and the retry completes"
  )
  func aFolderTimeoutLeavesTheRequestRunning() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let record = context.record
    let reader = context.reader
    let documents = context.documents
    let template = UUID().uuidString
    let pending = try await harness.engine.beginCreation(
      template: template,
      parent: documents.identifier,
      name: "Slow Folder",
      kind: .folder
    )
    harness.server.uploads.holdCreateFolder(named: "Slow Folder")

    let first = Task {
      try await harness.engine.upload(
        item: pending.identifier,
        template: template,
        parent: documents.identifier,
        name: "Slow Folder",
        kind: .folder,
        stagedPath: nil
      )
    }
    #expect(await harness.server.uploads.waitUntilCreateFolderHeld(named: "Slow Folder"))
    try await advance(harness.clock, pastTimerOf: AccountUploads.contentlessTimeout)

    var firstError: (any Error)?
    do { _ = try await first.value } catch { firstError = error }
    #expect(firstError as? UploadFailure == .serverUnreachable)
    #expect(try reader.item(pending.identifier) == nil, "the timed-out call wrote a row")

    // The request carries on. The retry attaches to it instead of sending a
    // second one.
    let retry = Task {
      try await harness.engine.upload(
        item: pending.identifier,
        template: template,
        parent: documents.identifier,
        name: "Slow Folder",
        kind: .folder,
        stagedPath: nil
      )
    }
    // The retry needs this long to attach to the running request. The count
    // was already 1, so the check is that the retry sent no second one.
    try await Task.sleep(for: .milliseconds(50))
    #expect(harness.server.uploads.createFolderRequests(named: "Slow Folder") == 1)

    harness.server.uploads.releaseCreateFolders()
    let row = try await retry.value
    #expect(row.identifier == pending.identifier)
    #expect(row.kind == .folder)
    #expect(harness.server.uploads.createFolderRequests(named: "Slow Folder") == 1)
    _ = record
  }

  @Test(
    "UPLOAD-12: a folder replayed after its commit keeps its identifier and asks MEGA once"
  )
  func aFolderReplayAfterCommitKeepsItsIdentifier() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let reader = context.reader
    let documents = context.documents
    let template = UUID().uuidString
    let pending = try await harness.engine.beginCreation(
      template: template,
      parent: documents.identifier,
      name: "Once",
      kind: .folder
    )
    harness.server.uploads.holdCreateFolder(named: "Once")
    let first = Task {
      try await harness.engine.upload(
        item: pending.identifier,
        template: template,
        parent: documents.identifier,
        name: "Once",
        kind: .folder,
        stagedPath: nil
      )
    }
    #expect(await harness.server.uploads.waitUntilCreateFolderHeld(named: "Once"))
    try await advance(harness.clock, pastTimerOf: AccountUploads.contentlessTimeout)
    var firstError: (any Error)?
    do { _ = try await first.value } catch { firstError = error }
    #expect(firstError as? UploadFailure == .serverUnreachable)

    harness.server.uploads.releaseCreateFolders()
    let marker = try #require(await waitForUnclaimed(reader, pending.identifier))
    #expect(marker.identifier == pending.identifier)
    #expect(try reader.item(pending.identifier) == nil, "the unclaimed folder reached the store")

    // The system retries the creation after the upload finished with no call.
    // The retry gets the same identifier and row, and MEGA sees one createFolder.
    let replayed = try await harness.engine.beginCreation(
      template: template,
      parent: documents.identifier,
      name: "Once",
      kind: .folder
    )
    #expect(replayed.identifier == pending.identifier)
    let row = try await harness.engine.upload(
      item: replayed.identifier,
      template: template,
      parent: documents.identifier,
      name: "Once",
      kind: .folder,
      stagedPath: nil
    )
    #expect(row.identifier == pending.identifier)
    #expect(row.handle == marker.node.handle)
    #expect(try reader.item(pending.identifier) == row)
    #expect(harness.server.uploads.createFolderRequests(named: "Once") == 1)
  }

  @Test(
    "CONF-10: a same-name file that predates the creation is a collision, never adopted"
  )
  func aSameNameFileThatPredatesTheCreationIsRefused() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let reader = context.reader
    let documents = context.documents
    let name = "report.pdf"
    let client = try await uploadSecondClient(harness)
    let oldContents = Data("MEGA's older report".utf8)
    let oldSource = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-old-\(UUID().uuidString).pdf")
    try oldContents.write(to: oldSource)
    defer { try? FileManager.default.removeItem(at: oldSource) }
    let old = try await client.uploadFile(
      at: oldSource, named: name, in: documents.handle)
    let oldRow = try #require(await waitForRow(reader, ["Documents", name]))
    #expect(oldRow.handle == old.handle)

    let template = UUID().uuidString
    let pending = try await harness.engine.beginCreation(
      template: template,
      parent: documents.identifier,
      name: name,
      kind: .file
    )
    let userContents = Data("the user's new report, longer than MEGA's".utf8)
    let staged = try stageUpload(userContents, for: pending.identifier, in: harness)
    let uploadsBefore = harness.server.uploads.uploadRequests(named: name)

    do {
      _ = try await harness.engine.upload(
        item: pending.identifier,
        template: template,
        parent: documents.identifier,
        name: name,
        kind: .file,
        stagedPath: staged
      )
      Issue.record("the creation uploaded over MEGA's file")
    } catch UploadFailure.collision(let existing) {
      #expect(existing.identifier == oldRow.identifier)
      #expect(existing.handle == old.handle)
    }

    // A collision is ADR-0005's normal answer, not a failed upload: no Failed
    // row and no "Couldn't upload" notification.
    #expect(try reader.failedCall(identifier: pending.identifier) == nil)
    #expect(uploadFailureNotifications(harness).isEmpty)

    #expect(
      harness.server.uploads.uploadRequests(named: name) == uploadsBefore,
      "the refused creation started an upload")
    let children = try await client.children(of: documents.handle)
    #expect(children.filter { $0.name == name }.count == 1)
    #expect(try reader.item(pending.identifier) == nil)
    try? await client.logout()
  }
}
