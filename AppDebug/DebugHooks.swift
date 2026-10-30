import Foundation
import KumoLogic
import os

/// Starts Kumo Dev's debug socket and macOS 26 switch logging. Kumo and Kumo
/// Dev's Release build use the stub in `AppStub/`.
enum AppDebugHooks {
  static func start(runtime: AppRuntime, variant: Variant) {
    #if KUMO_DEBUG
      startDebugSocket(runtime: runtime, variant: variant)
    #endif
  }

  #if KUMO_DEBUG
    private static var socket: DebugSocketServer?
    private static let logger = Logger(
      subsystem: Variant.logSubsystem(), category: "debug-socket")

    private static func startDebugSocket(runtime: AppRuntime, variant: Variant) {
      runtime.debugLogPlatformPath(variant: variant)
      guard let token = DebugToken.read(from: variant.debugTokenURL) else {
        logger.error(
          "app has no debug-socket token; the live runner writes \(variant.debugTokenURL.path, privacy: .public) before launch"
        )
        return
      }
      do {
        socket = try DebugSocketServer(
          path: variant.debugSocketURL,
          authorizer: DebugAuthorizer(token: token)
        ) {
          [weak runtime] request in
          guard let runtime else {
            return .failure(id: UUID(), reason: "the app is shutting down")
          }
          return await runtime.handleDebug(request)
        }
        logger.info(
          "app listening on debug socket \(variant.debugSocketURL.path, privacy: .public) pid=\(ProcessInfo.processInfo.processIdentifier, privacy: .public)"
        )
      } catch {
        logger.error(
          "app failed to start the debug socket error=\(String(describing: error), privacy: .public) pid=\(ProcessInfo.processInfo.processIdentifier, privacy: .public)"
        )
      }
    }
  #endif
}
