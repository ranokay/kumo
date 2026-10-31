import Foundation
import Testing

/// The live runner writes this beside its results before `xcodebuild test`.
/// Paths stay outside `~/Library/CloudStorage/`.
struct LiveConfig: Codable, Sendable {
  let runID: String
  let resultsDirectory: String
  let releaseGate: Bool
  let accountService: String
  /// The scenario IDs and areas the runner's `--only` named, such as `OPEN-1`
  /// or `FEED`. Nil runs every scenario.
  let scenarios: [String]?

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
      accountService: "kumo-test-mega",
      scenarios: nil
    )
  }

  var resultsURL: URL {
    URL(fileURLWithPath: resultsDirectory, isDirectory: true)
  }

  /// Whether the runner asked for the release gate; large tests read this.
  static var releaseGate: Bool {
    (try? load())?.releaseGate ?? false
  }

  /// Whether the runner's `--only` names this scenario or its area.
  static func selects(_ scenario: String) -> Bool {
    guard let scenarios = (try? load())?.scenarios else { return true }
    let area = scenario.split(separator: "-").first.map(String.init) ?? scenario
    return scenarios.contains(scenario) || scenarios.contains(area)
  }
}

extension Tag {
  @Tag static var large: Self
}

extension Trait where Self == ConditionTrait {
  /// Runs the test unless the runner's `--only` leaves out its scenario.
  static func scenario(_ id: String) -> Self {
    .enabled(if: LiveConfig.selects(id), "left out by --only")
  }
}
