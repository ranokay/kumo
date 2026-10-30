/// Kumo's walk up the folders, ported from the sync engine's
/// `LocalNode::exclusionState` and `calcExcluded` (`src/node.cpp:3803-3864` and
/// `:3929-4011` at v10.21.0, `d1c0cb7`).
///
/// The nearest folder whose file has a matching rule decides, and within one
/// file the last matching line wins. A folder exclusion is final for everything
/// under it, path rules match the path relative to the folder that holds the
/// file, `N` rules count only in that folder, and items are included when
/// nothing matches.
///
/// An item's name and path components are normalised to NFC before matching,
/// as the SDK does when it turns a local name into its cloud form
/// (`LocalPath::utf8_normalize`, `src/localpath.cpp:575-610`, reached through
/// `Path::toName`, `:1374-1379`). Mac names often arrive in NFD.
public struct IgnoreMatcher: Sendable {
  private let files: [String: IgnoreFile]

  /// `files` maps a folder's path in the Drive to the `.megaignore` it holds:
  /// `""` is the root, and `"a/b"` is the folder `b` inside `a`.
  public init(files: [String: IgnoreFile]) {
    var normalized: [String: IgnoreFile] = [:]
    for (folder, file) in files {
      normalized[Self.folderKey(folder)] = file
    }
    self.files = normalized
  }

  /// What the walk decides for an item at `path`, a path in the Drive with
  /// `/` separators. `size` is nil when the item's size is unknown; a negative
  /// size counts as unknown, as `m_off_t` callers pass -1.
  public func state(of path: String, kind: IgnoreItemKind, size: Int64? = nil) -> IgnoreState {
    let components = path.split(separator: "/").map {
      String($0).precomposedStringWithCanonicalMapping
    }
    guard let name = components.last else { return .included }
    let size = size.flatMap { $0 < 0 ? nil : $0 }

    // Every intermediate folder is checked as a folder, top-down and once
    // each, as the engine computes a node's state once and each child reuses
    // it (`src/node.cpp:3939-3940` and `:3979-3995`). A folder exclusion ends
    // the walk for its whole subtree.
    for depth in 1..<components.count {
      let folder = Array(components[..<depth])
      guard let folderName = folder.last else { continue }
      if nodeState(folder, name: folderName, kind: .folder, size: nil) == .excluded {
        return .excluded
      }
    }

    return nodeState(components, name: name, kind: kind, size: size)
  }

  /// One item's state, with every ancestor already known to be included.
  private func nodeState(
    _ components: [String],
    name: String,
    kind: IgnoreItemKind,
    size: Int64?
  ) -> IgnoreState {
    // The engine never syncs these names, whatever the rules say.
    if IgnoreDefaults.neverSyncsNames.contains(name) {
      return .excluded
    }

    if kind == .file {
      // Rules never match a `.megaignore`; only an excluded parent can take it
      // (`src/node.cpp:3998-4002`).
      if name == ".megaignore" {
        return .included
      }

      // Size rules come before name rules and apply to files only
      // (`src/node.cpp:4004-4007`).
      if let size, sizeState(size, components: components) == .excluded {
        return .excluded
      }
    }

    return nameState(name: name, components: components, kind: kind)
  }

  /// The nearest folder with a size rule decides for both bounds
  /// (`src/node.cpp:3836-3864`). A filter that keeps the size stops the walk,
  /// and a name rule can still exclude the file afterwards.
  private func sizeState(_ size: Int64, components: [String]) -> IgnoreState? {
    for depth in stride(from: components.count - 1, through: 0, by: -1) {
      guard let filter = files[Self.folderKey(components[0..<depth])]?.sizeFilter else {
        continue
      }
      return filter.includes(size) ? .included : .excluded
    }
    return nil
  }

  /// The nearest folder with a matching rule decides for name and path rules
  /// (`src/node.cpp:3803-3834`). A rule from a folder above the item's own is
  /// inherited, so its `N` rules are skipped.
  private func nameState(
    name: String,
    components: [String],
    kind: IgnoreItemKind
  ) -> IgnoreState {
    for depth in stride(from: components.count - 1, through: 0, by: -1) {
      guard let file = files[Self.folderKey(components[0..<depth])] else { continue }
      let relativePath = components[depth...].joined(separator: "/")
      let onlyInheritable = depth != components.count - 1
      if let state = file.match(
        name: name,
        path: relativePath,
        kind: kind,
        onlyInheritable: onlyInheritable
      ) {
        return state
      }
    }
    return .included
  }

  /// A folder path with `"/"` separators and no leading, trailing or repeated
  /// ones, in NFC.
  private static func folderKey(_ folder: some StringProtocol) -> String {
    folder.split(separator: "/").map {
      String($0).precomposedStringWithCanonicalMapping
    }.joined(separator: "/")
  }

  private static func folderKey(_ components: ArraySlice<String>) -> String {
    components.joined(separator: "/")
  }
}
