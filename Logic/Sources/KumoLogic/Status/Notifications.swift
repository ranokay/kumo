import Foundation
import Synchronization

/// One line the Notifications tab will show. Kumo records the event now; the
/// tab that renders these arrives in a later ticket.
public struct KumoNotification: Sendable, Equatable, Codable {
  public enum Kind: String, Sendable, Codable {
    /// A creation no call picked up within 24 hours went to the Rubbish Bin.
    case strayUpload
  }

  public let kind: Kind
  public let account: String?
  public let text: String
  public let date: Date

  public init(kind: Kind, account: String?, text: String, date: Date) {
    self.kind = kind
    self.account = account
    self.text = text
    self.date = date
  }
}

/// Where the engine records a Notifications entry. The app keeps the log; logic
/// tests pass a recorder.
public protocol NotificationRecording: Sendable {
  func record(_ notification: KumoNotification) async
}

public struct NoNotifications: NotificationRecording {
  public init() {}

  // The protocol's method is async; this recorder has nothing to wait for.
  // swiftlint:disable:next async_without_await
  public func record(_ notification: KumoNotification) async {
    // A caller that has no Notifications tab still has nothing to record.
  }
}

/// An in-memory Notifications log. The panel will read it in a later ticket.
public final class NotificationLog: NotificationRecording, @unchecked Sendable {
  private let entries = Mutex<[KumoNotification]>([])

  public init() {}

  // The protocol's method is async; the log is in memory.
  // swiftlint:disable:next async_without_await
  public func record(_ notification: KumoNotification) async {
    entries.withLock { $0.append(notification) }
  }

  public var recorded: [KumoNotification] {
    entries.withLock { $0 }
  }
}
