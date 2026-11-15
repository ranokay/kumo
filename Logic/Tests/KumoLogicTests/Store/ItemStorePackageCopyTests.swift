import Foundation
import KumoLogic
import SQLite3
import Testing

/// The record of the nodes a package's Conflicted copy is built from, and the
/// one transaction that gives them the Mac's rows (ADR-0005, CONF-9).
@Suite("Package copy store")
struct ItemStorePackageCopyTests {
  private func node(
    _ handle: UInt64,
    parent: MegaHandle,
    name: String,
    kind: MegaNodeKind,
    size: Int64? = nil,
    fingerprint: String? = nil
  ) -> MegaNode {
    MegaNode(
      handle: MegaHandle(handle),
      parent: parent,
      name: name,
      kind: kind,
      size: size,
      creationDate: Date(timeIntervalSince1970: 1_800_000_000),
      modificationDate: kind == .file ? Date(timeIntervalSince1970: 1_800_000_000) : nil,
      fingerprint: fingerprint
    )
  }

  @Test("the nodes a resolution records are read deepest first and forgotten together")
  func theBuildRecordRoundTrips() throws {
    let directory = try makeTemporaryDirectory("store-package-copy")
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("store.sqlite")
    let writer = try ItemStoreWriter(url: url)
    let reader = ItemStoreReader(url: url)
    let identifier = ItemIdentifier(rawValue: 0x7001)

    try writer.recordPackageCopy(
      identifier: identifier, node: PackageCopyNode(handle: MegaHandle(0x7100), depth: 0))
    try writer.recordPackageCopy(
      identifier: identifier, node: PackageCopyNode(handle: MegaHandle(0x7200), depth: 2))
    try writer.recordPackageCopy(
      identifier: identifier, node: PackageCopyNode(handle: MegaHandle(0x7300), depth: 1))
    // Recording the same node again keeps one row.
    try writer.recordPackageCopy(
      identifier: identifier, node: PackageCopyNode(handle: MegaHandle(0x7100), depth: 0))

    let nodes = try reader.packageCopyNodes(identifier: identifier)
    #expect(nodes.map(\.handle) == [MegaHandle(0x7200), MegaHandle(0x7300), MegaHandle(0x7100)])
    #expect(nodes.map(\.depth) == [2, 1, 0])
    #expect(
      try reader.packageCopyHandles()
        == [MegaHandle(0x7100), MegaHandle(0x7200), MegaHandle(0x7300)])

