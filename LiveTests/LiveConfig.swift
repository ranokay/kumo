import Foundation
import Testing

/// The live runner writes this beside its results before `xcodebuild test`.
/// Paths stay outside `~/Library/CloudStorage/`.
struct LiveConfig: Codable, Sendable {
  let runID: String
  let resultsDirectory: String
  let releaseGate: Bool
  let accountService: String

  static var worktree: URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
  }

  static func load() throws -> LiveConfig {
    let url = worktree.appendingPathComponent("build/live/run.json")
    if let data = try? Data(contentsOf: url) {
      return try JSONDecoder().decode(LiveConfig.self, from: data)
    }
    let runID = MegaTestRun.runID()
    return LiveConfig(
      runID: runID,
      resultsDirectory: worktree.appendingPathComponent("build/live/\(runID)").path,
      releaseGate: false,
      accountService: "kumo-test-mega"
    )
  }

  var resultsURL: URL {
    URL(fileURLWithPath: resultsDirectory, isDirectory: true)
  }

  /// Whether the runner asked for the release gate; large tests read this.
  static var releaseGate: Bool {
    (try? load())?.releaseGate ?? false
  }
}

extension Tag {
  @Tag static var large: Self
}
