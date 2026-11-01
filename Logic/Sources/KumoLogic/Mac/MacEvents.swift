import Foundation
import Synchronization

/// A Mac event that can leave MEGA's change feed behind.
public enum MacEvent: Sendable, Equatable {
  /// The Mac woke from sleep.
  case woke
  /// `NWPathMonitor` reported the network satisfied after it was not.
  case networkRestored
}

/// The Mac's events as the Account engine sees them. The app implements it over
/// the system wake notification and `NWPathMonitor`; logic tests drive a fake.
public protocol MacEvents: Sendable {
  func events() -> AsyncStream<MacEvent>
}

/// Fans one event out to every Account's stream. `AsyncStream` is
/// single-consumer, and each engine subscribes on its own.
public final class MacEventBroadcaster: @unchecked Sendable {
  private struct State {
    var continuations: [UUID: AsyncStream<MacEvent>.Continuation] = [:]
  }

  private let state = Mutex(State())

  public init() {}

  public func events() -> AsyncStream<MacEvent> {
    let id = UUID()
    let (stream, continuation) = AsyncStream.makeStream(
      of: MacEvent.self,
      bufferingPolicy: .unbounded
    )
    state.withLock { $0.continuations[id] = continuation }
    continuation.onTermination = { [weak self] _ in
      self?.state.withLock { state in
        _ = state.continuations.removeValue(forKey: id)
      }
    }
    return stream
  }

  public func send(_ event: MacEvent) {
    let streams = state.withLock { Array($0.continuations.values) }
    for stream in streams {
      stream.yield(event)
    }
  }

  /// How many engines are listening. Tests use it to wait for the engine's
  /// subscription before sending an event.
  public var subscriberCount: Int {
    state.withLock { $0.continuations.count }
  }
}

/// No events, for an engine no test drives with a Mac.
public struct NoMacEvents: MacEvents {
  public init() {}

  public func events() -> AsyncStream<MacEvent> {
    AsyncStream { continuation in
      continuation.finish()
    }
  }
}
