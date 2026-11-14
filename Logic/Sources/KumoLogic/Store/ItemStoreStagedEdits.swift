import Foundation
import SQLite3

/// One content edit's staged upload (ADR-0012). The clone uploads to the
/// Account's staging folder under a reserved name; the record survives a crash
/// and the system's retry claims the staged node instead of uploading again.
/// Each staged upload has its own row, so a newer save's row supersedes the
/// older one and the cleanup can delete the node it replaced.
public struct StagedEdit: Sendable, Equatable {
  public let identifier: ItemIdentifier
  /// The unique reserved name the clone uploads under, and the row's key.
  public let name: String
  /// The content the staged transfer holds.
  public let stamp: UploadStamp
  /// The staged node's MEGA handle, once its transfer finished.
  public let stagedHandle: MegaHandle?
  /// The Conflicted copy's name, decided by the second check.
  public let copyName: String?
  /// The second check found a conflict.
  public let conflicted: Bool
  /// The folder the copy commits into, or the Rubbish Bin.
  public let target: ItemDestination
  /// The cloud version a conflict kept, for the row published after the rename.
  public let cloudHandle: MegaHandle?
  /// The edit committed; the staged node only waits for its delete.
  public let committed: Bool
  public let createdAt: Date

  public init(  // NOSONAR: the record's columns travel together.
    identifier: ItemIdentifier,
    name: String,
    stamp: UploadStamp,
    stagedHandle: MegaHandle? = nil,
    copyName: String? = nil,
    conflicted: Bool = false,
    target: ItemDestination = .parent(nil),
    cloudHandle: MegaHandle? = nil,
    committed: Bool = false,
    createdAt: Date
  ) {
    self.identifier = identifier
    self.name = name
    self.stamp = stamp
    self.stagedHandle = stagedHandle
    self.copyName = copyName
    self.conflicted = conflicted
    self.target = target
    self.cloudHandle = cloudHandle
    self.committed = committed
    self.createdAt = createdAt
  }

  /// The same content the staged transfer holds.
  public func matches(_ stamp: UploadStamp) -> Bool {
    self.stamp == stamp
  }

  /// The same row with another staged handle.
  public func with(stagedHandle: MegaHandle) -> StagedEdit {
    StagedEdit(
      identifier: identifier, name: name, stamp: stamp,
      stagedHandle: stagedHandle, copyName: copyName, conflicted: conflicted,
      target: target, cloudHandle: cloudHandle, committed: committed,
      createdAt: createdAt)
  }

  /// The same row with the second check's decision.
  public func with(
    copyName: String,
    conflicted: Bool,
    target: ItemDestination,
    cloudHandle: MegaHandle?
  ) -> StagedEdit {
    StagedEdit(
      identifier: identifier, name: name, stamp: stamp,
      stagedHandle: stagedHandle, copyName: copyName, conflicted: conflicted,
      target: target, cloudHandle: cloudHandle, committed: committed,
      createdAt: createdAt)
  }

  /// The same row, marked committed.
  public var committedEdit: StagedEdit {
    StagedEdit(
      identifier: identifier, name: name, stamp: stamp,
      stagedHandle: stagedHandle, copyName: copyName, conflicted: conflicted,
      target: target, cloudHandle: cloudHandle, committed: true,
      createdAt: createdAt)
  }
}

/// A cloud version a conflict kept, waiting for the copy's on-disk rename
/// before its row joins the change journal (ADR-0005, UPLOAD-7).
public struct PendingCloudVersion: Sendable, Equatable {
  public let identifier: ItemIdentifier
  public let cloudHandle: MegaHandle
  /// The cloud version's name while it waits. A local file still under this
  /// name is the collision the publication must avoid.
  public let cloudName: String
  public let createdAt: Date

