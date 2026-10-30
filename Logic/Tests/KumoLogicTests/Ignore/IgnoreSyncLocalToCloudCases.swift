@testable import KumoLogic

extension IgnoreSyncTests {
  static var localToCloudCases: [Case] {
    [
      // LocalToCloudFilterFixture.AcceptableFilterNameClash.
      Case(
        "LocalToCloudFilterFixture.AcceptableFilterNameClash", "dl/fe",
        files: ["": "-:fe\n+sync:.megaignore"], expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.AcceptableFilterNameClash", "dl/fi",
        files: ["": "-:fe\n+sync:.megaignore"], expected: .included),

      // LocalToCloudFilterFixture.DoesntDownloadIgnoredNodes.
      Case(
        "LocalToCloudFilterFixture.DoesntDownloadIgnoredNodes", "d", kind: .folder,
        files: ["": "-:d\n-:f\nexclude-larger:15\n+sync:.megaignore"], expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.DoesntDownloadIgnoredNodes", "d/f",
        files: ["": "-:d\n-:f\nexclude-larger:15\n+sync:.megaignore"], expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.DoesntDownloadIgnoredNodes", "f",
        files: ["": "-:d\n-:f\nexclude-larger:15\n+sync:.megaignore"], expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.DoesntDownloadIgnoredNodes", "g", size: 16,
        files: ["": "-:d\n-:f\nexclude-larger:15\n+sync:.megaignore"], expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.DoesntDownloadIgnoredNodes", ".megaignore",
        files: ["": "-:d\n-:f\nexclude-larger:15\n+sync:.megaignore"], expected: .included),

      // LocalToCloudFilterFixture.DoesntMoveIgnoredNodes.
      Case(
        "LocalToCloudFilterFixture.DoesntMoveIgnoredNodes", "0/fx",
        files: ["": "+sync:.megaignore", "0": "-:*x\n+sync:.megaignore"], expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.DoesntMoveIgnoredNodes", "1/fx",
        files: ["": "+sync:.megaignore", "0": "-:*x\n+sync:.megaignore"], expected: .included),

      // LocalToCloudFilterFixture.DoesntRenameIgnoredNodes and
      // LocalToCloudFilterFixture.DoesntRubbishIgnoredNodes: `-:*x`.
      Case(
        sources: [
          "LocalToCloudFilterFixture.DoesntRenameIgnoredNodes",
          "LocalToCloudFilterFixture.DoesntRubbishIgnoredNodes",
        ], "fx",
        files: ["": "-:*x\n+sync:.megaignore"], expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.DoesntRenameIgnoredNodes", "fu",
        files: ["": "-:*x\n+sync:.megaignore"], expected: .included),

      // LocalToCloudFilterFixture.DoesntUploadIgnoredNodes.
      Case(
        "LocalToCloudFilterFixture.DoesntUploadIgnoredNodes", "db/fe0", size: 7,
        files: ["db": "exclude-smaller:8\nexclude-larger:16\n+sync:.megaignore"],
        expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.DoesntUploadIgnoredNodes", "db/fe1", size: 17,
        files: ["db": "exclude-smaller:8\nexclude-larger:16\n+sync:.megaignore"],
        expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.DoesntUploadIgnoredNodes", "db/fi0", size: 8,
        files: ["db": "exclude-smaller:8\nexclude-larger:16\n+sync:.megaignore"],
        expected: .included),
      Case(
        "LocalToCloudFilterFixture.DoesntUploadIgnoredNodes", "db/fi1", size: 16,
        files: ["db": "exclude-smaller:8\nexclude-larger:16\n+sync:.megaignore"],
        expected: .included),
      Case(
        "LocalToCloudFilterFixture.DoesntUploadIgnoredNodes", "dl/fe", size: 15,
        files: ["dl": "exclude-smaller:16\n+sync:.megaignore"], expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.DoesntUploadIgnoredNodes", "dl/fi", size: 16,
        files: ["dl": "exclude-smaller:16\n+sync:.megaignore"], expected: .included),
      Case(
        "LocalToCloudFilterFixture.DoesntUploadIgnoredNodes", "du/fe", size: 17,
        files: ["du": "exclude-larger:16\n+sync:.megaignore"], expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.DoesntUploadIgnoredNodes", "du/fi", size: 16,
        files: ["du": "exclude-larger:16\n+sync:.megaignore"], expected: .included),
      Case(
        "LocalToCloudFilterFixture.DoesntUploadIgnoredNodes", "dx", kind: .folder,
        files: ["": "-:*x\n+sync:.megaignore"], expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.DoesntUploadIgnoredNodes", "fu",
        files: ["": "-:*x\n+sync:.megaignore"], expected: .included),
      Case(
        "LocalToCloudFilterFixture.DoesntUploadIgnoredNodes", "fx",
        files: ["": "-:*x\n+sync:.megaignore"], expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.DoesntUploadIgnoredNodes", "db/.megaignore",
        files: ["db": "exclude-smaller:8\nexclude-larger:16\n+sync:.megaignore"],
        expected: .included),

      // LocalToCloudFilterFixture.ExcludedIgnoreFile.
      Case(
        "LocalToCloudFilterFixture.ExcludedIgnoreFile", "f", kind: .folder,
        files: excludedIgnoreFiles, expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.ExcludedIgnoreFile", "d/f",
        files: excludedIgnoreFiles, expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.ExcludedIgnoreFile", "e/g",
        files: excludedIgnoreFiles, expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.ExcludedIgnoreFile", "d/g",
        files: excludedIgnoreFiles, expected: .included),
      Case(
        "LocalToCloudFilterFixture.ExcludedIgnoreFile", "e/f",
        files: excludedIgnoreFiles, expected: .included),
      Case(
        "LocalToCloudFilterFixture.ExcludedIgnoreFile", ".megaignore",
        files: excludedIgnoreFiles, expected: .included),
      Case(
        "LocalToCloudFilterFixture.ExcludedIgnoreFile", "d/.megaignore",
        files: excludedIgnoreFiles, expected: .included),
      Case(
        "LocalToCloudFilterFixture.ExcludedIgnoreFile", "f/.megaignore",
        files: excludedIgnoreFiles, expected: .excluded),
      // Once the root file is gone, the folder f and its file sync again.
      Case(
        "LocalToCloudFilterFixture.ExcludedIgnoreFile", "f", kind: .folder,
        files: excludedIgnoreFilesWithoutRoot, expected: .included),
      Case(
        "LocalToCloudFilterFixture.ExcludedIgnoreFile", "f/.megaignore",
        files: excludedIgnoreFilesWithoutRoot, expected: .included),

      // LocalToCloudFilterFixture.FilterAdded.
      Case(
        "LocalToCloudFilterFixture.FilterAdded", "fxx",
        files: ["": "-:*x\n+sync:.megaignore"], expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.FilterAdded", "fu",
        files: ["": "-:*x\n+sync:.megaignore"], expected: .included),
      // fx matches the new rule, but the engine leaves an already-synced
      // cloud copy in place, which is why the test's remote model keeps it.
      Case(
        "LocalToCloudFilterFixture.FilterAdded", "fx",
        files: ["": "-:*x\n+sync:.megaignore"], expected: .excluded),

      // LocalToCloudFilterFixture.FilterChanged.
      Case(
        "LocalToCloudFilterFixture.FilterChanged", "fx",
        files: ["": "-:*y\nexclude-larger:2\n\n+sync:.megaignore"], expected: .included),
      Case(
        "LocalToCloudFilterFixture.FilterChanged", "fy",
        files: ["": "-:*y\nexclude-larger:2\n\n+sync:.megaignore"], expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.FilterChanged", "fz", size: 3,
        files: ["": "-:*y\nexclude-larger:2\n\n+sync:.megaignore"], expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.FilterChanged", "fx",
        files: ["": "-:*x\n+sync:.megaignore"], expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.FilterChanged", "fy",
        files: ["": "-:*x\n+sync:.megaignore"], expected: .included),
      Case(
        "LocalToCloudFilterFixture.FilterChanged", "fz", size: 3,
        files: ["": "-:*x\n+sync:.megaignore"], expected: .included),
      Case(
        "LocalToCloudFilterFixture.FilterChanged", "d/fx",
        files: ["d": "-:*x\n+sync:.megaignore"], expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.FilterChanged", "d/fy",
        files: ["d": "-:*x\n+sync:.megaignore"], expected: .included),

      // LocalToCloudFilterFixture.FilterDeferredChange: the root's `-:?`
      // excludes the single-character folders, so their files never sync.
      Case(
        "LocalToCloudFilterFixture.FilterDeferredChange", "0", kind: .folder,
        files: deferredChangeFiles, expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.FilterDeferredChange", "1", kind: .folder,
        files: deferredChangeFiles, expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.FilterDeferredChange", "0/f",
        files: deferredChangeFiles, expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.FilterDeferredChange", "1/g",
        files: deferredChangeFiles, expected: .excluded),
      // With the root file gone, the commented-out rule and the removed file
      // leave both items included.
      Case(
        "LocalToCloudFilterFixture.FilterDeferredChange", "0/f",
        files: ["0": "#-:f\n+sync:.megaignore"], expected: .included),
      Case(
        "LocalToCloudFilterFixture.FilterDeferredChange", "1/g",
        files: ["0": "#-:f\n+sync:.megaignore"], expected: .included),

      // LocalToCloudFilterFixture.FilterMovedAcrossHierarchy.
      Case(
        "LocalToCloudFilterFixture.FilterMovedAcrossHierarchy", "0/x",
        files: ["": "+sync:.megaignore", "0": "-:x\n+sync:.megaignore"],
        expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.FilterMovedAcrossHierarchy", "0/u",
        files: ["": "+sync:.megaignore", "0": "-:x\n+sync:.megaignore"],
        expected: .included),
      Case(
        "LocalToCloudFilterFixture.FilterMovedAcrossHierarchy", "1/x",
        files: ["": "+sync:.megaignore", "0": "-:x\n+sync:.megaignore"],
        expected: .included),
      Case(
        "LocalToCloudFilterFixture.FilterMovedAcrossHierarchy", "1/x",
        files: ["": "+sync:.megaignore", "1": "-:x\n+sync:.megaignore"],
        expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.FilterMovedAcrossHierarchy", "0/x",
        files: ["": "+sync:.megaignore", "1": "-:x\n+sync:.megaignore"],
        expected: .included),

      // LocalToCloudFilterFixture.FilterMovedBetweenSyncs: two syncs, so the
      // same item is excluded in one root and included in the other.
      Case(
        "LocalToCloudFilterFixture.FilterMovedBetweenSyncs", "d/x",
        files: ["": "+sync:.megaignore", "d": "-:x\n+sync:.megaignore"],
        expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.FilterMovedBetweenSyncs", "d/x",
        files: ["": "+sync:.megaignore"], expected: .included),
      Case(
        "LocalToCloudFilterFixture.FilterMovedBetweenSyncs", "d/y",
        files: ["": "+sync:.megaignore", "d": "-:y\n+sync:.megaignore"],
        expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.FilterMovedBetweenSyncs", "d/x",
        files: ["": "+sync:.megaignore", "d": "-:y\n+sync:.megaignore"],
        expected: .included),

      // LocalToCloudFilterFixture.FilterMovedDownHierarchy.
      Case(
        "LocalToCloudFilterFixture.FilterMovedDownHierarchy", "0/x",
        files: movedDownFiles, expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.FilterMovedDownHierarchy", "1/x",
        files: movedDownFiles, expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.FilterMovedDownHierarchy", "2/.megaignore",
        files: movedDownFiles, expected: .included),
      Case(
        "LocalToCloudFilterFixture.FilterMovedDownHierarchy", "2/0/.megaignore",
        files: movedDownFiles, expected: .included),
      // After the root file moved into 0, 1/x syncs again.
      Case(
        "LocalToCloudFilterFixture.FilterMovedDownHierarchy", "0/x",
        files: ["0": "-:x\n+sync:.megaignore", "2": "-:.megaignore\n+sync:.megaignore"],
        expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.FilterMovedDownHierarchy", "1/x",
        files: ["0": "-:x\n+sync:.megaignore", "2": "-:.megaignore\n+sync:.megaignore"],
        expected: .included),

      // LocalToCloudFilterFixture.FilterMovedIntoExcluded.
      Case(
        "LocalToCloudFilterFixture.FilterMovedIntoExcluded", "d", kind: .folder,
        files: movedIntoExcludedFiles, expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.FilterMovedIntoExcluded", "f",
        files: movedIntoExcludedFiles, expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.FilterMovedIntoExcluded", "d/g",
        files: movedIntoExcludedFiles, expected: .excluded),
      // With the file inside d, d and d/g sync again.
      Case(
        "LocalToCloudFilterFixture.FilterMovedIntoExcluded", "d/g",
        files: ["d": movedIntoExcludedRules], expected: .included),

      // LocalToCloudFilterFixture.FilterMovedUpHierarchy.
      Case(
        "LocalToCloudFilterFixture.FilterMovedUpHierarchy", "0/x",
        files: movedUpFiles, expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.FilterMovedUpHierarchy", "1/x",
        files: movedUpFiles, expected: .included),
      Case(
        "LocalToCloudFilterFixture.FilterMovedUpHierarchy", "2/0/.megaignore",
        files: movedUpFiles, expected: .included),
      // After the moves, `-:x` sits at the root and excludes 1/x.
      Case(
        "LocalToCloudFilterFixture.FilterMovedUpHierarchy", "1/x",
        files: ["": "-:x\n+sync:.megaignore", "2": "-:.megaignore\n+sync:.megaignore"],
        expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.FilterMovedUpHierarchy", "0/x",
        files: ["": "-:x\n+sync:.megaignore", "2": "-:.megaignore\n+sync:.megaignore"],
        expected: .excluded),

      // LocalToCloudFilterFixture.FilterOverwritten.
      Case(
        "LocalToCloudFilterFixture.FilterOverwritten", "fx",
        files: ["": "-:*x\n+sync:.megaignore"], expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.FilterOverwritten", "fu",
        files: ["": "-:*x\n+sync:.megaignore"], expected: .included),
      Case(
        "LocalToCloudFilterFixture.FilterOverwritten", "fu",
        files: ["": "-:*u\n+sync:.megaignore"], expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.FilterOverwritten", "fx",
        files: ["": "-:*u\n+sync:.megaignore"], expected: .included),

      // LocalToCloudFilterFixture.FilterRemoved.
      Case(
        "LocalToCloudFilterFixture.FilterRemoved", "fx",
        files: ["": "-:*x\n+sync:.megaignore"], expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.FilterRemoved", "fx", files: [:], expected: .included),

      // LocalToCloudFilterFixture.MoveToIgnoredRubbishesRemote: `1/f` moves
      // into the name rule, `1/g` (2 bytes) into the size rule.
      Case(
        "LocalToCloudFilterFixture.MoveToIgnoredRubbishesRemote", "1/f", size: 1,
        files: ["1": "-:f\nexclude-larger:1\n\n+sync:.megaignore"], expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.MoveToIgnoredRubbishesRemote", "1/g", size: 2,
        files: ["1": "-:f\nexclude-larger:1\n\n+sync:.megaignore"], expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.MoveToIgnoredRubbishesRemote", "0/f", size: 1,
        files: ["1": "-:f\nexclude-larger:1\n\n+sync:.megaignore"], expected: .included),
      Case(
        "LocalToCloudFilterFixture.MoveToIgnoredRubbishesRemote", "0/g", size: 2,
        files: ["1": "-:f\nexclude-larger:1\n\n+sync:.megaignore"], expected: .included),

      // LocalToCloudFilterFixture.OverwriteExcluded.
      Case(
        "LocalToCloudFilterFixture.OverwriteExcluded", "d/f",
        files: ["": "+sync:.megaignore", "d": "+:f\n+sync:.megaignore"],
        expected: .included),
      Case(
        "LocalToCloudFilterFixture.OverwriteExcluded", "f",
        files: ["": "+sync:.megaignore", "d": "+:f\n+sync:.megaignore"],
        expected: .included),
      Case(
        "LocalToCloudFilterFixture.OverwriteExcluded", "d/f",
        files: ["": "-:f\n+sync:.megaignore", "d": "+:f\n+sync:.megaignore"],
        expected: .included),
      Case(
        "LocalToCloudFilterFixture.OverwriteExcluded", "f",
        files: ["": "-:f\n+sync:.megaignore", "d": "+:f\n+sync:.megaignore"],
        expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.OverwriteExcluded", "d/f",
        files: ["": "-:f\n+sync:.megaignore"], expected: .excluded),

      // LocalToCloudFilterFixture.RenameToIgnoredRubbishesRemote.
      Case(
        "LocalToCloudFilterFixture.RenameToIgnoredRubbishesRemote", "x",
        files: ["": "-:x\n+sync:.megaignore"], expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.RenameToIgnoredRubbishesRemote", "u",
        files: ["": "-:x\n+sync:.megaignore"], expected: .included),

      // LocalToCloudFilterFixture.RenameReplaceIgnoreFile.
      Case(
        "LocalToCloudFilterFixture.RenameReplaceIgnoreFile", "d0/x",
        files: renamedIgnoreFiles, expected: .included),
      Case(
        "LocalToCloudFilterFixture.RenameReplaceIgnoreFile", "d1/y",
        files: renamedIgnoreFiles, expected: .included),
      Case(
        "LocalToCloudFilterFixture.RenameReplaceIgnoreFile", "d0/x",
        files: renamedIgnoreFilesWithXExcluded, expected: .excluded),
      Case(
        "LocalToCloudFilterFixture.RenameReplaceIgnoreFile", "d1/y",
        files: renamedIgnoreFilesWithXExcluded, expected: .included),
      Case(
        "LocalToCloudFilterFixture.RenameReplaceIgnoreFile", "d1/y",
        files: renamedIgnoreFilesWithBothExcluded, expected: .excluded),
    ]
  }
}
