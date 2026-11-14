import Foundation
import KumoMegaFake
import Synchronization
import Testing

@testable import KumoLogic

/// UPLOAD-7 at the store's edges: a pending cloud version stays out of the
/// store through reloads, catch-ups and restarts until the copy's rename, and
/// its hold ends on every path.
@Suite("Conflict publications")
struct ConflictPublicationTests {
  @Test("UPLOAD-7: a reload during the wait writes no cloud row until the rename")
  func aReloadDuringTheWaitWritesNothing() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let original = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let client = try await uploadSecondClient(harness)
    let cloud = try await uploadVersion(
      client, name: "budget.csv", in: context.documents.handle, contents: "MEGA's edit")
    try await waitForHandle(context.reader, original.identifier, cloud.handle)
    let row = try await save(
      harness, item: original, name: original.name, contents: "the Mac's edit",
      base: original.handle)
    #expect(row.conflictedCopy)
    let anchorBeforeWait = try context.reader.anchor()

    try await harness.engine.forceReload()
    #expect(
      try context.reader.item(handle: cloud.handle) == nil,
      "the reload published the cloud version before the rename")
    #expect(
      try context.reader.anchor() == anchorBeforeWait,
      "the reload wrote a journal entry for the held cloud version")

    let published = try await publishCloudVersion(
      harness, manager: harness.manager, item: row, cloud: cloud, name: row.name)
    #expect(published.handle == cloud.handle)
    _ = try #require(try context.reader.item(handle: cloud.handle))
    let rows = try context.reader.allItems(after: nil, limit: 1_000).items
    #expect(rows.count { $0.handle == cloud.handle } == 1, "the cloud row appeared twice")
    try? await client.logout()
  }

  @Test("UPLOAD-7: the publication survives a restart before the copy's rename")
  func thePublicationSurvivesARestart() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let original = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let client = try await uploadSecondClient(harness)
    let cloud = try await uploadVersion(
      client, name: "budget.csv", in: context.documents.handle, contents: "MEGA's edit")
    try await waitForHandle(context.reader, original.identifier, cloud.handle)
    let row = try await save(
      harness, item: original, name: original.name, contents: "the Mac's edit",
      base: original.handle)
    #expect(row.conflictedCopy)

    // The copy committed and the pending row is durable; quit before Finder
    // can rename anything and start again.
    await harness.engine.shutdown()
    let restarted = try makeHarness(
      directory: harness.directory,
      domainIdentifier: context.record.domainIdentifier,
      options: HarnessOptions(
        server: harness.server, sessions: harness.sessions, manager: harness.manager))
    try await restarted.engine.resume(context.record)
    #expect(try context.reader.item(handle: cloud.handle) == nil)
    try await Task.sleep(for: .milliseconds(50))
    #expect(
      try context.reader.item(handle: cloud.handle) == nil,
      "the resumed publication wrote the cloud row early")

    restarted.manager.setLocalName(row.name, forItem: row.identifier.hex)
    let published = try await waitForCloudRow(
      restarted, item: row, cloud: cloud.handle)
    #expect(published.handle == cloud.handle)
    try? await client.logout()
  }

  @Test("UPLOAD-7: a catch-up after a restart holds the cloud version and its newer Version")
  func aCatchUpAfterARestartHoldsTheCloudVersion() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let original = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let client = try await uploadSecondClient(harness)
    let cloud = try await uploadVersion(
      client, name: "budget.csv", in: context.documents.handle, contents: "MEGA's edit")
    try await waitForHandle(context.reader, original.identifier, cloud.handle)
    let row = try await save(
      harness, item: original, name: original.name, contents: "the Mac's edit",
      base: original.handle)
    #expect(row.conflictedCopy)
    await harness.engine.shutdown()

    let restarted = try makeHarness(
      directory: harness.directory,
      domainIdentifier: context.record.domainIdentifier,
      options: HarnessOptions(
        server: harness.server, sessions: harness.sessions, manager: harness.manager))
    try await restarted.engine.resume(context.record)
    let anchorBefore = try context.reader.anchor()
    // A Version written while the copy waits must be held with the cloud
    // version it replaced.
    let newer = try await uploadVersion(
      client, name: "budget.csv", in: context.documents.handle,
      contents: "a Version while the copy waits")
    try await restarted.engine.forceCatchUp()
    try await Task.sleep(for: .milliseconds(50))
    #expect(
      try context.reader.item(handle: cloud.handle) == nil,
      "the catch-up published the cloud version")
    #expect(
      try context.reader.item(handle: newer.handle) == nil,
      "the catch-up published the newer Version")
    #expect(
      try context.reader.anchor() == anchorBefore,
      "the catch-up wrote a journal entry for a held cloud version")

    restarted.manager.setLocalName(row.name, forItem: row.identifier.hex)
    let published = try await waitForCloudRow(restarted, item: row, cloud: newer.handle)
    #expect(published.handle == newer.handle, "the newest Version was not published")
    let rows = try context.reader.allItems(after: nil, limit: 1_000).items
    #expect(rows.count { $0.name == "budget.csv" && $0.handle == newer.handle } == 1)
    #expect(try context.reader.item(handle: cloud.handle) == nil)
    try? await client.logout()
  }

  @Test("UPLOAD-7: a failed copy ends its hold so the cloud version's changes reach the store")
  func aFailedCopyEndsItsHold() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let original = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let client = try await uploadSecondClient(harness)
    let cloud = try await uploadVersion(
      client, name: "budget.csv", in: context.documents.handle, contents: "MEGA's edit")
    try await waitForHandle(context.reader, original.identifier, cloud.handle)
    harness.server.failNextCopy()

    let staged = try stageUpload(Data("the Mac's edit".utf8), for: original.identifier, in: harness)
    let call = Task {
      try await harness.engine.upload(
        item: original.identifier,
        template: nil,
        parent: original.parent,
        name: original.name,
        kind: .file,
        stagedPath: staged,
        baseVersion: SocketItemVersion(
          content: Data(original.handle.hex.utf8), metadata: Data("m".utf8))
      )
    }
    var failed: (any Error)?
    do { _ = try await call.value } catch { failed = error }
    #expect(failed != nil)

    // The failed attempt's hold must be gone: the cloud version's next Version
    // reaches the store instead of waiting behind a leaked hold.
    let newer = try await uploadVersion(
      client, name: "budget.csv", in: context.documents.handle,
      contents: "a Version after the failed copy")
    _ = try #require(
      await waitForRow(
        context.reader, original.identifier, where: { $0.handle == newer.handle }, timeout: 3),
      "the failed copy's hold kept the cloud version's change out of the store")
    try? await client.logout()
  }

  @Test("UPLOAD-7: a copy deleted before its rename publishes the cloud version at once")
  func aDeletedCopyPublishesTheCloudVersion() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let original = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let client = try await uploadSecondClient(harness)
    let cloud = try await uploadVersion(
      client, name: "budget.csv", in: context.documents.handle, contents: "MEGA's edit")
    try await waitForHandle(context.reader, original.identifier, cloud.handle)
    let row = try await save(
      harness, item: original, name: original.name, contents: "the Mac's edit",
      base: original.handle)
    #expect(row.conflictedCopy)

    // The user moves the copy to the Trash before Finder renames it: nothing
    // can collide with the cloud version's name, so it publishes at once.
    try await harness.engine.deleteItem(item: row.identifier, recursive: false)
    let published = try await waitForCloudRow(harness, item: row, cloud: cloud.handle)
    #expect(published.handle == cloud.handle)
    #expect(published.name == "budget.csv")
    try? await client.logout()
  }

}
