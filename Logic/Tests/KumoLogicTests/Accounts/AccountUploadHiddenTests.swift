import Foundation
import KumoMegaFake
import Testing

@testable import KumoLogic

/// UPLOAD-15: after a restart, neither the node feed nor a full reload can
/// publish an upload that finished without a call.
@Suite("Account upload hidden after restart")
struct AccountUploadHiddenTests {
  @Test("UPLOAD-15: a feed change for a finished unclaimed node writes nothing")
  func aFeedChangeForAnUnclaimedNodeWritesNothing() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let record = context.record
    let reader = context.reader
    let documents = context.documents
    let pending = try await harness.engine.beginCreation(
      template: UUID().uuidString,
      parent: documents.identifier,
      name: "hidden.txt",
      kind: .file
    )
    let staged = try stageUpload(Data("hidden".utf8), for: pending.identifier, in: harness)
    let marker = try await finishWithNoCall(
      harness, item: pending.identifier, template: nil, parent: documents.identifier,
      name: "hidden.txt", staged: staged)
    let anchor = try reader.anchor()

    let restarted = try makeHarness(
      directory: harness.directory,
      domainIdentifier: harness.engine.domainIdentifier,
      options: HarnessOptions(
        server: harness.server,
        sessions: harness.sessions,
        manager: harness.manager
      )
    )
    try await restarted.engine.resume(record)
    let restartedReader = ItemStoreReader(
      url: restarted.engine.storeURL(for: record.domainIdentifier))

    harness.server.deliverChange(
      MegaNodeChangeBatch(changes: [
        MegaNodeChange(node: marker.node, isRemoved: false)
      ]),
      for: harness.fixture.account.email
    )
    try await Task.sleep(for: .milliseconds(100))
    #expect(try restartedReader.anchor().sequence == anchor.sequence)
    #expect(try restartedReader.item(pending.identifier) == nil)
  }

  @Test("UPLOAD-15: a reload with a finished unclaimed Version keeps the old row")
  func aReloadKeepsAnUnclaimedVersionHidden() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let reader = context.reader
    let original = try #require(try reader.item(at: ["Documents", "budget.csv"]))
    let staged = try stageUpload(
      Data("an unclaimed Version".utf8), for: original.identifier, in: harness)
    _ = try await finishWithNoCall(
      harness, item: original.identifier, template: nil, parent: original.parent,
      name: original.name, staged: staged)
    let anchor = try reader.anchor()

    try await harness.engine.forceReload()

    #expect(try reader.anchor().sequence == anchor.sequence)
    #expect(try reader.item(original.identifier)?.handle == original.handle)
  }

  @Test("UPLOAD-15: a reload with a finished unclaimed node writes nothing")
  func aReloadSkipsAnUnclaimedNode() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let reader = context.reader
    let documents = context.documents
    let pending = try await harness.engine.beginCreation(
      template: UUID().uuidString,
      parent: documents.identifier,
      name: "reloaded.txt",
      kind: .file
    )
    let staged = try stageUpload(
      Data("reload must not see me".utf8), for: pending.identifier, in: harness)
    _ = try await finishWithNoCall(
      harness, item: pending.identifier, template: nil, parent: documents.identifier,
      name: "reloaded.txt", staged: staged)
    let anchor = try reader.anchor()

    try await harness.engine.forceReload()

    #expect(try reader.anchor().sequence == anchor.sequence)
    #expect(try reader.item(pending.identifier) == nil)
  }
}
