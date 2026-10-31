import KumoLogic
import Testing

@Suite("Appearance setting")
struct KumoAppearanceTests {
  @Test("PANEL-7: Appearance defaults to System and keeps a saved choice")
  func appearanceDefaultAndSavedChoice() {
    #expect(KumoAppearance(savedValue: nil) == .system)
    #expect(KumoAppearance(savedValue: "not-an-appearance") == .system)
    #expect(KumoAppearance(savedValue: KumoAppearance.dark.rawValue) == .dark)
    #expect(KumoAppearance(savedValue: KumoAppearance.light.rawValue) == .light)
    #expect(KumoAppearance(savedValue: KumoAppearance.system.rawValue) == .system)
    #expect(KumoAppearance.allCases == [.system, .light, .dark])
  }
}
