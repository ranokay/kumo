import Foundation

/// The lookup the SDK runs for a child's name. `MegaClient::childnodebyname`
/// puts the name in NFC (`megaclient.cpp:1830-1840`, `LocalPath::utf8_normalize`
/// in `localpath.cpp:575`), and the node manager then compares that name byte for
/// byte with each child's name (`nodemanager.cpp`, `childNodeByNameType_internal`).
/// Case is not folded. An upload's target is found with this lookup, which is why
/// a save can become a Version of another file whose name differs only in
/// Unicode normalization (CONF-15).
public enum MegaNameLookup {
  /// The name as the SDK's lookup sends it.
  public static func query(_ name: String) -> String {
    name.precomposedStringWithCanonicalMapping
  }

  /// Whether a child named `childName` is one the lookup for `name` finds. Both
  /// names are compared in NFC, so a child stored in either spelling is found by
  /// either spelling of the name (CONF-15).
  public static func hits(_ childName: String, for name: String) -> Bool {
    query(childName).utf8.elementsEqual(query(name).utf8)
  }
}
