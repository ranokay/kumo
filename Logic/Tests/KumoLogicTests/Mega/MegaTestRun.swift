import Foundation
import KumoLogic

/// The `/Kumo tests/` folder SDK runs write in. Its run folders are named with
/// an ISO 8601 stamp, so a later run can delete the ones older than a day.
public enum MegaTestRun {
  public static let testsFolderName = "Kumo tests"
  public static let maximumAge: TimeInterval = 24 * 60 * 60

  /// Finds `/Kumo tests` under the Cloud Drive root, creating it if needed.
  public static func ensureTestsFolder(_ mega: any MegaProtocol, root: MegaNode) async throws
    -> MegaNode
  {
    if let existing = try await findTestsFolder(mega, root: root) {
      return existing
    }
    do {
      return try await mega.createFolder(named: testsFolderName, in: root.handle)
    } catch MegaError.alreadyExists {
      // Two tests in the same run may have raced to create it.
      guard let existing = try await findTestsFolder(mega, root: root) else {
        throw MegaError.alreadyExists(testsFolderName)
      }
      return existing
    }
  }

  private static func findTestsFolder(
    _ mega: any MegaProtocol,
    root: MegaNode
  ) async throws -> MegaNode? {
    let children = try await mega.children(of: root.handle)
    return children.first { $0.name == testsFolderName && $0.kind == .folder }
  }

  /// Deletes every run folder older than a day. Names that are not run folders
  /// are left alone, and so are files.
  public static func prune(
    _ mega: any MegaProtocol,
    testsFolder: MegaNode,
    now: Date = Date()
  ) async throws {
    let children = try await mega.children(of: testsFolder.handle)
    for child in children {
      guard child.kind == .folder, let date = date(fromRunID: child.name) else { continue }
      guard date < now.addingTimeInterval(-maximumAge) else { continue }
      do {
        try await mega.remove(child.handle)
      } catch {
        // Another test running in parallel may have pruned this folder first.
        let remaining = try await mega.children(of: testsFolder.handle)
        if remaining.contains(where: { $0.handle == child.handle }) {
          throw error
        }
      }
    }
  }

  /// Deletes run folders older than a day, creates `/Kumo tests/<runID>/`,
  /// runs the body, then deletes that folder for good, whether the body passed
  /// or failed.
  public static func withRun<T>(
    _ mega: any MegaProtocol,
    testsFolder: MegaNode,
    runID: String,
    now: Date = Date(),
    _ body: (MegaNode) async throws -> T
  ) async throws -> T {
    try await prune(mega, testsFolder: testsFolder, now: now)
    let run = try await mega.createFolder(named: runID, in: testsFolder.handle)
    do {
      let value = try await body(run)
      try await mega.remove(run.handle)
      return value
    } catch {
      try? await mega.remove(run.handle)
      throw error
    }
  }

  public static func runID(at date: Date = Date(), suffix: String? = nil) -> String {
    let random = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8))
    return "\(stamp(for: date))-\(suffix ?? random)"
  }

  /// The date in a run folder's name, or nil when the name is not a run folder.
  public static func date(fromRunID name: String) -> Date? {
    // A run ID is the 20-character timestamp, "-", then a suffix.
    guard name.count > 20, name.dropFirst(20).first == "-" else { return nil }
    let prefix = String(name.prefix(20))
    let formatter = makeFormatter()
    guard let date = formatter.date(from: prefix), formatter.string(from: date) == prefix else {
      return nil
    }
    return date
  }

  private static func stamp(for date: Date) -> String {
    makeFormatter().string(from: date)
  }

  private static func makeFormatter() -> DateFormatter {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyy-MM-dd'T'HH-mm-ss'Z'"
    return formatter
  }
}
