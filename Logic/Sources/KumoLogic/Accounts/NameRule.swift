import Foundation

/// The Mac's rule for two names in one folder.
public enum MacName {
  /// The key two names share when the Mac considers them one name in a folder.
  ///
  /// Measured on this Mac's APFS volume (`docs/research/apfs-name-folding.md`):
  /// the volume folds names with Unicode's full case folding and compares them
  /// normalization-insensitively. `café` and `cafe\u{0301}` are one name, as are
  /// `ß`/`ss`, `ς`/`σ`, `K`/`k` and `ﬁ`/`fi`; `ı`/`i` are two. `lowercased()`
  /// alone misses three of those pairs.
  public static func key(_ name: String) -> String {
    name.folding(options: .caseInsensitive, locale: nil)
      .precomposedStringWithCanonicalMapping
  }

  /// Whether the Mac treats two names in one folder as the same name. This is
  /// the one rule every name check uses (ADR-0005).
  /// Whether two names are the same spelling, byte for byte. Swift's `==` treats
  /// NFC and NFD spellings as equal, so a change from one to the other would read
  /// as no change (CONF-11).
  public static func bytesEqual(_ lhs: String, _ rhs: String) -> Bool {
    lhs.utf8.elementsEqual(rhs.utf8)
  }

  public static func isSame(_ lhs: String, _ rhs: String) -> Bool {
    key(lhs) == key(rhs)
  }
}

/// One item MEGA already has under a name the Mac calls taken.
struct NameClashMatch: Sendable {
  let item: StoredItem
  let node: MegaNode
  /// The lookup wrote the row because the store had not seen the node.
  let adopted: Bool
}

/// What a name lookup in a target folder found.
enum NameClashLookup: Sendable {
  case none
  /// The pending creation's own node, already on MEGA before the store saw it.
  /// It is not a clash with itself (UPLOAD-9).
  case own(MegaNode)
  /// The item MEGA has under that name.
  case taken(NameClashMatch)
  /// Another item's running upload or unclaimed marker owns the node. Its call
  /// writes the row; adopting or uploading now would duplicate it or make a
  /// Version of it (UPLOAD-15).
  case settling
}
