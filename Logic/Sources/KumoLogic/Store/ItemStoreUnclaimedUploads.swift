import Foundation
import SQLite3

/// A finished upload no call is waiting on (ADR-0012). It is not an item yet:
/// no read path sees it until a later call claims it, because writing the row
/// would take a journal sequence number Finder could enumerate before its call
/// returned. The staged clone stays beside it, so a retry can tell the same
/// content from a newer save.
public struct UnclaimedUpload: Sendable, Equatable {
  public let identifier: ItemIdentifier
  /// The system template for a creation; nil for an edit.
  public let templateIdentifier: String?
  public let parent: ItemIdentifier?
  public let node: MegaNode
  /// The handle the item held when this upload started, for an edit.
  public let oldHandle: MegaHandle?
  public let stampSize: Int64?
  public let stampModified: Date?
  public let completedAt: Date

  public var isCreation: Bool {
    templateIdentifier != nil
  }

  /// The same content the upload started from. A replay re-clones the source,
  /// which keeps its size and modification date but changes the inode.
  public func matches(size: Int64?, modified: Date?) -> Bool {
    guard let stampSize, let size, stampSize == size else { return false }
    switch (stampModified, modified) {
    case (nil, nil):
      return true
    case (let lhs?, let rhs?):
      return abs(lhs.timeIntervalSince(rhs)) <= 1
    default:
      return false
    }
  }
}

/// The MEGA handles an unclaimed upload keeps out of the change feed and a
/// reload until a call claims it.
public struct UnclaimedUploadHandles: Sendable {
  public let finished: Set<MegaHandle>
  public let old: Set<MegaHandle>

  public init(finished: Set<MegaHandle>, old: Set<MegaHandle>) {
    self.finished = finished
    self.old = old
  }

  public var isEmpty: Bool {
    finished.isEmpty && old.isEmpty
  }
}

/// The `unclaimed_uploads` table. Only the app writes it; the extension never
/// reads it because the rows it holds are not items yet.
enum ItemStoreUnclaimedUploads {
  static let columns = """
    identifier, template_identifier, parent_identifier, handle, name, kind, size,
    creation_date, modification_date, fingerprint, old_handle, stamp_size,
    stamp_modified, completed_at
    """

  static func record(_ upload: UnclaimedUpload, in handle: OpaquePointer) throws {
    let insert = try ItemStoreDatabase.prepare(
      handle,
      """
      INSERT INTO unclaimed_uploads (
        identifier, template_identifier, parent_identifier, handle, name, kind, size,
        creation_date, modification_date, fingerprint, old_handle, stamp_size,
        stamp_modified, completed_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(identifier) DO UPDATE SET
        template_identifier = excluded.template_identifier,
        parent_identifier = excluded.parent_identifier,
        handle = excluded.handle,
        name = excluded.name,
        kind = excluded.kind,
        size = excluded.size,
        creation_date = excluded.creation_date,
        modification_date = excluded.modification_date,
        fingerprint = excluded.fingerprint,
        old_handle = excluded.old_handle,
        stamp_size = excluded.stamp_size,
        stamp_modified = excluded.stamp_modified,
        completed_at = excluded.completed_at
      """
    )
    defer { sqlite3_finalize(insert) }
    bind(upload, to: insert)
    _ = try ItemStoreDatabase.step(insert, in: handle)
  }

  static func find(
    identifier: ItemIdentifier,
    in handle: OpaquePointer
  ) throws -> UnclaimedUpload? {
    let select = try ItemStoreDatabase.prepare(
      handle, "SELECT \(columns) FROM unclaimed_uploads WHERE identifier = ?")
    defer { sqlite3_finalize(select) }
    ItemStoreDatabase.bind(select, 1, identifier.hex)
    return try row(from: select, in: handle)
  }

  static func find(template: String, in handle: OpaquePointer) throws -> UnclaimedUpload? {
    let select = try ItemStoreDatabase.prepare(
      handle, "SELECT \(columns) FROM unclaimed_uploads WHERE template_identifier = ?")
    defer { sqlite3_finalize(select) }
    ItemStoreDatabase.bind(select, 1, template)
    return try row(from: select, in: handle)
  }

  static func all(in handle: OpaquePointer) throws -> [UnclaimedUpload] {
    let select = try ItemStoreDatabase.prepare(
      handle, "SELECT \(columns) FROM unclaimed_uploads ORDER BY completed_at, identifier")
    defer { sqlite3_finalize(select) }
    var uploads: [UnclaimedUpload] = []
    while try ItemStoreDatabase.step(select, in: handle) {
      uploads.append(try decode(from: select))
    }
    return uploads
  }

