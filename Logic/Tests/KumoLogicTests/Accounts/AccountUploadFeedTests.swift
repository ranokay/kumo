import Foundation
import KumoMegaFake
import Testing

@testable import KumoLogic

/// UPLOAD-10: the node feed's report of Kumo's own upload writes nothing,
/// whether it arrives before or after the call completes, and a crash leaves
/// the held change to the resume reconcile. UPLOAD-11's replay re-clones over a
/// stale staged file.
@Suite("Account upload feed")
struct AccountUploadFeedTests {  // swiftlint:disable:this type_body_length

  @Test(
    "UPLOAD-10: the feed reporting Kumo's own new file changes nothing and requests no download"
  )
  func theFeedReportingAnOwnNewFileChangesNothing() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let record = context.record
    let reader = context.reader
    let documents = context.documents
    let pending = try await harness.engine.beginCreation(
      template: UUID().uuidString,
      parent: documents.identifier,
      name: "own.txt",
      kind: .file
    )
    let row = try await uploadOwnFile(
      "own.txt", for: pending.identifier, template: nil, in: harness, reader: reader)

    let anchor = try reader.anchor()
    let client = try await uploadSecondClient(harness)
    let node = try await client.node(row.handle)
    let writer = try ItemStoreWriter(url: harness.engine.storeURL(for: record.domainIdentifier))
    let written = try writer.applyChanges(
      [MegaNodeChange(node: node, isRemoved: false)],
      now: harness.clock.now
    )

