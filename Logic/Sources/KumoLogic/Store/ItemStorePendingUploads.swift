import Foundation
import SQLite3

/// A creation Kumo started but MEGA has not answered yet (ADR-0003). The
/// identifier is minted before MEGA assigns a handle; the template identifier
/// is the one the system's `createItem` carries, so a creation replayed after a
/// crash finds this row.
public struct PendingUpload: Sendable, Equatable {
  public let identifier: ItemIdentifier
  public let templateIdentifier: String?
  public let parent: ItemIdentifier?
  public let name: String
  public let kind: MegaNodeKind
  /// The content the transfer started from. A store written before stamps
  /// existed has none, and its retry supersedes instead of joining.
  public let stamp: UploadStamp?
  /// A create already answered the system with a name collision. Its retry
  /// picks the free name the system chose instead of colliding again.
  public let collided: Bool
  public let createdAt: Date

  public init(
    identifier: ItemIdentifier,
    templateIdentifier: String?,
    parent: ItemIdentifier?,
    name: String,
    kind: MegaNodeKind,
    stamp: UploadStamp? = nil,
    collided: Bool = false,
    createdAt: Date
  ) {
    self.identifier = identifier
    self.templateIdentifier = templateIdentifier
    self.parent = parent
    self.name = name
    self.kind = kind
    self.stamp = stamp
    self.collided = collided
    self.createdAt = createdAt
  }
}

/// The pending-upload table's only accessors. The app records and clears rows;
/// the extension never writes the item store (ADR-0002).
enum ItemStorePendingUploads {
  static let columns = """
    identifier, template_identifier, parent_identifier, name, kind, stamp_size,
    stamp_modified, collided, created_at
    """

  /// Records a creation, or returns the row already recorded for the same
  /// template or identifier. A second extension process may begin the same
  /// creation; both must receive the first identifier.
  static func record(_ upload: PendingUpload, in handle: OpaquePointer) throws -> PendingUpload {
    if (try find(identifier: upload.identifier, in: handle)) != nil {
      try setStamp(upload.stamp, identifier: upload.identifier, in: handle)
      return try find(identifier: upload.identifier, in: handle) ?? upload
    }
    if let template = upload.templateIdentifier,
      let existing = try find(template: template, in: handle)
    {
      try setStamp(upload.stamp, identifier: existing.identifier, in: handle)
      return try find(identifier: existing.identifier, in: handle) ?? existing
    }
    let insert = try ItemStoreDatabase.prepare(
      handle,
      """
      INSERT INTO pending_uploads (
        identifier, template_identifier, parent_identifier, name, kind, stamp_size,
        stamp_modified, collided, created_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, 0, ?)
      ON CONFLICT(identifier) DO NOTHING
      """
    )
    defer { sqlite3_finalize(insert) }
    ItemStoreDatabase.bind(insert, 1, upload.identifier.hex)
    ItemStoreDatabase.bindOptional(insert, 2, upload.templateIdentifier)
    ItemStoreDatabase.bindOptional(insert, 3, upload.parent?.hex)
    ItemStoreDatabase.bind(insert, 4, upload.name)
    ItemStoreDatabase.bind(insert, 5, upload.kind == .folder ? "folder" : "file")
    ItemStoreDatabase.bindOptional(insert, 6, upload.stamp?.size)
    ItemStoreDatabase.bindOptional(insert, 7, upload.stamp?.modifiedMilliseconds)
    ItemStoreDatabase.bind(insert, 8, ItemStoreWriter.seconds(upload.createdAt))
    _ = try ItemStoreDatabase.step(insert, in: handle)
    if let stored = try find(identifier: upload.identifier, in: handle) {
      return stored
    }
    // A lost race on the template index: return whoever recorded first.
    if let template = upload.templateIdentifier,
      let stored = try find(template: template, in: handle)
    {
      return stored
    }
    throw ItemStoreError.corruptedRow("pending upload \(upload.identifier.hex) was not recorded")
  }

  static func setStamp(
    _ stamp: UploadStamp?,
    identifier: ItemIdentifier,
    in handle: OpaquePointer
  ) throws {
    guard let stamp else { return }
    let update = try ItemStoreDatabase.prepare(
      handle,
      "UPDATE pending_uploads SET stamp_size = ?, stamp_modified = ? WHERE identifier = ?")
    defer { sqlite3_finalize(update) }
    ItemStoreDatabase.bind(update, 1, stamp.size)
    ItemStoreDatabase.bindOptional(update, 2, stamp.modifiedMilliseconds)
    ItemStoreDatabase.bind(update, 3, identifier.hex)
    _ = try ItemStoreDatabase.step(update, in: handle)
  }

  static func find(template: String, in handle: OpaquePointer) throws -> PendingUpload? {
    let select = try ItemStoreDatabase.prepare(
      handle, "SELECT \(columns) FROM pending_uploads WHERE template_identifier = ?")
    defer { sqlite3_finalize(select) }
    ItemStoreDatabase.bind(select, 1, template)
    return try row(from: select, in: handle)
  }

  static func find(identifier: ItemIdentifier, in handle: OpaquePointer) throws -> PendingUpload? {
    let select = try ItemStoreDatabase.prepare(
      handle, "SELECT \(columns) FROM pending_uploads WHERE identifier = ?")
    defer { sqlite3_finalize(select) }
    ItemStoreDatabase.bind(select, 1, identifier.hex)
    return try row(from: select, in: handle)
  }

  static func all(in handle: OpaquePointer) throws -> [PendingUpload] {
    let select = try ItemStoreDatabase.prepare(
      handle, "SELECT \(columns) FROM pending_uploads ORDER BY identifier")
    defer { sqlite3_finalize(select) }
    var uploads: [PendingUpload] = []
    while try ItemStoreDatabase.step(select, in: handle) {
      uploads.append(try decode(from: select))
    }
    return uploads
  }

