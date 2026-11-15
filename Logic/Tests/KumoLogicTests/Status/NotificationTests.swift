import Foundation
import Synchronization
import Testing

@testable import KumoLogic

/// ADR-0014's notification rules and user stories 146, 147, 156 and 159.
@Suite("Notifications")
struct NotificationTests {
  @Test("NOTIF-1: an error posts once per start, and only the errors that post do")
  func anErrorPostsOncePerStart() async {
    let context = makeCentre()
    let locked = problem(.locked, text: "MEGA has locked one@example.com until you verify.")
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let clear = start.addingTimeInterval(120)

    await context.centre.notify(.problemStarted(locked))
    await context.centre.notify(.problemStarted(locked))
    #expect(context.poster.posts.count == 1, "a repeated start posted again")

    await context.centre.notify(
      .problemCleared(locked, started: start, ended: clear, uploadsResumed: 0))
    #expect(context.poster.posts.count == 1, "clearing posted a notification")

    await context.centre.notify(.problemStarted(locked))
    #expect(context.poster.posts.count == 2, "a new start after a clear did not post")

    let session = problem(.sessionExpired, text: "MEGA ended one@example.com's Session.")
    await context.centre.notify(.problemStarted(session))
    #expect(context.poster.posts.count == 3, "Session expired did not post")

    let signedOut = problem(.signedOut, text: "Signed out.")
    await context.centre.notify(.problemStarted(signedOut))
    #expect(context.poster.posts.count == 3, "Sign Out posted")

    let turnedOff = problem(.driveTurnedOff, text: "Your Drive is turned off.")
    await context.centre.notify(.problemStarted(turnedOff))
    #expect(context.poster.posts.count == 3, "a turned-off Drive posted")

    let warning = problem(.megaUnreachable, text: "Can't reach MEGA.")
    await context.centre.notify(.problemStarted(warning))
    #expect(context.poster.posts.count == 3, "a warning posted")

  }

  @Test("NOTIF-1: a clear the centre never saw start logs nothing")
  func anUnmatchedClearIsDropped() async {
    let context = makeCentre()
    let warning = problem(.megaUnreachable, text: "Can't reach MEGA.")
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    await context.centre.notify(
      .problemCleared(
        warning, started: start, ended: start.addingTimeInterval(60), uploadsResumed: 0))

    #expect(context.centre.recorded.isEmpty)
    #expect(context.poster.posts.isEmpty)
  }

  @Test("NOTIF-2: a clear logs how long the problem lasted and what resumed")
  func aClearLogsItsDurationAndWhatResumed() async {
    let context = makeCentre()
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let twoHoursLater = start.addingTimeInterval(2 * 60 * 60)

    let unreachable = problem(.megaUnreachable, text: "Can't reach MEGA.")
    await context.centre.notify(.problemStarted(unreachable))
    await context.centre.notify(
      .problemCleared(
        unreachable, started: start, ended: twoHoursLater, uploadsResumed: 0))
    #expect(context.centre.recorded.last?.kind == .clearedProblem)
    #expect(context.centre.recorded.last?.text == "MEGA reachable again after 2 h.")
    #expect(context.centre.recorded.last?.account == "one@example.com")
    #expect(context.centre.recorded.last?.date == twoHoursLater)

    let full = problem(.storageFull, text: "one@example.com is out of storage.")
    await context.centre.notify(.problemStarted(full))
    await context.centre.notify(
      .problemCleared(full, started: start, ended: twoHoursLater, uploadsResumed: 4))
    #expect(context.centre.recorded.last?.text == "Storage freed up after 2 h. 4 uploads resumed.")

    let limit = problem(.downloadLimit, text: "one@example.com reached MEGA's download limit.")
    await context.centre.notify(.problemStarted(limit))
    await context.centre.notify(
      .problemCleared(
        limit, started: start, ended: start.addingTimeInterval(15 * 60),
        uploadsResumed: 0))
    #expect(context.centre.recorded.last?.text == "Download limit reset after 15 min.")
  }

  @Test("NOTIF-3: each switch gates exactly the posts it names")
  func switchesGateTheirOwnPosts() async {
    let onlyUploads = NotificationSettings(conflictsAndErrors: false, finishedUploads: true)
    let uploads = makeCentre(settings: onlyUploads)
    let locked = problem(.locked, text: "MEGA has locked one@example.com.")
    await uploads.centre.notify(.problemStarted(locked))
    #expect(uploads.poster.posts.isEmpty, "conflicts off did not stop an error post")
    await uploads.centre.notify(
      .conflictedCopy(account: "one@example.com", name: "budget.csv", date: Date())
    )
    #expect(uploads.poster.posts.isEmpty, "conflicts off did not stop a Conflicted copy")
    await uploads.centre.notify(
      .recoveredRescue(account: "one@example.com", name: "draft.txt", date: Date())
    )
    #expect(uploads.poster.posts.isEmpty, "conflicts off did not stop a rescue")
    await uploads.centre.notify(
      .finishedUpload(account: "one@example.com", name: "photo.jpg", date: Date())
    )
    #expect(uploads.poster.posts.map(\.body) == ["Uploaded photo.jpg."])
    #expect(
      uploads.centre.recorded.map(\.kind)
        == [.conflictedCopy, .recoveredRescue, .finishedUpload])

