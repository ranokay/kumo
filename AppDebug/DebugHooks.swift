import Foundation
import KumoLogic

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

    private static func startDebugSocket(runtime: AppRuntime, variant: Variant) {
      runtime.debugLogPlatformPath(variant: variant)
      guard let token = DebugToken.read(from: variant.debugTokenURL) else {
        runtime.logger.error(
          "app has no debug-socket token",
          .path(variant.debugTokenURL.path)
        )
        return
      }
      do {
        socket = try DebugSocketServer(
          path: variant.debugSocketURL,
          authorizer: DebugAuthorizer(token: token),
          logger: runtime.logger
        ) {
          [weak runtime] request in
          guard let runtime else {
            return .failure(id: UUID(), reason: "the app is shutting down")
          }
          return await runtime.handleDebug(request)
        }
        runtime.logger.info(
          "app listens on the debug socket",
          .path(variant.debugSocketURL.path)
        )
      } catch {
        runtime.logger.error(
          "app failed to start the debug socket",
          .error(domain: "socket", code: 0, description: String(describing: error))
        )
      }
    }
  #endif
}
