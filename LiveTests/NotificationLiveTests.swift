import Foundation
import KumoLogic
import Testing

/// NOTIF-5: the one notification scenario only macOS decides. Kumo Dev posts
/// through `UNUserNotificationCenter`, and the debug socket reads the delivered
/// notifications back so the check asserts on state.
@Suite("Notifications live", .serialized)
struct NotificationLiveTests {
  @Test(
    "NOTIF-5: a finished upload posts a macOS notification only with its switch on",
    .scenario("NOTIF-5")
  )
  func aFinishedUploadPostsOnlyWithItsSwitchOn() async throws {
    try await withLiveApp { app, email, run, _ in
      // A denied app can deliver nothing, so the switch-off half would pass
      // without testing anything. Fail before placing a file, naming the status.
      let authorization = try app.deliveredNotifications()
      guard
        authorization.authorization == "authorized"
          || authorization.authorization == "provisional"
      else {
        throw LiveFailure.unexpected(
          "notification authorization is \(authorization.authorization); NOTIF-5 cannot observe a delivered notification"
        )
      }

      let drive = try app.driveFolder(for: email)
      let runPath = "/Kumo tests/\(run.name)"
      _ = try await waitForUploadRow(app, account: email, path: runPath)
      let runURL = uploadDriveURL(drive, runPath)
      try await waitForVisiblePath(runURL)
      defer {
        try? app.setNotificationSwitches(
          conflictsAndErrors: true, finishedUploads: false)
      }

      try app.setNotificationSwitches(
        conflictsAndErrors: true, finishedUploads: false)
      let offName = "notification-off-\(UUID().uuidString.prefix(8)).txt"
      let offSource = try app.placeSource(Data("no post for this one".utf8), name: offName)
      defer { try? FileManager.default.removeItem(at: offSource.deletingLastPathComponent()) }
      try app.placeItem(
        account: email, path: "\(runPath)/\(offName)", source: offSource, kind: "file")
      let offRow = try await waitForUploadRow(
        app, account: email, path: "\(runPath)/\(offName)")
      _ = try await waitForUploadedItem(
        app, url: runURL.appendingPathComponent(offName), identifier: offRow.identifier,
        timeout: 60)
      let offObservation = try await observeNoDeliveredNotification(
        app, named: offName, within: 5)
      #expect(
        offObservation.found == nil,
        "a switched-off upload posted \(offObservation.found?.body ?? "?"), authorization \(offObservation.authorization)"
      )
      print(
        "NOTIF-5: switch off, no delivered notification named \(offName) within 5 s (authorization \(offObservation.authorization))"
      )

      try app.setNotificationSwitches(conflictsAndErrors: true, finishedUploads: true)
      let onName = "notification-on-\(UUID().uuidString.prefix(8)).txt"
      let onSource = try app.placeSource(Data("post this one".utf8), name: onName)
      defer { try? FileManager.default.removeItem(at: onSource.deletingLastPathComponent()) }
      try app.placeItem(
        account: email, path: "\(runPath)/\(onName)", source: onSource, kind: "file")
      let onRow = try await waitForUploadRow(
        app, account: email, path: "\(runPath)/\(onName)")
      _ = try await waitForUploadedItem(
        app, url: runURL.appendingPathComponent(onName), identifier: onRow.identifier,
        timeout: 60)
      let delivered = try await waitForDeliveredNotification(
        app, named: onName, timeout: 30)
      let matching = delivered.notifications.filter { $0.body.contains(onName) }
      #expect(matching.count == 1, "the switched-on upload delivered \(matching.count) posts")
      print(
        "NOTIF-5: switch on, delivered \(matching.first?.title ?? "?") / \(matching.first?.body ?? "?") (authorization \(delivered.authorization))"
      )
    }
  }

  /// Watches the delivered notifications for a bounded interval. The switch-off
  /// half judges over time, so a post the app made after its call returned
  /// cannot slip past a single read.
  private func observeNoDeliveredNotification(
    _ app: LiveApp,
    named name: String,
    within interval: TimeInterval
  ) async throws -> (found: DebugDeliveredNotification?, authorization: String) {
    let deadline = Date().addingTimeInterval(interval)
    var authorization = "no answer"
    while Date() < deadline {
      let state = try app.deliveredNotifications()
      authorization = state.authorization
      if let found = state.notifications.first(where: { $0.body.contains(name) }) {
        return (found, authorization)
      }
      try await Task.sleep(for: .milliseconds(250))
    }
    return (nil, authorization)
  }

  /// Polls the app's delivered notifications until one body names the file, so a
  /// delayed delivery is waited for rather than raced.
  private func waitForDeliveredNotification(
    _ app: LiveApp,
    named name: String,
    timeout: TimeInterval
  ) async throws -> LiveDeliveredNotifications {
    let deadline = Date().addingTimeInterval(timeout)
    var last = LiveDeliveredNotifications(authorization: "no answer", notifications: [])
    while Date() < deadline {
      do {
        last = try app.deliveredNotifications()
        if last.notifications.contains(where: { $0.body.contains(name) }) {
          return last
        }
      } catch {
        last = LiveDeliveredNotifications(
          authorization: "read failed: \(error)", notifications: [])
      }
      try await Task.sleep(for: .milliseconds(250))
    }
    throw LiveFailure.unexpected(
      "no delivered notification named \(name); authorization \(last.authorization), delivered \(last.notifications.count)"
    )
  }
}
