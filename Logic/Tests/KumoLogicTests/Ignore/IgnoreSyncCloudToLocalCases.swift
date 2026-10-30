@testable import KumoLogic

extension IgnoreSyncTests {
  static var cloudToLocalCases: [Case] {
    [
      // CloudToLocalFilterFixture.DoesntDownloadIgnoredNodes.
      Case(
        "CloudToLocalFilterFixture.DoesntDownloadIgnoredNodes", "d/f",
        files: ["": "-:f\n+sync:.megaignore"], expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.DoesntDownloadIgnoredNodes", "f",
        files: ["": "-:f\n+sync:.megaignore"], expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.DoesntDownloadIgnoredNodes", "g",
        files: ["": "-:f\n+sync:.megaignore"], expected: .included),
      Case(
        "CloudToLocalFilterFixture.DoesntDownloadIgnoredNodes", "db/fe0", size: 7,
        files: ["db": "exclude-smaller:8\nexclude-larger:16"], expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.DoesntDownloadIgnoredNodes", "db/fe1", size: 17,
        files: ["db": "exclude-smaller:8\nexclude-larger:16"], expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.DoesntDownloadIgnoredNodes", "db/fi0", size: 8,
        files: ["db": "exclude-smaller:8\nexclude-larger:16"], expected: .included),
      Case(
        "CloudToLocalFilterFixture.DoesntDownloadIgnoredNodes", "db/fi1", size: 16,
        files: ["db": "exclude-smaller:8\nexclude-larger:16"], expected: .included),
      Case(
        "CloudToLocalFilterFixture.DoesntDownloadIgnoredNodes", "db/.megaignore",
        files: ["db": "exclude-smaller:8\nexclude-larger:16"], expected: .included),
      Case(
        "CloudToLocalFilterFixture.DoesntDownloadIgnoredNodes", "dl/fe", size: 15,
        files: ["dl": "exclude-smaller:16"], expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.DoesntDownloadIgnoredNodes", "dl/fi", size: 16,
        files: ["dl": "exclude-smaller:16"], expected: .included),
      Case(
        "CloudToLocalFilterFixture.DoesntDownloadIgnoredNodes", "du/fe", size: 17,
        files: ["du": "exclude-larger:16"], expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.DoesntDownloadIgnoredNodes", "du/fi", size: 16,
        files: ["du": "exclude-larger:16"], expected: .included),
      // The one inverted-bounds case in Sync_test.cpp: within [8, 16]
      // excluded, both ends included.
      Case(
        "CloudToLocalFilterFixture.DoesntDownloadIgnoredNodes", "dr/fe0", size: 8,
        files: ["dr": "exclude-smaller:16\nexclude-larger:8"], expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.DoesntDownloadIgnoredNodes", "dr/fe1", size: 16,
        files: ["dr": "exclude-smaller:16\nexclude-larger:8"], expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.DoesntDownloadIgnoredNodes", "dr/fe2", size: 9,
        files: ["dr": "exclude-smaller:16\nexclude-larger:8"], expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.DoesntDownloadIgnoredNodes", "dr/fe3", size: 15,
        files: ["dr": "exclude-smaller:16\nexclude-larger:8"], expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.DoesntDownloadIgnoredNodes", "dr/fi0", size: 7,
        files: ["dr": "exclude-smaller:16\nexclude-larger:8"], expected: .included),
      Case(
        "CloudToLocalFilterFixture.DoesntDownloadIgnoredNodes", "dr/fi1", size: 17,
        files: ["dr": "exclude-smaller:16\nexclude-larger:8"], expected: .included),
      Case(
        "CloudToLocalFilterFixture.DoesntDownloadIgnoredNodes", "dr/fi2", size: 0,
        files: ["dr": "exclude-smaller:16\nexclude-larger:8"], expected: .included),

      // CloudToLocalFilterFixture.DoesntMoveIgnoredNodes: `-:*x`, and a cloud
      // move from d/fx to fx keeps the exclusion.
      Case(
        "CloudToLocalFilterFixture.DoesntMoveIgnoredNodes", "d/fx",
        files: ["": "-:*x\n+sync:.megaignore"], expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.DoesntMoveIgnoredNodes", "fx",
        files: ["": "-:*x\n+sync:.megaignore"], expected: .excluded),

      // CloudToLocalFilterFixture.DoesntRenameIgnoredNodes and
      // CloudToLocalFilterFixture.DoesntRubbishIgnoredNodes: `-:x`.
      Case(
        sources: [
          "CloudToLocalFilterFixture.DoesntRenameIgnoredNodes",
          "CloudToLocalFilterFixture.DoesntRubbishIgnoredNodes",
        ], "x",
        files: ["": "-:x\n+sync:.megaignore"], expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.DoesntRenameIgnoredNodes", "y",
        files: ["": "-:x\n+sync:.megaignore"], expected: .included),

      // CloudToLocalFilterFixture.DoesntUploadIgnoredNodes.
      Case(
        "CloudToLocalFilterFixture.DoesntUploadIgnoredNodes", "da", kind: .folder,
        files: ["": "-:da\n-:f*\nexclude-smaller:2\n\n+sync:.megaignore"],
        expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.DoesntUploadIgnoredNodes", "da/f.txt",
        files: ["": "-:da\n-:f*\nexclude-smaller:2\n\n+sync:.megaignore"],
        expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.DoesntUploadIgnoredNodes", "db/f.txt",
        files: ["": "-:da\n-:f*\nexclude-smaller:2\n\n+sync:.megaignore"],
        expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.DoesntUploadIgnoredNodes", "db/g.txt",
        files: ["": "-:da\n-:f*\nexclude-smaller:2\n\n+sync:.megaignore"],
        expected: .included),
      Case(
        "CloudToLocalFilterFixture.DoesntUploadIgnoredNodes", "f.txt",
        files: ["": "-:da\n-:f*\nexclude-smaller:2\n\n+sync:.megaignore"],
        expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.DoesntUploadIgnoredNodes", "g.txt",
        files: ["": "-:da\n-:f*\nexclude-smaller:2\n\n+sync:.megaignore"],
        expected: .included),
      Case(
        "CloudToLocalFilterFixture.DoesntUploadIgnoredNodes", "h.txt", size: 1,
        files: ["": "-:da\n-:f*\nexclude-smaller:2\n\n+sync:.megaignore"],
        expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.DoesntUploadIgnoredNodes", "db/.megaignore",
        files: ["": "-:da\n-:f*\nexclude-smaller:2\n\n+sync:.megaignore"],
        expected: .included),

      // CloudToLocalFilterFixture.ExcludedIgnoreFile.
      Case(
        "CloudToLocalFilterFixture.ExcludedIgnoreFile", "0/f",
        files: cloudExcludedFiles, expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.ExcludedIgnoreFile", "1", kind: .folder,
        files: cloudExcludedFiles, expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.ExcludedIgnoreFile", "1/.megaignore",
        files: cloudExcludedFiles, expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.ExcludedIgnoreFile", ".megaignore",
        files: cloudExcludedFiles, expected: .included),
      Case(
        "CloudToLocalFilterFixture.ExcludedIgnoreFile", "0/.megaignore",
        files: cloudExcludedFiles, expected: .included),
      // Once the cloud root file is gone, folder 1 downloads.
      Case(
        "CloudToLocalFilterFixture.ExcludedIgnoreFile", "1", kind: .folder,
        files: ["0": "-:f\n+sync:.megaignore", "1": "#"], expected: .included),
      Case(
        "CloudToLocalFilterFixture.ExcludedIgnoreFile", "1/.megaignore",
        files: ["0": "-:f\n+sync:.megaignore", "1": "#"], expected: .included),

      // CloudToLocalFilterFixture.FilterAdded.
      Case(
        "CloudToLocalFilterFixture.FilterAdded", "d/x",
        files: ["": "+sync:.megaignore"], expected: .included),
      Case(
        "CloudToLocalFilterFixture.FilterAdded", "d/x",
        files: ["": "+sync:.megaignore", "d": "-:x\n+sync:.megaignore"],
        expected: .excluded),

      // CloudToLocalFilterFixture.FilterChanged.
      Case(
        "CloudToLocalFilterFixture.FilterChanged", "x",
        files: ["": "-:x\n+sync:.megaignore"], expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.FilterChanged", "y",
        files: ["": "-:x\n+sync:.megaignore"], expected: .included),
      Case(
        "CloudToLocalFilterFixture.FilterChanged", "x",
        files: ["": "-:y\n+sync:.megaignore"], expected: .included),
      Case(
        "CloudToLocalFilterFixture.FilterChanged", "y",
        files: ["": "-:y\n+sync:.megaignore"], expected: .excluded),

      // CloudToLocalFilterFixture.FilterDeferredChange.
      Case(
        "CloudToLocalFilterFixture.FilterDeferredChange", "d", kind: .folder,
        files: ["": "-:d\n+sync:.megaignore", "d": "-:x\n+sync:.megaignore"],
        expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.FilterDeferredChange", "d/x",
        files: ["": "-:d\n+sync:.megaignore", "d": "-:x\n+sync:.megaignore"],
        expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.FilterDeferredChange", "d/x",
        files: ["d": "-:x\n+sync:.megaignore"], expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.FilterDeferredChange", "d/y",
        files: ["d": "-:x\n+sync:.megaignore"], expected: .included),
      Case(
        "CloudToLocalFilterFixture.FilterDeferredChange", "d/x",
        files: ["d": "-:y\n+sync:.megaignore"], expected: .included),
      Case(
        "CloudToLocalFilterFixture.FilterDeferredChange", "d/y",
        files: ["d": "-:y\n+sync:.megaignore"], expected: .excluded),

      // CloudToLocalFilterFixture.FilterMovedAcrossHierarchy.
      Case(
        "CloudToLocalFilterFixture.FilterMovedAcrossHierarchy", "a/fa",
        files: ["a": "-:fa\n+sync:.megaignore", "": "+sync:.megaignore"],
        expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.FilterMovedAcrossHierarchy", "b/fa",
        files: ["a": "-:fa\n+sync:.megaignore", "": "+sync:.megaignore"],
        expected: .included),
      Case(
        "CloudToLocalFilterFixture.FilterMovedAcrossHierarchy", "b/fa",
        files: ["b": "-:fa\n+sync:.megaignore", "": "+sync:.megaignore"],
        expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.FilterMovedAcrossHierarchy", "a/fa",
        files: ["b": "-:fa\n+sync:.megaignore", "": "+sync:.megaignore"],
        expected: .included),

      // CloudToLocalFilterFixture.FilterMovedDownHierarchy.
      Case(
        "CloudToLocalFilterFixture.FilterMovedDownHierarchy", "a/fa",
        files: cloudMovedDownFiles, expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.FilterMovedDownHierarchy", "b/fa",
        files: cloudMovedDownFiles, expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.FilterMovedDownHierarchy", "c/.megaignore",
        files: cloudMovedDownFiles, expected: .included),
      // After the moves, only a/fa stays excluded.
      Case(
        "CloudToLocalFilterFixture.FilterMovedDownHierarchy", "a/fa",
        files: cloudMovedDownFilesAfter, expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.FilterMovedDownHierarchy", "b/fa",
        files: cloudMovedDownFilesAfter, expected: .included),
      Case(
        "CloudToLocalFilterFixture.FilterMovedDownHierarchy", "c/d/.megaignore",
        files: cloudMovedDownFilesAfter, expected: .included),

      // CloudToLocalFilterFixture.FilterMovedIntoExcluded.
      Case(
        "CloudToLocalFilterFixture.FilterMovedIntoExcluded", "d", kind: .folder,
        files: ["": movedIntoExcludedRules], expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.FilterMovedIntoExcluded", "f",
        files: ["": movedIntoExcludedRules], expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.FilterMovedIntoExcluded", "d/g",
        files: ["": movedIntoExcludedRules], expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.FilterMovedIntoExcluded", "d/g",
        files: ["d": movedIntoExcludedRules], expected: .included),

      // CloudToLocalFilterFixture.FilterMovedUpHierarchy.
      Case(
        "CloudToLocalFilterFixture.FilterMovedUpHierarchy", "a/fa",
        files: cloudMovedUpFiles, expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.FilterMovedUpHierarchy", "b/fa",
        files: cloudMovedUpFiles, expected: .included),
      Case(
        "CloudToLocalFilterFixture.FilterMovedUpHierarchy", "c/d/.megaignore",
        files: cloudMovedUpFiles, expected: .included),
      // After the move, the root rule excludes both a/fa and b/fa.
      Case(
        "CloudToLocalFilterFixture.FilterMovedUpHierarchy", "b/fa",
        files: cloudMovedUpFilesAfter, expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.FilterMovedUpHierarchy", "a/fa",
        files: cloudMovedUpFilesAfter, expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.FilterMovedUpHierarchy", "c/.megaignore",
        files: cloudMovedUpFilesAfter, expected: .included),

      // CloudToLocalFilterFixture.FilterRemoved.
      Case(
        "CloudToLocalFilterFixture.FilterRemoved", "fa",
        files: ["": "-:fa\n+sync:.megaignore"], expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.FilterRemoved", "fa", files: [:], expected: .included),

      // CloudToLocalFilterFixture.MoveToIgnoredRubbishesRemote: d/f moves
      // under the folder rule, x/g (1 byte) under the size rule.
      Case(
        "CloudToLocalFilterFixture.MoveToIgnoredRubbishesRemote", "d", kind: .folder,
        files: cloudMoveToIgnoredFiles, expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.MoveToIgnoredRubbishesRemote", "d/f", size: 1,
        files: cloudMoveToIgnoredFiles, expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.MoveToIgnoredRubbishesRemote", "x/g", size: 1,
        files: cloudMoveToIgnoredFiles, expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.MoveToIgnoredRubbishesRemote", "f", size: 1,
        files: cloudMoveToIgnoredFiles, expected: .included),
      Case(
        "CloudToLocalFilterFixture.MoveToIgnoredRubbishesRemote", "x/.megaignore",
        files: cloudMoveToIgnoredFiles, expected: .included),

      // CloudToLocalFilterFixture.OverwriteExcluded.
      Case(
        "CloudToLocalFilterFixture.OverwriteExcluded", "d/f",
        files: ["": "-:f\n+sync:.megaignore", "d": "+:f\n+sync:.megaignore"],
        expected: .included),
      Case(
        "CloudToLocalFilterFixture.OverwriteExcluded", "f",
        files: ["": "-:f\n+sync:.megaignore", "d": "+:f\n+sync:.megaignore"],
        expected: .excluded),
      Case(
        "CloudToLocalFilterFixture.OverwriteExcluded", "d/f",
        files: ["": "-:f\n+sync:.megaignore"], expected: .excluded),

      // CloudToLocalFilterFixture.RenameToIgnoredRubbishesRemote.
      Case(
        "CloudToLocalFilterFixture.RenameToIgnoredRubbishesRemote", "x",
        files: ["": "-:y\n+sync:.megaignore"], expected: .included),
      Case(
        "CloudToLocalFilterFixture.RenameToIgnoredRubbishesRemote", "y",
        files: ["": "-:y\n+sync:.megaignore"], expected: .excluded),
    ]
  }
}
