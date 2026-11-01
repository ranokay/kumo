import Foundation
import SQLite3

/// Tombstone retention for the change journal (ADR-0004): keep 30 days, and
/// remember the highest pruned sequence as the floor below which anchors have
/// missed a deletion.
enum ItemStoreTombstones {
  @discardableResult
  static func prune(_ handle: OpaquePointer, now: Date) throws -> UInt64 {
    try ItemStoreVersionHalves.prune(now: now, in: handle)
    let cutoff = ItemStoreWriter.seconds(
      now.addingTimeInterval(-ItemStoreWriter.tombstoneLifetime))
    let select = try ItemStoreDatabase.prepare(
      handle, "SELECT MAX(sequence) FROM tombstones WHERE deleted_at < ?")
    defer { sqlite3_finalize(select) }
    ItemStoreDatabase.bind(select, 1, cutoff)
    var removedMax: UInt64 = 0
    if try ItemStoreDatabase.step(select, in: handle) {
      removedMax = UInt64(ItemStoreDatabase.int64(select, 0))
    }
    guard removedMax > 0 else { return 0 }

    try ItemStoreDatabase.execute(
      handle, "DELETE FROM tombstones WHERE deleted_at < \(cutoff)")
    let floorText = try ItemStoreDatabase.metadata(handle, key: "tombstone_floor") ?? "0"
    let floor = max(UInt64(floorText) ?? 0, removedMax)
    try ItemStoreDatabase.setMetadata(handle, key: "tombstone_floor", value: String(floor))
    return floor
  }
}
