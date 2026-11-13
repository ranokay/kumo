import Foundation
import KumoLogic
import UserNotifications

/// Posts Kumo's macOS notifications through the user notification centre. The
/// status model decides what posts; this adapter only delivers it.
final class SystemNotificationPoster: NSObject, NotificationPosting,
  UNUserNotificationCenterDelegate, @unchecked Sendable
{
  private let logger: KumoLogger

  init(logger: KumoLogger) {
    self.logger = logger
    super.init()
    UNUserNotificationCenter.current().delegate = self
  }

  /// Asks once, at launch. A refusal still lets the Notifications tab work; only
  /// the macOS posts are lost.
  func requestAuthorization() async {
    let center = UNUserNotificationCenter.current()
    do {
      let granted = try await center.requestAuthorization(options: [.alert, .sound])
      logger.info("app notification authorization", .flag(granted))
    } catch {
      logger.error("app failed to ask for notification authorization", .error(error))
    }
  }

  nonisolated func post(_ notification: PostedNotification) async {
    let center = UNUserNotificationCenter.current()
    let settings = await center.notificationSettings()
    guard
      settings.authorizationStatus == .authorized
        || settings.authorizationStatus == .provisional
    else {
      logger.error(
        "app skipped a notification without authorization",
        .answer(Self.authorizationName(settings.authorizationStatus))
      )
      return
    }
    let content = UNMutableNotificationContent()
    content.title = notification.title
    content.body = notification.body
    content.sound = .default
    let request = UNNotificationRequest(
      identifier: UUID().uuidString,
      content: content,
      trigger: nil
    )
    do {
      try await center.add(request)
      logger.info("app posted a notification")
    } catch {
      logger.error("app failed to post a notification", .error(error))
    }
  }

  // The delegate's async signature; the options need no wait.
  // swiftlint:disable async_without_await
  /// Kumo is a menu-bar app: a notification must still show while its panel is
  /// open, which is when its app is active.
  nonisolated func userNotificationCenter(
    _: UNUserNotificationCenter,
    willPresent _: UNNotification
  ) async -> UNNotificationPresentationOptions {
    [.banner, .list, .sound]
  }
  // swiftlint:enable async_without_await

  static func authorizationName(_ status: UNAuthorizationStatus) -> String {
    switch status {
    case .notDetermined: return "notDetermined"
    case .denied: return "denied"
    case .authorized: return "authorized"
    case .provisional: return "provisional"
    case .ephemeral: return "ephemeral"
    @unknown default: return "unknown"
    }
  }
}

#if KUMO_DEBUG
  extension SystemNotificationPoster {
    /// What Kumo Dev's debug socket reports for NOTIF-5.
    static func delivered() async -> DeliveredNotifications {
      let center = UNUserNotificationCenter.current()
      let settings = await center.notificationSettings()
      let delivered: [DebugDeliveredNotification] = await withCheckedContinuation {
        continuation in
        center.getDeliveredNotifications { notifications in
          continuation.resume(
            returning: notifications.map {
              DebugDeliveredNotification(
                title: $0.request.content.title,
                body: $0.request.content.body
              )
            })
        }
      }
      return DeliveredNotifications(
        authorization: authorizationName(settings.authorizationStatus),
        notifications: delivered
      )
    }

    struct DeliveredNotifications: Sendable {
      let authorization: String
      let notifications: [DebugDeliveredNotification]
    }
  }
#endif
