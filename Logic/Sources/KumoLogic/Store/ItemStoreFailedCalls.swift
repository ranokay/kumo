import Foundation
import SQLite3

/// One call Kumo failed, kept per item so the Transfers window can show a
/// Waiting or Failed row and the Drive's Retry can clear it (ADR-0012). The row
/// lives until a later call for the item succeeds, the user retries the Drive,
/// or the item is deleted.
public struct FailedCall: Sendable, Equatable {
  public let identifier: ItemIdentifier
  public let name: String
  public let reason: String
  public let code: SocketUploadFailureCode
  public let failedAt: Date
  /// Unknown failures of this item in a row. A known code resets it to zero.
  public let consecutiveUnknown: Int
  /// True when the record gates this item's uploads until the Drive retries or
  /// the file changes (ADR-0013).
  public let cancelled: Bool
  /// The content the cancelled call held, so a later save clears the gate.
  public let stamp: UploadStamp?

  public init(
    identifier: ItemIdentifier,
    name: String,
    reason: String,
    code: SocketUploadFailureCode,
    failedAt: Date,
    consecutiveUnknown: Int,
    cancelled: Bool,
    stamp: UploadStamp?
  ) {
    self.identifier = identifier
    self.name = name
    self.reason = reason
    self.code = code
    self.failedAt = failedAt
    self.consecutiveUnknown = consecutiveUnknown
    self.cancelled = cancelled
    self.stamp = stamp
  }

  /// Whether the content a retry offers is the one the cancelled call held.
  /// Only then does the cancel gate keep failing it.
  public func matches(_ offered: UploadStamp?) -> Bool {
    guard cancelled else { return false }
    return stamp == offered
  }
}

extension ItemStoreWriter {
  /// Records the failure the call for `identifier` just got, replacing the
  /// item's earlier record. A known code resets `consecutiveUnknown`; an
  /// unknown one keeps counting.
  @discardableResult
  // The failed call's fields travel together into one row.
  // swiftlint:disable:next function_parameter_count
  public func recordFailure(
    identifier: ItemIdentifier,
    name: String,
    reason: String,
    code: SocketUploadFailureCode,
    consecutiveUnknown: Int,
    cancelled: Bool,
    stamp: UploadStamp?,
    now: Date
  ) throws -> FailedCall {
    try inTransaction { handle in
      let statement = try ItemStoreDatabase.prepare(
        handle,
        """
        INSERT INTO failed_calls (
          identifier, name, reason, code, failed_at, consecutive_unknown,
          cancelled, stamp_size, stamp_modified
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(identifier) DO UPDATE SET
          name = excluded.name,
          reason = excluded.reason,
          code = excluded.code,
          failed_at = excluded.failed_at,
          consecutive_unknown = excluded.consecutive_unknown,
          cancelled = excluded.cancelled,
          stamp_size = excluded.stamp_size,
          stamp_modified = excluded.stamp_modified
        """
      )
      defer { sqlite3_finalize(statement) }
      ItemStoreDatabase.bind(statement, 1, identifier.hex)
      ItemStoreDatabase.bind(statement, 2, name)
      ItemStoreDatabase.bind(statement, 3, reason)
      ItemStoreDatabase.bind(statement, 4, code.rawValue)
      ItemStoreDatabase.bind(statement, 5, Self.seconds(now))
      ItemStoreDatabase.bind(statement, 6, Int64(consecutiveUnknown))
      ItemStoreDatabase.bind(statement, 7, Int64(cancelled ? 1 : 0))
      ItemStoreDatabase.bindOptional(statement, 8, stamp?.size)
      ItemStoreDatabase.bindOptional(statement, 9, stamp?.modifiedMilliseconds)
      _ = try ItemStoreDatabase.step(statement, in: handle)
      return FailedCall(
        identifier: identifier,
        name: name,
        reason: reason,
        code: code,
        failedAt: now,
        consecutiveUnknown: consecutiveUnknown,
        cancelled: cancelled,
        stamp: stamp
      )
    }
  }

  /// Drops the item's record because a later call for it succeeded, or because
  /// the Drive's Retry cleared it.
  public func clearFailure(identifier: ItemIdentifier) throws {
    try inTransaction { handle in
      ItemStoreFailedCalls.delete(identifier: identifier, in: handle)
    }
  }

  /// The Drive's Retry: clears every final record on this Drive and every
  /// cancelled one, the unknown-error counts included. Returns the records so
  /// the caller can signal each File Provider error they answered.
  @discardableResult
  public func clearFailedUploads() throws -> [FailedCall] {
    try inTransaction { handle in
      let calls = try ItemStoreFailedCalls.finalAndCancelled(in: handle)
      for call in calls {
        ItemStoreFailedCalls.delete(identifier: call.identifier, in: handle)
      }
      return calls
    }
  }
}

