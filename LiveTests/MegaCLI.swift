import Foundation

/// The test CLI, used by the live suite as a second writer. `run-live-tests.sh`
/// builds it; `KUMO_MEGA_CLI` overrides the path.
struct MegaCLI {
  let executable: URL
  let service: String

  init(service: String = "kumo-test-mega") throws {
    executable = try Self.locate()
    self.service = service
  }

  /// Runs one write command inside `/Kumo tests/` and returns its output.
  @discardableResult
  func run(_ arguments: [String], timeout: TimeInterval = 120) throws -> String {
    guard let command = arguments.first else {
      throw LiveFailure.commandFailed("kumo-mega needs a command")
    }
    let process = Process()
    process.executableURL = executable
    process.arguments = [command, service] + arguments.dropFirst()
    process.environment = ProcessInfo.processInfo.environment
    let output = Pipe()
    let errors = Pipe()
    process.standardOutput = output
    process.standardError = errors
    try process.run()

    let deadline = Date().addingTimeInterval(timeout)
    while process.isRunning, Date() < deadline {
      Thread.sleep(forTimeInterval: 0.1)
    }
    if process.isRunning {
      process.terminate()
      throw LiveFailure.commandFailed(
        "kumo-mega \(arguments.joined(separator: " ")) did not finish")
    }
    let text =
      String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
      ?? ""
    let errorText =
      String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    guard process.terminationStatus == 0 else {
      throw LiveFailure.commandFailed(
        "kumo-mega \(arguments.joined(separator: " ")) failed: \(errorText)")
    }
    return text
  }

  static func locate() throws -> URL {
    if let override = ProcessInfo.processInfo.environment["KUMO_MEGA_CLI"],
      FileManager.default.isExecutableFile(atPath: override)
    {
      return URL(fileURLWithPath: override)
    }
    let url = LiveConfig.worktree.appendingPathComponent(
      "build/DerivedData/CLI/Build/Products/Debug/kumo-mega")
    guard FileManager.default.isExecutableFile(atPath: url.path) else {
      throw LiveFailure.commandFailed(
        "kumo-mega is not built at \(url.path); run `mise run live-tests` or set KUMO_MEGA_CLI")
    }
    return url
  }
}
