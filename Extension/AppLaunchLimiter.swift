import Darwin
import Foundation
import KumoLogic

/// Starts Kumo at most once a minute. The stamp is a file in the app group, so
/// the limit holds across extension processes, not only in memory (ADR-0002).
struct AppLaunchLimiter: Sendable {
  struct Stamp: Codable, Sendable {
    let lastLaunch: TimeInterval
  }

  let stampURL: URL
  let interval: TimeInterval

  init(stampURL: URL, interval: TimeInterval = 60) {
    self.stampURL = stampURL
    self.interval = interval
  }

  /// Checks the limit and records the launch in one exclusive section, so two
  /// extension processes cannot both launch inside the interval.
  func claimLaunch(now: Date) -> Bool {
    try? FileManager.default.createDirectory(
      at: stampURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    var claimed = false
    withExclusiveStamp {
      if let stamp = readStamp(),
        now.timeIntervalSince1970 - stamp.lastLaunch < interval
      {
        return
      }
      writeStamp(Stamp(lastLaunch: now.timeIntervalSince1970))
      claimed = true
    }
    return claimed
  }

  private func withExclusiveStamp(_ body: () -> Void) {
    let descriptor = open(stampURL.path, O_RDWR | O_CREAT, 0o600)
    guard descriptor >= 0 else { return }
    defer { close(descriptor) }
    guard flock(descriptor, LOCK_EX) == 0 else { return }
    defer { flock(descriptor, LOCK_UN) }
    body()
  }

  private func readStamp() -> Stamp? {
    guard
      let data = try? Data(contentsOf: stampURL),
      let stamp = try? JSONDecoder().decode(Stamp.self, from: data)
    else {
      return nil
    }
    return stamp
  }

  private func writeStamp(_ stamp: Stamp) {
    guard let data = try? JSONEncoder().encode(stamp) else { return }
    let descriptor = open(stampURL.path, O_WRONLY | O_TRUNC)
    guard descriptor >= 0 else { return }
    defer { close(descriptor) }
    data.withUnsafeBytes { raw in
      guard let base = raw.baseAddress else { return }
      _ = write(descriptor, base, raw.count)
    }
  }
}