  public init(
    identifier: ItemIdentifier,
    cloudHandle: MegaHandle,
    cloudName: String,
    createdAt: Date
  ) {
    self.identifier = identifier
    self.cloudHandle = cloudHandle
    self.cloudName = cloudName
    self.createdAt = createdAt
  }
}

/// The `staged_edits` and `pending_cloud_versions` tables and the record of
/// Kumo's own content versions. Only the app writes them.
enum ItemStoreStagedEdits {
  static let columns = """
    name, identifier, stamp_size, stamp_modified, staged_handle, copy_name,
    conflicted, target_parent, in_trash, cloud_handle, committed, created_at
    """

  static func record(_ edit: StagedEdit, in handle: OpaquePointer) throws {
    let insert = try ItemStoreDatabase.prepare(
      handle,
      """
      INSERT INTO staged_edits (
        name, identifier, stamp_size, stamp_modified, staged_handle, copy_name,
        conflicted, target_parent, in_trash, cloud_handle, committed, created_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(name) DO UPDATE SET
        identifier = excluded.identifier,
        stamp_size = excluded.stamp_size,
        stamp_modified = excluded.stamp_modified,
        staged_handle = excluded.staged_handle,
        copy_name = excluded.copy_name,
        conflicted = excluded.conflicted,
        target_parent = excluded.target_parent,
        in_trash = excluded.in_trash,
        cloud_handle = excluded.cloud_handle,
        committed = excluded.committed,
        created_at = excluded.created_at
      """
    )
    defer { sqlite3_finalize(insert) }
    bind(edit, to: insert)
    _ = try ItemStoreDatabase.step(insert, in: handle)
  }

  static func find(name: String, in handle: OpaquePointer) throws -> StagedEdit? {
    let select = try ItemStoreDatabase.prepare(
      handle, "SELECT \(columns) FROM staged_edits WHERE name = ?")
    defer { sqlite3_finalize(select) }
    ItemStoreDatabase.bind(select, 1, name)
    guard try ItemStoreDatabase.step(select, in: handle) else { return nil }
    return try decode(from: select)
  }

  /// The item's newest staged edit, which is the one a save of that item
  /// continues.
  static func newest(
    identifier: ItemIdentifier,
    in handle: OpaquePointer
  ) throws -> StagedEdit? {
    let select = try ItemStoreDatabase.prepare(
      handle,
      "SELECT \(columns) FROM staged_edits WHERE identifier = ? "
        + "ORDER BY created_at DESC, name DESC LIMIT 1")
    defer { sqlite3_finalize(select) }
    ItemStoreDatabase.bind(select, 1, identifier.hex)
    guard try ItemStoreDatabase.step(select, in: handle) else { return nil }
    return try decode(from: select)
  }

  static func all(in handle: OpaquePointer) throws -> [StagedEdit] {
    let select = try ItemStoreDatabase.prepare(
      handle, "SELECT \(columns) FROM staged_edits ORDER BY created_at, name")
    defer { sqlite3_finalize(select) }
    var edits: [StagedEdit] = []
    while try ItemStoreDatabase.step(select, in: handle) {
      edits.append(try decode(from: select))
    }
    return edits
  }

  /// The staged handles the feed must never publish.
  static func handles(in handle: OpaquePointer) throws -> Set<MegaHandle> {
    let select = try ItemStoreDatabase.prepare(
      handle, "SELECT staged_handle FROM staged_edits WHERE staged_handle IS NOT NULL")
    defer { sqlite3_finalize(select) }
    var handles: Set<MegaHandle> = []
    while try ItemStoreDatabase.step(select, in: handle) {
      if let text = ItemStoreDatabase.text(select, 0), let value = MegaHandle(hex: text) {
        handles.insert(value)
      }
    }
    return handles
  }

