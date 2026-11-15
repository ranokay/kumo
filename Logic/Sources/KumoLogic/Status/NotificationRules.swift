import Foundation

extension StatusModel {
  /// What one notifier event logs, posts, or both. The switches gate posts only:
  /// the Notifications tab keeps listing what happened either way.
  ///
  /// A started problem posts once. `NotificationCentre` drops a repeated start
  /// while the same problem is active, and an unmatched clear. This function
  /// only decides content.
  public static func notification(
    for event: NotificationEvent,
    settings: NotificationSettings
  ) -> NotificationDecision {
    switch event {
    case .problemStarted(let problem):
      guard problem.kind.postsWhenStarted, settings.conflictsAndErrors else {
        return NotificationDecision()
      }
      return NotificationDecision(
        post: PostedNotification(
          title: problem.account ?? "Kumo",
          body: problem.text
        )
      )

    case .problemCleared(let problem, let started, let ended, let uploadsResumed):
      return NotificationDecision(
        entry: KumoNotification(
          kind: .clearedProblem,
          account: problem.account,
          text: clearedText(
            for: problem.kind, started: started, ended: ended,
            uploadsResumed: uploadsResumed),
          date: ended
        )
      )

    case .strayUpload(let account, let name, let date):
      return NotificationDecision(
        entry: KumoNotification(
          kind: .strayUpload,
          account: account,
          text:
            "Moved \(name) to the Rubbish Bin because no call picked it up within 24 hours.",
          date: date
        )
      )

    case .finishedUpload(let account, let name, let date):
      return NotificationDecision(
        entry: KumoNotification(
          kind: .finishedUpload,
          account: account,
          text: "Uploaded \(name).",
          date: date
        ),
        post: settings.finishedUploads
          ? PostedNotification(title: account ?? "Kumo", body: "Uploaded \(name).")
          : nil
      )

    case .conflictedCopy(let account, let name, let date):
      return NotificationDecision(
        entry: KumoNotification(
          kind: .conflictedCopy,
          account: account,
          text: "Made a Conflicted copy of \(name).",
          date: date
        ),
        post: settings.conflictsAndErrors
          ? PostedNotification(
            title: account ?? "Kumo",
            body: "Made a Conflicted copy of \(name)."
          )
          : nil
      )

    case .recoveredRescue(let account, let name, let date):
      return NotificationDecision(
        entry: KumoNotification(
          kind: .recoveredRescue,
          account: account,
          text: "Moved \(name) to the Recovered folder.",
          date: date
        ),
        post: settings.conflictsAndErrors
          ? PostedNotification(
            title: account ?? "Kumo",
            body: "Moved \(name) to the Recovered folder."
          )
          : nil
      )

    case .uploadFailed(let account, let name, let reason, let date):
      return uploadFailedDecision(
        account: account, name: name, reason: reason, date: date, settings: settings)
    }
  }

  /// One failed upload's history line and post. Several inside a minute are
  /// collapsed by `NotificationCentre`, which keeps this content unchanged.
  private static func uploadFailedDecision(
    account: String?,
    name: String,
    reason: String,
    date: Date,
    settings: NotificationSettings
  ) -> NotificationDecision {
    let text = "Couldn't upload \(name): \(reason)"
    return NotificationDecision(
      entry: KumoNotification(
        kind: .uploadFailed,
        account: account,
        text: text,
        date: date
      ),
      post: settings.conflictsAndErrors
        ? PostedNotification(title: account ?? "Kumo", body: text)
        : nil
    )
  }

  /// "MEGA reachable again after 2 h.", "Storage freed up after 2 h. 4 uploads
  /// resumed.", "Download limit reset after 15 min." (ADR-0014).
  private static func clearedText(
    for kind: ProblemKind,
    started: Date,
    ended: Date,
    uploadsResumed: Int
  ) -> String {
    let after = " after \(duration(ended.timeIntervalSince(started)))."
    switch kind {
    case .macOffline:
      return "Your Mac is back online\(after)"
    case .megaUnreachable:
      return "MEGA reachable again\(after)"
    case .storageFull, .paywall:
      var text = "Storage freed up\(after)"
      if uploadsResumed > 0 {
        let uploads = uploadsResumed == 1 ? "1 upload" : "\(uploadsResumed) uploads"
        text += " \(uploads) resumed."
      }
      return text
    case .ownerStorageFull:
      return "The Shared folder's owner has room again\(after)"
    case .downloadLimit:
      return "Download limit reset\(after)"
    case .locked:
      return "MEGA unlocked the Account\(after)"
    case .suspended:
      return "MEGA unsuspended the Account\(after)"
    case .businessExpired:
      return "The business subscription is active again\(after)"
    case .businessGracePeriod:
      return "The business payment arrived\(after)"
    case .driveTurnedOff:
      return "The Drive is back on\(after)"
    case .sessionExpired, .signedOut:
      return "Signed in again\(after)"
    }
  }

  /// "2 h", "45 min", "20 s". Hours drop a zero minute part.
  private static func duration(_ seconds: TimeInterval) -> String {
    let total = max(0, Int(seconds.rounded(.down)))
    if total >= 60 * 60 {
      let hours = total / (60 * 60)
      let minutes = (total % (60 * 60)) / 60
      return minutes == 0 ? "\(hours) h" : "\(hours) h \(minutes) min"
    }
    if total >= 60 {
      return "\(total / 60) min"
    }
    return "\(total) s"
  }
}
