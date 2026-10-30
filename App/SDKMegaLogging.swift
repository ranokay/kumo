import KumoLogic
import KumoMega

/// Starts the app's SDK logger bridge. The SDK callback only queues through
/// `KumoLogger`; the writer thread does the scrubbing and the file write.
///
/// The callback runs on the SDK's own threads, never on the main actor.
nonisolated enum SDKMegaLogging {
  nonisolated static func install(into logger: KumoLogger) {
    let handler: @Sendable (String, Int, String, String, String?) -> Void = {
      @Sendable time, level, source, message, account in
      logger.logSDK(
        time: time,
        level: level,
        source: source,
        message: message,
        account: account
      )
    }
    KumoMegaLogging.start(handler: handler)
  }
}