  /// Drops everything keyed to a deleted item: its staged records, its own
  /// Version and any pending cloud version.
  static func deleteAll(identifier: ItemIdentifier, in handle: OpaquePointer) throws {
    for table in ["staged_edits", "pending_cloud_versions", "own_versions"] {
      let delete = try ItemStoreDatabase.prepare(
        handle, "DELETE FROM \(table) WHERE identifier = ?")
      defer { sqlite3_finalize(delete) }
      ItemStoreDatabase.bind(delete, 1, identifier.hex)
      _ = try ItemStoreDatabase.step(delete, in: handle)
    }
  }

  static func delete(name: String, in handle: OpaquePointer) throws {
    let delete = try ItemStoreDatabase.prepare(
      handle, "DELETE FROM staged_edits WHERE name = ?")
    defer { sqlite3_finalize(delete) }
    ItemStoreDatabase.bind(delete, 1, name)
    _ = try ItemStoreDatabase.step(delete, in: handle)
  }

  static func recordPending(
    _ pending: PendingCloudVersion,
    in handle: OpaquePointer
  ) throws {
    let insert = try ItemStoreDatabase.prepare(
      handle,
      """
      INSERT INTO pending_cloud_versions (identifier, cloud_handle, cloud_name, created_at)
      VALUES (?, ?, ?, ?)
      ON CONFLICT(identifier) DO UPDATE SET
        cloud_handle = excluded.cloud_handle,
        cloud_name = excluded.cloud_name,
        created_at = excluded.created_at
      """
    )
    defer { sqlite3_finalize(insert) }
    ItemStoreDatabase.bind(insert, 1, pending.identifier.hex)
    ItemStoreDatabase.bind(insert, 2, pending.cloudHandle.hex)
    ItemStoreDatabase.bind(insert, 3, pending.cloudName)
    ItemStoreDatabase.bind(insert, 4, ItemStoreWriter.seconds(pending.createdAt))
    _ = try ItemStoreDatabase.step(insert, in: handle)
  }

  static func pending(in handle: OpaquePointer) throws -> [PendingCloudVersion] {
    let select = try ItemStoreDatabase.prepare(
      handle,
      "SELECT identifier, cloud_handle, cloud_name, created_at "
        + "FROM pending_cloud_versions ORDER BY created_at, identifier")
    defer { sqlite3_finalize(select) }
    var pending: [PendingCloudVersion] = []
    while try ItemStoreDatabase.step(select, in: handle) {
      guard
        let identifier = ItemStoreDatabase.text(select, 0).flatMap(ItemIdentifier.init(hex:)),
        let cloud = ItemStoreDatabase.text(select, 1).flatMap(MegaHandle.init(hex:)),
        let name = ItemStoreDatabase.text(select, 2)
      else {
        throw ItemStoreError.corruptedRow("a pending cloud version is corrupt")
      }
      pending.append(
        PendingCloudVersion(
          identifier: identifier,
          cloudHandle: cloud,
          cloudName: name,
          createdAt: Date(
            timeIntervalSince1970: TimeInterval(ItemStoreDatabase.int64(select, 3)))
        ))
    }
    return pending
  }

  static func deletePending(identifier: ItemIdentifier, in handle: OpaquePointer) throws {
    let delete = try ItemStoreDatabase.prepare(
      handle, "DELETE FROM pending_cloud_versions WHERE identifier = ?")
    defer { sqlite3_finalize(delete) }
    ItemStoreDatabase.bind(delete, 1, identifier.hex)
    _ = try ItemStoreDatabase.step(delete, in: handle)
  }

  static func recordOwnVersion(
    identifier: ItemIdentifier,
    handle nodeHandle: MegaHandle,
    in handle: OpaquePointer
  ) throws {
    let insert = try ItemStoreDatabase.prepare(
      handle,
      """
      INSERT INTO own_versions (identifier, handle) VALUES (?, ?)
      ON CONFLICT(identifier) DO UPDATE SET handle = excluded.handle
      """
    )
    defer { sqlite3_finalize(insert) }
    ItemStoreDatabase.bind(insert, 1, identifier.hex)
    ItemStoreDatabase.bind(insert, 2, nodeHandle.hex)
    _ = try ItemStoreDatabase.step(insert, in: handle)
  }

