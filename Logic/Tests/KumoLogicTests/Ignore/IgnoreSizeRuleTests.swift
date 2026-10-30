import Testing

@testable import KumoLogic

@Suite("Ignore size rule parsing")
struct IgnoreSizeRuleTests {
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
}
