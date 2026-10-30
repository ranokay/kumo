import KumoLogic
import Testing

@Suite("Extension debug switch")
struct DebugSwitchTests {
  @Test func theExtensionReadsTheSwitchFromTheAppGroup() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let provider = fixture.extensionInstance()

    try DebugSwitches(forceMacOS26: true).write(to: fixture.variant.debugSwitchesURL)
    #expect(!provider.usesMacOS27Path())

    try DebugSwitches(forceMacOS26: false).write(to: fixture.variant.debugSwitchesURL)
    if #available(macOS 27, *) {
      #expect(provider.usesMacOS27Path())
    } else {
      #expect(!provider.usesMacOS27Path())
    }
  }
}
