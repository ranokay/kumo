import Testing

@testable import KumoLogic

@Suite("Ignore defaults")
struct IgnoreDefaultsTests {
  /// ADR-0008: MEGA's default list without `-:.*`.
  private let adrList = [
    "Thumbs.db",
    "desktop.ini",
    "~*",
    "*~.*",
    "*.crdownload",
    "*.sb-????????-??????",
    "*.tmp",
  ]

  @Test func theDefaultsAreADR0008sList() {
    #expect(IgnoreDefaults.patterns == adrList)
  }

  @Test func theDefaultsAreARootFileWithOneExclusionLineEach() {
    #expect(IgnoreDefaults.text == adrList.map { "-:\($0)" }.joined(separator: "\n"))
    #expect(IgnoreDefaults.file.isValid)
    #expect(IgnoreDefaults.file.rules.count == adrList.count)
    #expect(!IgnoreDefaults.file.syncsMegaignore)
  }

  @Test func theDefaultsParseAsCaseInsensitiveNameExclusions() {
    for rule in IgnoreDefaults.file.rules {
      #expect(!rule.isInclusion)
      #expect(rule.target == .all)
      #expect(rule.kind == .name)
      #expect(rule.isInheritable)
    }
  }

  @Test(
    arguments: [
      ("Thumbs.db", 0),
      ("thumbs.db", 0),
      ("desktop.ini", 1),
      ("~$report.docx", 2),
      ("report.docx~.bak", 3),
      ("movie.crdownload", 4),
      ("x.sb-12345678-123456", 5),
      ("page.tmp", 6),
    ])
  func eachDefaultMatchesItsKindOfName(name: String, index: Int) {
    let rule = IgnoreDefaults.file.rules[index]
    #expect(rule.matches(name: Array(name.utf8), path: Array(name.utf8)))
  }

  @Test func dotFilesKeepSyncingBecauseTheListOmitsMEGAsDotRule() {
    let rules = IgnoreMatcher(files: ["": IgnoreDefaults.file])

    #expect(rules.state(of: ".git", kind: .folder) == .included)
    #expect(rules.state(of: ".env", kind: .file) == .included)
    #expect(rules.state(of: "Thumbs.db", kind: .file) == .excluded)
    #expect(rules.state(of: "d/page.tmp", kind: .file) == .excluded)
  }

  @Test func theFixedListIsNotInTheDefaults() {
    // `.DS_Store`, `desktop.ini`, `.Spotlight-V100` and `Icon\r` never sync
    // through the engine's own list (`src/node.cpp:2629-2635` at the pin), not
    // through a rule Kumo writes.
    #expect(!IgnoreDefaults.patterns.contains(".DS_Store"))
    #expect(!IgnoreDefaults.patterns.contains(".Spotlight-V100"))
  }
}