  static func isOwnVersion(
    identifier: ItemIdentifier,
    handle nodeHandle: MegaHandle,
    in handle: OpaquePointer
  ) throws -> Bool {
    let select = try ItemStoreDatabase.prepare(
      handle, "SELECT handle FROM own_versions WHERE identifier = ?")
    defer { sqlite3_finalize(select) }
    ItemStoreDatabase.bind(select, 1, identifier.hex)
    guard try ItemStoreDatabase.step(select, in: handle) else { return false }
    return ItemStoreDatabase.text(select, 0) == nodeHandle.hex
  }

  private static func bind(_ edit: StagedEdit, to statement: OpaquePointer) {
    ItemStoreDatabase.bind(statement, 1, edit.name)
    ItemStoreDatabase.bind(statement, 2, edit.identifier.hex)
    ItemStoreDatabase.bind(statement, 3, edit.stamp.size)
    ItemStoreDatabase.bindOptional(statement, 4, edit.stamp.modifiedMilliseconds)
    ItemStoreDatabase.bindOptional(statement, 5, edit.stagedHandle?.hex)
    ItemStoreDatabase.bindOptional(statement, 6, edit.copyName)
    ItemStoreDatabase.bind(statement, 7, Int64(edit.conflicted ? 1 : 0))
    var parent: String?
    var inTrash = false
    switch edit.target {
    case .parent(let identifier):
      parent = identifier?.hex
    case .trash:
      inTrash = true
    }
    ItemStoreDatabase.bindOptional(statement, 8, parent)
    ItemStoreDatabase.bind(statement, 9, Int64(inTrash ? 1 : 0))
    ItemStoreDatabase.bindOptional(statement, 10, edit.cloudHandle?.hex)
    ItemStoreDatabase.bind(statement, 11, Int64(edit.committed ? 1 : 0))
    ItemStoreDatabase.bind(statement, 12, ItemStoreWriter.seconds(edit.createdAt))
  }

  private static func decode(from select: OpaquePointer) throws -> StagedEdit {
    guard
      let name = ItemStoreDatabase.text(select, 0),
      let identifier = ItemStoreDatabase.text(select, 1).flatMap(ItemIdentifier.init(hex:))
    else {
      throw ItemStoreError.corruptedRow("a staged edit is corrupt")
    }
    let inTrash = ItemStoreDatabase.int64(select, 8) != 0
    return StagedEdit(
      identifier: identifier,
      name: name,
      stamp: UploadStamp(
        size: Int64(ItemStoreDatabase.int64(select, 2)),
        modifiedMilliseconds: ItemStoreDatabase.isNull(select, 3)
          ? nil : ItemStoreDatabase.int64(select, 3)
      ),
      stagedHandle: ItemStoreDatabase.text(select, 4).flatMap(MegaHandle.init(hex:)),
      copyName: ItemStoreDatabase.text(select, 5),
      conflicted: ItemStoreDatabase.int64(select, 6) != 0,
      target: inTrash
        ? .trash
        : .parent(ItemStoreDatabase.text(select, 7).flatMap(ItemIdentifier.init(hex:))),
      cloudHandle: ItemStoreDatabase.text(select, 9).flatMap(MegaHandle.init(hex:)),
      committed: ItemStoreDatabase.int64(select, 10) != 0,
      createdAt: Date(
        timeIntervalSince1970: TimeInterval(ItemStoreDatabase.int64(select, 11)))
    )
  }
}

extension ItemStoreWriter {
  /// Records a staged edit before its transfer starts.
  public func beginStagedEdit(_ edit: StagedEdit) throws {
    try inTransaction { handle in
      try ItemStoreStagedEdits.record(edit, in: handle)
    }
  }

