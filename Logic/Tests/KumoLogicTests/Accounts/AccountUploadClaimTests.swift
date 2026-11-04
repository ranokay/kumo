import Foundation
import Testing

@testable import KumoLogic

// The claim rules share one fixture and read best together.
// swiftlint:disable file_length
/// UPLOAD-15: every retry path applies the call's name and parent, claims the
/// marker once and leaves no marker behind.
@Suite("Account upload claims")
struct AccountUploadClaimTests {  // swiftlint:disable:this type_body_length
  @Test("UPLOAD-15: a creation retry claims and renames in one journal entry")
  func aCreationRetryClaimsAndRenames() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let reader = context.reader
    let documents = context.documents
    let template = UUID().uuidString
    let pending = try await harness.engine.beginCreation(
      template: template,
      parent: documents.identifier,
      name: "old-name.txt",
      kind: .file
    )
    let staged = try stageUpload(
      Data("claim and rename".utf8), for: pending.identifier, in: harness)
    _ = try await finishWithNoCall(
      harness, item: pending.identifier, template: template, parent: documents.identifier,
      name: "old-name.txt", staged: staged)
    let anchor = try reader.anchor()

    let replayed = try await harness.engine.beginCreation(
      template: template,
      parent: documents.identifier,
      name: "new-name.txt",
      kind: .file
    )
    #expect(replayed.identifier == pending.identifier)
    let row = try await harness.engine.upload(
      item: replayed.identifier,
      template: template,
      parent: documents.identifier,
      name: "new-name.txt",
      kind: .file,
      stagedPath: staged
    )
    #expect(row.name == "new-name.txt")
    #expect(try reader.anchor().sequence == anchor.sequence + 1)
    #expect(try reader.unclaimedUpload(identifier: pending.identifier) == nil)
    let client = try await uploadSecondClient(harness)
    let children = try await client.children(of: documents.handle)
    #expect(children.contains { $0.handle == row.handle && $0.name == "new-name.txt" })
    try? await client.logout()
  }

  @Test("UPLOAD-15: an edit retry claims and renames under its own upload target")
  func anEditRetryClaimsAndRenames() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let reader = context.reader
    let documents = context.documents
    let original = try #require(try reader.item(at: ["Documents", "budget.csv"]))
    let staged = try stageUpload(
      Data("an edit and a rename".utf8), for: original.identifier, in: harness)
    _ = try await finishWithNoCall(
      harness, item: original.identifier, template: nil, parent: original.parent,
      name: original.name, staged: staged)
    let anchor = try reader.anchor()

    let row = try await harness.engine.upload(
      item: original.identifier,
      template: nil,
      parent: original.parent,
      name: "renamed.csv",
      targetParent: original.parent,
      targetName: original.name,
      kind: .file,
      stagedPath: staged
    )
    #expect(row.identifier == original.identifier)
    #expect(row.name == "renamed.csv")
    #expect(try reader.anchor().sequence == anchor.sequence + 1)
    #expect(try reader.unclaimedUpload(identifier: original.identifier) == nil)

    let client = try await uploadSecondClient(harness)
    let children = try await client.children(of: documents.handle)
    let node = try #require(children.first { $0.handle == row.handle })
    #expect(node.name == "renamed.csv")
    try? await client.logout()
  }

  @Test("UPLOAD-15: later unclaimed Versions keep the row's original handle hidden")
  // swiftlint:disable:next function_body_length
  func laterMarkersKeepTheRowsHandleHidden() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let reader = context.reader
    let original = try #require(try reader.item(at: ["Documents", "budget.csv"]))
    let anchor = try reader.anchor()
    let staged = try stageUpload(
      Data("the first unclaimed Version".utf8), for: original.identifier, in: harness)
    let first = try await finishWithNoCall(
      harness, item: original.identifier, template: nil, parent: original.parent,
      name: original.name, staged: staged)

    let secondContents = Data("the second unclaimed Version is longer".utf8)
    try secondContents.write(to: staged)
    _ = try await finishWithNoCall(
      harness, item: original.identifier, template: nil, parent: original.parent,
      name: original.name, staged: staged)
    // The helper can still see the first marker while the second run finishes;
    // wait for the marker the latest content produced.
    let deadline = Date().addingTimeInterval(3)
    var second = try #require(try reader.unclaimedUpload(identifier: original.identifier))
    while second.node.handle == first.node.handle, Date() < deadline {
      try await Task.sleep(for: .milliseconds(10))
      second = try #require(try reader.unclaimedUpload(identifier: original.identifier))
    }
    #expect(second.node.handle != first.node.handle)
    #expect(second.node.size == Int64(secondContents.count))
    // Every marker keeps the row's H0, not the previous marker's node.
    #expect(second.oldHandle == original.handle)

    try await harness.engine.forceReload()
    #expect(try reader.anchor().sequence == anchor.sequence)
    #expect(try reader.item(original.identifier)?.handle == original.handle)
    #expect(try reader.item(original.identifier)?.size == original.size)

    // A feed change for H0, which MEGA no longer lists as current, must not
    // remove the row either.
    let removedOld = MegaNode(
      handle: original.handle,
      parent: context.documents.handle,
      name: original.name,
      kind: .file,
      size: original.size,
      creationDate: original.creationDate,
      modificationDate: original.modificationDate,
      fingerprint: original.fingerprint
    )
    harness.server.deliverChange(
      MegaNodeChangeBatch(changes: [MegaNodeChange(node: removedOld, isRemoved: true)]),
      for: harness.fixture.account.email
    )
    try await Task.sleep(for: .milliseconds(100))
    #expect(try reader.anchor().sequence == anchor.sequence)
    #expect(try reader.item(original.identifier)?.handle == original.handle)

    // The latest marker's content claims it and writes one journal entry.
    let row = try await harness.engine.upload(
      item: original.identifier,
      template: nil,
      parent: original.parent,
      name: original.name,
      kind: .file,
      stagedPath: staged
    )
    #expect(row.handle == second.node.handle)
    #expect(row.size == Int64(secondContents.count))
    #expect(try reader.anchor().sequence == anchor.sequence + 1)
    #expect(try reader.unclaimedUpload(identifier: original.identifier) == nil)
  }

  @Test("UPLOAD-15: a stale marker stays hidden until the new content commits")
  func aStaleMarkerStaysHidden() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let reader = context.reader
    let documents = context.documents
    let template = UUID().uuidString
    let pending = try await harness.engine.beginCreation(
      template: template,
      parent: documents.identifier,
      name: "hidden-until-commit.txt",
      kind: .file
    )
    let staged = try stageUpload(Data("first".utf8), for: pending.identifier, in: harness)
    let marker = try await finishWithNoCall(
      harness, item: pending.identifier, template: template,
      parent: documents.identifier, name: "hidden-until-commit.txt", staged: staged)
    let anchor = try reader.anchor()

    let newer = Data("the newer save is longer than the first".utf8)
    try newer.write(to: staged)
    harness.server.uploads.holdNextUpload()
    let call = Task {
      try await harness.engine.upload(
        item: pending.identifier,
        template: template,
        parent: documents.identifier,
        name: "hidden-until-commit.txt",
        kind: .file,
        stagedPath: staged
      )
    }
    #expect(await harness.server.uploads.waitUntilUploadHeld())
    #expect(try reader.anchor().sequence == anchor.sequence, "the new upload changed the journal")
    #expect(try reader.item(pending.identifier) == nil)
    #expect(try reader.unclaimedUpload(identifier: pending.identifier) == marker)

    harness.server.uploads.releaseUploads()
    let row = try await call.value
    #expect(row.size == Int64(newer.count))
    #expect(try reader.anchor().sequence == anchor.sequence + 1)
    #expect(try reader.unclaimedUpload(identifier: pending.identifier) == nil)
  }

  @Test("UPLOAD-15: a failed call leaves the stale marker in place")
  func aFailedCallKeepsTheMarker() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let reader = context.reader
    let documents = context.documents
    let pending = try await harness.engine.beginCreation(
      template: UUID().uuidString,
      parent: documents.identifier,
      name: "still-hidden.txt",
      kind: .file
    )
    let staged = try stageUpload(Data("first".utf8), for: pending.identifier, in: harness)
    let marker = try await finishWithNoCall(
      harness, item: pending.identifier, template: nil,
      parent: documents.identifier, name: "still-hidden.txt", staged: staged)
    try Data("newer".utf8).write(to: staged)
    var failure: (any Error)?
    do {
      _ = try await harness.engine.upload(
        item: pending.identifier,
        template: nil,
        parent: documents.identifier,
        name: "still-hidden.txt",
        kind: .file,
        stagedPath: harness.uploadsDirectory.appendingPathComponent("not-this-item")
      )
    } catch {
      failure = error
    }
    #expect(failure as? UploadFailure == .invalidStagingPath)
    #expect(try reader.unclaimedUpload(identifier: pending.identifier) == marker)
    #expect(try reader.item(pending.identifier) == nil)
  }

  @Test("UPLOAD-15: a claim keeps a rename another writer made while the marker waited")
  func aClaimKeepsASecondWritersRename() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let reader = context.reader
    let documents = context.documents
    let pending = try await harness.engine.beginCreation(
      template: UUID().uuidString,
      parent: documents.identifier,
      name: "before-rename.txt",
      kind: .file
    )
    let staged = try stageUpload(Data("claim me".utf8), for: pending.identifier, in: harness)
    let marker = try await finishWithNoCall(
      harness, item: pending.identifier, template: nil,
      parent: documents.identifier, name: "before-rename.txt", staged: staged)

    let writer = try await uploadSecondClient(harness)
    let renamed = try await writer.rename(marker.node.handle, to: "renamed-elsewhere.txt")
    #expect(renamed.name == "renamed-elsewhere.txt")
    try? await writer.logout()

    let row = try await harness.engine.upload(
      item: pending.identifier,
      template: nil,
      parent: documents.identifier,
      name: "before-rename.txt",
      kind: .file,
      stagedPath: staged
    )
    #expect(row.handle == marker.node.handle)
    #expect(row.name == "renamed-elsewhere.txt", "the claim renamed MEGA's newer state back")
    #expect(try reader.item(pending.identifier)?.name == "renamed-elsewhere.txt")
    #expect(try reader.unclaimedUpload(identifier: pending.identifier) == nil)
  }

  @Test("UPLOAD-15: a claim on a node another writer removed uploads the content again")
  func aClaimOnARemovedNodeUploadsAgain() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let reader = context.reader
    let documents = context.documents
    let pending = try await harness.engine.beginCreation(
      template: UUID().uuidString,
      parent: documents.identifier,
      name: "removed-elsewhere.txt",
      kind: .file
    )
    let contents = Data("upload me again".utf8)
    let staged = try stageUpload(contents, for: pending.identifier, in: harness)
    let marker = try await finishWithNoCall(
      harness, item: pending.identifier, template: nil,
      parent: documents.identifier, name: "removed-elsewhere.txt", staged: staged)

    let writer = try await uploadSecondClient(harness)
    try await writer.remove(marker.node.handle)
    try? await writer.logout()

    let row = try await harness.engine.upload(
      item: pending.identifier,
      template: nil,
      parent: documents.identifier,
      name: "removed-elsewhere.txt",
      kind: .file,
      stagedPath: staged
    )
    #expect(row.handle != marker.node.handle)
    #expect(row.size == Int64(contents.count))
    #expect(try reader.unclaimedUpload(identifier: pending.identifier) == nil)
    #expect(harness.server.uploads.uploadRequests(named: "removed-elsewhere.txt") == 2)
  }

  @Test("UPLOAD-15: a same-size save 1 ms newer is not the marker's content")
  func aSameSizeNewerSaveIsStale() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let reader = context.reader
    let documents = context.documents
    let pending = try await harness.engine.beginCreation(
      template: UUID().uuidString,
      parent: documents.identifier,
      name: "same-bytes.txt",
      kind: .file
    )
    let contents = Data(repeating: 0x41, count: 32)
    let staged = try stageUpload(contents, for: pending.identifier, in: harness)
    let stamp = try uploadStamp(staged)
    let originalDate = try #require(
      FileManager.default.attributesOfItem(atPath: staged.path)[.modificationDate] as? Date)
    let marker = try await finishWithNoCall(
      harness, item: pending.identifier, template: nil,
      parent: documents.identifier, name: "same-bytes.txt", staged: staged)
    #expect(marker.stamp == stamp, "the marker lost the stamp's precision")

    let newer = Data(repeating: 0x42, count: 32)
    try newer.write(to: staged)
    try FileManager.default.setAttributes(
      [.modificationDate: originalDate.addingTimeInterval(0.001)],
      ofItemAtPath: staged.path)
    let row = try await harness.engine.upload(
      item: pending.identifier,
      template: nil,
      parent: documents.identifier,
      name: "same-bytes.txt",
      kind: .file,
      stagedPath: staged
    )
    #expect(row.size == 32)
    #expect(harness.server.uploads.uploadRequests(named: "same-bytes.txt") == 2)
    #expect(try reader.unclaimedUpload(identifier: pending.identifier) == nil)
    let client = try await uploadSecondClient(harness)
    let children = try await client.children(of: documents.handle)
    #expect(children.contains { $0.handle == row.handle && $0.size == 32 })
    try? await client.logout()
  }

  @Test("UPLOAD-15: the 24-hour sweep skips an item whose new upload is running")
  func aSweepSkipsARunningUpload() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let reader = context.reader
    let documents = context.documents
    let pending = try await harness.engine.beginCreation(
      template: UUID().uuidString,
      parent: documents.identifier,
      name: "still-uploading.txt",
      kind: .file
    )
    let staged = try stageUpload(Data("first".utf8), for: pending.identifier, in: harness)
    let marker = try await finishWithNoCall(
      harness, item: pending.identifier, template: nil,
      parent: documents.identifier, name: "still-uploading.txt", staged: staged)
    try Data("the newer save is longer".utf8).write(to: staged)
    harness.server.uploads.holdNextUpload()
    let call = Task {
      try await harness.engine.upload(
        item: pending.identifier,
        template: nil,
        parent: documents.identifier,
        name: "still-uploading.txt",
        kind: .file,
        stagedPath: staged
      )
    }
    #expect(await harness.server.uploads.waitUntilUploadHeld())
    harness.clock.advance(by: AccountUploads.strayLifetime + 1)
    await harness.engine.sweepStrayUploads()
    #expect(try reader.unclaimedUpload(identifier: pending.identifier) == marker)
    #expect(harness.server.rubbishBinHandles(for: harness.fixture.account.email).isEmpty)

    harness.server.uploads.releaseUploads()
    // Advancing the clock also timed out the call; the transfer finishes with
    // no waiter and leaves the newer marker.
    _ = try? await call.value
    let deadline = Date().addingTimeInterval(3)
    var newer = try? reader.unclaimedUpload(identifier: pending.identifier)
    while newer?.node.size != Int64("the newer save is longer".utf8.count), Date() < deadline {
      try await Task.sleep(for: .milliseconds(10))
      newer = try? reader.unclaimedUpload(identifier: pending.identifier)
    }
    #expect(newer?.node.size == Int64("the newer save is longer".utf8.count))
    #expect(harness.server.rubbishBinHandles(for: harness.fixture.account.email).isEmpty)
  }

  @Test("UPLOAD-16: a delete during a stale marker's upload trashes the newest save")
  func aDeleteDuringAStaleUploadTrashesTheNewestSave() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let reader = context.reader
    let documents = context.documents
    let pending = try await harness.engine.beginCreation(
      template: UUID().uuidString,
      parent: documents.identifier,
      name: "deleted-during.txt",
      kind: .file
    )
    let staged = try stageUpload(Data("first".utf8), for: pending.identifier, in: harness)
    _ = try await finishWithNoCall(
      harness, item: pending.identifier, template: nil,
      parent: documents.identifier, name: "deleted-during.txt", staged: staged)
    let newer = Data("the newest save survives until the delete".utf8)
    try newer.write(to: staged)
    harness.server.uploads.holdNextUpload()
    let call = Task {
      try await harness.engine.upload(
        item: pending.identifier,
        template: nil,
        parent: documents.identifier,
        name: "deleted-during.txt",
        kind: .file,
        stagedPath: staged
      )
    }
    #expect(await harness.server.uploads.waitUntilUploadHeld())
    let deletion = Task {
      try await harness.engine.deleteItem(item: pending.identifier, recursive: false)
    }
    try await Task.sleep(for: .milliseconds(100))
    harness.server.uploads.releaseUploads()
    let row = try await call.value
    try await deletion.value
    #expect(row.size == Int64(newer.count))
    #expect(try reader.item(pending.identifier)?.inTrash == true)
    #expect(
      harness.server.rubbishBinHandles(for: harness.fixture.account.email)
        .contains(row.handle))
  }

  @Test("UPLOAD-15: a retry with new content uploads over the marker and leaves none")
  func aChangedRetryUploadsOverTheMarker() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let reader = context.reader
    let documents = context.documents
    let template = UUID().uuidString
    let pending = try await harness.engine.beginCreation(
      template: template,
      parent: documents.identifier,
      name: "changing.txt",
      kind: .file
    )
    let staged = try stageUpload(Data("first".utf8), for: pending.identifier, in: harness)
    _ = try await finishWithNoCall(
      harness, item: pending.identifier, template: template, parent: documents.identifier,
      name: "changing.txt", staged: staged)

    let newer = Data("the newer save is longer than the first".utf8)
    try newer.write(to: staged)
    let row = try await harness.engine.upload(
      item: pending.identifier,
      template: template,
      parent: documents.identifier,
      name: "changing.txt",
      kind: .file,
      stagedPath: staged
    )
    #expect(row.size == Int64(newer.count))
    #expect(try reader.unclaimedUpload(identifier: pending.identifier) == nil)
    #expect(try reader.item(pending.identifier)?.size == Int64(newer.count))
    #expect(harness.server.uploads.uploadRequests(named: "changing.txt") == 2)
  }
}