    let onlyConflicts = NotificationSettings(conflictsAndErrors: true, finishedUploads: false)
    let errors = makeCentre(settings: onlyConflicts)
    await errors.centre.notify(.problemStarted(locked))
    #expect(errors.poster.posts.map(\.body) == [locked.text])
    await errors.centre.notify(
      .conflictedCopy(account: "one@example.com", name: "budget.csv", date: Date())
    )
    await errors.centre.notify(
      .recoveredRescue(account: "one@example.com", name: "draft.txt", date: Date())
    )
    #expect(errors.poster.posts.count == 3)
    await errors.centre.notify(
      .finishedUpload(account: "one@example.com", name: "photo.jpg", date: Date())
    )
    #expect(errors.poster.posts.count == 3, "finished uploads off did not stop a post")
    #expect(errors.centre.recorded.count == 3, "a switched-off post dropped its history line")
  }

  @Test("NOTIF-4: the Notifications tab lists each kind and the chips filter it")
  func theTabListsAndFiltersEntries() {
    let entries = [
      notification(.finishedUpload, account: "one@example.com", minute: 1),
      notification(.conflictedCopy, account: "two@example.com", minute: 2),
      notification(.strayUpload, account: "one@example.com", minute: 3),
      notification(.clearedProblem, account: nil, minute: 4),
    ]
    let accounts = [panelAccount("one@example.com"), panelAccount("two@example.com")]

    let all = snapshot(accounts: accounts, notifications: entries, selected: .all)
    #expect(all.notifications.count == 4)
    #expect(
      all.notifications.map(\.kind)
        == [.clearedProblem, .strayUpload, .conflictedCopy, .finishedUpload],
      "the tab is not newest first")
    #expect(all.notifications.first?.email == nil, "an Account-less entry gained an email")

    let one = snapshot(
      accounts: accounts, notifications: entries, selected: .account("one@example.com"))
    #expect(
      one.notifications.map(\.text)
        == [
          notification(.clearedProblem, account: nil, minute: 4).text,
          notification(.strayUpload, account: "one@example.com", minute: 3).text,
          notification(.finishedUpload, account: "one@example.com", minute: 1).text,
        ])

    let two = snapshot(
      accounts: accounts, notifications: entries, selected: .account("two@example.com"))
    #expect(two.notifications.count == 2)

    let single = snapshot(
      accounts: [accounts[0]], notifications: entries, selected: .all)
    #expect(single.notifications.allSatisfy { $0.email == nil })
  }

  @Test("NOTIF-6: the two switches default to on and off and keep a saved value")
  func switchesPersist() throws {
    let suite = "KumoNotificationTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    #expect(
      NotificationSettings(defaults: defaults)
        == NotificationSettings(conflictsAndErrors: true, finishedUploads: false))

    let saved = NotificationSettings(conflictsAndErrors: false, finishedUploads: true)
    saved.save(to: defaults)
    #expect(NotificationSettings(defaults: defaults) == saved)
  }

  @Test("NOTIF-7: several failed uploads within a minute post one notification")
  func failedUploadsInAMinutePostOnce() async {
    let context = makeCentre()
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    for offset in [0.0, 30, 59] {
      await context.centre.notify(
        .uploadFailed(
          account: "one@example.com", name: "file-\(Int(offset)).txt",
          reason: "Upload cancelled", date: start.addingTimeInterval(offset))
      )
    }
    #expect(context.poster.posts.count == 1, "each failed upload posted")
    #expect(context.centre.recorded.count == 3, "the history dropped a failed upload")

    await context.centre.notify(
      .uploadFailed(
        account: "one@example.com", name: "later.txt", reason: "Upload cancelled",
        date: start.addingTimeInterval(120)))
    #expect(context.poster.posts.count == 2, "a failure a minute later did not post")

    let quiet = makeCentre(
      settings: NotificationSettings(conflictsAndErrors: false, finishedUploads: false))
    await quiet.centre.notify(
      .uploadFailed(
        account: "one@example.com", name: "quiet.txt", reason: "Upload cancelled", date: start))
    #expect(quiet.poster.posts.isEmpty, "the conflicts switch did not gate a failed upload")
    #expect(quiet.centre.recorded.count == 1)
  }

  private func makeCentre(
    settings: NotificationSettings = NotificationSettings()
  ) -> TestNotifier {
    let poster = PostRecorder()
    return TestNotifier(
      centre: NotificationCentre(
        log: NotificationLog(),
        poster: poster,
        settings: { settings }
      ),
      poster: poster
    )
  }

  private func problem(_ kind: ProblemKind, text: String) -> Problem {
    Problem(kind: kind, account: "one@example.com", text: text)
  }

  private func notification(
    _ kind: KumoNotification.Kind,
    account: String?,
    minute: Int
  ) -> KumoNotification {
    KumoNotification(
      kind: kind,
      account: account,
      text: "entry \(minute)",
      date: Date(timeIntervalSince1970: TimeInterval(minute * 60))
    )
  }

  private func panelAccount(_ email: String) -> PanelAccount {
    PanelAccount(email: email, storage: nil, storageState: nil)
  }

  private func snapshot(
    accounts: [PanelAccount],
    notifications: [KumoNotification],
    selected: PanelFilter
  ) -> PanelSnapshot {
    StatusModel.snapshot(
      PanelInput(
        accounts: accounts,
        banners: [],
        notifications: notifications,
        paused: false,
        selectedChip: selected,
        showAllBanners: false
      )
    )
  }
}

/// Records the posts a notifier makes.
final class PostRecorder: NotificationPosting, @unchecked Sendable {
  private let storage = Mutex<[PostedNotification]>([])

  var posts: [PostedNotification] {
    storage.withLock { $0 }
  }

  // swiftlint:disable:next async_without_await
  func post(_ notification: PostedNotification) async {
    storage.withLock { $0.append(notification) }
  }
}

/// A notifier and the posts it made.
struct TestNotifier {
  let centre: NotificationCentre
  let poster: PostRecorder
}
