/// The rules Kumo applies when an Account's root has no `.megaignore`
/// (ADR-0008).
public enum IgnoreDefaults {
  /// Names the sync engine never syncs, whatever the rules say
  /// (`src/node.cpp:2629-2635` at v10.21.0, `d1c0cb7`).
  static let neverSyncsNames: Set<String> = [
    ".DS_Store",
    "desktop.ini",
    ".Spotlight-V100",
    "Icon\r",
  ]

  /// MEGA's predefined name exclusions (`src/syncfilter.cpp:249-259` at the
  /// pin) without `-:.*`, which ADR-0008 leaves out so dot-files keep syncing.
  public static let patterns = [
    "Thumbs.db",
    "desktop.ini",
    "~*",
    "*~.*",
    "*.crdownload",
    "*.sb-????????-??????",
    "*.tmp",
  ]

  /// The defaults as case-insensitive name exclusions, in file order.
  public static let rules: [IgnoreRule] = patterns.map { pattern in
    IgnoreRule(
      isInclusion: false,
      target: .all,
      kind: .name,
      isInheritable: true,
      pattern: .glob(GlobPattern(Array(pattern.utf8), caseSensitive: false))
    )
  }
}
