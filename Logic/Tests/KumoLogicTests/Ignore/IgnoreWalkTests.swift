import Testing

@testable import KumoLogic

@Suite("Ignore walk")
struct IgnoreWalkTests {
  private func matcher(_ files: [String: String]) -> IgnoreMatcher {
    IgnoreMatcher(files: files.mapValues { IgnoreFile(text: $0) })
  }

  @Test func theNearestFolderWithAMatchDecides() {
    let rules = matcher([
      "": "-:*.txt",
      "d": "+:*.txt",
    ])

    #expect(rules.state(of: "a.txt", kind: .file) == .excluded)
    #expect(rules.state(of: "d/a.txt", kind: .file) == .included)
  }

  @Test func aFolderWithoutAMatchLeavesItsParentsToDecide() {
    let rules = matcher([
      "": "-:*.txt",
      "d": "+:keep.txt",
    ])

    #expect(rules.state(of: "d/other.txt", kind: .file) == .excluded)
    #expect(rules.state(of: "d/keep.txt", kind: .file) == .included)
  }

  @Test func theLastMatchingLineInAFileWins() {
    let rules = matcher([
      "": "-:*\n+:keep"
    ])

    #expect(rules.state(of: "keep", kind: .file) == .included)
    #expect(rules.state(of: "other", kind: .file) == .excluded)
  }

  @Test func anNRuleCountsOnlyInItsOwnFolder() {
    let local = matcher([
      "": "-N:*.tmp"
    ])
    #expect(local.state(of: "a.tmp", kind: .file) == .excluded)
    #expect(local.state(of: "d/a.tmp", kind: .file) == .included)

    let inherited = matcher([
      "": "-n:*.tmp"
    ])
    #expect(inherited.state(of: "d/a.tmp", kind: .file) == .excluded)
  }

  @Test func pathRulesMatchRelativeToTheFolderHoldingTheFile() {
    let rules = matcher([
      "": "-p:x",
      "d": "-p:x",
    ])

    #expect(rules.state(of: "x", kind: .file) == .excluded)
    #expect(rules.state(of: "d/x", kind: .file) == .excluded)
    // Relative to d the path is "sub/x", which the rule does not match, and
    // the root's `-p:x` sees "d/sub/x".
    #expect(rules.state(of: "d/sub/x", kind: .file) == .included)
  }

  @Test func intermediateFoldersAreCheckedAsFolders() {
    let rules = matcher([
      "": "-d:build"
    ])

    #expect(rules.state(of: "build", kind: .folder) == .excluded)
    #expect(rules.state(of: "build/a.txt", kind: .file) == .excluded)
    // The rule targets folders, so a file of that name is left alone.
    #expect(rules.state(of: "build", kind: .file) == .included)
  }

  @Test func aFolderExclusionIsFinalForEverythingUnderIt() {
    let rules = matcher([
      "": "-d:d",
      "d": "+:a.txt",
    ])

    #expect(rules.state(of: "d/a.txt", kind: .file) == .excluded)
    #expect(rules.state(of: "d/sub/a.txt", kind: .file) == .excluded)
  }

  @Test func rulesNeverMatchTheIgnoreFile() {
    let rules = matcher([
      "": "-:.*\n-:.megaignore\nexclude-larger:1"
    ])

    #expect(rules.state(of: ".megaignore", kind: .file, size: 0) == .included)
    #expect(rules.state(of: "d/.megaignore", kind: .file, size: 0) == .included)
  }

  @Test func anExcludedParentStillTakesTheIgnoreFile() {
    let rules = matcher([
      "": "-d:d"
    ])

    #expect(rules.state(of: "d/.megaignore", kind: .file) == .excluded)
  }

  @Test(arguments: [".DS_Store", "desktop.ini", ".Spotlight-V100", "Icon\r"])
  func theFixedListNeverSyncs(name: String) {
    let rules = matcher([:])

    #expect(rules.state(of: name, kind: .file) == .excluded)
    #expect(rules.state(of: "d/\(name)", kind: .file) == .excluded)
  }

  @Test func aFolderFromTheFixedListTakesItsSubtree() {
    let rules = matcher([:])

    #expect(rules.state(of: ".Spotlight-V100", kind: .folder) == .excluded)
    #expect(rules.state(of: ".Spotlight-V100/index", kind: .file) == .excluded)
  }