  static func handles(in handle: OpaquePointer) throws -> UnclaimedUploadHandles {
    let select = try ItemStoreDatabase.prepare(
      handle, "SELECT handle, old_handle FROM unclaimed_uploads")
    defer { sqlite3_finalize(select) }
    var finished: Set<MegaHandle> = []
    var old: Set<MegaHandle> = []
    while try ItemStoreDatabase.step(select, in: handle) {
      if let text = ItemStoreDatabase.text(select, 0), let raw = UInt64(text, radix: 16) {
        finished.insert(MegaHandle(raw))
      }
      if let text = ItemStoreDatabase.text(select, 1), let raw = UInt64(text, radix: 16) {
        old.insert(MegaHandle(raw))
      }
    }
    return UnclaimedUploadHandles(finished: finished, old: old)
  }

  static func delete(identifier: ItemIdentifier, in handle: OpaquePointer) throws {
    let delete = try ItemStoreDatabase.prepare(
      handle, "DELETE FROM unclaimed_uploads WHERE identifier = ?")
    defer { sqlite3_finalize(delete) }
    ItemStoreDatabase.bind(delete, 1, identifier.hex)
    _ = try ItemStoreDatabase.step(delete, in: handle)
  }

  private static func bind(_ upload: UnclaimedUpload, to statement: OpaquePointer) {
    ItemStoreDatabase.bind(statement, 1, upload.identifier.hex)
    ItemStoreDatabase.bindOptional(statement, 2, upload.templateIdentifier)
    ItemStoreDatabase.bindOptional(statement, 3, upload.parent?.hex)
    ItemStoreDatabase.bind(statement, 4, upload.node.handle.hex)
    ItemStoreDatabase.bind(statement, 5, upload.node.name)
    ItemStoreDatabase.bind(statement, 6, upload.node.kind == .folder ? "folder" : "file")
    ItemStoreDatabase.bindOptional(statement, 7, upload.node.size)
    ItemStoreDatabase.bind(statement, 8, ItemStoreWriter.seconds(upload.node.creationDate))
    ItemStoreDatabase.bindOptional(
      statement, 9, upload.node.modificationDate.map(ItemStoreWriter.seconds))
    ItemStoreDatabase.bindOptional(statement, 10, upload.node.fingerprint)
    ItemStoreDatabase.bindOptional(statement, 11, upload.oldHandle?.hex)
    ItemStoreDatabase.bindOptional(statement, 12, upload.stampSize)
    ItemStoreDatabase.bindOptional(
      statement, 13, upload.stampModified.map(ItemStoreWriter.seconds))
    ItemStoreDatabase.bind(statement, 14, ItemStoreWriter.seconds(upload.completedAt))
  }

  private static func row(
    from select: OpaquePointer,
    in handle: OpaquePointer
  ) throws -> UnclaimedUpload? {
    guard try ItemStoreDatabase.step(select, in: handle) else { return nil }
    return try decode(from: select)
  }

  private static func decode(from select: OpaquePointer) throws -> UnclaimedUpload {
    guard
      let identifierText = ItemStoreDatabase.text(select, 0),
      let identifier = ItemIdentifier(hex: identifierText),
      let handleText = ItemStoreDatabase.text(select, 3),
      let rawHandle = UInt64(handleText, radix: 16),
      let name = ItemStoreDatabase.text(select, 4),
      let kindText = ItemStoreDatabase.text(select, 5)
    else {
      throw ItemStoreError.corruptedRow("an unclaimed upload is corrupt")
    }
    let node = MegaNode(
      handle: MegaHandle(rawHandle),
      parent: nil,
      name: name,
      kind: kindText == "folder" ? .folder : .file,
      size: ItemStoreDatabase.isNull(select, 6)
        ? nil : Int64(ItemStoreDatabase.int64(select, 6)),
      creationDate: Date(
        timeIntervalSince1970: TimeInterval(ItemStoreDatabase.int64(select, 7))),
      modificationDate: ItemStoreDatabase.isNull(select, 8)
        ? nil : Date(timeIntervalSince1970: TimeInterval(ItemStoreDatabase.int64(select, 8))),
      fingerprint: ItemStoreDatabase.text(select, 9)
    )
    let oldRaw = ItemStoreDatabase.text(select, 10).flatMap { UInt64($0, radix: 16) }
    return UnclaimedUpload(
      identifier: identifier,
      templateIdentifier: ItemStoreDatabase.text(select, 1),
      parent: ItemStoreDatabase.text(select, 2).flatMap(ItemIdentifier.init(hex:)),
      node: node,
      oldHandle: oldRaw.map(MegaHandle.init(rawValue:)),
      stampSize: ItemStoreDatabase.isNull(select, 11)
        ? nil : Int64(ItemStoreDatabase.int64(select, 11)),
      stampModified: ItemStoreDatabase.isNull(select, 12)
        ? nil : Date(timeIntervalSince1970: TimeInterval(ItemStoreDatabase.int64(select, 12))),
      completedAt: Date(
        timeIntervalSince1970: TimeInterval(ItemStoreDatabase.int64(select, 13)))
    )
  }
}
