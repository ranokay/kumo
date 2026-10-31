/// Kumo's Appearance setting. It follows macOS by default and keeps a saved
/// choice across launches.
public enum KumoAppearance: String, Sendable, CaseIterable, Identifiable {
  case system
  case light
  case dark

  /// The defaults key the app reads and writes.
  public static let defaultsKey = "KumoAppearance"

  public var id: String {
    rawValue
  }

  public var title: String {
    switch self {
    case .system: return "System"
    case .light: return "Light"
    case .dark: return "Dark"
    }
  }

  /// The saved choice, or System when nothing valid was saved.
  public init(savedValue: String?) {
    self = savedValue.flatMap(Self.init(rawValue:)) ?? .system
  }
}
