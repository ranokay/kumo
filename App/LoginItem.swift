import KumoLogic
import ServiceManagement

/// Kumo opens at login, always. It registers the main app once at launch and
/// logs the status macOS reports, which is what the Settings switch shows.
@MainActor
enum LoginItem {
  /// Whether macOS currently reports the app as a login item. The Settings
  /// switch is disabled, but it shows what macOS says rather than claiming
  /// Kumo is always on when registration failed or needs approval.
  static var isEnabled: Bool {
    SMAppService.mainApp.status == .enabled
  }

  static func register(logger: KumoLogger) {
    let service = SMAppService.mainApp
    do {
      try service.register()
    } catch {
      logger.error(
        "open at login registration failed",
        .error(error)
      )
    }
    logger.info(
      "open at login status",
      .flag(service.status == .enabled),
      .count(Int(service.status.rawValue))
    )
  }
}