  /// Records that a create already answered a name collision, so its retry
  /// uploads under the free name the system chose.
  static func markCollided(identifier: ItemIdentifier, in handle: OpaquePointer) throws {
    let update = try ItemStoreDatabase.prepare(
      handle, "UPDATE pending_uploads SET collided = 1 WHERE identifier = ?")
    defer { sqlite3_finalize(update) }
    ItemStoreDatabase.bind(update, 1, identifier.hex)
    _ = try ItemStoreDatabase.step(update, in: handle)
  }

  static func delete(identifier: ItemIdentifier, in handle: OpaquePointer) throws {
    let delete = try ItemStoreDatabase.prepare(
      handle, "DELETE FROM pending_uploads WHERE identifier = ?")
    defer { sqlite3_finalize(delete) }
    ItemStoreDatabase.bind(delete, 1, identifier.hex)
    _ = try ItemStoreDatabase.step(delete, in: handle)
  }

  /// The identifier a creation used once its upload committed, so a replayed
  /// `createItem` finds the same item after the completion was lost (ADR-0003).
  static func created(template: String, in handle: OpaquePointer) throws -> ItemIdentifier? {
    let select = try ItemStoreDatabase.prepare(
      handle, "SELECT identifier FROM created_items WHERE template_identifier = ?")
    defer { sqlite3_finalize(select) }
    ItemStoreDatabase.bind(select, 1, template)
    guard try ItemStoreDatabase.step(select, in: handle),
      let text = ItemStoreDatabase.text(select, 0)
    else {
      return nil
    }
    return ItemIdentifier(hex: text)
  }

  /// The name the system asked the creation under, which a bounced retry carries
  /// even after the Mac's file moved to the bounced name (CONF-10).
  static func createdOriginalName(template: String, in handle: OpaquePointer) throws -> String? {
    let select = try ItemStoreDatabase.prepare(
      handle, "SELECT original_name FROM created_items WHERE template_identifier = ?")
    defer { sqlite3_finalize(select) }
    ItemStoreDatabase.bind(select, 1, template)
    guard try ItemStoreDatabase.step(select, in: handle) else { return nil }
    return ItemStoreDatabase.text(select, 0)
  }

  static func recordCreated(
    template: String,
    identifier: ItemIdentifier,
    originalName: String? = nil,
    now: Date,
    in handle: OpaquePointer
  ) throws {
    let insert = try ItemStoreDatabase.prepare(
      handle,
      """
      INSERT INTO created_items (template_identifier, identifier, created_at, original_name)
      VALUES (?, ?, ?, ?)
      ON CONFLICT(template_identifier) DO UPDATE SET
        identifier = excluded.identifier, created_at = excluded.created_at,
        original_name = COALESCE(created_items.original_name, excluded.original_name)
      """
    )
    defer { sqlite3_finalize(insert) }
    ItemStoreDatabase.bind(insert, 1, template)
    ItemStoreDatabase.bind(insert, 2, identifier.hex)
    ItemStoreDatabase.bind(insert, 3, ItemStoreWriter.seconds(now))
    ItemStoreDatabase.bindOptional(insert, 4, originalName)
    _ = try ItemStoreDatabase.step(insert, in: handle)
  }

  static func deleteCreated(template: String, in handle: OpaquePointer) throws {
    let delete = try ItemStoreDatabase.prepare(
      handle, "DELETE FROM created_items WHERE template_identifier = ?")
    defer { sqlite3_finalize(delete) }
    ItemStoreDatabase.bind(delete, 1, template)
    _ = try ItemStoreDatabase.step(delete, in: handle)
  }

  static func count(in handle: OpaquePointer) throws -> Int {
    let select = try ItemStoreDatabase.prepare(handle, "SELECT COUNT(*) FROM pending_uploads")
    defer { sqlite3_finalize(select) }
    guard try ItemStoreDatabase.step(select, in: handle) else { return 0 }
    return Int(ItemStoreDatabase.int64(select, 0))
  }

  private static func row(
    from select: OpaquePointer,
    in handle: OpaquePointer
  ) throws -> PendingUpload? {
    guard try ItemStoreDatabase.step(select, in: handle) else { return nil }
    return try decode(from: select)
  }

  private static func decode(from select: OpaquePointer) throws -> PendingUpload {
    guard
      let identifierText = ItemStoreDatabase.text(select, 0),
      let identifier = ItemIdentifier(hex: identifierText),
      let name = ItemStoreDatabase.text(select, 3),
      let kindText = ItemStoreDatabase.text(select, 4)
    else {
      throw ItemStoreError.corruptedRow("a pending upload is corrupt")
    }
    return PendingUpload(
      identifier: identifier,
      templateIdentifier: ItemStoreDatabase.text(select, 1),
      parent: ItemStoreDatabase.text(select, 2).flatMap(ItemIdentifier.init(hex:)),
      name: name,
      kind: kindText == "folder" ? .folder : .file,
      stamp: ItemStoreDatabase.isNull(select, 5)
        ? nil
        : UploadStamp(
          size: Int64(ItemStoreDatabase.int64(select, 5)),
          modifiedMilliseconds: ItemStoreDatabase.isNull(select, 6)
            ? nil : ItemStoreDatabase.int64(select, 6)
        ),
      collided: ItemStoreDatabase.int64(select, 7) == 1,
      createdAt: Date(
        timeIntervalSince1970: TimeInterval(ItemStoreDatabase.int64(select, 8)))
    )
  }
}
