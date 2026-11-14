import Foundation
import Testing

@testable import KumoLogic

/// CONF-7: a tombstone keeps the path its row lived at, so a create or move
/// into a folder MEGA deleted can re-create it (ADR-0005).
@Suite("Removed item paths")
struct ItemStoreRemovedPathTests {
  @Test("CONF-7: a second removal keeps the path the first tombstone recorded")
  func aSecondRemovalKeepsThePath() throws {
    let directory = try makeTemporaryDirectory("store-removed-path")
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("store.sqlite")
    let root = MegaHandle(0xA100)
    let documents = node(handle: MegaHandle(0xB100), parent: root, name: "Documents", kind: .folder)
    let reports = node(
      handle: MegaHandle(0xB200), parent: documents.handle, name: "Reports", kind: .folder)
    let writer = try ItemStoreWriter(url: url)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    try writer.writeFullDrive(root: root, items: [documents, reports])
    let reader = ItemStoreReader(url: url)
    let row = try #require(try reader.item(at: ["Documents", "Reports"]))

    try writer.applyChanges([MegaNodeChange(node: reports, isRemoved: true)], now: now)

    let first = try #require(try reader.removedItem(row.identifier))
    #expect(first.name == "Reports")
    #expect(first.parent == row.parent)

    // The second removal has no row left to describe it. Its NULL path must
    // not wipe the one the first removal recorded.
    let handle = try ItemStoreDatabase.open(url, readOnly: false)
    defer { ItemStoreDatabase.close(handle) }
    try ItemStoreWriter.recordTombstone(
      identifier: row.identifier, removed: nil, sequence: 99, now: now, in: handle)

    let kept = try #require(
      try reader.removedItem(row.identifier), "the second removal wiped the path")
    #expect(kept.name == "Reports")
    #expect(kept.parent == row.parent)
    #expect(kept.kind == .folder)
  }

  private func node(
    handle: MegaHandle,
    parent: MegaHandle,
    name: String,
    kind: MegaNodeKind
  ) -> MegaNode {
    MegaNode(
      handle: handle,
      parent: parent,
      name: name,
      kind: kind,
      size: nil,
      creationDate: Date(timeIntervalSince1970: 1_800_000_000),
      modificationDate: nil,
      fingerprint: nil
    )
  }
}
