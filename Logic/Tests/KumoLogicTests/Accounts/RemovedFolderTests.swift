import Foundation
import KumoMegaFake
import SQLite3
import Testing

@testable import KumoLogic

/// CONF-7: a create or move into a folder MEGA deleted re-creates the folder,
/// and a folder a second writer already made at the same path is adopted
/// rather than duplicated (ADR-0005).
@Suite("Removed folders")
struct RemovedFolderTests {
  @Test("CONF-7: a move into a deleted folder re-creates it")
  func aMoveIntoADeletedFolderRestoresIt() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let versioned = try #require(try context.reader.item(at: ["Documents", "versioned.txt"]))
    let reports = try #require(try context.reader.item(at: ["Documents", "Reports"]))
    let client = try await uploadSecondClient(harness)
    try await deleteForever(client, reports.handle, in: context.reader)

    let row = try await harness.engine.changeItem(
      item: versioned.identifier,
      name: versioned.name,
      destination: .parent(reports.identifier)
    )

    let folder = try #require(
      try context.reader.item(at: ["Documents", reports.name]),
      "the folder was not re-created")
    #expect(folder.parent == context.documents.identifier)
    #expect(row.parent == folder.identifier)
    let node = try await client.node(versioned.handle)
    #expect(node.parent == folder.handle)
    try? await client.logout()
  }

  @Test("CONF-7: a move into a deleted folder adopts the folder a second writer made")
  func aMoveAdoptsTheSecondWritersFolder() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let versioned = try #require(try context.reader.item(at: ["Documents", "versioned.txt"]))
    let reports = try #require(try context.reader.item(at: ["Documents", "Reports"]))
    let client = try await uploadSecondClient(harness)
    try await deleteForever(client, reports.handle, in: context.reader)
    #expect(try context.reader.item(reports.identifier) == nil)

    // A second writer makes a folder at the same path, and its change reaches
    // the store before the Mac's move.
    let made = try await client.createFolder(
      named: reports.name, in: context.documents.handle)
    let madeRow = try #require(
      await waitForRow(context.reader, ["Documents", reports.name]),
      "the second writer's folder never reached the store")
    #expect(madeRow.handle == made.handle)
    #expect(madeRow.identifier != reports.identifier)

    let row = try await harness.engine.changeItem(
      item: versioned.identifier,
      name: versioned.name,
      destination: .parent(reports.identifier)
    )

    // The second writer's row is used as it stands: no second row for its
    // handle, and the old identifier stays deleted.
    let folders = try folderRows(
      handle: made.handle, in: harness, identifier: context.record.domainIdentifier)
    #expect(folders == [madeRow.identifier.hex], "the restore wrote another row for the handle")
    #expect(try context.reader.item(reports.identifier) == nil, "the old folder came back")
    #expect(row.parent == madeRow.identifier, "the move did not land in the folder")
    let node = try await client.node(versioned.handle)
    #expect(node.parent == made.handle)
    let children = try context.reader.page(
      parent: madeRow.identifier, after: nil, limit: 100)
    #expect(children.items.contains { $0.identifier == versioned.identifier })
    try? await client.logout()
  }

  @Test("CONF-7: a create into a deleted folder lands in the folder a second writer made")
  func aCreateLandsInTheAdoptedFolder() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let reports = try #require(try context.reader.item(at: ["Documents", "Reports"]))
    let client = try await uploadSecondClient(harness)
    try await deleteForever(client, reports.handle, in: context.reader)
    let made = try await client.createFolder(
      named: reports.name, in: context.documents.handle)
    let madeRow = try #require(
      await waitForRow(context.reader, ["Documents", reports.name]),
      "the second writer's folder never reached the store")

    let template = UUID().uuidString
    let pending = try await harness.engine.beginCreation(
      template: template,
      parent: reports.identifier,
      name: "made-after-delete.txt",
      kind: .file
    )
    #expect(pending.parent == madeRow.identifier, "the creation kept the deleted parent")
    let staged = try stageUpload(
      Data("the Mac's file".utf8), for: pending.identifier, in: harness)
    // The call still names the folder Finder had, which the store no longer
    // holds.
    let row = try await harness.engine.upload(
      item: pending.identifier,
      template: template,
      parent: reports.identifier,
      name: "made-after-delete.txt",
      kind: .file,
      stagedPath: staged
    )

    #expect(row.parent == madeRow.identifier)
    let node = try await client.node(row.handle)
    #expect(node.parent == made.handle)
    let folders = try folderRows(
      handle: made.handle, in: harness, identifier: context.record.domainIdentifier)
    #expect(folders == [madeRow.identifier.hex], "the create wrote another folder row")
    try? await client.logout()
  }

  /// Every store row a folder handle owns, read straight from the table so a
  /// duplicate handle shows even when a reader returns only one row.
  private func folderRows(
    handle: MegaHandle,
    in harness: Harness,
    identifier: String
  ) throws -> [String] {
    let url = harness.engine.storeURL(for: identifier)
    let pointer = try ItemStoreDatabase.open(url, readOnly: false)
    defer { ItemStoreDatabase.close(pointer) }
    let select = try ItemStoreDatabase.prepare(
      pointer, "SELECT identifier FROM items WHERE handle = ?")
    defer { sqlite3_finalize(select) }
    ItemStoreDatabase.bind(select, 1, handle.hex)
    var rows: [String] = []
    while try ItemStoreDatabase.step(select, in: pointer) {
      if let text = ItemStoreDatabase.text(select, 0) {
        rows.append(text)
      }
    }
    return rows
  }
}
