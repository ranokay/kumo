import SQLite3

/// The reader's Trash and Rubbish Bin access, which the store keeps beside the
/// Cloud Drive (ADR-0005).
extension ItemStoreReader {
  /// Lists the Drive's Trash: the Rubbish Bin's direct children, which are the
  /// rows whose parent is nil and whose `in_trash` is set. Their own children
  /// stay folders of the Trash, not entries of it.
  public func trashPage(after token: ItemPageToken?, limit: Int) throws -> ItemPage {
    let pageSize = max(limit, 1)
    let handle = try open()
    defer { sqlite3_close(handle) }

    let statement: OpaquePointer
    if let token {
      statement = try ItemStoreDatabase.prepare(
        handle,
        """
        SELECT \(ItemStoreColumns.names) FROM items
        WHERE parent_identifier IS NULL AND in_trash = 1
          AND (name > ? OR (name = ? AND identifier > ?))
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
        SELECT \(ItemStoreColumns.names) FROM items
        WHERE parent_identifier IS NULL AND in_trash = 1
        ORDER BY name, identifier
        LIMIT ?
        """
      )
      ItemStoreDatabase.bind(statement, 1, Int64(pageSize + 1))
    }
    defer { sqlite3_finalize(statement) }

    return try Self.collect(statement, in: handle, limit: pageSize)
  }

  /// The Rubbish Bin root's MEGA handle. A move MEGA reports with this parent
  /// is a move to the Trash. A store written before the Trash was synced has
  /// none until its next reconcile.
  public func rubbishHandle() throws -> MegaHandle? {
    try metadataHandle(key: "rubbish_handle")
  }

  func metadataHandle(key: String) throws -> MegaHandle? {
    let handle = try open()
    defer { sqlite3_close(handle) }
    guard let text = try ItemStoreDatabase.metadata(handle, key: key),
      let raw = UInt64(text, radix: 16)
    else {
      return nil
    }
    return MegaHandle(raw)
  }

}