    #expect(written == nil)
    #expect(try reader.anchor() == anchor)
    #expect(harness.manager.downloadRequests.isEmpty)
    #expect(try reader.item(pending.identifier)?.handle == row.handle)
    try? await client.logout()
  }

  @Test(
    "UPLOAD-10: the feed reporting Kumo's own new Version changes nothing with versioning on or off",
    arguments: [true, false]
  )
  func theFeedReportingAnOwnVersionChangesNothing(versioning: Bool) async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let record = context.record
    let reader = context.reader
    let documents = try #require(try reader.item(named: "Documents", parent: nil))
    let original = try #require(try reader.item(at: ["Documents", "budget.csv"]))
    let client = try await uploadSecondClient(harness)
    try await client.setFileVersioning(versioning)

    let contents = Data("a version Kumo uploaded itself".utf8)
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
    #expect(row.handle != original.handle)

    let anchor = try reader.anchor()
    var replayed: [MegaNodeChange] = []
    if versioning {
      replayed.append(
        MegaNodeChange(node: try await client.node(original.handle), isRemoved: false))
    } else {
      replayed.append(
        MegaNodeChange(
          node: uploadVersionNode(
            handle: original.handle, parent: documents.handle, name: original.name,
            kind: .file, size: original.size),
          isRemoved: true
        )
      )
    }
    replayed.append(MegaNodeChange(node: try await client.node(row.handle), isRemoved: false))
    let writer = try ItemStoreWriter(url: harness.engine.storeURL(for: record.domainIdentifier))
    let written = try writer.applyChanges(replayed, now: harness.clock.now)

    #expect(written == nil, "the replayed own Version wrote a journal entry")
    #expect(try reader.anchor() == anchor)
    #expect(try reader.item(original.identifier)?.handle == row.handle)
    #expect(try reader.item(original.identifier)?.identifier == original.identifier)
    #expect(harness.manager.downloadRequests.isEmpty)
    try await client.setFileVersioning(true)
    try? await client.logout()
  }

  @Test(
    "UPLOAD-10: a new file the feed reports before its completion stays out of the journal until the row"
  )
  func aFeedChangeBeforeCompletionWaitsForTheCommit() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let record = context.record
    let reader = context.reader
    let documents = context.documents
    let pending = try await harness.engine.beginCreation(
      template: UUID().uuidString,
      parent: documents.identifier,
      name: "held.txt",
      kind: .file
    )
    let contents = Data("held until the transfer finishes".utf8)
    let staged = try stageUpload(contents, for: pending.identifier, in: harness)
    let anchor = try reader.anchor()

    harness.server.uploads.holdNextUpload()
    let upload = Task {
      try await harness.engine.upload(
        item: pending.identifier,
        template: nil,
        parent: documents.identifier,
        name: "held.txt",
        kind: .file,
        stagedPath: staged
      )
    }
    #expect(await harness.server.uploads.waitUntilUploadHeld())
    #expect(try reader.item(pending.identifier) == nil, "the held change wrote the row")
    #expect(try reader.anchor() == anchor, "the held change took a sequence number")
    #expect(harness.manager.downloadRequests.isEmpty)

    harness.server.uploads.releaseUploads()
    let row = try await upload.value
    #expect(row.identifier == pending.identifier)
    #expect(try reader.item(pending.identifier)?.handle == row.handle)
    #expect(try reader.anchor().sequence == anchor.sequence + 1)
    #expect(harness.manager.downloadRequests.isEmpty)
    _ = record
  }

  @Test(
    "UPLOAD-10: a new Version the feed reports before its completion leaves the old row until the commit",
    arguments: [true, false]
  )
  func aVersionFeedBeforeCompletionWaitsForTheCommit(versioning: Bool) async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let record = context.record
    let reader = context.reader
    let original = try #require(try reader.item(at: ["Documents", "budget.csv"]))
    let client = try await uploadSecondClient(harness)
    try await client.setFileVersioning(versioning)
    let contents = Data("a held version of the file".utf8)
    let staged = try stageUpload(contents, for: original.identifier, in: harness)
    let anchor = try reader.anchor()

    harness.server.uploads.holdNextUpload()
    let upload = Task {
      try await harness.engine.upload(
        item: original.identifier,
        template: nil,
        parent: original.parent,
        name: original.name,
        kind: .file,
        stagedPath: staged
      )
    }
    #expect(await harness.server.uploads.waitUntilUploadHeld())
    #expect(try reader.item(original.identifier) == original, "the feed changed the old row")
    #expect(try reader.anchor() == anchor, "the held change took a sequence number")

    harness.server.uploads.releaseUploads()
    let row = try await upload.value
    #expect(row.identifier == original.identifier)
    #expect(row.handle != original.handle)
    #expect(try reader.item(original.identifier)?.handle == row.handle)
    #expect(try reader.anchor().sequence == anchor.sequence + 1)
    #expect(harness.manager.downloadRequests.isEmpty)
    try await client.setFileVersioning(true)
    try? await client.logout()
    _ = record
  }

  @Test(
    "UPLOAD-11: a replayed create re-clones over the staged file and the newer content wins"
  )
  // swiftlint:disable:next function_body_length
  func aReplayedCloneSupersedesTheStaleUpload() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let record = context.record
    let reader = context.reader
    let documents = context.documents
    let pending = try await harness.engine.beginCreation(
      template: UUID().uuidString,
      parent: documents.identifier,
      name: "slow.txt",
      kind: .file
    )
    let firstContents = Data(repeating: 0x41, count: 32)
    let firstStaged = try stageUpload(firstContents, for: pending.identifier, in: harness)

    harness.server.uploads.holdNextUpload()
    let stale = Task {
      try await harness.engine.upload(
        item: pending.identifier,
        template: nil,
        parent: documents.identifier,
        name: "slow.txt",
        kind: .file,
        stagedPath: firstStaged
      )
    }
    #expect(await harness.server.uploads.waitUntilUploadHeld())

    // The system's retried createItem clones the source again, over the stale
    // clone. The app must upload the current bytes, not the old ones.
    let secondContents = Data(repeating: 0x42, count: 64)
    try FileManager.default.removeItem(at: firstStaged)
    try secondContents.write(to: firstStaged)

    let current = try await harness.engine.upload(
      item: pending.identifier,
      template: nil,
      parent: documents.identifier,
      name: "slow.txt",
      kind: .file,
      stagedPath: firstStaged
    )
    #expect(current.size == Int64(secondContents.count))
    #expect(current.identifier == pending.identifier)

    harness.server.uploads.releaseUploads()
    #expect(
      harness.server.uploads.cancelledUploads >= 1,
      "superseding did not cancel the older SDK upload")
    let staleResult = try await stale.value
    #expect(staleResult == current, "the stale upload won the call")
    #expect(try reader.item(pending.identifier)?.size == Int64(secondContents.count))

    let client = try await uploadSecondClient(harness)
    let children = try await client.children(of: documents.handle)
    let node = try #require(children.first { $0.name == "slow.txt" })
    #expect(node.handle == current.handle)
    #expect(node.size == Int64(secondContents.count))
    try? await client.logout()
    _ = record
  }

  @Test(
    "UPLOAD-10: a cancel that lands during a supersede keeps the held changes until the commit"
  )
  // swiftlint:disable:next function_body_length
  func aCancelDuringSupersedeKeepsTheHeldChanges() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let reader = context.reader
    let documents = context.documents
    let name = "shared.txt"
    let oldContents = Data("first!".utf8)
    let template = UUID().uuidString
    let pending = try await harness.engine.beginCreation(
      template: template,
      parent: documents.identifier,
      name: name,
      kind: .file
    )
    let item = pending.identifier
    let staged = try stageUpload(oldContents, for: item, in: harness)

    // Start a creation whose own node change is held, then let another writer
    // make a same-name node that the old claim also holds.
    harness.server.uploads.holdNextUpload()
    let oldTask = Task {
      try await harness.engine.upload(
        item: item,
        template: template,
        parent: documents.identifier,
        name: name,
        kind: .file,
        stagedPath: staged
      )
    }
    #expect(await harness.server.uploads.waitUntilUploadHeld())
    let client = try await uploadSecondClient(harness)
    let foreignSource = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-foreign-\(UUID().uuidString).txt")
    try oldContents.write(to: foreignSource)
    defer { try? FileManager.default.removeItem(at: foreignSource) }
    let foreign = try await client.uploadFile(
      at: foreignSource, named: name, in: documents.handle)
    #expect(try reader.item(at: ["Documents", name]) == nil)

    // A newer save supersedes. The older transfer is cancelled and the new
    // claim inherits everything the old one held.
    let newContents = Data("second and longer".utf8)
    try FileManager.default.removeItem(at: staged)
    try newContents.write(to: staged)
    harness.server.uploads.holdNextUpload()
    let newTask = Task {
      try await harness.engine.upload(
        item: item,
        template: template,
        parent: documents.identifier,
        name: name,
        kind: .file,
        stagedPath: staged
      )
    }
    let deadline = Date().addingTimeInterval(5)
    while harness.server.uploads.heldUploads < 2, Date() < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(harness.server.uploads.cancelledUploads >= 1)
    #expect(
      try reader.item(at: ["Documents", name]) == nil,
      "a held change escaped before the newer run committed")

    harness.server.uploads.releaseUploads()
    let oldResult = try await oldTask.value
    let newResult = try await newTask.value
    #expect(oldResult == newResult)
    #expect(oldResult.handle == newResult.handle)
    #expect(oldResult.size == Int64(newContents.count))
    #expect(try reader.item(at: ["Documents", name])?.handle == newResult.handle)
    #expect(foreign.handle != newResult.handle)
    try? await client.logout()
  }
}
