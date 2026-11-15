import Foundation

/// One item as the store keeps it. The identifier outlives the MEGA handle
/// (ADR-0003); a nil parent means the Cloud Drive root, which Finder shows as
/// `.rootContainer`.
public struct StoredItem: Sendable, Equatable {
  public let identifier: ItemIdentifier
  public let handle: MegaHandle
  public let parent: ItemIdentifier?
  public let name: String
  public let kind: MegaNodeKind
  public let size: Int64?
  public let creationDate: Date
  public let modificationDate: Date?
  public let fingerprint: String?
  /// True only for a row that is a direct child of MEGA's Rubbish Bin. A
  /// descendant of a trashed folder keeps its ordinary parent and this is
  /// false, so "in the Trash" is this flag on the row or on an ancestor. Every
  /// path that writes the flag follows that rule: a move into the bin from
  /// Finder, a move the change feed reports from another client, a full fetch,
  /// a reload and a reconcile.
  public let inTrash: Bool
  /// The Account-wide change sequence of the last change that touched the row
  /// (ADR-0004).
  public let sequence: UInt64
  /// True on the item that kept the Mac's edit in a conflict: the Conflicted
  /// copy (ADR-0005). It stays with the row for the item's life.
  public let conflictedCopy: Bool
  /// The content version Finder still sees when the row's node changed without
  /// its bytes. A package's Conflicted copy moves every row onto a node of the
  /// copy, and a file whose bytes did not change must keep the version the
  /// system already holds, or it is downloaded again (ADR-0005, CONF-9). nil
  /// means the row's handle.
  public let presentedContentVersion: MegaHandle?

  public init(
    identifier: ItemIdentifier,
    handle: MegaHandle,
    parent: ItemIdentifier?,
    name: String,
    kind: MegaNodeKind,
    size: Int64?,
    creationDate: Date,
    modificationDate: Date?,
    fingerprint: String?,
    inTrash: Bool = false,
    sequence: UInt64,
    conflictedCopy: Bool = false,
    presentedContentVersion: MegaHandle? = nil
  ) {
    self.identifier = identifier
    self.handle = handle
    self.parent = parent
    self.name = name
    self.kind = kind
    self.size = size
    self.creationDate = creationDate
    self.modificationDate = modificationDate
    self.fingerprint = fingerprint
    self.inTrash = inTrash
    self.sequence = sequence
    self.conflictedCopy = conflictedCopy
    self.presentedContentVersion = presentedContentVersion
  }
}

/// The path a row had when the store deleted it, kept with its tombstone so a
/// create or move into a folder MEGA or the user deleted can re-create it
/// (ADR-0005). The identifier is the one Finder knows, and re-creating the
/// folder keeps it.
public struct RemovedItem: Sendable, Equatable {
  public let identifier: ItemIdentifier
  public let name: String
  public let parent: ItemIdentifier?
  public let kind: MegaNodeKind

  public init(
    identifier: ItemIdentifier,
    name: String,
    parent: ItemIdentifier?,
    kind: MegaNodeKind
  ) {
    self.identifier = identifier
    self.name = name
    self.parent = parent
    self.kind = kind
  }
}

/// One page of the change journal: the rows and tombstones above an anchor,
/// and the anchor that describes the end of the page.
public struct ItemChangePage: Sendable, Equatable {
  public let items: [StoredItem]
  public let deleted: [ItemIdentifier]
  public let anchor: ItemStoreAnchor
  public let moreComing: Bool

  public init(
    items: [StoredItem],
    deleted: [ItemIdentifier],
    anchor: ItemStoreAnchor,
    moreComing: Bool
  ) {
    self.items = items
    self.deleted = deleted
    self.anchor = anchor
    self.moreComing = moreComing
  }
}

/// The last row of a page: its sort key (the MEGA name) and its identifier.
public struct ItemPageToken: Sendable, Equatable, Codable {
  public let name: String
  public let identifier: ItemIdentifier

  public init(name: String, identifier: ItemIdentifier) {
    self.name = name
    self.identifier = identifier
  }
}

public struct ItemPage: Sendable, Equatable {
  public let items: [StoredItem]
  /// Set when another page follows.
  public let next: ItemPageToken?

  public init(items: [StoredItem], next: ItemPageToken?) {
    self.items = items
    self.next = next
  }
}

/// ADR-0004's sync anchor: the store's random epoch plus its change sequence.
public struct ItemStoreAnchor: Sendable, Equatable, CustomStringConvertible {
  public let epoch: UInt64
  public let sequence: UInt64

  public init(epoch: UInt64, sequence: UInt64) {
    self.epoch = epoch
    self.sequence = sequence
  }

  public init?(data: Data) {
    guard let text = String(data: data, encoding: .utf8) else { return nil }
    let parts = text.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 2, parts[0].count == 16,
      let epoch = UInt64(parts[0], radix: 16),
      let sequence = UInt64(parts[1])
    else {
      return nil
    }
    self.init(epoch: epoch, sequence: sequence)
  }

  public var data: Data {
    Data(description.utf8)
  }

  public var description: String {
    "\(String(format: "%016llx", epoch)):\(sequence)"
  }
}

public enum ItemStoreError: Error, Equatable, CustomStringConvertible {
  case storeMissing(String)
  case notInitialized(String)
  case invalidTree(MegaHandle)
  case rootIsNotAnItem(MegaHandle)
  case corruptedRow(String)
  /// The anchor is from another epoch or below the pruned tombstone floor
  /// (ADR-0004).
  case syncAnchorExpired
  /// A newer build stamped the store with a schema this build does not know,
  /// so writing to it could break what that build stored.
  case unsupportedSchema(found: Int32, supported: Int32)
  case sqlite(code: Int32, message: String)

  public var description: String {
    switch self {
    case .storeMissing(let path): return "no item store at \(path)"
    case .notInitialized(let path): return "item store at \(path) has no metadata"
    case .invalidTree(let handle): return "the tree is missing parent \(handle)"
    case .rootIsNotAnItem(let handle): return "the root \(handle) was written as an item"
    case .corruptedRow(let detail): return "an item row is corrupt: \(detail)"
    case .syncAnchorExpired: return "the sync anchor is past the change journal"
    case .unsupportedSchema(let found, let supported):
      return "the item store has schema \(found), and this build writes up to \(supported)"
    case .sqlite(let code, let message): return "SQLite error \(code): \(message)"
    }
  }
}
