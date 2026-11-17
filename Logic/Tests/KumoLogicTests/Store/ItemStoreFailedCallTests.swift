import Foundation
import KumoLogic
import Testing

/// ADR-0012: each failed call is recorded per item, dropped when a later call
/// succeeds or the item is deleted, and the Drive's Retry clears only final
/// records.
@Suite("Failed calls")
struct ItemStoreFailedCallTests {
  @Test("TRANSFER-2: a failed call is kept per item, and a later success drops it")
  func aFailureIsKeptAndASuccessDropsIt() throws {
    let store = try makeStore()
    defer { try? FileManager.default.removeItem(at: store.directory) }
    let writer = try ItemStoreWriter(url: store.url)
    let reader = ItemStoreReader(url: store.url)
    let item = try #require(try reader.item(at: ["Documents", "budget.csv"]))

    try writer.recordFailure(
      identifier: item.identifier,
      name: item.name,
      reason: "MEGA did not answer the change",
      code: .serverUnreachable,
      consecutiveUnknown: 0,
      cancelled: false,
      stamp: nil,
      now: store.now
    )
    let recorded = try #require(try reader.failedCall(identifier: item.identifier))
    #expect(recorded.code == .serverUnreachable)
    #expect(recorded.reason == "MEGA did not answer the change")
    #expect(recorded.failedAt == store.now)
    #expect(try reader.failedCalls().count == 1)

    try writer.clearFailure(identifier: item.identifier)
    #expect(try reader.failedCall(identifier: item.identifier) == nil)
    #expect(try reader.failedCalls().isEmpty)
  }

  @Test("TRANSFER-2: an unknown count keeps rising and a known code resets it")
  func theUnknownCountRisesAndResets() throws {
    let store = try makeStore()
    defer { try? FileManager.default.removeItem(at: store.directory) }
    let writer = try ItemStoreWriter(url: store.url)
    let reader = ItemStoreReader(url: store.url)
    let item = try #require(try reader.item(at: ["Documents", "budget.csv"]))

    try writer.recordFailure(
      identifier: item.identifier, name: item.name, reason: "rate limited",
      code: .serverUnreachable, consecutiveUnknown: 4, cancelled: false, stamp: nil,
      now: store.now)
    #expect(try reader.failedCall(identifier: item.identifier)?.consecutiveUnknown == 4)

    try writer.recordFailure(
      identifier: item.identifier, name: item.name, reason: "MEGA did not answer",
      code: .serverUnreachable, consecutiveUnknown: 0, cancelled: false, stamp: nil,
      now: store.now)
    #expect(try reader.failedCall(identifier: item.identifier)?.consecutiveUnknown == 0)
  }

  @Test("TRANSFER-2: deleting the item drops its record")
  func deletingTheItemDropsItsRecord() throws {
    let store = try makeStore()
    defer { try? FileManager.default.removeItem(at: store.directory) }
    let writer = try ItemStoreWriter(url: store.url)
    let reader = ItemStoreReader(url: store.url)
    let item = try #require(try reader.item(at: ["Documents", "budget.csv"]))
    try writer.recordFailure(
      identifier: item.identifier, name: item.name, reason: "Upload cancelled",
      code: .cannotSynchronize, consecutiveUnknown: 0, cancelled: true,
      stamp: UploadStamp(size: 76, modifiedMilliseconds: nil), now: store.now)

    #expect(try writer.deleteItemRows(identifier: item.identifier, now: store.now))
    #expect(try reader.failedCall(identifier: item.identifier) == nil)
  }

  @Test("TRANSFER-2: the Drive's Retry clears final records only")
  func retryClearsFinalRecordsOnly() throws {
    let store = try makeStore()
    defer { try? FileManager.default.removeItem(at: store.directory) }
    let writer = try ItemStoreWriter(url: store.url)
    let reader = ItemStoreReader(url: store.url)
    let first = try #require(try reader.item(at: ["Documents", "budget.csv"]))
    let second = try #require(try reader.item(at: ["Documents", "notes.txt"]))
    try writer.recordFailure(
      identifier: first.identifier, name: first.name, reason: "Upload cancelled",
      code: .cannotSynchronize, consecutiveUnknown: 0, cancelled: true, stamp: nil,
      now: store.now)
    try writer.recordFailure(
      identifier: second.identifier, name: second.name, reason: "MEGA did not answer",
      code: .serverUnreachable, consecutiveUnknown: 0, cancelled: false, stamp: nil,
      now: store.now)

    let cleared = try writer.clearFailedUploads()
    #expect(cleared.map(\.identifier) == [first.identifier])
    #expect(try reader.failedCall(identifier: first.identifier) == nil)
    let waiting = try #require(try reader.failedCall(identifier: second.identifier))
    #expect(waiting.code == .serverUnreachable)
  }

  private struct Store {
    let directory: URL
    let url: URL
    let now: Date
  }

  private func makeStore() throws -> Store {
    let directory = try makeTemporaryDirectory("failed-calls")
    let url = directory.appendingPathComponent("store.sqlite")
    let root = MegaHandle(0xA100)
    let documents = node(0xB100, parent: root, name: "Documents", kind: .folder)
    let budget = node(
      0xC100, parent: documents.handle, name: "budget.csv", kind: .file, size: 76)
    let notes = node(0xC200, parent: documents.handle, name: "notes.txt", kind: .file, size: 3)
    let writer = try ItemStoreWriter(url: url)
    try writer.writeFullDrive(root: root, items: [documents, budget, notes])
    return Store(
      directory: directory,
      url: url,
      now: Date(timeIntervalSince1970: 1_800_000_000)
    )
  }

  private func node(
    _ handle: UInt64,
    parent: MegaHandle,
    name: String,
    kind: MegaNodeKind,
    size: Int64? = nil
  ) -> MegaNode {
    MegaNode(
      handle: MegaHandle(handle),
      parent: parent,
      name: name,
      kind: kind,
      size: kind == .file ? size : nil,
      creationDate: Date(timeIntervalSince1970: 1_800_000_000),
      modificationDate: kind == .file
        ? Date(timeIntervalSince1970: 1_800_000_000) : nil,
      fingerprint: nil
    )
  }
}