  @Test func sizeRulesApplyToFilesOnly() {
    let rules = matcher([
      "": "exclude-smaller:10"
    ])

    #expect(rules.state(of: "small.txt", kind: .file, size: 5) == .excluded)
    #expect(rules.state(of: "small", kind: .folder, size: 5) == .included)
  }

  @Test func theNearestSizeRuleDecidesForBothBounds() {
    let rules = matcher([
      "": "exclude-smaller:100",
      "d": "exclude-smaller:10",
    ])

    #expect(rules.state(of: "f", kind: .file, size: 50) == .excluded)
    // The nearest rule keeps a 50-byte file, so the parent's rule is not read.
    #expect(rules.state(of: "d/f", kind: .file, size: 50) == .included)
    #expect(rules.state(of: "d/f", kind: .file, size: 5) == .excluded)
  }

  @Test func anIncludeRuleCannotUndoASizeExclusion() {
    let rules = matcher([
      "": "exclude-larger:10\n+:f"
    ])

    #expect(rules.state(of: "f", kind: .file, size: 20) == .excluded)
    #expect(rules.state(of: "g", kind: .file, size: 20) == .excluded)
    #expect(rules.state(of: "f", kind: .file, size: 5) == .included)
  }

  @Test func aSizeRuleThatKeepsTheFileStillLetsNameRulesExcludeIt() {
    let rules = matcher([
      "": "exclude-larger:100\n-:f"
    ])

    #expect(rules.state(of: "f", kind: .file, size: 50) == .excluded)
  }

  @Test func aFileOfUnknownSizeIsIncluded() {
    let rules = matcher([
      "": "exclude-larger:10"
    ])

    #expect(rules.state(of: "f", kind: .file, size: nil) == .included)
    // The SDK's callers pass -1 for an unknown size.
    #expect(rules.state(of: "f", kind: .file, size: -1) == .included)
  }

  @Test func namesAreMatchedInNFC() {
    // Mac names often arrive decomposed; the SDK normalises to NFC before
    // matching (`src/localpath.cpp:575-610` at the pin).
    let decomposed = "cafe\u{0301}.txt"
    let rules = matcher([
      "": "-:café.txt"
    ])

    #expect(rules.state(of: decomposed, kind: .file) == .excluded)
  }

  @Test func folderNamesInAPathAreMatchedInNFC() {
    let decomposed = "docs/cafe\u{0301}.txt"
    let rules = matcher([
      "": "-p:docs/café.txt"
    ])

    #expect(rules.state(of: decomposed, kind: .file) == .excluded)
  }

  @Test func folderKeysAreReadInNFCTOO() {
    let decomposedFolder = "cafe\u{0301}"
    let rules = matcher([
      decomposedFolder: "-:x"
    ])

    #expect(rules.state(of: "café/x", kind: .file) == .excluded)
  }

  @Test func aPathMayCarryLeadingOrTrailingSlashes() {
    let rules = matcher([
      "": "-p:d/f"
    ])

    #expect(rules.state(of: "/d/f/", kind: .file) == .excluded)
    #expect(rules.state(of: "d//f", kind: .file) == .excluded)
  }

  @Test func aDeepPathEvaluatesEachFolderOnce() {
    // The engine computes each folder's state once, so a 120-component path
    // must not cost an evaluation per ancestor prefix.
    let folders = (0..<120).map { "d\($0)" }
    let rules = matcher(["": "-:target\n-:skip"])
    let deep = folders.joined(separator: "/")

    #expect(rules.state(of: deep + "/target", kind: .file) == .excluded)
    #expect(rules.state(of: deep + "/other", kind: .file) == .included)

    // A folder exclusion 60 levels down ends the walk there.
    var skipped = Array(folders[..<60])
    skipped.append("skip")
    skipped += Array(folders[60...])
    #expect(rules.state(of: skipped.joined(separator: "/") + "/f", kind: .file) == .excluded)
  }

  @Test func nothingMatchedMeansIncluded() {
    #expect(IgnoreMatcher(files: [:]).state(of: "a/b/c.txt", kind: .file) == .included)
  }
}
