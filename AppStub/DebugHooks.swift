import KumoLogic

/// Kumo and Kumo Dev's Release build have no debug socket.
enum AppDebugHooks {
  static func start(runtime: AppRuntime, variant: Variant) {
    _ = runtime
    _ = variant
  }
}
