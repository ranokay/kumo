import Foundation
import Testing

@testable import KumoLogic

@Suite("Debug switches")
struct DebugSwitchesTests {
  @Test func theFileRoundTripsAndAMissingFileMeansNoOverride() throws {
    let directory = try makeTemporaryDirectory("switches")
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent(DebugSwitches.fileName)

    #expect(DebugSwitches.read(from: url) == DebugSwitches())
    try DebugSwitches(forceMacOS26: true).write(to: url)
    #expect(DebugSwitches.read(from: url).forceMacOS26)
    try DebugSwitches(forceMacOS26: false).write(to: url)
    #expect(!DebugSwitches.read(from: url).forceMacOS26)
  }

  @Test func aForcedMacOS26SwitchTakesTheMacOS26Path() {
    if #available(macOS 27, *) {
      #expect(Self.path(forceMacOS26: false) == "macos27")
      #expect(Self.path(forceMacOS26: true) == "macos26")
    } else {
      #expect(Self.path(forceMacOS26: false) == "macos26")
      #expect(Self.path(forceMacOS26: true) == "macos26")
    }
  }

  /// The branch form every macOS 27 branch uses. The `#available` stays in the
  /// condition, so a macOS 27 API inside the first branch is refined.
  private static func path(forceMacOS26: Bool) -> String {
    if #available(macOS 27, *), !forceMacOS26 {
      return "macos27"
    }
    return "macos26"
  }
}
