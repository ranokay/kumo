import Foundation

/// The clock the engine's transfer rules run on. The app uses wall time; logic
/// tests move a manual clock so a 30-second rule takes no time.
public protocol KumoClock: Sendable {
  var now: Date { get }
  func sleep(for interval: TimeInterval) async throws
}

public struct SystemKumoClock: KumoClock {
  public init() {}

  public var now: Date {
    Date()
  }

  public func sleep(for interval: TimeInterval) async throws {
    guard interval > 0 else { return }
    try await Task.sleep(for: .seconds(interval))
  }
}
