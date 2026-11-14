/// The MEGA parent a change names, and where a row already sits, for
/// `AccountEdits` (ADR-0005).
extension AccountEdits {
  /// The handle and stored parent a destination asks MEGA for.
  struct Target {
    let handle: MegaHandle
    let parent: ItemIdentifier?
    let inTrash: Bool
  }

  static func target(
    _ destination: ItemDestination,
    reader: ItemStoreReader,
    rootHandle: MegaHandle?,
    rubbishHandle: MegaHandle?
  ) throws -> Target {
    switch destination {
    case .trash:
      guard let rubbishHandle else { throw UploadFailure.trashUnavailable }
      return Target(handle: rubbishHandle, parent: nil, inTrash: true)
    case .parent(let parent):
      guard let parent else {
        guard let rootHandle else { throw UploadFailure.notAFolder }
        return Target(handle: rootHandle, parent: nil, inTrash: false)
      }
      guard let row = try reader.item(parent), row.kind == .folder else {
        throw UploadFailure.notAFolder
      }
      return Target(handle: row.handle, parent: parent, inTrash: false)
    }
  }

  static func currentParentHandle(
    _ row: StoredItem,
    reader: ItemStoreReader,
    rootHandle: MegaHandle?,
    rubbishHandle: MegaHandle?
  ) throws -> MegaHandle? {
    if row.inTrash {
      return rubbishHandle
    }
    guard let parent = row.parent else {
      return rootHandle
    }
    guard let row = try reader.item(parent) else { throw UploadFailure.itemMissing }
    return row.handle
  }

  /// The destination the row already sits in, so a call that changes nothing
  /// can answer without asking MEGA. A direct child of the Rubbish Bin sits in
  /// the Trash; any other row sits in its stored parent.
  static func currentDestination(_ row: StoredItem) -> ItemDestination {
    row.inTrash ? .trash : .parent(row.parent)
  }

  /// Whether MEGA keeps the item in the Rubbish Bin: true for a direct child of
  /// the bin (the only rows that carry `in_trash`) or a descendant of one.
  static func isInTrash(
    _ row: StoredItem,
    reader: ItemStoreReader
  ) throws -> Bool {
    var current: StoredItem? = row
    var seen: Set<ItemIdentifier> = []
    while let item = current {
      if item.inTrash {
        return true
      }
      guard let parent = item.parent, seen.insert(item.identifier).inserted else {
        return false
      }
      current = try reader.item(parent)
    }
    return false
  }

  /// True when `row` is still the version Finder deleted.
  static func matches(_ version: SocketItemVersion, row: StoredItem) -> Bool {
    let presented = ItemPresentation.present(row)
    return presented.contentVersion == version.content
      && presented.metadataVersion == version.metadata
  }

  /// What a permanent delete from the Trash should do with a version that no
  /// longer matches the row (ADR-0005, CONF-7).
  enum DeleteIntent {
    /// The content is unchanged: an earlier call already moved the item here,
    /// so the retry must not escalate to a permanent delete.
    case alreadyTrashed
    /// The Mac's own save moved the content on, so the delete still applies.
    case delete
    /// Another writer made a new Version, so the system puts the item back.
    case rejected
  }

  /// ADR-0005's own-version half of the conflict test. The fingerprint half
  /// needs local bytes, and a delete call carries none, so it is not applied
  /// here: a second writer's Version is rejected even with the same bytes.
  static func deleteIntent(
    _ version: SocketItemVersion,
    row: StoredItem,
    reader: ItemStoreReader
  ) -> DeleteIntent {
    if ItemPresentation.present(row).contentVersion == version.content {
      return .alreadyTrashed
    }
    if (try? reader.isOwnVersion(identifier: row.identifier, handle: row.handle)) == true {
      return .delete
    }
    return .rejected
  }

  /// Whether moving the item into `target` would put a folder inside itself or
  /// one of its descendants. MEGA refuses such a move, so Kumo checks the
  /// store first and lets MEGA keep its arrangement (ADR-0005).
  static func wouldCycle(
    _ item: ItemIdentifier,
    into target: Target,
    reader: ItemStoreReader
  ) -> Bool {
    var current = target.parent
    var seen: Set<ItemIdentifier> = []
    while let identifier = current, seen.insert(identifier).inserted {
      if identifier == item { return true }
      current = (try? reader.item(identifier))?.parent
    }
    return false
  }

  static func stored(
    from result: Result<StoredItem, any Error>
  ) throws -> StoredItem {
    switch result {
    case .success(let row): return row
    case .failure(let error): throw error
    }
  }
}
