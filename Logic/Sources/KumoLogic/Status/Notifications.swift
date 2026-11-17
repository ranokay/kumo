import Foundation
import Synchronization

/// One line the Notifications tab shows. Kumo records the event now; the status
/// model decides the text.
public struct KumoNotification: Sendable, Equatable, Codable {
  public enum Kind: String, Sendable, Codable {
    /// A creation no call picked up within 24 hours went to the Rubbish Bin.
    case strayUpload
    /// A file finished uploading to MEGA.
    case finishedUpload
    /// Kumo kept both sides of a conflict as a Conflicted copy.
    case conflictedCopy
    /// An edit Kumo could not upload where it was went to the Recovered folder.
    case recoveredRescue
    /// A problem the panel pinned a banner for has cleared.
    case clearedProblem
    /// An upload failed for good and its row waits for the Drive's Retry.
    case uploadFailed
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

/// A condition the panel pins a banner for (ADR-0014). It is also the unit the
/// notification rules read: an error posts once when it starts, a warning does
/// not.
public enum ProblemKind: String, Sendable, Codable, CaseIterable {
  case macOffline
  case megaUnreachable
  case storageFull
  case paywall
  case ownerStorageFull
  case downloadLimit
  case locked
  case suspended
  case businessExpired
  case businessGracePeriod
  case driveTurnedOff
  case sessionExpired
  case signedOut

  /// Errors outrank warnings everywhere in the panel.
  public var level: BannerLevel {
    switch self {
    case .storageFull, .paywall, .locked, .suspended, .businessExpired,
      .driveTurnedOff, .sessionExpired, .signedOut:
      return .error
    case .macOffline, .megaUnreachable, .ownerStorageFull, .downloadLimit,
      .businessGracePeriod:
      return .warning
    }
  }

  /// Each error posts one macOS notification when it starts, except the two only
  /// the user causes: turning a Drive off and Signing Out (ADR-0014, ADR-0015).
  public var postsWhenStarted: Bool {
    level == .error && self != .driveTurnedOff && self != .signedOut
  }
}

/// One banner's condition, as the notifier sees it. `text` is the banner's own
/// wording, so the post and the banner never drift apart.
public struct Problem: Sendable, Equatable {
  public let kind: ProblemKind
  public let account: String?
  public let text: String

  public init(kind: ProblemKind, account: String?, text: String) {
    self.kind = kind
    self.account = account
    self.text = text
  }
}

/// Something the status model turns into a Notifications entry, a macOS post, or
/// both. Later tickets send their own events here.
public enum NotificationEvent: Sendable, Equatable {
  case problemStarted(Problem)
  case problemCleared(Problem, started: Date, ended: Date, uploadsResumed: Int)
  case strayUpload(account: String?, name: String, date: Date)
  case finishedUpload(account: String?, name: String, date: Date)
  case conflictedCopy(account: String?, name: String, date: Date)
  case recoveredRescue(account: String?, name: String, date: Date)
  /// One upload's call failed definitively. Several inside a minute post once
  /// (ADR-0012).
  case uploadFailed(account: String?, name: String, reason: String, date: Date)
}

/// What one event produces: a history line, a macOS notification, or nothing.
public struct NotificationDecision: Sendable, Equatable {
  public let entry: KumoNotification?
  public let post: PostedNotification?

  public init(entry: KumoNotification? = nil, post: PostedNotification? = nil) {
    self.entry = entry
    self.post = post
  }
}

/// A macOS notification's content. The status model decides it; the app's
/// adapter hands it to `UNUserNotificationCenter`.
public struct PostedNotification: Sendable, Equatable {
  public let title: String
  public let body: String

  public init(title: String, body: String) {
    self.title = title
    self.body = body
  }
}

/// The two Notifications switches in Settings › General (user story 159).
public struct NotificationSettings: Sendable, Equatable {
  public static let conflictsAndErrorsKey = "KumoNotifyConflictsAndErrors"
  public static let finishedUploadsKey = "KumoNotifyFinishedUploads"

  public var conflictsAndErrors: Bool
  public var finishedUploads: Bool

  public init(conflictsAndErrors: Bool = true, finishedUploads: Bool = false) {
    self.conflictsAndErrors = conflictsAndErrors
    self.finishedUploads = finishedUploads
  }

  /// The saved values, or the defaults when nothing valid was saved.
  public init(defaults: UserDefaults) {
    conflictsAndErrors =
      (defaults.object(forKey: Self.conflictsAndErrorsKey) as? Bool) ?? true
    finishedUploads =
      (defaults.object(forKey: Self.finishedUploadsKey) as? Bool) ?? false
  }

