import Foundation
import Testing

@testable import KumoLogic

/// UPLOAD-16: `deleteItem` waits for an upload, then moves its last save to the
/// Rubbish Bin, whether the upload was claimed or finished with no call.
@Suite("Account upload delete")
struct AccountUploadDeleteTests {
  @Test("UPLOAD-16: a delete trashes the node a finished upload left unclaimed")
  func aDeleteTrashesAnUnclaimedNode() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let reader = context.reader
    let documents = context.documents
    let pending = try await harness.engine.beginCreation(
      template: UUID().uuidString,
      parent: documents.identifier,
      name: "deleted.txt",
      kind: .file
    )
    let contents = Data("the last save".utf8)
    let staged = try stageUpload(contents, for: pending.identifier, in: harness)
    let marker = try await finishWithNoCall(
      harness, item: pending.identifier, template: nil, parent: documents.identifier,
      name: "deleted.txt", staged: staged)

    try await harness.engine.deleteItem(item: pending.identifier, recursive: false)

    let bin = harness.server.rubbishBinHandles(for: harness.fixture.account.email)
    #expect(bin.contains(marker.node.handle))
    let row = try #require(try reader.item(pending.identifier))
    #expect(row.inTrash)
    #expect(row.handle == marker.node.handle)
    #expect(try reader.unclaimedUpload(identifier: pending.identifier) == nil)
  }

  @Test("UPLOAD-16: a delete trashes an edit's finished node, not the row's old handle")
  func aDeleteTrashesTheFinishedEdit() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let reader = context.reader
    let original = try #require(try reader.item(at: ["Documents", "budget.csv"]))
    let staged = try stageUpload(
      Data("the edit that finished with no call".utf8), for: original.identifier, in: harness)
    let marker = try await finishWithNoCall(
      harness, item: original.identifier, template: nil, parent: original.parent,
      name: original.name, staged: staged)

    try await harness.engine.deleteItem(item: original.identifier, recursive: false)

    let row = try #require(try reader.item(original.identifier))
    #expect(row.inTrash)
    #expect(row.handle == marker.node.handle)
    #expect(row.handle != original.handle)
    #expect(
      harness.server.rubbishBinHandles(for: harness.fixture.account.email)
        .contains(marker.node.handle))
  }

  @Test("UPLOAD-16: a delete whose source MEGA already removed drops its row")
  func aDeleteDropsARowWhoseSourceIsGone() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let reader = context.reader
    let original = try #require(try reader.item(at: ["Documents", "budget.csv"]))
    let staged = try stageUpload(
      Data("the edit whose node MEGA lost".utf8), for: original.identifier, in: harness)
    let marker = try await finishWithNoCall(
      harness, item: original.identifier, template: nil, parent: original.parent,
      name: original.name, staged: staged)
    harness.server.forgetNode(marker.node.handle, for: harness.fixture.account.email)

    try await harness.engine.deleteItem(item: original.identifier, recursive: false)

    #expect(try reader.item(original.identifier) == nil)
    #expect(try reader.unclaimedUpload(identifier: original.identifier) == nil)
  }

  @Test("UPLOAD-16: a stale Rubbish Bin keeps the marker and its row")
  func aStaleRubbishBinKeepsTheMarker() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let reader = context.reader
    let original = try #require(try reader.item(at: ["Documents", "budget.csv"]))
    let staged = try stageUpload(
      Data("the edit a stale bin cannot trash".utf8), for: original.identifier, in: harness)
    let marker = try await finishWithNoCall(
      harness, item: original.identifier, template: nil, parent: original.parent,
      name: original.name, staged: staged)
    harness.server.forgetNode(
      harness.fixture.rubbishNode.handle, for: harness.fixture.account.email)

    await #expect(throws: UploadFailure.trashUnavailable) {
      try await harness.engine.deleteItem(item: original.identifier, recursive: false)
    }
    #expect(try reader.item(original.identifier) != nil)
    #expect(
      try reader.unclaimedUpload(identifier: original.identifier)?.node.handle == marker.node.handle
    )
  }

  @Test("UPLOAD-11: a save whose parent is the Trash uploads and stays in the Rubbish Bin")
  func aSaveInTheTrashStaysThere() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let reader = context.reader
    let original = try #require(try reader.item(at: ["Documents", "budget.csv"]))
    try await harness.engine.deleteItem(item: original.identifier, recursive: false)
    let trashed = try #require(try reader.item(original.identifier))
    #expect(trashed.inTrash)

    let contents = Data("the save made after the file reached the Trash".utf8)
    let staged = try stageUpload(contents, for: original.identifier, in: harness)
    let row = try await harness.engine.upload(
      item: original.identifier,
      template: nil,
      parent: nil,
      name: original.name,
      destination: .trash,
      targetDestination: .trash,
      kind: .file,
      stagedPath: staged
    )
    #expect(row.inTrash)
    #expect(row.size == Int64(contents.count))
    #expect(
      harness.server.rubbishBinHandles(for: harness.fixture.account.email)
        .contains(row.handle))
    #expect(try reader.item(original.identifier)?.inTrash == true)
  }

  @Test("UPLOAD-16: a delete waits for a running upload whose call timed out")
  func aDeleteWaitsForARunningUpload() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let reader = context.reader
    let documents = context.documents
    let pending = try await harness.engine.beginCreation(
      template: UUID().uuidString,
      parent: documents.identifier,
      name: "busy.txt",
      kind: .file
    )
    let staged = try stageUpload(Data("still uploading".utf8), for: pending.identifier, in: harness)
    harness.server.uploads.holdNextUpload()
    let upload = Task {
      try await harness.engine.upload(
        item: pending.identifier,
        template: nil,
        parent: documents.identifier,
        name: "busy.txt",
        kind: .file,
        stagedPath: staged
      )
    }
    #expect(await harness.server.uploads.waitUntilUploadHeld())
    try await advance(harness.clock, pastTimerOf: AccountUploads.uploadIdleTimeout)
    let failed = ResultFlag()
    Task {
      do { _ = try await upload.value } catch { failed.fail(error) }
    }
    #expect(await poll { failed.isFailed })

    let deletion = Task {
      try await harness.engine.deleteItem(item: pending.identifier, recursive: false)
    }
    try await Task.sleep(for: .milliseconds(150))
    #expect(
      harness.server.rubbishBinHandles(for: harness.fixture.account.email).isEmpty,
      "the delete trashed the item before the upload finished")
    #expect(try reader.item(pending.identifier) == nil)

    harness.server.uploads.releaseUploads()
    try await deletion.value
    let row = try #require(try reader.item(pending.identifier))
    #expect(row.inTrash)
    #expect(
      harness.server.rubbishBinHandles(for: harness.fixture.account.email).contains(row.handle))
  }
}
