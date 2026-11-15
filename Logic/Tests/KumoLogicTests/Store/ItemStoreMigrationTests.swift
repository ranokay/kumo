import Foundation
import KumoLogic
import SQLite3
import Testing

/// A store written before the change journal lacks `items.sequence` and the
/// tombstones table. The app's writer migrates it on resume, before the
/// extension's read-only connections ask for changes.
@Suite("Item store migration")
struct ItemStoreMigrationTests {
  @Test func anOldStoreGainsTheChangeJournal() throws {
    let directory = try makeTemporaryDirectory("store-migration")
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("store.sqlite")
    let root = MegaHandle(0xA100)
    let identifier = ItemIdentifier(rawValue: 0x1234)
    try writeOldStore(url: url, root: root, identifier: identifier)

    // The writer's initializer is the migration the app runs on resume.
    let writer = try ItemStoreWriter(url: url)
    let reader = ItemStoreReader(url: url)

    let row = try #require(try reader.item(identifier))
    #expect(row.sequence == 1, "the migrated row did not start below new changes")
    #expect(try reader.anchor().sequence == 1)

    let added = MegaNode(
      handle: MegaHandle(0xD500),
      parent: root,
      name: "new.txt",
      kind: .file,
      size: 3,
      creationDate: Date(timeIntervalSince1970: 1_800_000_000),
      modificationDate: Date(timeIntervalSince1970: 1_800_000_000),
      fingerprint: nil
    )
    let applied = try writer.applyChanges(
      [MegaNodeChange(node: added, isRemoved: false)],
      now: Date(timeIntervalSince1970: 1_800_000_000)
    )
    #expect(applied != nil)
    #expect(try reader.item(at: ["new.txt"]) != nil)
  }

  @Test("an old store gains the Conflicted-copy flag and the staging tables")
  func anOldStoreGainsTheConflictColumns() throws {
    let directory = try makeTemporaryDirectory("store-conflict-migration")
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("store.sqlite")
    let identifier = ItemIdentifier(rawValue: 0x4321)
    try writeOldStore(url: url, root: MegaHandle(0xA100), identifier: identifier)

    _ = try ItemStoreWriter(url: url)
    let reader = ItemStoreReader(url: url)
    #expect(try reader.item(identifier)?.conflictedCopy == false, "the flag did not default")
    #expect(try reader.stagedEdits().isEmpty)
    #expect(try reader.pendingCloudVersions().isEmpty)
    #expect(try reader.stagingHandle() == nil)
  }

  @Test("a new store and a migrated one are stamped with the schema version")
  func storesAreStampedWithTheSchemaVersion() throws {
    let directory = try makeTemporaryDirectory("store-stamp")
    defer { try? FileManager.default.removeItem(at: directory) }
    let fresh = directory.appendingPathComponent("fresh.sqlite")
    _ = try ItemStoreWriter(url: fresh)
    #expect(userVersion(fresh) == ItemStoreWriter.schemaVersion)

    let old = directory.appendingPathComponent("old.sqlite")
    try writeOldStore(url: old, root: MegaHandle(0xA100), identifier: ItemIdentifier(rawValue: 1))
    #expect(userVersion(old) == 0, "the old store fixture is already stamped")
    _ = try ItemStoreWriter(url: old)
    #expect(userVersion(old) == ItemStoreWriter.schemaVersion)
  }

