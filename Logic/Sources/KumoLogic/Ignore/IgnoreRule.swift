/// What an item is, for the rule targets the SDK distinguishes
/// (`src/syncfilter.cpp:841-887` at v10.21.0, `d1c0cb7`).
public enum IgnoreItemKind: Sendable, Equatable {
  case file
  case folder
  case symlink
}

/// What the walk decided for one item. The matcher only ever sees loaded files,
/// so it has no `unknown`, unlike MEGA's `ExclusionState`. A broken or
/// never-valid `.megaignore` is the caller's business: ADR-0008 keeps the
/// folder's last valid rules, and a file that was never valid holds back new
/// items in its folder and below.
public enum IgnoreState: Sendable, Equatable {
  case included
  case excluded
}

/// One parsed name or path rule, the Swift form of the SDK's `StringFilter`
/// (`src/syncfilter.cpp:41-105` at the pin).
public struct IgnoreRule: Sendable {
  /// Which item kinds a rule applies to, the SDK's `Target` classes
  /// (`src/syncfilter.cpp:841-887`).
  public enum Target: Sendable, Equatable {
    case all
    case folder
    case file
    case symlink
  }

  /// What a rule matches, the SDK's name and path filters (`:756-791`).
  public enum Kind: Sendable, Equatable {
    case name
    case path
  }

  /// True for a `+` rule, false for a `-` rule.
  public let isInclusion: Bool

  public let target: Target

  public let kind: Kind

  /// False for an `N` rule, which counts only in the folder that holds it.
  public let isInheritable: Bool

  let pattern: IgnorePattern

  func applies(to kind: IgnoreItemKind) -> Bool {
    switch target {
    case .all:
      return true
    case .folder:
      return kind == .folder
    case .file:
      return kind == .file
    case .symlink:
      return kind == .symlink
    }
  }

  func matches(name: [UInt8], path: [UInt8]) -> Bool {
    pattern.matches(kind == .name ? name : path)
  }
}

/// One `.megaignore` file's size rule, the SDK's `SizeFilter`
/// (`src/syncfilter.cpp:24-39` and `:686-707` at the pin).
///
/// `lower` of zero means no lower limit and `upper` of `UInt64.max` means no
/// upper limit. A lower bound above the upper bound excludes the range between
/// them, both ends included, which is how MEGAsync reads a "between" rule.
public struct IgnoreSizeFilter: Sendable, Equatable {
  var lower: UInt64 = 0
  var upper: UInt64 = .max

  public init() {}

  /// True when a file of this size is kept, the SDK's `SizeFilter::match`.
  func includes(_ size: Int64) -> Bool {
    let size = UInt64(size)
    if lower > upper {
      return size < upper || size > lower
    }
    return size >= lower && size <= upper
  }
}
