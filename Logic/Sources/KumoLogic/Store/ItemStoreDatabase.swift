import Foundation
import SQLite3

/// The small slice of SQLite Kumo uses. Both interfaces open their own
/// connection per operation, so a reader in the extension never shares a
/// handle with the app's writer.
enum ItemStoreDatabase {
  static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

  /// Closes a connection the reader opened.
  static func close(_ handle: OpaquePointer) {
    sqlite3_close(handle)
  }

  static func open(_ url: URL, readOnly: Bool) throws -> OpaquePointer {
    var handle: OpaquePointer?
    let access = readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
    let result = sqlite3_open_v2(url.path, &handle, access | SQLITE_OPEN_FULLMUTEX, nil)
    guard result == SQLITE_OK, let handle else {
      let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "could not open"
      if let handle {
        sqlite3_close(handle)
      }
      throw ItemStoreError.sqlite(code: result, message: message)
    }
    sqlite3_busy_timeout(handle, 5_000)
    if !readOnly {
      // The extension reads read-only and can't create the -wal and -shm
      // files, so it fails with SQLITE_CANTOPEN once the last writer's close
      // deletes them. Persistent WAL keeps them on disk.
      var persist: Int32 = 1
      sqlite3_file_control(handle, "main", SQLITE_FCNTL_PERSIST_WAL, &persist)
    }
    return handle
  }

