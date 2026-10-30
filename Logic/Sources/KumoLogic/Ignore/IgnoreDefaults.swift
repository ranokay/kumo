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

  /// The defaults as the root `.megaignore` file's text: one `-:<pattern>`
  /// line each. Settings and Restore Defaults write this text (ADR-0008).
  public static let text = patterns.map { "-:\($0)" }.joined(separator: "\n")

  /// The defaults applied as if they were the root `.megaignore`, which is
  /// what ADR-0008 does when an Account's root has no file.
  public static let file = IgnoreFile(text: text)
}
