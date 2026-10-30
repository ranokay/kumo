import Foundation
import SQLite3

/// The shared read side of an Account's item store. The app and the extension
/// both use it; it never writes. Each call opens a read-only connection, so a
/// reader is safe while the app's writer commits (WAL, ADR-0002).
public struct ItemStoreReader: Sendable {
  public let url: URL

  public init(url: URL) {
    self.url = url
  }

  public func item(_ identifier: ItemIdentifier) throws -> StoredItem? {
    let handle = try open()
    defer { sqlite3_close(handle) }
    let statement = try ItemStoreDatabase.prepare(
      handle,
      "SELECT \(Self.columns) FROM items WHERE identifier = ?"
    )
    defer { sqlite3_finalize(statement) }
    ItemStoreDatabase.bind(statement, 1, identifier.hex)
    guard try ItemStoreDatabase.step(statement, in: handle) else { return nil }
    return try Self.item(from: statement)
  }

  /// One row by its parent and name. A nil parent is the Cloud Drive root.
  public func item(named name: String, parent: ItemIdentifier?) throws -> StoredItem? {
    let handle = try open()
    defer { sqlite3_close(handle) }
    let statement = try ItemStoreDatabase.prepare(
      handle,
      "SELECT \(Self.columns) FROM items WHERE name = ? AND parent_identifier IS ?"
    )
    defer { sqlite3_finalize(statement) }
    ItemStoreDatabase.bind(statement, 1, name)
    bindParent(parent, to: statement, at: 2)
    guard try ItemStoreDatabase.step(statement, in: handle) else { return nil }
    return try Self.item(from: statement)
  }

  /// The row at a slash-separated path below the root, walked one name at a
  /// time so a never-opened folder needs no File Provider enumeration.
  public func item(at path: [String]) throws -> StoredItem? {
    var parent: ItemIdentifier?
    var found: StoredItem?
    for component in path {
      guard let row = try item(named: component, parent: parent) else { return nil }
      found = row
      parent = row.identifier
    }
    return found
  }

  public func itemCount() throws -> Int {
    let handle = try open()
    defer { sqlite3_close(handle) }
    let statement = try ItemStoreDatabase.prepare(handle, "SELECT COUNT(*) FROM items")
    defer { sqlite3_finalize(statement) }
    guard try ItemStoreDatabase.step(statement, in: handle) else { return 0 }
    return Int(ItemStoreDatabase.int64(statement, 0))
  }

  /// Lists one folder in keyset order. The page token holds the last row's
  /// sort key and identifier, so pages stay stable while the store changes.
  public func page(
    parent: ItemIdentifier?,
    after token: ItemPageToken?,
    limit: Int
  ) throws -> ItemPage {
    let pageSize = max(limit, 1)
    let handle = try open()
    defer { sqlite3_close(handle) }

    let statement: OpaquePointer
    if let token {
      statement = try ItemStoreDatabase.prepare(
        handle,
        """
        SELECT \(Self.columns) FROM items
        WHERE parent_identifier IS ?
          AND (name > ? OR (name = ? AND identifier > ?))
        ORDER BY name, identifier
        LIMIT ?
        """
      )
      bindParent(parent, to: statement, at: 1)
      ItemStoreDatabase.bind(statement, 2, token.name)
      ItemStoreDatabase.bind(statement, 3, token.name)
      ItemStoreDatabase.bind(statement, 4, token.identifier.hex)
      ItemStoreDatabase.bind(statement, 5, Int64(pageSize + 1))
    } else {
      statement = try ItemStoreDatabase.prepare(
        handle,
        """
        SELECT \(Self.columns) FROM items
        WHERE parent_identifier IS ?
        ORDER BY name, identifier
        LIMIT ?
        """
      )
      bindParent(parent, to: statement, at: 1)
      ItemStoreDatabase.bind(statement, 2, Int64(pageSize + 1))
    }
    defer { sqlite3_finalize(statement) }

    return try Self.collect(statement, in: handle, limit: pageSize)
  }

  /// Lists every item, the working set's first enumeration (ADR-0004).
  public func allItems(after token: ItemPageToken?, limit: Int) throws -> ItemPage {
    let pageSize = max(limit, 1)
    let handle = try open()
    defer { sqlite3_close(handle) }

    let statement: OpaquePointer
    if let token {
      statement = try ItemStoreDatabase.prepare(
        handle,
        """
        SELECT \(Self.columns) FROM items
        WHERE name > ? OR (name = ? AND identifier > ?)
        ORDER BY name, identifier
        LIMIT ?
        """
      )
      ItemStoreDatabase.bind(statement, 1, token.name)
      ItemStoreDatabase.bind(statement, 2, token.name)
      ItemStoreDatabase.bind(statement, 3, token.identifier.hex)
      ItemStoreDatabase.bind(statement, 4, Int64(pageSize + 1))
    } else {
      statement = try ItemStoreDatabase.prepare(
        handle,
        """
        SELECT \(Self.columns) FROM items
        ORDER BY name, identifier
        LIMIT ?
        """
      )
      ItemStoreDatabase.bind(statement, 1, Int64(pageSize + 1))
    }
    defer { sqlite3_finalize(statement) }

    return try Self.collect(statement, in: handle, limit: pageSize)
  }

  public func anchor() throws -> ItemStoreAnchor {
    let handle = try open()
    defer { sqlite3_close(handle) }
    guard
      let epochText = try ItemStoreDatabase.metadata(handle, key: "epoch"),
      let sequenceText = try ItemStoreDatabase.metadata(handle, key: "sequence"),
      let epoch = UInt64(epochText, radix: 16),
      let sequence = UInt64(sequenceText)
    else {
      throw ItemStoreError.notInitialized(url.path)
    }
    return ItemStoreAnchor(epoch: epoch, sequence: sequence)
  }

  /// The Cloud Drive root's MEGA handle, which the first full fetch records.
  /// Change batches name it as the parent of top-level items.
  public func rootHandle() throws -> MegaHandle? {
    let handle = try open()
    defer { sqlite3_close(handle) }
    guard let text = try ItemStoreDatabase.metadata(handle, key: "root_handle"),
      let raw = UInt64(text, radix: 16)
    else {
      return nil
    }
    return MegaHandle(raw)
  }

  private func open() throws -> OpaquePointer {
    guard FileManager.default.fileExists(atPath: url.path) else {
      throw ItemStoreError.storeMissing(url.path)
    }
    return try ItemStoreDatabase.open(url, readOnly: true)
  }

  private func bindParent(
    _ parent: ItemIdentifier?,
    to statement: OpaquePointer,
    at index: Int32
  ) {
    if let parent {
      ItemStoreDatabase.bind(statement, index, parent.hex)
    } else {
      ItemStoreDatabase.bindNull(statement, index)
    }
  }

  private static func collect(
    _ statement: OpaquePointer,
    in handle: OpaquePointer,
    limit: Int
  ) throws -> ItemPage {
    var items: [StoredItem] = []
    var hasMore = false
    while try ItemStoreDatabase.step(statement, in: handle) {
      if items.count == limit {
        hasMore = true
        break
      }
      items.append(try item(from: statement))
    }
    guard hasMore, let last = items.last else {
      return ItemPage(items: items, next: nil)
    }
    return ItemPage(items: items, next: ItemPageToken(name: last.name, identifier: last.identifier))
  }

  private static func item(from statement: OpaquePointer) throws -> StoredItem {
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
      fingerprint: ItemStoreDatabase.text(statement, 8)
    )
  }

  private static let columns = """
    identifier, handle, parent_identifier, name, kind, size,
    creation_date, modification_date, fingerprint
    """
}