  public func save(to defaults: UserDefaults) {
    defaults.set(conflictsAndErrors, forKey: Self.conflictsAndErrorsKey)
    defaults.set(finishedUploads, forKey: Self.finishedUploadsKey)
  }
}

/// Where the app posts a macOS notification. The app's adapter implements it
/// through `UNUserNotificationCenter`; logic tests pass a recorder.
public protocol NotificationPosting: Sendable {
  func post(_ notification: PostedNotification) async
}

public struct NoNotificationPosts: NotificationPosting {
  public init() {}

  // The protocol's method is async; this poster has nothing to wait for.
  // swiftlint:disable:next async_without_await
  public func post(_: PostedNotification) async {
    // A caller with no macOS notifications still has nothing to post.
  }
}

/// Where the engine sends a notification event. The status model decides what
/// that event logs and posts.
public protocol Notifying: Sendable {
  func notify(_ event: NotificationEvent) async
}

public struct NoNotifications: Notifying {
  public init() {}

  // The protocol's method is async; this notifier has nothing to wait for.
  // swiftlint:disable:next async_without_await
  public func notify(_: NotificationEvent) async {
    // A caller with no Notifications tab still has nothing to record.
  }
}

/// An in-memory Notifications log, read by the panel.
public final class NotificationLog: @unchecked Sendable {
  private let entries = Mutex<[KumoNotification]>([])
  private let continuations = Mutex<[UUID: AsyncStream<KumoNotification>.Continuation]>([:])

  public init() {}

  // The callers are async; the log is in memory.
  // swiftlint:disable:next async_without_await
  public func record(_ notification: KumoNotification) async {
    entries.withLock { $0.append(notification) }
    for continuation in continuations.withLock({ Array($0.values) }) {
      continuation.yield(notification)
    }
  }

  public var recorded: [KumoNotification] {
    entries.withLock { $0 }
  }

  /// Each entry as it is recorded, so the open panel can redraw.
  public var changes: AsyncStream<KumoNotification> {
    AsyncStream { continuation in
      let id = UUID()
      continuations.withLock { $0[id] = continuation }
      continuation.onTermination = { [weak self] _ in
        self?.continuations.withLock { $0[id] = nil }
      }
    }
  }
}

/// The notifier the engine holds: applies the status model's rules, keeps the
/// history and posts through the app's adapter. It posts a problem's start once:
/// a repeated start while the same problem is active is ignored, and a clear
/// lets the next start post again.
public final class NotificationCentre: Notifying, @unchecked Sendable {
  public let log: NotificationLog
  private let poster: any NotificationPosting
  private let settings: @Sendable () -> NotificationSettings
  private let activeProblems = Mutex<Set<ProblemKey>>([])
  /// When the last failed-upload notification posted, so several failures in a
  /// minute post once.
  private let lastFailedUploadPost = Mutex<Date?>(nil)

  public init(
    log: NotificationLog = NotificationLog(),
    poster: any NotificationPosting = NoNotificationPosts(),
    settings: @escaping @Sendable () -> NotificationSettings = { NotificationSettings() }
  ) {
    self.log = log
    self.poster = poster
    self.settings = settings
  }

  public var recorded: [KumoNotification] {
    log.recorded
  }

  public var changes: AsyncStream<KumoNotification> {
    log.changes
  }

  public func notify(_ event: NotificationEvent) async {
    switch event {
    case .problemStarted(let problem):
      let key = ProblemKey(problem)
      // Mark the problem active before the switches are read: a switch turned
      // on mid-problem must not let a repeated start post.
      guard activeProblems.withLock({ $0.insert(key).inserted }) else { return }
    case .problemCleared(let problem, _, _, _):
      // A clear the centre never saw begin logs nothing and posts nothing.
      guard activeProblems.withLock({ $0.remove(ProblemKey(problem)) != nil }) else {
        return
      }
    case .strayUpload, .finishedUpload, .conflictedCopy, .recoveredRescue, .uploadFailed:
      break
    }
    var decision = StatusModel.notification(for: event, settings: settings())
    if case .uploadFailed(_, _, _, let date) = event {
      // Several uploads failing within a minute post one notification. The
      // history still records each one.
      let shouldPost = lastFailedUploadPost.withLock { last -> Bool in
        if let last, date.timeIntervalSince(last) < 60 { return false }
        last = date
        return true
      }
      if !shouldPost {
        decision = NotificationDecision(entry: decision.entry)
      }
    }
    if let entry = decision.entry {
      await log.record(entry)
    }
    if let post = decision.post {
      await poster.post(post)
    }
  }
}

private struct ProblemKey: Hashable {
  let kind: ProblemKind
  let account: String?

  init(_ problem: Problem) {
    kind = problem.kind
    account = problem.account
  }
}
