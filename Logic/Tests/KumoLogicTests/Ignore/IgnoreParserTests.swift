import Testing

@testable import KumoLogic

@Suite("Ignore rule parsing")
struct IgnoreParserTests {
  @Test func nameRuleFieldsDefaultLikeTheSDK() throws {
    let rule = try #require(IgnoreFile(text: "-:x").rules.first)
    #expect(!rule.isInclusion)
    #expect(rule.target == .all)
    #expect(rule.kind == .name)
    #expect(rule.isInheritable)

    if case .glob = rule.pattern {
    } else {
      Issue.record("-:x should be a glob")
    }
  }

  @Test func includeAndExcludeClasses() throws {
    let exclude = try #require(IgnoreFile(text: "-:x").rules.first)
    let include = try #require(IgnoreFile(text: "+:x").rules.first)
    #expect(!exclude.isInclusion)
    #expect(include.isInclusion)
  }

  @Test(
    arguments: [
      ("-a:x", IgnoreRule.Target.all),
      ("-d:x", .folder),
      ("-f:x", .file),
      ("-s:x", .symlink),
    ])
  func targetField(line: String, target: IgnoreRule.Target) throws {
    let rule = try #require(IgnoreFile(text: line).rules.first)
    #expect(rule.target == target)
  }

  @Test(
    arguments: [
      ("-:x", IgnoreRule.Kind.name, true),
      ("-n:x", .name, true),
      ("-N:x", .name, false),
      ("-p:x", .path, true),
      // No type field: a `/` in the pattern makes the rule a path rule.
      ("-:a/b", .path, true),
      ("-:x", .name, true),
    ])
  func typeField(line: String, kind: IgnoreRule.Kind, inheritable: Bool) throws {
    let rule = try #require(IgnoreFile(text: line).rules.first)
    #expect(rule.kind == kind)
    #expect(rule.isInheritable == inheritable)
  }

  @Test func everyFieldCanAppearTogether() throws {
    // The help centre's own example: an include glob for files on a path.
    let rule = try #require(IgnoreFile(text: "+fpg:video/family/*.avi").rules.first)
    #expect(rule.isInclusion)
    #expect(rule.target == .file)
    #expect(rule.kind == .path)
    #expect(rule.isInheritable)
  }

