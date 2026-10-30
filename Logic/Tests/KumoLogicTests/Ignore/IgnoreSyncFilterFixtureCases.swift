extension IgnoreSyncTests {
  static var filterFixtureCases: [Case] {
    [
      // FilterFixture.AlreadySyncedFilterIsLoaded: `-:f`, `-:g`.
      Case(
        "FilterFixture.AlreadySyncedFilterIsLoaded", "f",
        files: ["": "-:f\n-:g\n+sync:.megaignore"], expected: .excluded),
      Case(
        "FilterFixture.AlreadySyncedFilterIsLoaded", "g",
        files: ["": "-:f\n-:g\n+sync:.megaignore"], expected: .excluded),
      Case(
        "FilterFixture.AlreadySyncedFilterIsLoaded", "h",
        files: ["": "-:f\n-:g\n+sync:.megaignore"], expected: .included),
      Case(
        "FilterFixture.AlreadySyncedFilterIsLoaded", ".megaignore",
        files: ["": "-:f\n-:g\n+sync:.megaignore"], expected: .included),

      // FilterFixture.CaseSensitiveFilter: `-G:f` and `-:g`.
      Case(
        "FilterFixture.CaseSensitiveFilter", "a/f",
        files: ["": "-G:f\n-:g\n+sync:.megaignore"], expected: .excluded),
      Case(
        "FilterFixture.CaseSensitiveFilter", "a/g",
        files: ["": "-G:f\n-:g\n+sync:.megaignore"], expected: .excluded),
      Case(
        "FilterFixture.CaseSensitiveFilter", "b/F",
        files: ["": "-G:f\n-:g\n+sync:.megaignore"], expected: .included),
      Case(
        "FilterFixture.CaseSensitiveFilter", "b/G",
        files: ["": "-G:f\n-:g\n+sync:.megaignore"], expected: .excluded),
      Case(
        "FilterFixture.CaseSensitiveFilter", "a", kind: .folder,
        files: ["": "-G:f\n-:g\n+sync:.megaignore"], expected: .included),
      Case(
        "FilterFixture.CaseSensitiveFilter", "b", kind: .folder,
        files: ["": "-G:f\n-:g\n+sync:.megaignore"], expected: .included),

      // FilterFixture.FilterChangeWhileDownloading and
      // FilterFixture.FilterChangeWhileUploading write `-:f` mid-transfer.
      Case(
        sources: [
          "FilterFixture.FilterChangeWhileDownloading",
          "FilterFixture.FilterChangeWhileUploading",
        ], "f",
        files: ["": "-:f\n+sync:.megaignore"], expected: .excluded),

      // FilterFixture.NameFilter.
      Case(
        "FilterFixture.NameFilter", "d/df.n", files: ["": nameFilterRules],
        expected: .excluded),
      Case(
        "FilterFixture.NameFilter", "d/df.ni", files: ["": nameFilterRules],
        expected: .included),
      Case(
        "FilterFixture.NameFilter", "d/df.nN", files: ["": nameFilterRules],
        expected: .excluded),
      Case(
        "FilterFixture.NameFilter", "d/df.X", files: ["": nameFilterRules],
        expected: .included),
      Case(
        "FilterFixture.NameFilter", "f.n", files: ["": nameFilterRules], expected: .excluded),
      Case(
        "FilterFixture.NameFilter", "f.ni", files: ["": nameFilterRules], expected: .included),
      // The test's comment calls f.nN excluded, but its remote model keeps it:
      // `+N:*.nN` is the last line that matches, and at the root the N rule
      // applies.
      Case(
        "FilterFixture.NameFilter", "f.nN", files: ["": nameFilterRules], expected: .included),
      Case(
        "FilterFixture.NameFilter", "f.X", files: ["": nameFilterRules], expected: .excluded),
      Case(
        "FilterFixture.NameFilter", "f.Xi", files: ["": nameFilterRules], expected: .included),
      Case(
        "FilterFixture.NameFilter", "d.n", kind: .folder, files: ["": nameFilterRules],
        expected: .excluded),
      Case(
        "FilterFixture.NameFilter", "d.n/f.ni", files: ["": nameFilterRules],
        expected: .excluded),

      // FilterFixture.OrderDependentFilter.
      Case(
        "FilterFixture.OrderDependentFilter", "a",
        files: ["": "-:a*\n+:ab*\n-:abc*\n+:abcd*\n+sync:.megaignore"], expected: .excluded),
      Case(
        "FilterFixture.OrderDependentFilter", "ab",
        files: ["": "-:a*\n+:ab*\n-:abc*\n+:abcd*\n+sync:.megaignore"], expected: .included),
      Case(
        "FilterFixture.OrderDependentFilter", "abc",
        files: ["": "-:a*\n+:ab*\n-:abc*\n+:abcd*\n+sync:.megaignore"], expected: .excluded),
      Case(
        "FilterFixture.OrderDependentFilter", "abcd",
        files: ["": "-:a*\n+:ab*\n-:abc*\n+:abcd*\n+sync:.megaignore"], expected: .included),

      // FilterFixture.PathFilter.
      Case(
        "FilterFixture.PathFilter", "d/d", kind: .folder, files: ["": pathFilterRules],
        expected: .excluded),
      Case(
        "FilterFixture.PathFilter", "d/d/f", files: ["": pathFilterRules], expected: .excluded),
      Case(
        "FilterFixture.PathFilter", "d/f", files: ["": pathFilterRules], expected: .included),
      Case(
        "FilterFixture.PathFilter", "di/di", kind: .folder, files: ["": pathFilterRules],
        expected: .included),
      Case(
        "FilterFixture.PathFilter", "di/di/f", files: ["": pathFilterRules], expected: .included),
      Case(
        "FilterFixture.PathFilter", "di/f", files: ["": pathFilterRules], expected: .included),
      Case(
        "FilterFixture.PathFilter", "dL/d", kind: .folder, files: ["": pathFilterRules],
        expected: .excluded),
      Case(
        "FilterFixture.PathFilter", "dL/f", files: ["": pathFilterRules], expected: .included),
      Case(
        "FilterFixture.PathFilter", "dJ/d", kind: .folder, files: ["": pathFilterRules],
        expected: .included),
      Case(
        "FilterFixture.PathFilter", "dJ/f", files: ["": pathFilterRules], expected: .included),

      // FilterFixture.TargetSpecificFilter.
      Case(
        "FilterFixture.TargetSpecificFilter", "da", kind: .folder,
        files: ["": targetSpecificRules], expected: .excluded),
      Case(
        "FilterFixture.TargetSpecificFilter", "db", kind: .folder,
        files: ["": targetSpecificRules], expected: .included),
      Case(
        "FilterFixture.TargetSpecificFilter", "dc", kind: .folder,
        files: ["": targetSpecificRules], expected: .excluded),
      Case(
        "FilterFixture.TargetSpecificFilter", "dxa", kind: .folder,
        files: ["": targetSpecificRules], expected: .included),
      Case(
        "FilterFixture.TargetSpecificFilter", "dxc", kind: .folder,
        files: ["": targetSpecificRules], expected: .included),
      Case(
        "FilterFixture.TargetSpecificFilter", "da/fa", files: ["": targetSpecificRules],
        expected: .excluded),
      Case(
        "FilterFixture.TargetSpecificFilter", "fa", files: ["": targetSpecificRules],
        expected: .included),
      Case(
        "FilterFixture.TargetSpecificFilter", "fb", files: ["": targetSpecificRules],
        expected: .excluded),
      Case(
        "FilterFixture.TargetSpecificFilter", "fc", files: ["": targetSpecificRules],
        expected: .excluded),
      Case(
        "FilterFixture.TargetSpecificFilter", "fxb", files: ["": targetSpecificRules],
        expected: .included),
      Case(
        "FilterFixture.TargetSpecificFilter", "fxc", files: ["": targetSpecificRules],
        expected: .included),
      Case(
        "FilterFixture.TargetSpecificFilter", "db/fb", files: ["": targetSpecificRules],
        expected: .excluded),
      Case(
        "FilterFixture.TargetSpecificFilter", "db/fc", files: ["": targetSpecificRules],
        expected: .excluded),
      Case(
        "FilterFixture.TargetSpecificFilter", "dxa/fb", files: ["": targetSpecificRules],
        expected: .excluded),
      Case(
        "FilterFixture.TargetSpecificFilter", "dxa/fc", files: ["": targetSpecificRules],
        expected: .excluded),
      Case(
        "FilterFixture.TargetSpecificFilter", "dxa/fxb", files: ["": targetSpecificRules],
        expected: .included),
      Case(
        "FilterFixture.TargetSpecificFilter", "dxa/fxc", files: ["": targetSpecificRules],
        expected: .included),
      Case(
        "FilterFixture.TargetSpecificFilter", "dxc/fb", files: ["": targetSpecificRules],
        expected: .excluded),
      Case(
        "FilterFixture.TargetSpecificFilter", "dxc/fc", files: ["": targetSpecificRules],
        expected: .excluded),
      Case(
        "FilterFixture.TargetSpecificFilter", "dxc/fxb", files: ["": targetSpecificRules],
        expected: .included),
      Case(
        "FilterFixture.TargetSpecificFilter", "dxc/fxc", files: ["": targetSpecificRules],
        expected: .included),
    ]
  }
}