  static func execute(_ handle: OpaquePointer, _ sql: String) throws {
    var message: UnsafeMutablePointer<CChar>?
    let result = sqlite3_exec(handle, sql, nil, nil, &message)
    guard result == SQLITE_OK else {
      let text = message.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(handle))
      sqlite3_free(message)
      throw ItemStoreError.sqlite(code: result, message: text)
    }
  }

  static func prepare(_ handle: OpaquePointer, _ sql: String) throws -> OpaquePointer {
    var statement: OpaquePointer?
    let result = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
    guard result == SQLITE_OK, let statement else {
      throw ItemStoreError.sqlite(
        code: result,
        message: String(cString: sqlite3_errmsg(handle))
      )
    }
    return statement
  }

  static func step(_ statement: OpaquePointer, in handle: OpaquePointer) throws -> Bool {
    let result = sqlite3_step(statement)
    switch result {
    case SQLITE_ROW: return true
    case SQLITE_DONE: return false
    default:
      throw ItemStoreError.sqlite(
        code: result,
        message: String(cString: sqlite3_errmsg(handle))
      )
    }
  }

  static func bind(_ statement: OpaquePointer, _ index: Int32, _ value: String) {
    sqlite3_bind_text(statement, index, value, -1, transient)
  }

  static func bind(_ statement: OpaquePointer, _ index: Int32, _ value: Int64) {
    sqlite3_bind_int64(statement, index, value)
  }

  static func bindNull(_ statement: OpaquePointer, _ index: Int32) {
    sqlite3_bind_null(statement, index)
  }

  static func bindOptional(_ statement: OpaquePointer, _ index: Int32, _ value: Int64?) {
    if let value {
      bind(statement, index, value)
    } else {
      bindNull(statement, index)
    }
  }

  static func bindOptional(_ statement: OpaquePointer, _ index: Int32, _ value: String?) {
    if let value {
      bind(statement, index, value)
    } else {
      bindNull(statement, index)
    }
  }

  static func text(_ statement: OpaquePointer, _ column: Int32) -> String? {
    guard let bytes = sqlite3_column_text(statement, column) else { return nil }
    return String(cString: bytes)
  }

  static func int64(_ statement: OpaquePointer, _ column: Int32) -> Int64 {
    sqlite3_column_int64(statement, column)
  }

  static func isNull(_ statement: OpaquePointer, _ column: Int32) -> Bool {
    sqlite3_column_type(statement, column) == SQLITE_NULL
  }

  static func metadata(_ handle: OpaquePointer, key: String) throws -> String? {
    let statement = try prepare(handle, "SELECT value FROM metadata WHERE key = ?")
    defer { sqlite3_finalize(statement) }
    bind(statement, 1, key)
    guard try step(statement, in: handle) else { return nil }
    return text(statement, 0)
  }

  static func setMetadata(_ handle: OpaquePointer, key: String, value: String) throws {
    let statement = try prepare(
      handle,
      "INSERT INTO metadata (key, value) VALUES (?, ?) "
        + "ON CONFLICT(key) DO UPDATE SET value = excluded.value"
    )
    defer { sqlite3_finalize(statement) }
    bind(statement, 1, key)
    bind(statement, 2, value)
    _ = try step(statement, in: handle)
  }

  /// The schema version the store was last migrated to, or 0 for a store that
  /// predates the stamp.
  static func userVersion(_ handle: OpaquePointer) throws -> Int32 {
    let statement = try prepare(handle, "PRAGMA user_version")
    defer { sqlite3_finalize(statement) }
    guard try step(statement, in: handle) else { return 0 }
    return sqlite3_column_int(statement, 0)
  }

  /// Adds the change-journal column to a store written before this ticket.
  /// A fresh store gets it from `schema`; an older one keeps its rows at
  /// sequence 1, which is below every change this ticket writes.
  static func addSequenceColumnIfNeeded(_ handle: OpaquePointer) throws {
    try addColumnIfNeeded(
      handle,
      table: "items",
      column: "sequence",
      definition: "INTEGER NOT NULL DEFAULT 1"
    )
  }

  /// Adds a column to a store written before it existed, so an upgrade never
  /// needs a fresh full fetch.
  static func addColumnIfNeeded(
    _ handle: OpaquePointer,
    table: String,
    column: String,
    definition: String
  ) throws {
    let statement = try prepare(handle, "PRAGMA table_info(\(table))")
    defer { sqlite3_finalize(statement) }
    var found = false
    while try step(statement, in: handle) {
      if text(statement, 1) == column {
        found = true
        break
      }
    }
    guard !found else { return }
    try execute(handle, "ALTER TABLE \(table) ADD COLUMN \(column) \(definition)")
  }

  static let schema = """
    CREATE TABLE IF NOT EXISTS metadata (
      key TEXT PRIMARY KEY NOT NULL,
      value TEXT NOT NULL
    );
    CREATE TABLE IF NOT EXISTS items (
      identifier TEXT PRIMARY KEY NOT NULL,
      handle TEXT NOT NULL,
      parent_identifier TEXT,
      name TEXT NOT NULL,
      kind TEXT NOT NULL,
      size INTEGER,
      creation_date INTEGER NOT NULL,
      modification_date INTEGER,
      fingerprint TEXT,
      sequence INTEGER NOT NULL DEFAULT 1,
      in_trash INTEGER NOT NULL DEFAULT 0,
      conflicted_copy INTEGER NOT NULL DEFAULT 0,
      presented_content_version TEXT
    );
    CREATE INDEX IF NOT EXISTS items_parent_name
      ON items (parent_identifier, name, identifier);
    CREATE INDEX IF NOT EXISTS items_name
      ON items (name, identifier);
    CREATE INDEX IF NOT EXISTS items_handle
      ON items (handle);
    CREATE TABLE IF NOT EXISTS used_identifiers (
      identifier TEXT PRIMARY KEY NOT NULL
    );
    CREATE TABLE IF NOT EXISTS tombstones (
      identifier TEXT PRIMARY KEY NOT NULL,
      sequence INTEGER NOT NULL,
      deleted_at INTEGER NOT NULL,
      name TEXT,
      parent_identifier TEXT,
      kind TEXT
    );
    CREATE INDEX IF NOT EXISTS tombstones_sequence
      ON tombstones (sequence, identifier);
    CREATE TABLE IF NOT EXISTS version_halves (
      identifier TEXT PRIMARY KEY NOT NULL,
      parent_identifier TEXT,
      name TEXT NOT NULL,
      replacement TEXT,
      recorded_at INTEGER NOT NULL
    );
    CREATE INDEX IF NOT EXISTS version_halves_lookup
      ON version_halves (parent_identifier, name);
    CREATE TABLE IF NOT EXISTS pending_uploads (
      identifier TEXT PRIMARY KEY NOT NULL,
      template_identifier TEXT,
      parent_identifier TEXT,
      name TEXT NOT NULL,
      kind TEXT NOT NULL,
      stamp_size INTEGER,
      stamp_modified INTEGER,
      created_at INTEGER NOT NULL
    );
    CREATE UNIQUE INDEX IF NOT EXISTS pending_uploads_template
      ON pending_uploads (template_identifier)
      WHERE template_identifier IS NOT NULL;
    CREATE INDEX IF NOT EXISTS pending_uploads_lookup
      ON pending_uploads (parent_identifier, name, kind);
    CREATE TABLE IF NOT EXISTS created_items (
      template_identifier TEXT PRIMARY KEY NOT NULL,
      identifier TEXT NOT NULL,
      created_at INTEGER NOT NULL,
      original_name TEXT
    );
    CREATE TABLE IF NOT EXISTS unclaimed_uploads (
      identifier TEXT PRIMARY KEY NOT NULL,
      template_identifier TEXT,
      parent_identifier TEXT,
      handle TEXT NOT NULL,
      name TEXT NOT NULL,
      kind TEXT NOT NULL,
      size INTEGER,
      creation_date INTEGER NOT NULL,
      modification_date INTEGER,
      fingerprint TEXT,
      old_handle TEXT,
      stamp_size INTEGER,
      stamp_modified INTEGER,
      in_trash INTEGER NOT NULL DEFAULT 0,
      completed_at INTEGER NOT NULL
    );
    CREATE INDEX IF NOT EXISTS unclaimed_uploads_template
      ON unclaimed_uploads (template_identifier);
    CREATE INDEX IF NOT EXISTS unclaimed_uploads_handle
      ON unclaimed_uploads (handle);
    CREATE INDEX IF NOT EXISTS unclaimed_uploads_old_handle
      ON unclaimed_uploads (old_handle);
    CREATE TABLE IF NOT EXISTS own_versions (
      identifier TEXT PRIMARY KEY NOT NULL,
      handle TEXT NOT NULL
    );
    CREATE TABLE IF NOT EXISTS staged_edits (
      name TEXT PRIMARY KEY NOT NULL,
      identifier TEXT NOT NULL,
      stamp_size INTEGER,
      stamp_modified INTEGER,
      staged_handle TEXT,
      copy_name TEXT,
      conflicted INTEGER NOT NULL DEFAULT 0,
      target_parent TEXT,
      in_trash INTEGER NOT NULL DEFAULT 0,
      cloud_handle TEXT,
      committed INTEGER NOT NULL DEFAULT 0,
      created_at INTEGER NOT NULL
    );
    CREATE INDEX IF NOT EXISTS staged_edits_handle
      ON staged_edits (staged_handle);
    CREATE INDEX IF NOT EXISTS staged_edits_identifier
      ON staged_edits (identifier, created_at);
    CREATE TABLE IF NOT EXISTS pending_cloud_versions (
      identifier TEXT PRIMARY KEY NOT NULL,
      cloud_handle TEXT NOT NULL,
      cloud_name TEXT NOT NULL,
      cloud_parent TEXT NOT NULL,
      created_at INTEGER NOT NULL
    );
    CREATE TABLE IF NOT EXISTS package_copy_nodes (
      identifier TEXT NOT NULL,
      handle TEXT NOT NULL,
      depth INTEGER NOT NULL,
      PRIMARY KEY (identifier, handle)
    );
    CREATE TABLE IF NOT EXISTS failed_calls (
      identifier TEXT PRIMARY KEY NOT NULL,
      name TEXT NOT NULL,
      reason TEXT NOT NULL,
      code TEXT NOT NULL,
      failed_at INTEGER NOT NULL,
      consecutive_unknown INTEGER NOT NULL DEFAULT 0,
      cancelled INTEGER NOT NULL DEFAULT 0,
      stamp_size INTEGER,
      stamp_modified INTEGER
    );
    CREATE INDEX IF NOT EXISTS failed_calls_code
      ON failed_calls (code, identifier);
    """

  /// Indexes that depend on the change-journal column, so they run after the
  /// migration on an older store.
  static let sequenceIndexes = """
    CREATE INDEX IF NOT EXISTS items_sequence
      ON items (sequence, identifier);
    """
}

