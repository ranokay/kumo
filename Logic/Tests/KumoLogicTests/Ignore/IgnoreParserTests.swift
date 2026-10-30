import Foundation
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

  @Test func sizeRulesParseWithBinaryUnits() throws {
    let smaller = try #require(IgnoreFile(text: "exclude-smaller:4").sizeFilter)
    #expect(smaller.includes(4))
    #expect(!smaller.includes(3))

    let larger = try #require(IgnoreFile(text: "exclude-larger:8m").sizeFilter)
    #expect(larger.includes(8 << 20))
    #expect(!larger.includes((8 << 20) + 1))

    let kilobytes = try #require(IgnoreFile(text: "exclude-smaller:1K").sizeFilter)
    #expect(kilobytes.includes(1024))
    #expect(!kilobytes.includes(1023))

    let gigabytes = try #require(IgnoreFile(text: "exclude-smaller:1g").sizeFilter)
    #expect(gigabytes.includes(1 << 30))

    let terabytes = try #require(IgnoreFile(text: "exclude-smaller:1T").sizeFilter)
    #expect(terabytes.includes(1 << 40))
  }

  @Test func whitespaceAfterTheColonIsAllowed() throws {
    let filter = try #require(IgnoreFile(text: "exclude-larger: 4").sizeFilter)
    #expect(!filter.includes(5))
  }

  @Test(
    arguments: [
      "exclude-larger:4 ",
      "exclude-larger:4x",
      "exclude-larger:4 k",
      "exclude-larger",
      "exclude-bigger:4",
      "exclude-larger:",
      "exclude-larger:-4",
    ])
  func invalidSizeRules(line: String) {
    let file = IgnoreFile(text: line)
    #expect(file.sizeFilter == nil)
    #expect(file.invalidLines.map(\.number) == [1])
  }

  @Test func trailingWhitespaceAfterAUnitIsAllowed() throws {
    let filter = try #require(IgnoreFile(text: "exclude-smaller:2k   ").sizeFilter)
    #expect(filter.includes(2048))
  }

  @Test func aNumberThatDoesNotFitIn64BitsIsASyntaxError() {
    let file = IgnoreFile(text: "exclude-smaller:18446744073709551616")
    #expect(file.invalidLines.map(\.reason) == [.syntax])
    #expect(file.sizeFilter == nil)
  }

  @Test func aShiftedUnitThatDoesNotFitIn64BitsIsUnrepresentable() {
    // 2^54 * 2^10 = 2^64.
    let file = IgnoreFile(text: "exclude-smaller:18014398509481984k")
    #expect(file.invalidLines.map(\.reason) == [.unrepresentableLimit])
    #expect(file.sizeFilter == nil)
  }

  @Test func equalBoundsAreInvalidAndKeepTheEarlierBound() throws {
    let file = IgnoreFile(text: "exclude-larger:4\nexclude-smaller:4")
    #expect(file.invalidLines.map(\.number) == [2])
    #expect(file.invalidLines.map(\.reason) == [.equalSizeBounds])

    // MEGA aborts the file; Kumo keeps the valid part.
    let filter = try #require(file.sizeFilter)
    #expect(filter.includes(4))
    #expect(!filter.includes(5))
  }

  @Test func aLowerBoundAboveTheUpperBoundExcludesTheRange() throws {
    // CloudToLocalFilterFixture.DoesntDownloadIgnoredNodes holds this case.
    let file = IgnoreFile(text: "exclude-smaller:16\nexclude-larger:8")
    #expect(file.isValid)
    let filter = try #require(file.sizeFilter)
    #expect(filter.includes(0))
    #expect(filter.includes(7))
    #expect(!filter.includes(8))
    #expect(!filter.includes(9))
    #expect(!filter.includes(15))
    #expect(!filter.includes(16))
    #expect(filter.includes(17))
  }

  @Test func aMalformedRegexIsAnInvalidLine() {
    let file = IgnoreFile(text: "-:before\n-r:(\n-R:[z-a]\n-:after")
    #expect(file.invalidLines.map(\.number) == [2, 3])
    #expect(file.invalidLines.map(\.reason) == [.syntax, .syntax])
    #expect(file.rules.count == 2)
  }

  @Test func aBadLineKeepsTheSizeAndNameRulesBeforeAndAfterIt() throws {
    let file = IgnoreFile(
      text: """
        exclude-smaller:8
        -:ignored
        nonsense
        exclude-larger:16
        -:ignored-too
        """)

    #expect(file.invalidLines.map(\.number) == [3])
    let filter = try #require(file.sizeFilter)
    #expect(!filter.includes(7))
    #expect(filter.includes(8))
    #expect(filter.includes(16))
    #expect(!filter.includes(17))
    #expect(file.rules.count == 2)
  }

  @Test func anInvalidFileKeepsEveryValidRuleApart() {
    let file = IgnoreFile(text: "-:a\nbad\n-r:(\n-:b")
    #expect(!file.isValid)
    #expect(file.rules.count == 2)
    #expect(file.invalidLines.count == 2)
  }
}
