import AppKit
import Foundation
import KumoLogic

/// Quitting Kumo Dev for a restart, and telling a clean quit from a crash.
extension LiveApp {
  /// Quits the installed Kumo Dev through its own Quit path and waits for it to
  /// exit. It never launches it again: the extension must do that.
  func terminateForRestart(oldPID: pid_t?) throws {
    let quitAt = Date()
    do {
      let answer = try sendDebug(.quit(id: UUID()), timeout: 30)
      print("live quit answer: \(answer)")
    } catch {
      print("live quit send failed: \(error)")
    }
    let deadline = Date().addingTimeInterval(20)
    while runningPID() == oldPID, Date() < deadline {
      Thread.sleep(forTimeInterval: 0.1)
    }
    guard runningPID() != oldPID else {
      throw LiveFailure.unexpected("Kumo Dev did not quit normally")
    }
    // A crash ends the process as a quit does, so the old process's own log
    // must say every engine shut down. ReportCrash writes a report a moment
    // after the exit, so wait for one before calling the quit clean.
    if let oldPID, !loggedCleanShutdown(pid: oldPID) {
      throw LiveFailure.unexpected(
        "Kumo Dev pid \(oldPID) ended without logging that every engine shut down")
    }
    let reportDeadline = Date().addingTimeInterval(5)
    while Date() < reportDeadline {
      if let report = Self.crashReports(since: quitAt).first {
        throw LiveFailure.unexpected(
          "Kumo Dev crashed while quitting: \(report.lastPathComponent)")
      }
      Thread.sleep(forTimeInterval: 0.25)
    }
    print("live quit Kumo Dev and waited for the extension to start it")
  }

  /// Whether the app process `pid` logged the end of its quit path. Each
  /// process writes its own JSON Lines file, named after its pid, under the
  /// app group's `logs` folder.
  func loggedCleanShutdown(pid: pid_t) -> Bool {
    let folder = containerURL.appendingPathComponent("logs")
    let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    return files.contains { name in
      guard name.hasPrefix("app-\(pid)-"), name.hasSuffix(".jsonl"),
        let text = try? String(
          contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
      else { return false }
      return text.contains("\"message\":\"app shut down every engine\"")
    }
  }

  /// Kumo Dev's crash reports written since `date`, told from the user's Kumo
  /// by the bundle ID on the report's first line.
  static func crashReports(since date: Date) -> [URL] {
    let folder = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Logs/DiagnosticReports")
    let files =
      (try? FileManager.default.contentsOfDirectory(
        at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
    return files.filter { url in
      guard url.pathExtension == "ips",
        let created = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate,
        created >= date,
        let text = try? String(contentsOf: url, encoding: .utf8),
        let header = text.split(separator: "\n", maxSplits: 1).first
      else { return false }
      return header.contains("\"bundleID\":\"\(bundleIdentifier)\"")
    }
  }
}