/// The item row columns both readers and writers decode, in statement order.
enum ItemStoreColumns {
  static let names = """
    identifier, handle, parent_identifier, name, kind, size,
    creation_date, modification_date, fingerprint, sequence, in_trash,
    conflicted_copy, presented_content_version
    """

  static func item(from statement: OpaquePointer) throws -> StoredItem {
    guard
      let identifier = ItemIdentifier(hex: ItemStoreDatabase.text(statement, 0) ?? ""),
      let handleRaw = UInt64(ItemStoreDatabase.text(statement, 1) ?? "", radix: 16),
      let name = ItemStoreDatabase.text(statement, 3),
      let kindText = ItemStoreDatabase.text(statement, 4)
    else {
      throw ItemStoreError.corruptedRow("a required column is missing")
    }
    return StoredItem(
      identifier: identifier,
      handle: MegaHandle(handleRaw),
      parent: ItemStoreDatabase.text(statement, 2).flatMap(ItemIdentifier.init(hex:)),
      name: name,
      kind: kindText == "folder" ? .folder : .file,
      size: ItemStoreDatabase.isNull(statement, 5)
        ? nil : Int64(ItemStoreDatabase.int64(statement, 5)),
      creationDate: Date(
        timeIntervalSince1970: TimeInterval(ItemStoreDatabase.int64(statement, 6))),
      modificationDate: ItemStoreDatabase.isNull(statement, 7)
        ? nil : Date(timeIntervalSince1970: TimeInterval(ItemStoreDatabase.int64(statement, 7))),
      fingerprint: ItemStoreDatabase.text(statement, 8),
      inTrash: ItemStoreDatabase.int64(statement, 10) == 1,
      sequence: UInt64(ItemStoreDatabase.int64(statement, 9)),
      conflictedCopy: ItemStoreDatabase.int64(statement, 11) == 1,
      presentedContentVersion: ItemStoreDatabase.text(statement, 12)
        .flatMap(MegaHandle.init(hex:))
    )
  }
}
