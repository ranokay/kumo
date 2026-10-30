import Testing

@testable import KumoLogic

/// IGNORE-1: Kumo's matcher against every filter case in the SDK's
/// `tests/integration/Sync_test.cpp` at v10.21.0 (`d1c0cb7`).
///
/// Each case ports one expectation from the fixture tests, and names the
/// `TEST_F` it comes from. `everyFilterTestInThePinIsCited` proves the table
/// plus the no-case list covers every filter test in that file: the
/// `FilterFixture`, `FilterFailureFixture`, `LocalToCloudFilterFixture` and
/// `CloudToLocalFilterFixture` tests, and every other test that authors a
/// `.megaignore`.
struct IgnoreSyncTests {
  struct Case: CustomTestStringConvertible, Sendable {
    /// The `TEST_F` names this expectation comes from.
    let sources: [String]

    /// The item's path in the Drive.
    let item: String

    let kind: IgnoreItemKind

    /// The item's size in bytes; nil means unknown.
    let size: Int64?

    /// Folder path in the Drive -> the `.megaignore` text it holds.
    let files: [String: String]

    let expected: IgnoreState

    var testDescription: String {
      "\(sources.joined(separator: " + ")): \(item)"
    }

    init(
      _ source: String,
      _ item: String,
      kind: IgnoreItemKind = .file,
      size: Int64? = nil,
      files: [String: String],
      expected: IgnoreState
    ) {
      self.init(
        sources: [source],
        item,
        kind: kind,
        size: size,
        files: files,
        expected: expected
      )
    }

    init(
      sources: [String],
      _ item: String,
      kind: IgnoreItemKind = .file,
      size: Int64? = nil,
      files: [String: String],
      expected: IgnoreState
    ) {
      self.sources = sources
      self.item = item
      self.kind = kind
      self.size = size
      self.files = files
      self.expected = expected
    }
  }

  /// A filter test whose case is not a rule decision, so the table cannot
  /// port it. The reason says what its case is instead.
  struct NoMatcherCase: Sendable {
    let test: String
    let reason: String
  }

  static let cases: [Case] = filterFixtureCases + localToCloudCases + cloudToLocalCases

