import Foundation
import KumoMegaFake
import Testing

@testable import KumoLogic

/// ADR-0005's change path: renames, moves, the Trash, Put Back and permanent
/// deletes apply on MEGA (MOVE-1 … MOVE-3).
@Suite("Account edits")
struct AccountEditTests {

  @Test("MOVE-1: a rename applies on MEGA and keeps the item's handle and identifier")
  func aRenameApplies() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let budget = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))

    let row = try await harness.engine.changeItem(
      item: budget.identifier,
      name: "invoice.csv",
      destination: .parent(budget.parent)
    )

    #expect(row.identifier == budget.identifier)
    #expect(row.handle == budget.handle, "a rename changed the handle")
    #expect(row.name == "invoice.csv")
    #expect(row.parent == budget.parent)
    #expect(try context.reader.item(at: ["Documents", "budget.csv"]) == nil)
    #expect(
      try context.reader.item(at: ["Documents", "invoice.csv"])?.identifier
        == budget.identifier)

    let client = try await uploadSecondClient(harness)
    let documents = try #require(try context.reader.item(at: ["Documents"]))
    let names = try await client.children(of: documents.handle).map { $0.name }
    #expect(names.contains("invoice.csv"))
    #expect(!names.contains("budget.csv"))
    try? await client.logout()
  }

  @Test("MOVE-1: a move applies on MEGA and keeps the item's handle")
  func aMoveApplies() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let budget = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let reports = try #require(try context.reader.item(at: ["Documents", "Reports"]))

    let row = try await harness.engine.changeItem(
      item: budget.identifier,
      name: budget.name,
      destination: .parent(reports.identifier)
    )

    #expect(row.identifier == budget.identifier)
    #expect(row.handle == budget.handle)
    #expect(row.parent == reports.identifier)
    #expect(try context.reader.item(at: ["Documents", "budget.csv"]) == nil)
    #expect(
      try context.reader.item(at: ["Documents", "Reports", "budget.csv"])?.identifier
        == budget.identifier)

    let client = try await uploadSecondClient(harness)
    let inReports = try await client.children(of: reports.handle)
    #expect(inReports.contains { $0.handle == budget.handle && $0.name == "budget.csv" })
    try? await client.logout()
  }

  @Test("MOVE-2: moving to the Trash reaches MEGA's Rubbish Bin, and Put Back restores it")
  func aMoveToTheTrashAndBack() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let budget = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let client = try await uploadSecondClient(harness)

    let trashed = try await harness.engine.changeItem(
      item: budget.identifier,
      name: budget.name,
      destination: .trash
    )

    #expect(trashed.inTrash)
    #expect(trashed.parent == nil)
    #expect(trashed.handle == budget.handle, "trashing changed the handle")
    #expect(try context.reader.rubbishHandle() == harness.fixture.rubbishNode.handle)
    #expect(
      try context.reader.trashPage(after: nil, limit: 100).items.map(\.identifier) == [
        budget.identifier
      ])
    #expect(try context.reader.item(at: ["Documents", "budget.csv"]) == nil)
    let inBin = try await client.children(of: harness.fixture.rubbishNode.handle)
    #expect(inBin.contains { $0.handle == budget.handle })
    #expect(
      ItemPresentation.present(trashed).parentIdentifier == FinderContainer.trashIdentifier,
      "the working set does not show the item in the Trash")

    let restored = try await harness.engine.changeItem(
      item: budget.identifier,
      name: trashed.name,
      destination: .parent(budget.parent)
    )

    #expect(restored.inTrash == false)
    #expect(restored.parent == budget.parent)
    #expect(restored.handle == budget.handle)
    #expect(try context.reader.trashPage(after: nil, limit: 100).items.isEmpty)
    let back = try await client.children(of: harness.fixture.rubbishNode.handle)
    #expect(!back.contains { $0.handle == budget.handle })
    let documents = try #require(try context.reader.item(at: ["Documents"]))
    let inDocuments = try await client.children(of: documents.handle)
    #expect(inDocuments.contains { $0.handle == budget.handle && $0.name == "budget.csv" })
    try? await client.logout()
  }

  @Test("MOVE-2: another client trashing an item lists it in the Trash and out of its folder")
  func anotherClientTrashesAnItem() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let budget = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let documents = try #require(try context.reader.item(at: ["Documents"]))
    let writer = try await uploadSecondClient(harness)
    let bin = try await writer.rubbishNode()

    _ = try await writer.move(budget.handle, to: bin.handle)

    let moved = try await waitForTrashRow(context.reader, budget.identifier)
    #expect(moved.inTrash)
    #expect(moved.parent == nil)
    #expect(moved.identifier == budget.identifier)
    let inside = try context.reader.page(parent: documents.identifier, after: nil, limit: 100)
    #expect(!inside.items.contains { $0.identifier == budget.identifier })
    #expect(
      ItemPresentation.present(moved).parentIdentifier == FinderContainer.trashIdentifier)
    try? await writer.logout()
  }

  @Test("MOVE-3: deleteItem outside the Trash moves the item to the Rubbish Bin")
  func deletingOutsideTheTrashTrashes() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let budget = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let client = try await uploadSecondClient(harness)

    try await harness.engine.deleteItem(item: budget.identifier, recursive: false)

    let row = try #require(try context.reader.item(budget.identifier))
    #expect(row.inTrash)
    #expect(row.parent == nil)
    let inBin = try await client.children(of: harness.fixture.rubbishNode.handle)
    #expect(inBin.contains { $0.handle == budget.handle }, "MEGA deleted it instead of trashing it")
    try? await client.logout()
  }

  @Test("MOVE-3: deleteItem inside the Trash deletes the folder and its files for good")
  func deletingInsideTheTrashDeletesForGood() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let reports = try #require(try context.reader.item(at: ["Documents", "Reports"]))
    let budget = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let client = try await uploadSecondClient(harness)
    _ = try await harness.engine.changeItem(
      item: budget.identifier,
      name: budget.name,
      destination: .parent(reports.identifier)
    )

    try await harness.engine.deleteItem(item: reports.identifier, recursive: true)
    #expect(try context.reader.item(reports.identifier)?.inTrash == true)

    let before = try context.reader.anchor()
    try await harness.engine.deleteItem(item: reports.identifier, recursive: true)

    #expect(try context.reader.item(reports.identifier) == nil)
    #expect(try context.reader.item(budget.identifier) == nil)
    let changes = try context.reader.changes(
      after: before, current: try context.reader.anchor(), limit: 100)
    #expect(changes.deleted.contains(reports.identifier))
    #expect(changes.deleted.contains(budget.identifier))
    let inBin = try await client.children(of: harness.fixture.rubbishNode.handle)
    #expect(!inBin.contains { $0.handle == reports.handle })
    await #expect(throws: MegaError.nodeNotFound(reports.handle)) {
      _ = try await client.node(reports.handle)
    }
    await #expect(throws: MegaError.nodeNotFound(budget.handle)) {
      _ = try await client.node(budget.handle)
    }
    try? await client.logout()
  }

  @Test("MOVE-3: a folder in the Trash is not deleted without the recursive option")
  func aNonEmptyTrashFolderNeedsRecursive() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let reports = try #require(try context.reader.item(at: ["Documents", "Reports"]))
    let budget = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    _ = try await harness.engine.changeItem(
      item: budget.identifier,
      name: budget.name,
      destination: .parent(reports.identifier)
    )
    try await harness.engine.deleteItem(item: reports.identifier, recursive: true)

    await #expect(throws: UploadFailure.directoryNotEmpty) {
      try await harness.engine.deleteItem(item: reports.identifier, recursive: false)
    }
    #expect(try context.reader.item(reports.identifier)?.inTrash == true)
  }

  @Test("MOVE-3: a non-empty folder outside the Trash needs the recursive option")
  func aNonEmptyFolderOutsideTheTrashNeedsRecursive() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let reports = try #require(try context.reader.item(at: ["Documents", "Reports"]))
    let budget = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    _ = try await harness.engine.changeItem(
      item: budget.identifier,
      name: budget.name,
      destination: .parent(reports.identifier)
    )

    await #expect(throws: UploadFailure.directoryNotEmpty) {
      try await harness.engine.deleteItem(item: reports.identifier, recursive: false)
    }
    #expect(try context.reader.item(reports.identifier)?.inTrash == false)

    try await harness.engine.deleteItem(item: reports.identifier, recursive: true)
    #expect(try context.reader.item(reports.identifier)?.inTrash == true)
    #expect(try context.reader.item(budget.identifier)?.inTrash == false)
  }

  @Test("MOVE-1: a change of an item the store does not hold answers noSuchItem")
  func aMissingItemIsRefused() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    _ = try await signInForUploads(harness)
    let missing = ItemIdentifier(rawValue: 0xFFFF_0000_0000_0001)
    // A rename or move alone of a file MEGA deleted forever leaves it deleted
    // (ADR-0005, CONF-7).
    await #expect(throws: UploadFailure.noSuchItem) {
      _ = try await harness.engine.changeItem(
        item: missing, name: "x.txt", destination: .parent(nil))
    }
    // A missing item is the router's normal noSuchItem answer, not a failed
    // upload: no Failed row and no "Couldn't upload" notification.
    let reader = ItemStoreReader(url: harness.engine.storeURL(for: harness.engine.domainIdentifier))
    #expect(try reader.failedCall(identifier: missing) == nil)
    #expect(uploadFailureNotifications(harness).isEmpty)
    // A delete of an item the store no longer holds already holds.
    try await harness.engine.deleteItem(item: missing, recursive: false)
  }

  @Test("MOVE-1: a change that asks for the row's current name and folder writes nothing")
  func aNoOpChangeAnswersTheRow() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let budget = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))

    let row = try await harness.engine.changeItem(
      item: budget.identifier,
      name: budget.name,
      destination: .parent(budget.parent)
    )
    #expect(row == budget)
    #expect(harness.server.edits.requestCount(.rename, named: budget.name) == 0)
    #expect(harness.server.edits.requestCount(.move, named: budget.name) == 0)
  }

  private func waitForTrashRow(
    _ reader: ItemStoreReader,
    _ identifier: ItemIdentifier,
    timeout: TimeInterval = 2
  ) async throws -> StoredItem {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let row = try reader.item(identifier), row.inTrash {
        return row
      }
      try? await Task.sleep(for: .milliseconds(5))
    }
    throw UploadFailure.itemMissing
  }

}