    try writer.clearPackageCopy(identifier: identifier)
    #expect(try reader.packageCopyNodes(identifier: identifier).isEmpty)
    #expect(try reader.packageCopyHandles().isEmpty)
  }

  @Test("a schema 4 store opens in place with its rows intact")
  func aSchemaFourStoreMigratesInPlace() throws {
    let directory = try makeTemporaryDirectory("store-schema-four")
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("store.sqlite")
    let root = MegaHandle(0x8100)
    let folder = node(0x8200, parent: root, name: "Notes.rtfd", kind: .folder)
    let file = node(
      0x8300, parent: folder.handle, name: "TXT.rtf", kind: .file, size: 12,
      fingerprint: "fingerprint")
    try ItemStoreWriter(url: url).writeFullDrive(root: root, items: [folder, file])
    let before = try #require(try ItemStoreReader(url: url).item(handle: file.handle))

    // A build before this change wrote schema 4 and knew no package copies.
    try execute(url, "DROP TABLE package_copy_nodes")
    try execute(url, "PRAGMA user_version = 4")

    _ = try ItemStoreWriter(url: url)
    let reader = ItemStoreReader(url: url)
    let after = try #require(try reader.item(handle: file.handle))
    #expect(after == before, "the migration changed a row")
    #expect(after.identifier == before.identifier)
    #expect(try reader.item(at: ["Notes.rtfd", "TXT.rtf"]) == before)
    #expect(
      try userVersion(url) == ItemStoreWriter.schemaVersion,
      "the store was not stamped with the new schema")
    #expect(after.presentedContentVersion == nil, "the new column did not default")
    #expect(try reader.packageCopyHandles().isEmpty, "the new table did not appear empty")
  }

  @Test("the copy's transaction keeps every identifier, records own versions and the hold")
  func theCopyIsOneTransaction() throws {
    let directory = try makeTemporaryDirectory("store-package-commit")
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("store.sqlite")
    let root = MegaHandle(0x9100)
    let package = node(0x9200, parent: root, name: "Notes.rtfd", kind: .folder)
    let file = node(
      0x9300, parent: package.handle, name: "TXT.rtf", kind: .file, size: 7,
      fingerprint: "old")
    let extra = node(0x9400, parent: package.handle, name: "gone.txt", kind: .file, size: 3)
    try ItemStoreWriter(url: url).writeFullDrive(root: root, items: [package, file, extra])
    let reader = ItemStoreReader(url: url)
    let packageRow = try #require(try reader.item(handle: package.handle))
    let fileRow = try #require(try reader.item(handle: file.handle))
    let extraRow = try #require(try reader.item(handle: extra.handle))
    let writer = try ItemStoreWriter(url: url)

    try writer.recordPackageCopy(
      identifier: packageRow.identifier,
      node: PackageCopyNode(handle: MegaHandle(0xA200), depth: 0))

    let rebuiltPackage = node(
      0xA100, parent: root, name: "Notes (Conflicted copy).rtfd", kind: .folder)
    let rebuiltFile = node(
      0xA200, parent: MegaHandle(0xA100), name: "TXT.rtf", kind: .file, size: 9,
      fingerprint: "the Mac's")
    let pending = PendingCloudVersion(
      identifier: packageRow.identifier, cloudHandle: package.handle,
      cloudName: package.name, cloudParent: root,
      createdAt: Date(timeIntervalSince1970: 1_800_000_000))

    let committed = try writer.commitPackage(
      [
        PackageCopyRow(
          identifier: packageRow.identifier, node: rebuiltPackage,
          parent: nil, conflictedCopy: true),
        PackageCopyRow(
          identifier: fileRow.identifier, node: rebuiltFile, parent: packageRow.identifier,
          keepsContentVersion: true),
      ],
      dropped: [extraRow.identifier],
      pendingCloud: pending,
      package: packageRow.identifier,
      now: Date(timeIntervalSince1970: 1_800_000_000)
    )

    // Identifiers and paths stay; the nodes and the package's name change.
    #expect(committed[packageRow.identifier]?.identifier == packageRow.identifier)
    #expect(committed[packageRow.identifier]?.name == "Notes (Conflicted copy).rtfd")
    #expect(committed[packageRow.identifier]?.conflictedCopy == true)
    #expect(committed[fileRow.identifier]?.identifier == fileRow.identifier)
    #expect(committed[fileRow.identifier]?.handle == MegaHandle(0xA200))
    // Finder keeps the content version it had for the file whose bytes did not
    // change, so the system does not download it again (ADR-0005, CONF-9).
    #expect(committed[fileRow.identifier]?.presentedContentVersion == fileRow.handle)
    #expect(committed[fileRow.identifier]?.parent == packageRow.identifier)
    #expect(
      try reader.item(at: ["Notes (Conflicted copy).rtfd", "TXT.rtf"])?.handle
        == MegaHandle(0xA200))
    // Every built node is Kumo's own version for its row.
    #expect(
      try reader.isOwnVersion(identifier: fileRow.identifier, handle: MegaHandle(0xA200)))
    #expect(
      try reader.isOwnVersion(
        identifier: packageRow.identifier, handle: MegaHandle(0xA100)))
    // The cloud package's row waits for the copy's rename.
    #expect(try reader.pendingCloudVersions().map(\.identifier) == [packageRow.identifier])
    // The dropped file leaves with a tombstone, and the build record is gone.
    #expect(try reader.item(extraRow.identifier) == nil)
    #expect(try reader.packageCopyHandles().isEmpty)
  }

  private func execute(_ url: URL, _ sql: String) throws {
    var handle: OpaquePointer?
    guard sqlite3_open(url.path, &handle) == SQLITE_OK, let handle else {
      throw ItemStoreError.storeMissing(url.path)
    }
    defer { sqlite3_close(handle) }
    guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
      throw ItemStoreError.corruptedRow("could not run \(sql)")
    }
  }

  private func userVersion(_ url: URL) throws -> Int32 {
    var handle: OpaquePointer?
    guard sqlite3_open(url.path, &handle) == SQLITE_OK, let handle else {
      throw ItemStoreError.storeMissing(url.path)
    }
    defer { sqlite3_close(handle) }
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(handle, "PRAGMA user_version", -1, &statement, nil) == SQLITE_OK,
      let statement
    else {
      throw ItemStoreError.corruptedRow("could not read user_version")
    }
    defer { sqlite3_finalize(statement) }
    guard sqlite3_step(statement) == SQLITE_ROW else {
      throw ItemStoreError.corruptedRow("user_version is empty")
    }
    return sqlite3_column_int(statement, 0)
  }
}