  static let allFilterTests: Set<String> = [
    "FilterFixture.AlreadySyncedFilterIsLoaded",
    "FilterFixture.CaseSensitiveFilter",
    "FilterFixture.ExclusionSpecifiedWhenSyncAdded",
    "FilterFixture.FilterChangeWhileDownloading",
    "FilterFixture.FilterChangeWhileUploading",
    "FilterFixture.NameFilter",
    "FilterFixture.OrderDependentFilter",
    "FilterFixture.PathFilter",
    "FilterFixture.TargetSpecificFilter",
    "FilterFailureFixture.ResolveBrokenIgnoreFile",
    "FilterFailureFixture.TriggersStall",
    "LocalToCloudFilterFixture.AcceptableFilterNameClash",
    "LocalToCloudFilterFixture.DoesntDownloadIgnoredNodes",
    "LocalToCloudFilterFixture.DoesntMoveIgnoredNodes",
    "LocalToCloudFilterFixture.DoesntRenameIgnoredNodes",
    "LocalToCloudFilterFixture.DoesntRubbishIgnoredNodes",
    "LocalToCloudFilterFixture.DoesntUploadIgnoredNodes",
    "LocalToCloudFilterFixture.ExcludedIgnoreFile",
    "LocalToCloudFilterFixture.FilterAdded",
    "LocalToCloudFilterFixture.FilterChanged",
    "LocalToCloudFilterFixture.FilterDeferredChange",
    "LocalToCloudFilterFixture.FilterMovedAcrossHierarchy",
    "LocalToCloudFilterFixture.FilterMovedBetweenSyncs",
    "LocalToCloudFilterFixture.FilterMovedDownHierarchy",
    "LocalToCloudFilterFixture.FilterMovedIntoExcluded",
    "LocalToCloudFilterFixture.FilterMovedUpHierarchy",
    "LocalToCloudFilterFixture.FilterNameClash",
    "LocalToCloudFilterFixture.FilterOverwritten",
    "LocalToCloudFilterFixture.FilterRemoved",
    "LocalToCloudFilterFixture.MoveToIgnoredRubbishesRemote",
    "LocalToCloudFilterFixture.OverwriteExcluded",
    "LocalToCloudFilterFixture.RenameToIgnoredRubbishesRemote",
    "LocalToCloudFilterFixture.RenameReplaceIgnoreFile",
    "CloudToLocalFilterFixture.DoesntDownloadIgnoredNodes",
    "CloudToLocalFilterFixture.DoesntMoveIgnoredNodes",
    "CloudToLocalFilterFixture.DoesntRenameIgnoredNodes",
    "CloudToLocalFilterFixture.DoesntRubbishIgnoredNodes",
    "CloudToLocalFilterFixture.DoesntUploadIgnoredNodes",
    "CloudToLocalFilterFixture.ExcludedIgnoreFile",
    "CloudToLocalFilterFixture.FilterAdded",
    "CloudToLocalFilterFixture.FilterChanged",
    "CloudToLocalFilterFixture.FilterDeferredChange",
    "CloudToLocalFilterFixture.FilterMovedAcrossHierarchy",
    "CloudToLocalFilterFixture.FilterMovedDownHierarchy",
    "CloudToLocalFilterFixture.FilterMovedIntoExcluded",
    "CloudToLocalFilterFixture.FilterMovedUpHierarchy",
    "CloudToLocalFilterFixture.FilterNameClash",
    "CloudToLocalFilterFixture.FilterNameClashMultiple",
    "CloudToLocalFilterFixture.FilterRemoved",
    "CloudToLocalFilterFixture.MoveToIgnoredRubbishesRemote",
    "CloudToLocalFilterFixture.OverwriteExcluded",
    "CloudToLocalFilterFixture.RenameToIgnoredRubbishesRemote",
    "SyncTest.BasicSync_MoveLocalFolderBetweenSyncs",
    "SyncTest.MoveTargetHasFilesystemWatch",
    "SyncTest.RootHasFilesystemWatch",
    "SyncTest.MonitoringExternalBackupRestoresInMirroringMode",
    "SyncTest.StallsWhenDownloadTargetHasLongName",
    "SyncTest.BasicSync_RapidLocalChangesWhenUploadCompletes",
    "SyncTest.ExistingCloudMoveTargetMovedToDebrisWhenSynced",
    "SyncTest.StallsWhenExistingCloudMoveTargetUnknown",
    "SyncTest.StallsWhenExistingCloudMoveTargetUnsynced",
    "SyncTest.UndecryptableSharesBehavior",
    "SyncTest.CloudHorizontalMoveChain",
    "SyncTest.IgnoreFilesShouldBeHidden",
  ]

