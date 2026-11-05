import Foundation

/// The upload staging folder's housekeeping and the checks a call makes before
/// it starts.
extension AccountUploads {
  /// Deletes clones a crash left behind. A clone for a pending creation stays,
  /// because the system's retry uploads it.
  func sweepStaleFiles() {
    let manager = FileManager.default
    try? manager.createDirectory(at: stagingURL, withIntermediateDirectories: true)
    guard
      let files = try? manager.contentsOfDirectory(
        at: stagingURL, includingPropertiesForKeys: nil)
    else {
      return
    }
    let reader = ItemStoreReader(url: storeURL)
    for file in files {
      guard let item = ItemIdentifier(hex: file.lastPathComponent) else {
        try? manager.removeItem(at: file)
        continue
      }
      let pending = (try? reader.pendingUpload(identifier: item)) ?? nil
      let row = (try? reader.item(item)) ?? nil
      let unclaimed = (try? reader.unclaimedUpload(identifier: item)) ?? nil
      if pending == nil, row == nil, unclaimed == nil {
        try? manager.removeItem(at: file)
      }
    }
  }

  /// A finished upload whose call timed out or never came. `deleteItem` uses it
  /// so the Rubbish Bin holds the last save.
  func unclaimedUpload(_ item: ItemIdentifier) -> UnclaimedUpload? {
    try? ItemStoreReader(url: storeURL).unclaimedUpload(identifier: item)
  }

  func removeStaged(_ item: ItemIdentifier) {
    try? FileManager.default.removeItem(at: stagingURL.appendingPathComponent(item.hex))
  }

  func validateParent(_ parent: ItemIdentifier?, reader: ItemStoreReader) throws {
    guard let parent else { return }
    guard let row = try reader.item(parent) else { throw UploadFailure.itemMissing }
    guard row.kind == .folder else { throw UploadFailure.notAFolder }
  }

  /// A creation whose completion was lost is already committed. The retry gets
  /// its row and starts no second upload (ADR-0003).
  func committedCreation(
    item: ItemIdentifier,
    template: String?,
    stagedPath: URL?
  ) throws -> StoredItem? {
    guard let template,
      let committed = try ItemStoreReader(url: storeURL).item(item)
    else {
      return nil
    }
    if let stagedPath {
      try? FileManager.default.removeItem(at: stagedPath)
    }
    try? ItemStoreWriter(url: storeURL).discardPendingUpload(identifier: item)
    completed[item] = committed
    logger?.info(
      "app answered a replayed creation",
      .identifier(item.hex),
      .identifier(template)
    )
    return committed
  }

  // MEGA may already have the creation: a crash between its answer and the
  // commit leaves the pending row and a reconciled row. Re-key the row MEGA
  // made to the identifier `createItem` minted, without asking MEGA for a
  // second folder or file.
  // swiftlint:disable:next function_parameter_count
  func adoptCreationMEGAAlreadyHad(
    item: ItemIdentifier,
    template: String?,
    name: String,
    parent: ItemIdentifier?,
    kind: MegaNodeKind,
    stagedPath: URL?
  ) throws -> StoredItem? {
    let reader = ItemStoreReader(url: storeURL)
    guard template != nil,
      let pending = try reader.pendingUpload(identifier: item),
      let sameName = try reader.item(named: name, parent: parent),
      sameName.kind == kind,
      sameName.identifier != item,
      sameName.creationDate >= pending.createdAt,
      kind == .folder || fileMatches(sameName, stagedPath: stagedPath)
    else {
      return nil
    }
    let node = MegaNode(
      handle: sameName.handle,
      parent: nil,
      name: sameName.name,
      kind: sameName.kind,
      size: sameName.size,
      creationDate: sameName.creationDate,
      modificationDate: sameName.modificationDate,
      fingerprint: sameName.fingerprint
    )
    let row = try ItemStoreWriter(url: storeURL).commitUpload(
      identifier: item,
      templateIdentifier: template,
      node: node,
      parent: sameName.parent,
      now: clock.now
    )
    if let stagedPath {
      try? FileManager.default.removeItem(at: stagedPath)
    }
    completed[item] = row
    logger?.info(
      "app adopted a creation MEGA already had",
      .identifier(item.hex),
      .identifier(row.handle.hex)
    )
    return row
  }

  /// A file this creation could have made has the staged clone's size and
  /// modification time. A same-name file the user just met on MEGA does not
  /// pass, so its bytes are uploaded instead of silently adopted (ADR-0005).
  func fileMatches(_ row: StoredItem, stagedPath: URL?) -> Bool {
    guard let stagedPath,
      let attributes = try? FileManager.default.attributesOfItem(atPath: stagedPath.path),
      let size = (attributes[.size] as? NSNumber)?.int64Value,
      row.size == size,
      let stagedDate = attributes[.modificationDate] as? Date,
      let rowDate = row.modificationDate
    else {
      return false
    }
    return abs(stagedDate.timeIntervalSince(rowDate)) <= 2
  }
}
