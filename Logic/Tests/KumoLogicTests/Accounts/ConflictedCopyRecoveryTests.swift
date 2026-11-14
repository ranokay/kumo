import Foundation
import KumoMegaFake
import Testing

@testable import KumoLogic

/// The conflict path's recovery and ordering: a copy a crash left, a later
/// save of the copy, a newer save during a commit, and a versioning-off
/// replacement (UPLOAD-1, UPLOAD-7).
@Suite("Conflicted copy recovery")
struct ConflictedCopyRecoveryTests {
  @Test("CONF-1: a copy a crashed attempt made is adopted instead of copied again")
  func aCrashAfterTheCopyAdoptsIt() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let original = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let client = try await uploadSecondClient(harness)
    let cloud = try await uploadVersion(
      client, name: "budget.csv", in: context.documents.handle, contents: "MEGA's edit")
    try await waitForHandle(context.reader, original.identifier, cloud.handle)
    let row = try #require(try context.reader.item(original.identifier))
    let staging = try #require(try context.reader.stagingHandle())

    // The crashed attempt: a staged node and the copy MEGA accepted, with the
    // record naming both.
    let staged = try stageUpload(Data("the Mac's edit".utf8), for: original.identifier, in: harness)
    let stagedName = "crash.kumo-staging"
    let stagedNode = try await client.uploadFile(at: staged, named: stagedName, in: staging)
    let stamp = try uploadStamp(staged)
    let copyName = ConflictedCopyName.make(
      original: row.name, at: harness.clock.now, isTaken: { _ in false })
    let copyNode = try await client.copy(
      stagedNode.handle, to: context.documents.handle, as: copyName)
    try ItemStoreWriter(url: harness.engine.storeURL(for: context.record.domainIdentifier))
      .beginStagedEdit(
        StagedEdit(
          identifier: row.identifier, name: stagedName, stamp: stamp,
          createdAt: harness.clock.now
        ).with(
          copyName: copyName, conflicted: true,
          target: .parent(context.documents.identifier), cloudHandle: cloud.handle
        ).with(stagedHandle: stagedNode.handle))
    let copies = harness.server.uploads.copyRequests

    let edited = try await harness.engine.upload(
      item: row.identifier,
      template: nil,
      parent: row.parent,
      name: row.name,
      kind: .file,
      stagedPath: staged,
      baseVersion: SocketItemVersion(
        content: Data(original.handle.hex.utf8), metadata: Data("m".utf8))
    )

    #expect(edited.conflictedCopy)
    #expect(edited.handle == copyNode.handle, "the retry did not adopt the accepted copy")
    #expect(harness.server.uploads.copyRequests == copies, "the retry copied the edit again")
    let adopted = try await client.node(copyNode.handle)
    #expect(adopted.parent == context.documents.handle, "the adopted copy was versioned")
    let children = try await client.children(of: context.documents.handle)
    #expect(children.count { $0.name == copyName } == 1)
  }

  @Test("CONF-1: a later save of the Conflicted copy still applies its rename")
  func aLaterSaveOfTheCopyRenamesIt() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let original = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let client = try await uploadSecondClient(harness)
    let cloud = try await uploadVersion(
      client, name: "budget.csv", in: context.documents.handle, contents: "MEGA's edit")
    try await waitForHandle(context.reader, original.identifier, cloud.handle)
    let copy = try await save(
      harness, item: original, name: original.name, contents: "the Mac's edit",
      base: original.handle)
    #expect(copy.conflictedCopy)

    let staged = try stageUpload(
      Data("a later save of the copy".utf8), for: copy.identifier, in: harness)
    let renamed = try await harness.engine.upload(
      item: copy.identifier,
      template: nil,
      parent: copy.parent,
      name: "renamed copy.csv",
      kind: .file,
      stagedPath: staged,
      baseVersion: SocketItemVersion(
        content: Data(copy.handle.hex.utf8), metadata: Data("m".utf8))
    )

    #expect(renamed.name == "renamed copy.csv", "the later save's rename was lost")
    let node = try await client.node(renamed.handle)
    #expect(node.name == "renamed copy.csv")
    #expect(try context.reader.item(copy.identifier)?.name == "renamed copy.csv")
  }

  @Test("UPLOAD-1: a newer save waits for the older copy's commit")
  func aNewerSaveWaitsForTheCopyCommit() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let original = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let base = SocketItemVersion(
      content: Data(original.handle.hex.utf8), metadata: Data("m".utf8))
    let older = Data("the older save".utf8)
    let newer = Data("the newer save is longer".utf8)

    harness.server.uploads.holdNextCopy()
    let first = Task {
      try await harness.engine.upload(
        item: original.identifier, template: nil, parent: original.parent,
        name: original.name, kind: .file,
        stagedPath: try stageUpload(older, for: original.identifier, in: harness),
        baseVersion: base)
    }
    #expect(await harness.server.uploads.waitUntilCopyHeld())
    let second = Task {
      try await harness.engine.upload(
        item: original.identifier, template: nil, parent: original.parent,
        name: original.name, kind: .file,
        stagedPath: try stageUpload(newer, for: original.identifier, in: harness),
        baseVersion: base)
    }
    try await Task.sleep(for: .milliseconds(100))
    harness.server.uploads.releaseCopies()

    let olderRow = try await first.value
    let newerRow = try await second.value
    #expect(olderRow.size == Int64(older.count))
    #expect(newerRow.size == Int64(newer.count))
    #expect(
      try context.reader.item(original.identifier)?.size == Int64(newer.count),
      "the older copy committed last")
  }

  @Test("UPLOAD-7: with versioning off the replacement under the name is published")
  func aVersioningOffReplacementIsPublished() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let original = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let client = try await uploadSecondClient(harness)
    try await client.setFileVersioning(false)
    defer { Task { try? await client.setFileVersioning(true) } }
    let cloud = try await uploadVersion(
      client, name: "budget.csv", in: context.documents.handle, contents: "MEGA's edit")
    try await waitForHandle(context.reader, original.identifier, cloud.handle)
    let copy = try await save(
      harness, item: original, name: original.name, contents: "the Mac's edit",
      base: original.handle)
    #expect(copy.conflictedCopy)

    // Versioning off replaces the cloud node: its handle is gone and a new
    // node holds the name.
    let replacement = try await uploadVersion(
      client, name: "budget.csv", in: context.documents.handle,
      contents: "the replacement under the name")
    let published = try await publishCloudVersion(
      harness, manager: harness.manager, item: copy, cloud: replacement, name: copy.name)
    #expect(published.handle == replacement.handle, "the replacement was not published")
    #expect(published.name == "budget.csv")
  }
}