  @Test("a stamped store is opened without running the migration again")
  func aStampedStoreIsNotMigratedAgain() throws {
    let directory = try makeTemporaryDirectory("store-stamped")
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("store.sqlite")
    _ = try ItemStoreWriter(url: url)
    // A table the migration would create again if it ran.
    execute(url, "DROP TABLE version_halves")

    _ = try ItemStoreWriter(url: url)

    #expect(
      !tableExists(url, "version_halves"),
      "opening a stamped store ran the schema again")
  }

  @Test("a store stamped by a newer build is refused, not written")
  func aNewerStoreIsRefused() throws {
    let directory = try makeTemporaryDirectory("store-newer")
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("store.sqlite")
    _ = try ItemStoreWriter(url: url)
    let newer = ItemStoreWriter.schemaVersion + 1
    execute(url, "PRAGMA user_version = \(newer)")

    #expect(
      throws: ItemStoreError.unsupportedSchema(
        found: newer, supported: ItemStoreWriter.schemaVersion)
    ) {
      _ = try ItemStoreWriter(url: url)
    }
    #expect(userVersion(url) == newer, "the refused store was stamped down")
  }

  @Test func anOldStoreGainsVersionHalves() throws {
    let directory = try makeTemporaryDirectory("store-version-migration")
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("store.sqlite")
    let root = MegaHandle(0xA100)
    let identifier = ItemIdentifier(rawValue: 0x1234)
    try writeOldStore(url: url, root: root, identifier: identifier)

    // The writer's initializer creates the table the same way it migrates the
    // change journal, before any change batch runs.
    let writer = try ItemStoreWriter(url: url)
    let reader = ItemStoreReader(url: url)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let old = MegaNode(
      handle: MegaHandle(0xB100),
      parent: root,
      name: "old.txt",
      kind: .file,
      size: 3,
      creationDate: Date(timeIntervalSince1970: 1_800_000_000),
      modificationDate: Date(timeIntervalSince1970: 1_800_000_000),
      fingerprint: nil
    )
    try writer.applyChanges([MegaNodeChange(node: old, isRemoved: true)], now: now)

    let added = MegaNode(
      handle: MegaHandle(0xD500),
      parent: root,
      name: "old.txt",
      kind: .file,
      size: 4,
      creationDate: Date(timeIntervalSince1970: 1_800_000_100),
      modificationDate: Date(timeIntervalSince1970: 1_800_000_100),
      fingerprint: nil
    )
    try writer.applyChanges([MegaNodeChange(node: added, isRemoved: false)], now: now)

    let row = try #require(try reader.item(at: ["old.txt"]))
    #expect(row.identifier == identifier, "the migrated store lost the version link")
    #expect(row.handle == added.handle)
  }

  @Test("MOVE-2: an old store gains in_trash and the Rubbish Bin without losing rows")
  func anOldStoreGainsTheTrash() throws {
    let directory = try makeTemporaryDirectory("store-trash-migration")
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("store.sqlite")
    let root = MegaHandle(0xA100)
    let bin = MegaHandle(0xA200)
    let identifier = ItemIdentifier(rawValue: 0x1234)
    try writeOldStore(url: url, root: root, identifier: identifier)

    let writer = try ItemStoreWriter(url: url)
    let reader = ItemStoreReader(url: url)
    #expect(try reader.item(identifier)?.inTrash == false)
    #expect(try reader.rubbishHandle() == nil)

    // Resume reconciles the store when it has no Rubbish Bin handle.
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let trashed = MegaNode(
      handle: MegaHandle(0xB100),
      parent: bin,
      name: "old.txt",
      kind: .file,
      size: 3,
      creationDate: now,
      modificationDate: now,
      fingerprint: nil
    )
    try writer.reconcile(items: [trashed], root: root, trashRoot: bin, now: now)

    #expect(try reader.rubbishHandle() == bin)
    let rows = try reader.trashPage(after: nil, limit: 10).items
    #expect(rows.map(\.identifier) == [identifier])
    #expect(try reader.item(at: ["old.txt"]) == nil)
  }

  @Test("CONF-7: an old store's tombstones gain the deleted row's path")
  func anOldStoreGainsTheDeletedPath() throws {
    let directory = try makeTemporaryDirectory("store-removed-migration")
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("store.sqlite")
    let root = MegaHandle(0xA100)
    let identifier = ItemIdentifier(rawValue: 0x1234)
    try writeOldStore(url: url, root: root, identifier: identifier)
    // The tombstones table a store from before this ticket has: no path.
    execute(
      url,
      """
      CREATE TABLE tombstones (
        identifier TEXT PRIMARY KEY NOT NULL,
        sequence INTEGER NOT NULL,
        deleted_at INTEGER NOT NULL
      )
      """)

    let writer = try ItemStoreWriter(url: url)
    let reader = ItemStoreReader(url: url)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let removed = MegaNode(
      handle: MegaHandle(0xB100),
      parent: root,
      name: "old.txt",
      kind: .file,
      size: 3,
      creationDate: now,
      modificationDate: now,
      fingerprint: nil
    )
    try writer.applyChanges([MegaNodeChange(node: removed, isRemoved: true)], now: now)

    let path = try #require(
      try reader.removedItem(identifier), "the delete recorded no path")
    #expect(path.name == "old.txt")
    #expect(path.parent == nil)
    #expect(path.kind == .file)
  }

  @Test("a store written before failed calls gains the table")
  func anOldStoreGainsTheFailedCallsTable() throws {
    let directory = try makeTemporaryDirectory("store-failed-calls-migration")
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("store.sqlite")
    let identifier = ItemIdentifier(rawValue: 0x4321)
    try writeOldStore(url: url, root: MegaHandle(0xA100), identifier: identifier)

    let writer = try ItemStoreWriter(url: url)
    let reader = ItemStoreReader(url: url)
    try writer.recordFailure(
      identifier: identifier,
      name: "old.txt",
      reason: "MEGA refused the request",
      code: .cannotSynchronize,
      consecutiveUnknown: 0,
      cancelled: false,
      stamp: nil,
      now: Date(timeIntervalSince1970: 1_800_000_000)
    )
    #expect(try reader.failedCall(identifier: identifier)?.reason == "MEGA refused the request")
  }

  private func writeOldStore(
    url: URL,
    root: MegaHandle,
    identifier: ItemIdentifier
  ) throws {
    var handle: OpaquePointer?
    #expect(sqlite3_open(url.path, &handle) == SQLITE_OK)
    guard let handle else {
      Issue.record("could not open \(url.path)")
      return
    }
    defer { sqlite3_close(handle) }
    let sql = """
      CREATE TABLE metadata (key TEXT PRIMARY KEY NOT NULL, value TEXT NOT NULL);
      CREATE TABLE items (
        identifier TEXT PRIMARY KEY NOT NULL,
        handle TEXT NOT NULL,
        parent_identifier TEXT,
        name TEXT NOT NULL,
        kind TEXT NOT NULL,
        size INTEGER,
        creation_date INTEGER NOT NULL,
        modification_date INTEGER,
        fingerprint TEXT
      );
      CREATE TABLE used_identifiers (identifier TEXT PRIMARY KEY NOT NULL);
      INSERT INTO metadata (key, value) VALUES
        ('epoch', '0000000000000001'),
        ('sequence', '1'),
        ('root_handle', '\(root.hex)');
      INSERT INTO used_identifiers (identifier) VALUES ('\(identifier.hex)');
      INSERT INTO items (
        identifier, handle, parent_identifier, name, kind, size,
        creation_date, modification_date, fingerprint
      ) VALUES (
        '\(identifier.hex)', '\(MegaHandle(0xB100).hex)', NULL,
        'old.txt', 'file', 3, 1800000000, 1800000000, NULL
      );
      """
    var message: UnsafeMutablePointer<CChar>?
    let result = sqlite3_exec(handle, sql, nil, nil, &message)
    if result != SQLITE_OK {
      let text = message.map { String(cString: $0) } ?? "unknown"
      sqlite3_free(message)
      Issue.record("old store failed: \(text)")
    }
  }

  private func userVersion(_ url: URL) -> Int32 {
    query(url, "PRAGMA user_version") { sqlite3_column_int($0, 0) } ?? 0
  }

  private func tableExists(_ url: URL, _ name: String) -> Bool {
    query(url, "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = '\(name)'") { _ in
      true
    } ?? false
  }

  private func execute(_ url: URL, _ sql: String) {
    var handle: OpaquePointer?
    #expect(sqlite3_open(url.path, &handle) == SQLITE_OK)
    defer { sqlite3_close(handle) }
    #expect(sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK)
  }

  private func query<T>(_ url: URL, _ sql: String, _ read: (OpaquePointer) -> T) -> T? {
    var handle: OpaquePointer?
    #expect(sqlite3_open(url.path, &handle) == SQLITE_OK)
    defer { sqlite3_close(handle) }
    var statement: OpaquePointer?
    #expect(sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK)
    defer { sqlite3_finalize(statement) }
    guard sqlite3_step(statement) == SQLITE_ROW, let statement else { return nil }
    return read(statement)
  }
}