  /// Writes a staged node's handle once its transfer finished, so a retry or a
  /// cleanup can find it.
  public func setStagedHandle(name: String, handle: MegaHandle) throws {
    try inTransaction { transaction in
      guard let edit = try ItemStoreStagedEdits.find(name: name, in: transaction) else {
        return
      }
      try ItemStoreStagedEdits.record(edit.with(stagedHandle: handle), in: transaction)
    }
  }

  /// Records the second check's decision before the copy request: its name,
  /// whether it is a Conflicted copy, where it commits, and the cloud version a
  /// conflict keeps.
  public func setStagedCopy(
    name: String,
    copyName: String,
    conflicted: Bool,
    target: ItemDestination,
    cloudHandle: MegaHandle?
  ) throws {
    try inTransaction { transaction in
      guard let edit = try ItemStoreStagedEdits.find(name: name, in: transaction) else {
        return
      }
      try ItemStoreStagedEdits.record(
        edit.with(
          copyName: copyName, conflicted: conflicted, target: target,
          cloudHandle: cloudHandle),
        in: transaction
      )
    }
  }

  /// Marks the edit committed; the staged node is now only waiting for its
  /// delete.
  public func markStagedCommitted(name: String) throws {
    try inTransaction { transaction in
      guard let edit = try ItemStoreStagedEdits.find(name: name, in: transaction) else {
        return
      }
      try ItemStoreStagedEdits.record(edit.committedEdit, in: transaction)
    }
  }

  public func deleteStagedEdit(name: String) throws {
    try inTransaction { handle in
      try ItemStoreStagedEdits.delete(name: name, in: handle)
    }
  }

  /// Remembers the cloud version a conflict kept, so its row survives a restart
  /// and waits for the copy's rename.
  public func recordPendingCloudVersion(_ pending: PendingCloudVersion) throws {
    try inTransaction { handle in
      try ItemStoreStagedEdits.deletePending(identifier: pending.identifier, in: handle)
      try ItemStoreStagedEdits.recordPending(pending, in: handle)
    }
  }

  public func deletePendingCloudVersion(identifier: ItemIdentifier) throws {
    try inTransaction { handle in
      try ItemStoreStagedEdits.deletePending(identifier: identifier, in: handle)
    }
  }

}

extension ItemStoreReader {
  public func stagedEdit(identifier: ItemIdentifier) throws -> StagedEdit? {
    let handle = try open()
    defer { sqlite3_close(handle) }
    return try ItemStoreStagedEdits.newest(identifier: identifier, in: handle)
  }

  public func stagedEdit(name: String) throws -> StagedEdit? {
    let handle = try open()
    defer { sqlite3_close(handle) }
    return try ItemStoreStagedEdits.find(name: name, in: handle)
  }

  public func stagedEdits() throws -> [StagedEdit] {
    let handle = try open()
    defer { sqlite3_close(handle) }
    return try ItemStoreStagedEdits.all(in: handle)
  }

  /// The staged nodes the feed must never publish.
  public func stagedHandles() throws -> Set<MegaHandle> {
    let handle = try open()
    defer { sqlite3_close(handle) }
    return try ItemStoreStagedEdits.handles(in: handle)
  }

  public func pendingCloudVersions() throws -> [PendingCloudVersion] {
    let handle = try open()
    defer { sqlite3_close(handle) }
    return try ItemStoreStagedEdits.pending(in: handle)
  }

  /// Whether the item's current content version came from Kumo's own upload.
  public func isOwnVersion(
    identifier: ItemIdentifier,
    handle nodeHandle: MegaHandle
  ) throws -> Bool {
    let handle = try open()
    defer { sqlite3_close(handle) }
    return try ItemStoreStagedEdits.isOwnVersion(
      identifier: identifier, handle: nodeHandle, in: handle)
  }

  public func stagingHandle() throws -> MegaHandle? {
    try metadataHandle(key: "staging_handle")
  }
}
