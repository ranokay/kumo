import Foundation
import KumoMegaFake
import Testing

@testable import KumoLogic

/// UPLOAD-15: an upload that finishes with no call waiting is not an item until
/// a call claims it, across a restart, and a creation nobody picks up in 24
/// hours goes to the Rubbish Bin with a Notifications entry.
@Suite("Account upload unclaimed")
struct AccountUploadUnclaimedTests {
  @Test("UPLOAD-15: no read path exposes a finished upload until its call claims it")
  func noReadPathExposesAnUnclaimedUpload() async throws {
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
      name: "unclaimed.txt",
      kind: .file
    )
    let contents = Data("claim me later".utf8)
    let staged = try stageUpload(contents, for: pending.identifier, in: harness)
    let anchor = try reader.anchor()
    let marker = try await finishWithNoCall(
      harness, item: pending.identifier, template: nil, parent: documents.identifier,
      name: "unclaimed.txt", staged: staged)
    #expect(marker.node.size == Int64(contents.count))

    #expect(try reader.anchor().sequence == anchor.sequence, "the finished upload took a sequence")
    #expect(try reader.item(pending.identifier) == nil)
    #expect(try reader.item(at: ["Documents", "unclaimed.txt"]) == nil)
    #expect(
      try reader.page(parent: documents.identifier, after: nil, limit: 20).items
        .allSatisfy { $0.identifier != pending.identifier })
    #expect(
      try reader.allItems(after: nil, limit: 100).items.allSatisfy {
        $0.identifier != pending.identifier
      })
    #expect(
      try reader.changes(after: anchor, current: reader.anchor(), limit: 20).items.isEmpty)

    // A restart keeps the marker and the store exactly as it was.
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
    #expect(try restartedReader.item(pending.identifier) == nil)
    #expect(try restartedReader.anchor().sequence == anchor.sequence)

    // The system's retry picks the marker up, journals once and uploads nothing.
    let row = try await restarted.engine.upload(
      item: pending.identifier,
      template: template,
      parent: documents.identifier,
      name: "unclaimed.txt",
      kind: .file,
      stagedPath: staged
    )
    #expect(row.identifier == pending.identifier)
    #expect(row.handle == marker.node.handle)
    #expect(try restartedReader.anchor().sequence == anchor.sequence + 1)
    #expect(try restartedReader.item(pending.identifier) == row)
    let page = try restartedReader.changes(
      after: anchor, current: restartedReader.anchor(), limit: 20)
    #expect(page.items.map { $0.identifier } == [pending.identifier])
    #expect(harness.server.uploads.uploadRequests(named: "unclaimed.txt") == 1)
  }

  @Test("UPLOAD-15: an edit's finished Version stays off every read path until claimed")
  func anUnclaimedVersionKeepsTheOldRowVisible() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let reader = context.reader
    let original = try #require(try reader.item(at: ["Documents", "budget.csv"]))
    let contents = Data("the edit no call waited for".utf8)
    let staged = try stageUpload(contents, for: original.identifier, in: harness)
    let anchor = try reader.anchor()
    let marker = try await finishWithNoCall(
      harness, item: original.identifier, template: nil, parent: original.parent,
      name: original.name, staged: staged)
    #expect(marker.oldHandle == original.handle)

    #expect(try reader.item(original.identifier)?.handle == original.handle)
    #expect(try reader.item(original.identifier)?.size == original.size)
    #expect(
      try reader.page(parent: original.parent, after: nil, limit: 50).items
        .first { $0.identifier == original.identifier }?.handle == original.handle)
    #expect(try reader.changes(after: anchor, current: reader.anchor(), limit: 20).items.isEmpty)
    #expect(try reader.item(original.identifier)?.handle != marker.node.handle)

    let row = try await harness.engine.upload(
      item: original.identifier,
      template: nil,
      parent: original.parent,
      name: original.name,
      kind: .file,
      stagedPath: staged
    )
    #expect(row.handle == marker.node.handle)
    #expect(try reader.anchor().sequence == anchor.sequence + 1)
  }

  @Test("UPLOAD-15: a creation no call claims in 24 hours goes to the Rubbish Bin")
  func aStrayCreationReachesTheRubbishBinAndCanUploadAgain() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let reader = context.reader
    let documents = context.documents
    let template = UUID().uuidString
    let pending = try await harness.engine.beginCreation(
      template: template,
      parent: documents.identifier,
      name: "stray.txt",
      kind: .file
    )
    let contents = Data("a file whose call never came back".utf8)
    let staged = try stageUpload(contents, for: pending.identifier, in: harness)
    let marker = try await finishWithNoCall(
      harness, item: pending.identifier, template: template, parent: documents.identifier,
      name: "stray.txt", staged: staged)

    harness.clock.advance(by: AccountUploads.strayLifetime + 1)
    await harness.engine.sweepStrayUploads()

    let bin = harness.server.rubbishBinHandles(for: harness.fixture.account.email)
    #expect(bin.contains(marker.node.handle))
    let trashed = try #require(try reader.item(pending.identifier))
    #expect(trashed.inTrash)
    #expect(try reader.unclaimedUpload(identifier: pending.identifier) == nil)
    #expect(try reader.createdItem(templateIdentifier: template) == nil)
    let events = (harness.notifier as? RecordingNotifier)?.events ?? []
    let strays = events.compactMap { event -> (String?, String)? in
      guard case .strayUpload(let account, let name, _) = event else { return nil }
      return (account, name)
    }
    #expect(strays.count == 1)
    #expect(strays.first?.0 == harness.fixture.account.email)
    #expect(strays.first?.1 == "stray.txt")

    // A late createItem retry mints a new item and uploads the file again, so
    // the user's file is live again rather than being answered with the trash.
    let retry = try await harness.engine.beginCreation(
      template: template,
      parent: documents.identifier,
      name: "stray.txt",
      kind: .file
    )
    #expect(retry.identifier != pending.identifier)
    let retryStaged = try stageUpload(contents, for: retry.identifier, in: harness)
    let row = try await harness.engine.upload(
      item: retry.identifier,
      template: template,
      parent: documents.identifier,
      name: "stray.txt",
      kind: .file,
      stagedPath: retryStaged
    )
    #expect(row.inTrash == false)
    #expect(try reader.item(retry.identifier)?.inTrash == false)
    #expect(bin.contains(marker.node.handle), "the trashed copy left the Rubbish Bin")
  }

  @Test("UPLOAD-15: an edit no call claims never strays")
  func anEditNeverStrays() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let original = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let staged = try stageUpload(
      Data("an edit waiting for its call".utf8), for: original.identifier, in: harness)
    _ = try await finishWithNoCall(
      harness, item: original.identifier, template: nil, parent: original.parent,
      name: original.name, staged: staged)
    harness.clock.advance(by: AccountUploads.strayLifetime + 1)
    await harness.engine.sweepStrayUploads()
    #expect(try context.reader.unclaimedUpload(identifier: original.identifier) != nil)
    #expect(harness.server.rubbishBinHandles(for: harness.fixture.account.email).isEmpty)
    let events = (harness.notifier as? RecordingNotifier)?.events ?? []
    #expect(
      !events.contains { event in
        if case .strayUpload = event { return true }
        return false
      },
      "an edit strayed")
  }
}