extension ItemStoreReader {
  /// The item's current failed call, or nil when a later call succeeded or the
  /// item was deleted.
  public func failedCall(identifier: ItemIdentifier) throws -> FailedCall? {
    let handle = try open()
    defer { sqlite3_close(handle) }
    return try ItemStoreFailedCalls.find(identifier: identifier, in: handle)
  }

  /// Every item this Drive's calls failed and no later call cleared.
  public func failedCalls() throws -> [FailedCall] {
    let handle = try open()
    defer { sqlite3_close(handle) }
    return try ItemStoreFailedCalls.all(in: handle)
  }
}

enum ItemStoreFailedCalls {
  static func find(identifier: ItemIdentifier, in handle: OpaquePointer) throws -> FailedCall? {
    let statement = try ItemStoreDatabase.prepare(
      handle,
      """
      SELECT identifier, name, reason, code, failed_at, consecutive_unknown,
        cancelled, stamp_size, stamp_modified
      FROM failed_calls WHERE identifier = ?
      """
    )
    defer { sqlite3_finalize(statement) }
    ItemStoreDatabase.bind(statement, 1, identifier.hex)
    guard try ItemStoreDatabase.step(statement, in: handle) else { return nil }
    return try call(from: statement)
  }

  static func all(in handle: OpaquePointer) throws -> [FailedCall] {
    let statement = try ItemStoreDatabase.prepare(
      handle,
      """
      SELECT identifier, name, reason, code, failed_at, consecutive_unknown,
        cancelled, stamp_size, stamp_modified
      FROM failed_calls ORDER BY identifier
      """
    )
    defer { sqlite3_finalize(statement) }
    var calls: [FailedCall] = []
    while try ItemStoreDatabase.step(statement, in: handle) {
      calls.append(try call(from: statement))
    }
    return calls
  }

  static func delete(identifier: ItemIdentifier, in handle: OpaquePointer) {
    guard
      let statement = try? ItemStoreDatabase.prepare(
        handle, "DELETE FROM failed_calls WHERE identifier = ?")
    else {
      return
    }
    defer { sqlite3_finalize(statement) }
    ItemStoreDatabase.bind(statement, 1, identifier.hex)
    _ = try? ItemStoreDatabase.step(statement, in: handle)
  }

  /// The records the Drive's Retry covers: a final failure and a cancelled
  /// upload, which keeps the waiting code it answered before Cancel.
  static func finalAndCancelled(in handle: OpaquePointer) throws -> [FailedCall] {
    let statement = try ItemStoreDatabase.prepare(
      handle,
      """
      SELECT identifier, name, reason, code, failed_at, consecutive_unknown,
        cancelled, stamp_size, stamp_modified
      FROM failed_calls
      WHERE code = ? OR cancelled = 1
      ORDER BY identifier
      """
    )
    defer { sqlite3_finalize(statement) }
    ItemStoreDatabase.bind(statement, 1, SocketUploadFailureCode.cannotSynchronize.rawValue)
    var calls: [FailedCall] = []
    while try ItemStoreDatabase.step(statement, in: handle) {
      calls.append(try call(from: statement))
    }
    return calls
  }

  private static func call(from statement: OpaquePointer) throws -> FailedCall {
    guard
      let identifier = ItemStoreDatabase.text(statement, 0).flatMap(ItemIdentifier.init(hex:)),
      let name = ItemStoreDatabase.text(statement, 1),
      let reason = ItemStoreDatabase.text(statement, 2),
      let codeText = ItemStoreDatabase.text(statement, 3),
      let code = SocketUploadFailureCode(rawValue: codeText)
    else {
      throw ItemStoreError.corruptedRow("a failed call is missing a required column")
    }
    let size =
      ItemStoreDatabase.isNull(statement, 7)
      ? nil : ItemStoreDatabase.int64(statement, 7)
    let modified =
      ItemStoreDatabase.isNull(statement, 8)
      ? nil : ItemStoreDatabase.int64(statement, 8)
    let stamp = size.map {
      UploadStamp(size: $0, modifiedMilliseconds: modified)
    }
    return FailedCall(
      identifier: identifier,
      name: name,
      reason: reason,
      code: code,
      failedAt: Date(
        timeIntervalSince1970: TimeInterval(ItemStoreDatabase.int64(statement, 4))),
      consecutiveUnknown: Int(ItemStoreDatabase.int64(statement, 5)),
      cancelled: ItemStoreDatabase.int64(statement, 6) == 1,
      stamp: stamp
    )
  }
}
