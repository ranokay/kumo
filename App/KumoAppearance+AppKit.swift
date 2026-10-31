import AppKit
import KumoLogic

extension KumoAppearance {
  /// The setting applies to the whole app, so System leaves AppKit to follow
  /// macOS and the other two pin the app's appearance.
  var nsAppearance: NSAppearance? {
    switch self {
    case .system: return nil
    case .light: return NSAppearance(named: .aqua)
    case .dark: return NSAppearance(named: .darkAqua)
    }
  }
}
