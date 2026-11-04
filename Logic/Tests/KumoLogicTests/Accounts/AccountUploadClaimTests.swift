import Foundation
import Testing

@testable import KumoLogic

/// UPLOAD-15: every retry path applies the call's name and parent, claims the
/// marker once and leaves no marker behind.
@Suite("Account upload claims")
struct AccountUploadClaimTests {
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
