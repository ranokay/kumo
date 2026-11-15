/// Pairs the items of one tree with the items of another by relative path, so a
/// tree built by copying keeps the originals' identifiers (ADR-0003's fourth
/// re-keying case). A package's Conflicted copy uses it now, and #82's move
/// across a share boundary will, so it is one unit over plain values with no
/// package code in it (ADR-0005, CONF-9).
public enum TreePairing {
  /// One item of a tree: where it sits, what it is, and the fingerprint that
  /// tells two files the Mac calls the same name apart.
  public struct Item: Sendable, Equatable {
    /// The path below the tree's root, one component per folder.
    public let path: [String]
    public let kind: MegaNodeKind
    /// MEGA's fingerprint; files only, folders carry none.
    public let fingerprint: String?

    public init(path: [String], kind: MegaNodeKind, fingerprint: String? = nil) {
      self.path = path
      self.kind = kind
      self.fingerprint = fingerprint
    }
  }

  /// For each destination item, the index of the source item that is the same
  /// item, or nil when the destination has no counterpart.
  ///
  /// A path matches when the Mac's own name rule says so, so two files whose
  /// names differ only in case or normalization compete for one path and the
  /// fingerprint picks: the same bytes keep the original's identifier, and a
  /// different file under that name is new. A lone candidate needs no
  /// fingerprint, because a save that changed the bytes still belongs to the
  /// same identifier.
  public static func pairs(source: [Item], destination: [Item]) -> [Int?] {
    let keys = source.map(pathKey)
    var taken = Set<Int>()
    return destination.map { item in
      let wanted = pathKey(item)
      let candidates = source.indices.filter { keys[$0] == wanted && !taken.contains($0) }
      guard let match = choose(item, among: candidates, in: source) else { return nil }
      taken.insert(match)
      return match
    }
  }

  /// The source item a destination item pairs with out of the ones sharing its
  /// path: the one with the same bytes when several do, then the one with the
  /// same spelling, then the first left.
  private static func choose(
    _ item: Item,
    among candidates: [Int],
    in source: [Item]
  ) -> Int? {
    guard candidates.count > 1 else { return candidates.first }
    if let fingerprint = item.fingerprint,
      let same = candidates.first(where: { source[$0].fingerprint == fingerprint })
    {
      return same
    }
    if let spelled = candidates.first(where: { sameSpelling(source[$0].path, item.path) }) {
      return spelled
    }
    return candidates.first
  }

  /// Whether two paths are the same spelling, byte for byte.
  private static func sameSpelling(_ lhs: [String], _ rhs: [String]) -> Bool {
    lhs.count == rhs.count
      && zip(lhs, rhs).allSatisfy { MacName.bytesEqual($0, $1) }
  }

  /// The path and kind the Mac compares two items by, through its folding
  /// rule: a file and a folder of one name are different items.
  private static func pathKey(_ item: Item) -> String {
    (item.kind == .folder ? "d/" : "f/")
      + item.path.map(MacName.key).joined(separator: "/")
  }
}