  static let noMatcherCases: [NoMatcherCase] = [
    NoMatcherCase(
      test: "FilterFixture.ExclusionSpecifiedWhenSyncAdded",
      reason:
        "its case is the retired `SyncOptions.excludePath` path exclusion, not a `.megaignore` line; ADR-0008 keeps every exclusion in the file."
    ),
    NoMatcherCase(
      test: "FilterFailureFixture.ResolveBrokenIgnoreFile",
      reason:
        "its case is the engine's stall on the `bad` line; Kumo keeps the file's last valid version (ADR-0008), and IgnoreParserTests covers that line as invalid."
    ),
    NoMatcherCase(
      test: "FilterFailureFixture.TriggersStall",
      reason:
        "its case is the engine's stall when the lower and upper size bounds are equal; IgnoreParserTests covers the equal-bounds error."
    ),
    NoMatcherCase(
      test: "LocalToCloudFilterFixture.FilterNameClash",
      reason: "two cloud `.megaignore` files are an engine name clash; no rule is evaluated."
    ),
    NoMatcherCase(
      test: "CloudToLocalFilterFixture.FilterNameClash",
      reason: "two cloud `.megaignore` files are an engine name clash; no rule is evaluated."
    ),
    NoMatcherCase(
      test: "CloudToLocalFilterFixture.FilterNameClashMultiple",
      reason:
        "two cloud name clashes, one of them for `.megaignore`, are engine conflicts; no rule is evaluated."
    ),
    NoMatcherCase(
      test: "SyncTest.BasicSync_MoveLocalFolderBetweenSyncs",
      reason: "the file holds only `+sync:.megaignore`, which makes no rule."
    ),
    NoMatcherCase(
      test: "SyncTest.MoveTargetHasFilesystemWatch",
      reason: "the file holds only `+sync:.megaignore`, which makes no rule."
    ),
    NoMatcherCase(
      test: "SyncTest.RootHasFilesystemWatch",
      reason: "the file holds only `+sync:.megaignore`, which makes no rule."
    ),
    NoMatcherCase(
      test: "SyncTest.MonitoringExternalBackupRestoresInMirroringMode",
      reason: "the file holds only `+sync:.megaignore`, which makes no rule."
    ),
    NoMatcherCase(
      test: "SyncTest.StallsWhenDownloadTargetHasLongName",
      reason:
        "it uploads a 256-character name as the whole file; the line has no class field and no rule to match."
    ),
    NoMatcherCase(
      test: "SyncTest.BasicSync_RapidLocalChangesWhenUploadCompletes",
      reason: "the file holds only `+sync:.megaignore`, which makes no rule."
    ),
    NoMatcherCase(
      test: "SyncTest.ExistingCloudMoveTargetMovedToDebrisWhenSynced",
      reason: "the file holds only `+sync:.megaignore`, which makes no rule."
    ),
    NoMatcherCase(
      test: "SyncTest.StallsWhenExistingCloudMoveTargetUnknown",
      reason: "the file holds only `+sync:.megaignore`, which makes no rule."
    ),
    NoMatcherCase(
      test: "SyncTest.StallsWhenExistingCloudMoveTargetUnsynced",
      reason: "the file holds only `+sync:.megaignore`, which makes no rule."
    ),
    NoMatcherCase(
      test: "SyncTest.UndecryptableSharesBehavior",
      reason: "the file holds only `+sync:.megaignore`, which makes no rule."
    ),
    NoMatcherCase(
      test: "SyncTest.CloudHorizontalMoveChain",
      reason: "the file holds only `+sync:.megaignore`, which makes no rule."
    ),
    NoMatcherCase(
      test: "SyncTest.IgnoreFilesShouldBeHidden",
      reason: "the files hold comments only; the test checks Finder's hidden flag."
    ),
  ]

  @Test("IGNORE-1: Sync_test.cpp filter cases", arguments: IgnoreSyncTests.cases)
  func syncTestFilterCase(_ testCase: Case) {
    for (folder, text) in testCase.files {
      let file = IgnoreFile(text: text)
      #expect(
        file.isValid,
        "\(testCase.sources) writes an invalid file for \(folder): \(file.invalidLines)"
      )
    }

    let matcher = IgnoreMatcher(files: testCase.files.mapValues { IgnoreFile(text: $0) })
    #expect(
      matcher.state(of: testCase.item, kind: testCase.kind, size: testCase.size)
        == testCase.expected
    )
  }

  @Test func everyFilterTestInThePinIsCited() {
    let cited = Set(Self.cases.flatMap(\.sources))
    let exempt = Set(Self.noMatcherCases.map(\.test))

    #expect(Self.cases.allSatisfy { !$0.sources.isEmpty })
    #expect(exempt.count == Self.noMatcherCases.count)
    #expect(cited.isDisjoint(with: exempt))
    #expect(cited.union(exempt) == Self.allFilterTests)
  }
}
