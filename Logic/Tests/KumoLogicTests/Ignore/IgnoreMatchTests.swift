import Foundation
import Testing

@testable import KumoLogic

@Suite("Ignore rule matching")
struct IgnoreMatchTests {
  @Test func asteriskAlsoMatchesASlash() {
    // The SDK's `wildcardMatch` treats `/` like any other byte
    // (`src/utils.cpp:3293-3336` at the pin); PathFilter relies on it.
    let file = IgnoreFile(text: "-p:a*b")
    #expect(file.match(name: "b", path: "a/b", kind: .file, onlyInheritable: false) == .excluded)
    #expect(file.match(name: "b", path: "a/x/b", kind: .file, onlyInheritable: false) == .excluded)
    #expect(file.match(name: "b", path: "ab", kind: .file, onlyInheritable: false) == .excluded)
    #expect(file.match(name: "b", path: "a/x/c", kind: .file, onlyInheritable: false) == nil)
  }

  @Test func questionMarkMatchesExactlyOneByte() {
    let file = IgnoreFile(text: "-:?.txt")
    #expect(
      file.match(name: "a.txt", path: "a.txt", kind: .file, onlyInheritable: false) == .excluded)
    // "é" is two UTF-8 bytes, so the name is one byte too long.
    #expect(file.match(name: "é.txt", path: "é.txt", kind: .file, onlyInheritable: false) == nil)

    let twoBytes = IgnoreFile(text: "-:??.txt")
    #expect(
      twoBytes.match(name: "é.txt", path: "é.txt", kind: .file, onlyInheritable: false)
        == .excluded)
  }

  @Test func thereAreNoCharacterClasses() {
    let file = IgnoreFile(text: "-:[ab]")
    #expect(file.match(name: "a", path: "a", kind: .file, onlyInheritable: false) == nil)
    #expect(
      file.match(name: "[ab]", path: "[ab]", kind: .file, onlyInheritable: false) == .excluded)
  }

  @Test func thereIsNoEscapeCharacter() {
    // A backslash is an ordinary byte, so this pattern needs one in the name.
    let file = IgnoreFile(text: "-:a\\*")
    #expect(
      file.match(name: "a\\b", path: "a\\b", kind: .file, onlyInheritable: false) == .excluded)
    #expect(file.match(name: "a\\", path: "a\\", kind: .file, onlyInheritable: false) == .excluded)
    #expect(file.match(name: "ab", path: "ab", kind: .file, onlyInheritable: false) == nil)
  }

  @Test func caseInsensitiveGlobsFoldAsciiLettersOnly() {
    let ascii = IgnoreFile(text: "-:A*")
    #expect(
      ascii.match(name: "apple", path: "apple", kind: .file, onlyInheritable: false) == .excluded)
    #expect(
      ascii.match(name: "APPLE", path: "APPLE", kind: .file, onlyInheritable: false) == .excluded)

    // É and é differ only in their second UTF-8 byte, which C-locale toupper
    // leaves alone, so the fold does not reach them.
    let nonASCII = IgnoreFile(text: "-:É*")
    #expect(
      nonASCII.match(name: "épple", path: "épple", kind: .file, onlyInheritable: false) == nil)
  }

  @Test func aRegexMustMatchTheWholeName() {
    let prefix = IgnoreFile(text: "-r:foo")
    #expect(
      prefix.match(name: "foo", path: "foo", kind: .file, onlyInheritable: false) == .excluded)
    #expect(
      prefix.match(name: "foobar", path: "foobar", kind: .file, onlyInheritable: false) == nil)

    let spanning = IgnoreFile(text: "-r:foo.*")
    #expect(
      spanning.match(name: "foobar", path: "foobar", kind: .file, onlyInheritable: false)
        == .excluded)
  }

  @Test func posixExtendedIsByteWiseWhereICUIsNot() {
    // `.` is one byte in std::regex over a UTF-8 string, so `..` matches "é".
    // NSRegularExpression runs ICU, where "é" is one character and `..` needs
    // two of them; this is the regression test for using std::regex.
    let bytes = IgnoreFile(text: "-r:..")
    #expect(bytes.match(name: "é", path: "é", kind: .file, onlyInheritable: false) == .excluded)
    #expect(bytes.match(name: "e", path: "e", kind: .file, onlyInheritable: false) == nil)

    // POSIX ERE has no `\d`; libc++ rejects the pattern, where ICU would read
    // it as a digit class. The bad line is what proves the engine is libc++.
    let escapedClass = IgnoreFile(text: "-r:\\d+")
    #expect(escapedClass.rules.isEmpty)
    #expect(escapedClass.invalidLines.map(\.reason) == [.syntax])

    // A POSIX bracket expression works, but its ctype classes are ASCII only.
    let alpha = IgnoreFile(text: "-r:[[:alpha:]]+")
    #expect(alpha.match(name: "abc", path: "abc", kind: .file, onlyInheritable: false) == .excluded)
    #expect(alpha.match(name: "é", path: "é", kind: .file, onlyInheritable: false) == nil)
  }

  @Test func aNameRuleReadsTheNameAndAPathRuleReadsThePath() {
    let name = IgnoreFile(text: "-:b")
    #expect(name.match(name: "b", path: "a/b", kind: .file, onlyInheritable: false) == .excluded)

    let path = IgnoreFile(text: "-p:b")
    #expect(path.match(name: "b", path: "a/b", kind: .file, onlyInheritable: false) == nil)
    #expect(path.match(name: "b", path: "b", kind: .file, onlyInheritable: false) == .excluded)
  }

  @Test func targetFiltersApplyOnlyToTheirKind() {
    let file = IgnoreFile(text: "-d:item")
    #expect(
      file.match(name: "item", path: "item", kind: .folder, onlyInheritable: false) == .excluded)
    #expect(file.match(name: "item", path: "item", kind: .file, onlyInheritable: false) == nil)

    let symlink = IgnoreFile(text: "-s:item")
    #expect(
      symlink.match(name: "item", path: "item", kind: .symlink, onlyInheritable: false) == .excluded
    )
    #expect(symlink.match(name: "item", path: "item", kind: .file, onlyInheritable: false) == nil)
  }

  @Test func theLastMatchingLineWins() {
    let file = IgnoreFile(text: "-:*\n+:keep")
    #expect(
      file.match(name: "keep", path: "keep", kind: .file, onlyInheritable: false) == .included)
    #expect(
      file.match(name: "other", path: "other", kind: .file, onlyInheritable: false) == .excluded)

    let reversed = IgnoreFile(text: "+:keep\n-:*")
    #expect(
      reversed.match(name: "keep", path: "keep", kind: .file, onlyInheritable: false) == .excluded)
  }

  @Test func onlyInheritableSkipsNRules() throws {
    let file = IgnoreFile(text: "-N:*.tmp")
    #expect(
      file.match(name: "a.tmp", path: "a.tmp", kind: .file, onlyInheritable: false) == .excluded)
    #expect(file.match(name: "a.tmp", path: "a.tmp", kind: .file, onlyInheritable: true) == nil)
  }
}