  @Test func globCaseFollowsTheStrategyField() {
    let insensitive = IgnoreFile(text: "-:f")
    let sensitive = IgnoreFile(text: "-G:f")
    #expect(
      insensitive.match(name: "f", path: "f", kind: .file, onlyInheritable: false) == .excluded)
    #expect(
      insensitive.match(name: "F", path: "F", kind: .file, onlyInheritable: false) == .excluded)
    #expect(sensitive.match(name: "f", path: "f", kind: .file, onlyInheritable: false) == .excluded)
    #expect(sensitive.match(name: "F", path: "F", kind: .file, onlyInheritable: false) == nil)
  }

  @Test func regexStrategyUsesPOSIXExtendedSyntax() {
    // A glob would read `a|b` as four literal bytes.
    let regex = IgnoreFile(text: "-r:a|b")
    #expect(regex.match(name: "a", path: "a", kind: .file, onlyInheritable: false) == .excluded)
    #expect(regex.match(name: "a|b", path: "a|b", kind: .file, onlyInheritable: false) == nil)

    let glob = IgnoreFile(text: "-g:a|b")
    #expect(glob.match(name: "a", path: "a", kind: .file, onlyInheritable: false) == nil)
    #expect(glob.match(name: "a|b", path: "a|b", kind: .file, onlyInheritable: false) == .excluded)
  }

  @Test func regexCaseFollowsTheStrategyField() {
    let insensitive = IgnoreFile(text: "-r:FOO")
    let sensitive = IgnoreFile(text: "-R:FOO")
    #expect(
      insensitive.match(name: "foo", path: "foo", kind: .file, onlyInheritable: false) == .excluded)
    #expect(sensitive.match(name: "foo", path: "foo", kind: .file, onlyInheritable: false) == nil)
    #expect(
      sensitive.match(name: "FOO", path: "FOO", kind: .file, onlyInheritable: false) == .excluded)
  }

  @Test func trailingWhitespaceIsTrimmedFromThePattern() {
    let file = IgnoreFile(text: "-:x \t")
    #expect(file.match(name: "x", path: "x", kind: .file, onlyInheritable: false) == .excluded)
  }

  @Test func anEmptyPatternIsAValidGlobThatMatchesNothing() {
    // The SDK's trim stops at the pattern start and its `m > n` guard never
    // fires (`src/syncfilter.cpp:1171-1178` at the pin), so `-:` is accepted.
    let file = IgnoreFile(text: "-:")
    #expect(file.isValid)
    #expect(file.rules.count == 1)
    #expect(file.match(name: "x", path: "x", kind: .file, onlyInheritable: false) == nil)
    #expect(file.match(name: "", path: "", kind: .file, onlyInheritable: false) == .excluded)
  }

  @Test func invalidLinesCarryTheirNumbersAndTheValidRulesStay() {
    let file = IgnoreFile(
      text: """
        -:keep-before
        bad line
        -f:keep-after
        """)

    #expect(file.invalidLines.map(\.number) == [2])
    #expect(file.invalidLines.map(\.text) == ["bad line"])
    #expect(file.invalidLines.map(\.reason) == [.syntax])
    #expect(file.rules.count == 2)
    #expect(
      file.match(name: "keep-before", path: "", kind: .file, onlyInheritable: false) == .excluded)
    #expect(
      file.match(name: "keep-after", path: "", kind: .file, onlyInheritable: false) == .excluded)
  }

  @Test func theLoaderFollowsTheSDKLineHandling() {
    // BOM, a blank first line, a comment, CRLF, a whitespace-only line and a
    // bare CR, with an invalid line whose number counts every physical line.
    let text =
      "\u{FEFF}\r\n# comment\r\n-:one\r\n  \r-:two\n  # not a comment\n-:three\r\n"
    let file = IgnoreFile(bytes: Array(text.utf8))

    #expect(file.rules.count == 3)
    #expect(file.invalidLines.map(\.number) == [6])
    #expect(file.invalidLines.map(\.text) == ["  # not a comment"])
    #expect(file.match(name: "one", path: "", kind: .file, onlyInheritable: false) == .excluded)
    #expect(file.match(name: "two", path: "", kind: .file, onlyInheritable: false) == .excluded)
    #expect(file.match(name: "three", path: "", kind: .file, onlyInheritable: false) == .excluded)
  }

  @Test func aCommentOnlyCountsAtColumnZero() {
    let file = IgnoreFile(text: " # note\n# note\n-:x")
    #expect(file.invalidLines.map(\.number) == [1])
    #expect(file.rules.count == 1)
  }

  @Test func blankLinesCountTowardTheLineNumber() {
    // An editor shows the bad line on line 3 of the first two files and on
    // line 5 of the third, so the banner's number has to match.
    let lineFeedFile = IgnoreFile(text: "-:a\n\nbad\n-:b")
    #expect(lineFeedFile.rules.count == 2)
    #expect(lineFeedFile.invalidLines.map(\.number) == [3])

    let crlf = IgnoreFile(text: "-:a\r\n\r\nbad\r\n-:b")
    #expect(crlf.rules.count == 2)
    #expect(crlf.invalidLines.map(\.number) == [3])

    let mixed = IgnoreFile(text: "-:a\r\n\r\n-:b\n\nbad")
    #expect(mixed.rules.count == 2)
    #expect(mixed.invalidLines.map(\.number) == [5])
  }

  @Test func aBareCarriageReturnEndsOneLine() {
    let file = IgnoreFile(text: "-:a\rbad\r-:b")
    #expect(file.rules.count == 2)
    #expect(file.invalidLines.map(\.number) == [2])
  }

  @Test func linesAndPatternsAreNormalisedToNFC() {
    // The file holds the NFD spelling of "café".
    let decomposed = "cafe\u{0301}.txt"
    let file = IgnoreFile(text: "-:\(decomposed)")
    #expect(
      file.match(name: "café.txt", path: "café.txt", kind: .file, onlyInheritable: false)
        == .excluded)
  }

  @Test func aLineThatIsNotUTF8IsInvalidAndTheRestStays() {
    var bytes = Array("-:before\n".utf8)
    bytes += [0xFF, 0xFE]
    bytes += Array("\n-:after\n".utf8)

    let file = IgnoreFile(bytes: bytes)
    #expect(file.invalidLines.map(\.number) == [2])
    #expect(file.invalidLines.map(\.reason) == [.normalization])
    #expect(file.rules.count == 2)
  }

  @Test func syncDirectivesAreAcceptedAndMakeNoRule() {
    let included = IgnoreFile(text: "+sync:.megaignore\n-:x")
    #expect(included.syncsMegaignore)
    #expect(included.rules.count == 1)
    #expect(included.isValid)

    let excluded = IgnoreFile(text: "-sync:.megaignore")
    #expect(!excluded.syncsMegaignore)
    #expect(excluded.rules.isEmpty)
    #expect(excluded.isValid)

    // The SDK compares the directive exactly, before trimming.
    let trailingSpace = IgnoreFile(text: "+sync:.megaignore ")
    #expect(!trailingSpace.syncsMegaignore)
    #expect(trailingSpace.rules.isEmpty)
    #expect(trailingSpace.invalidLines.map(\.reason) == [.syntax])
  }

  @Test func aMalformedRegexIsAnInvalidLine() {
    // libc++ on the macOS 26 runner accepts [z-a]; the macOS 27 libc++ rejects
    // it. An unterminated class is malformed in both.
    let file = IgnoreFile(text: "-:before\n-r:(\n-R:[\n-:after")
    #expect(file.invalidLines.map(\.number) == [2, 3])
    #expect(file.invalidLines.map(\.reason) == [.syntax, .syntax])
    #expect(file.rules.count == 2)
  }

  @Test func anInvalidFileKeepsEveryValidRuleApart() {
    let file = IgnoreFile(text: "-:a\nbad\n-r:(\n-:b")
    #expect(!file.isValid)
    #expect(file.rules.count == 2)
    #expect(file.invalidLines.count == 2)
  }
}
