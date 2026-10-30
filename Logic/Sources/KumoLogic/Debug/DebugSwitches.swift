import Foundation

/// The debug switch that forces the macOS 26 path of a macOS 27 branch.
///
/// The switch is a file in the app group because fileproviderd launches the
/// extension without the runner's arguments. Debug builds read it at the branch
/// site; release builds pass `false` and follow the SDK's availability.
///
/// Keep the compiler's availability refinement at the branch site:
///
///     if #available(macOS 27, *), !forceMacOS26 {
///       // macOS 27 path, where macOS 27 APIs may be called
///     } else {
///       // macOS 26 path
///     }
///
/// A `Bool` helper that hides `#available` cannot guard a macOS 27 API on a
/// macOS 26 deployment target.
public struct DebugSwitches: Codable, Sendable, Equatable {
  public static let fileName = "DebugSwitches.json"

  public var forceMacOS26: Bool

  public init(forceMacOS26: Bool = false) {
    self.forceMacOS26 = forceMacOS26
  }

  /// A missing or malformed file means no override.
  public static func read(from url: URL) -> DebugSwitches {
    guard
      let data = try? Data(contentsOf: url),
      let value = try? JSONDecoder().decode(DebugSwitches.self, from: data)
    else {
      return DebugSwitches()
    }
    return value
  }

  public func write(to url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try JSONEncoder().encode(self).write(to: url, options: .atomic)
  }
}
