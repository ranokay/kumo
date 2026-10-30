# MEGA ignore rules (.megaignore)

Checked on 2026-10-15 against three primary sources:

- `meganz/sdk` at commit `7e4519cc1d8c42312444482766b761c899894e6f` (2026-10-12, 182 commits after the v10.21.0 tag Kumo pins), cited as `sdk:<path>:<lines>`.
- `meganz/MEGAsync` at commit `22e72f5ac548d5024b13eef773fb31dceab99332` (2026-09-21), cited as `megasync:<path>:<lines>`. Paths are relative to `src/MEGASync/`.
- MEGA's help centre pages [What is .megaignore and how do I use it?](https://help.mega.io/desktop-app/desktop-setup/megaignore) and [How do I set up exclusion rules for my syncs and backups?](https://help.mega.io/desktop-app/desktop-setup/exclusion-rules), both "Updated on 19 December 2025". They are cited as "help, megaignore" and "help, exclusion rules".

Claims marked "inference" were reasoned from the code rather than read in it or observed. Nothing was built or run.

## Short answer

A `.megaignore` file is a list of line rules. A name rule has the form `<class><target><type><strategy>:<pattern>`, for example `-f:*.tmp` or `+fpg:video/family/*.avi`. A size rule has the form `exclude-smaller:4k` or `exclude-larger:8M`. Rules in a folder's file apply to that folder and everything below it. Within one file the last matching rule wins, and the nearest folder whose file has a matching rule decides. MEGAsync's "Manage exclusions" settings dialog edits the same `.megaignore` file in the sync root. There is no separate settings-level list any more. By default the file is local only and hidden. It uploads only if it contains `+sync:.megaignore`.

The parser and single-file matcher are the `FilterChain` class in `sdk:src/syncfilter.cpp`. `MegaApi` and the Objective-C bindings expose none of it. The class does compile into the Swift package, which builds without the sync engine, so an Objective-C++ shim could call it directly (unverified). The folder-by-folder evaluation lives in the sync engine's `LocalNode`, which the Swift package does not compile, so Kumo has to write that part itself either way.

## File format

- The loader reads UTF-8 and skips a leading BOM (`sdk:src/utils.cpp:3247-3254`). It splits lines on `\r` or `\n` and drops lines made only of whitespace (`sdk:src/utils.cpp:3256-3283`).
- Each line is converted to Unicode NFC. A line that cannot be normalised fails the whole file (`sdk:src/syncfilter.cpp:551-559`, `sdk:src/localpath.cpp:575-610`).
- A line whose first character is `#` is a comment (`sdk:src/syncfilter.cpp:561-565`). Leading whitespace is not stripped, so `  # note` or `  -:x` is a syntax error. The help page says the same about `#` (help, megaignore).
- A line starting with `e` is parsed as a size rule (`sdk:src/syncfilter.cpp:568-576`). Every other line is parsed as a name rule (`sdk:src/syncfilter.cpp:577-581`).
- One bad line rejects the whole file, and the previously loaded rules are kept unchanged (`sdk:src/syncfilter.cpp:541-586`). How the sync engine reacts is covered under "Broken files" below.

## Name rules

Format: `<CLASS><TARGET><TYPE><STRATEGY>:<PATTERN>`, parsed by the static `add(const string&, StringFilterPtrVector&, bool&)` in `sdk:src/syncfilter.cpp:1028-1229`. Each field is one character, and every field after the class is optional.

| Field | Character | Meaning | Source |
|---|---|---|---|
| Class (required) | `-` | Exclude | `sdk:src/syncfilter.cpp:1052-1065` |
| | `+` | Include | same |
| Target | `a` or omitted | Files, folders and symlinks | `sdk:src/syncfilter.cpp:1075-1101` |
| | `d` | Folders only | same |
| | `f` | Files only | same |
| | `s` | Symlinks only | same |
| Type | `n` | Name, in this folder and all folders below | `sdk:src/syncfilter.cpp:1104-1126` |
| | `N` | Name, in this folder only (not inherited) | same, `inheritable = false` at 1109 |
| | `p` | Path relative to the folder holding the `.megaignore`, always with `/` separators | same |
| | omitted | `p` if the pattern contains `/`, otherwise `n` | `sdk:src/syncfilter.cpp:1165-1169` |
| Strategy | `g` or omitted | Glob, case-insensitive | `sdk:src/syncfilter.cpp:1129-1157` |
| | `G` | Glob, case-sensitive | same |
| | `r` | Regex, case-insensitive | same |
| | `R` | Regex, case-sensitive | same |

- The pattern starts after the `:`. Trailing whitespace is trimmed, and an empty pattern is a syntax error (`sdk:src/syncfilter.cpp:1159-1178`).
  Correction: that last claim does not follow from the cited code. The trim loop stops at the pattern start (`while (n > m && ...)`, `sdk:src/syncfilter.cpp:1171-1175`), so the `m > n` check at `:1177` never fires. At the pin (v10.21.0, `d1c0cb7`) the lines are the same, and `-:` parses as a glob with an empty pattern. That glob matches only an empty name, so it matches no item. Kumo's port follows the pin (`Logic/Sources/KumoLogic/Ignore/IgnoreFile.swift`).
- **Glob.** `GlobMatcher` calls `wildcardMatch` (`sdk:src/syncfilter.cpp:793-807`), which knows only `*` and `?` (`sdk:src/utils.cpp:3293-3336`). There are no `[...]` classes and no escape character. `*` also matches `/`, so `-p:d*/d*` matches `dJ/d` and deeper paths (the `PathFilter` test at `sdk:tests/integration/Sync_test.cpp:13553-13607` relies on this). A case-insensitive glob upper-cases both sides byte by byte with `std::toupper` (`sdk:src/syncfilter.cpp:1273-1281`). In the default C locale that folds ASCII letters only (inference).
- **Regex.** `std::regex` with `extended | optimize` flags, plus `icase` for `r` (`sdk:src/syncfilter.cpp:1250-1264`). That is POSIX extended syntax, and `std::regex_match` requires the whole name or path to match (`sdk:src/syncfilter.cpp:826-829`). A malformed regex is a syntax error (`sdk:src/syncfilter.cpp:1199-1202`). The help page also names POSIX ERE (help, megaignore).
- **Matched strings.** A name rule matches the item's own name. A path rule matches the item's path relative to the folder that holds the `.megaignore` file (`sdk:src/syncfilter.cpp:756-783`, `sdk:src/node.cpp:3811-3830`). Local names are converted to cloud form first, which normalises them to NFC and undoes the SDK's `%xx` escapes for characters the filesystem forbids (`sdk:src/localpath.cpp:1374-1379`).
- **Sync flag.** `+sync:.megaignore` and `-sync:.megaignore` are a separate directive that switches uploading of the file itself on or off (`sdk:src/syncfilter.cpp:1067-1072`). The match is exact before trimming, so a trailing space makes the line parse as a symlink-target rule, which fails with a syntax error (inference from the order of `sdk:src/syncfilter.cpp:1067-1178`).

Help-centre examples (help, megaignore): `-f:*.txt` with `+fg:work*.txt`, `-N:*.avi`, `-fp:video/*.avi`, `+fpg:video/family/*.avi`, `-nr:.*foo.*`, `-d:private`, and `-:*`.

## Size rules

Parsed by the static `add(const string&, SizeFilterPtr&)` in `sdk:src/syncfilter.cpp:889-1026`.

- The directive is `exclude-smaller:<n>[unit]`, which sets the lower bound, or `exclude-larger:<n>[unit]`, which sets the upper bound (`sdk:src/syncfilter.cpp:892-916, 1006-1014`). Whitespace may follow the colon (`919-922`). The number must be unsigned decimal (`924-940`).
- The unit is an optional single letter, `k`, `m`, `g` or `t` in either case. Units are binary: 2^10, 2^20, 2^30 and 2^40 (`sdk:src/syncfilter.cpp:942-998`). No space may come between the number and the unit, and a trailing space after a bare number is a syntax error (inference from `943-972`). A value that overflows 64 bits is an error (`987-994`).
- Bounds are inclusive on the kept side. `exclude-smaller:16` keeps a 16-byte file, and `exclude-larger:16` keeps a 16-byte file (`sdk:src/syncfilter.cpp:704-706`; test at `sdk:tests/integration/Sync_test.cpp:15368-15373`).
- If both bounds are set and the lower bound is above the upper bound, the rule excludes the range between them, inclusive (`sdk:src/syncfilter.cpp:697-702, 1020-1023`). For example, `exclude-smaller:16` with `exclude-larger:8` excludes sizes 8 to 16 (`sdk:tests/integration/Sync_test.cpp:15374-15382`). Equal bounds are an error (`sdk:src/syncfilter.cpp:1017-1018`) and stall the sync (`sdk:tests/integration/Sync_test.cpp:13796-13848`).
- Size rules apply only to files (`sdk:src/node.cpp:3997-4007`). A file of unknown size counts as included (`sdk:src/node.cpp:3841-3843`).
- Size rules affect only items that are not yet synced. Once a node is synced, its exclusion state is recomputed with size `-1`, so later edits that change its size keep syncing (`sdk:src/node.cpp:4042-4051`; test at `sdk:tests/integration/Sync_test.cpp:15428-15443`). The help page says the same (help, megaignore). Moving a synced file into a folder whose size rule excludes it does exclude it, and the other side's copy goes to the debris folder (`sdk:tests/integration/Sync_test.cpp:16697-16787`).

### Where the help centre and the code disagree

- The help page lists units `K`, `M` and `G`. The code also accepts `T`.
- The help page says a lower bound greater than or equal to the upper bound is invalid. The code rejects only equal bounds, and a lower bound above the upper bound gives the in-range exclusion described above. The SDK's tests rely on that.

## How rules are evaluated

The matcher is `LocalNode::exclusionState` (`sdk:src/node.cpp:3929-4011`) with `LocalNode::calcExcluded` (`sdk:src/node.cpp:3803-3864`), both inside the sync engine's `#ifdef ENABLE_SYNC` block (`sdk:src/node.cpp:2028-4073`). `ExclusionState` has four values: excluded, included, unknown, and unmatched (`sdk:include/mega/types.h:1318-1328`).

1. If the parent folder is excluded or its state is unknown, the child gets the same state (`sdk:src/node.cpp:3939-3940`). A folder exclusion therefore removes its whole subtree, and no `+` rule can bring back a child. The `NameFilter` test excludes `d.n/f.ni` despite `+:*.ni` (`sdk:tests/integration/Sync_test.cpp:13452-13517`).
2. If the folder's `.megaignore` failed to load, or a load is pending, the child's state is unknown (`sdk:src/node.cpp:3961-3970`).
3. Each intermediate folder in a multi-component path is checked as a folder first (`sdk:src/node.cpp:3979-3995`).
4. For a file, size rules come before name rules (`sdk:src/node.cpp:4004-4006`). The walk goes from the nearest folder upwards, and the first folder that has a size rule decides (`sdk:src/node.cpp:3846-3860`). A size exclusion cannot be undone by a `+` name rule.
5. Name and path rules use the same upward walk. At each folder with a `.megaignore`, `FilterChain::match` scans that file's rules from last to first and returns the first rule whose target and pattern match (`sdk:src/syncfilter.cpp:603-626`). The last matching line in a file therefore wins (`OrderDependentFilter`, `sdk:tests/integration/Sync_test.cpp:13519-13551`). The first folder, walking up, with any matching rule decides, so a subfolder's file can override its parent's. `N` rules count only in the folder that defines them (`sdk:src/node.cpp:3817-3821`). The path string grows by one component at each step up (`sdk:src/node.cpp:3829`). If nothing matches, the item is included (`sdk:src/node.cpp:3832-3833`).
6. Separately from `.megaignore`, the engine never syncs `desktop.ini`, `.DS_Store`, `.Spotlight-V100` or `Icon\r` (`sdk:src/node.cpp:2629-2635, 4031-4035`).

## The .megaignore file itself

- Rules never match a `.megaignore` file. It is excluded only when its parent folder is excluded (`sdk:src/node.cpp:3998-4002`). A `-:.megaignore` rule has no effect (`ExcludedIgnoreFile`, `sdk:tests/integration/Sync_test.cpp:14277-14330`). The help page says the same (help, megaignore).
- Uploading depends on the sync flag in the local copy. With no local copy, a cloud copy counts as included so it can be downloaded. If the local copy fails to parse, the file is treated as excluded. Otherwise `+sync:.megaignore` decides (`sdk:src/node.cpp:3946-3960`). The engine never uploads a local-only ignore file (`sdk:src/sync.cpp:7885-7891, 10119-10129`). The help page states that "By default .megaignore files are not synced" (help, megaignore).
- Rules are always loaded from the local copy (`sdk:src/sync.cpp:8534-8557`, `sdk:src/node.cpp:3794-3801`). If a folder has a `.megaignore` only in the cloud, the engine creates an empty, not-yet-loaded filter chain so that nothing else in that folder syncs until the file is downloaded and loaded (`sdk:src/sync.cpp:8510-8518`). The help page says a cloud copy "will be downloaded before syncing proceeds in that folder and below", and its "Caveats" section warns that moving a `.megaignore` in the cloud can briefly lift its rules (help, megaignore).
- Two cloud `.megaignore` files in one folder are a name clash, and the folder does not sync until one is removed (`sdk:tests/integration/Sync_test.cpp:13860-13979`).

## Broken files

A `.megaignore` that fails to load sets the folder's exclusion state to unknown (`sdk:src/node.cpp:3961-3964`). The engine reports a stall with `SyncWaitReason::FileIssue` and `PathProblem::IgnoreFileMalformed` (`sdk:tests/integration/Sync_test.cpp:13796-13848`; enum value 17 at `sdk:include/megaapi.h:8707`). The engine also skips move detection for any item whose state is unknown (`sdk:src/sync.cpp:9045-9053`). Pausing, disabling or removing that sync clears the stall (`sdk:tests/integration/Sync_test.cpp:13686-13794`). The help page warns that other parts of the sync may also be affected (help, megaignore).

## Remote versus local items

Rules apply the same way in both directions.

- A cloud node is evaluated by its cloud name, type and size (`sdk:src/sync.cpp:7837-7855`). An item that exists only locally, or only in the cloud, gets no sync node unless it is included (`sdk:src/sync.cpp:10331-10353`). When both exist but have no sync node, both sizes are checked, and either side being excluded skips the pair (`sdk:src/sync.cpp:10257-10275`).
- Excluded files are not downloaded (`CloudToLocalFilterFixture.DoesntDownloadIgnoredNodes`, `sdk:tests/integration/Sync_test.cpp:15348-15464`) and not uploaded (`LocalToCloudFilterFixture.DoesntUploadIgnoredNodes`, line 14201).
- When a synced item becomes excluded, the engine drops its sync record (`sdk:src/node.cpp:4053-4059`). Deleting it on one side afterwards does not delete the other copy (`DoesntRubbishIgnoredNodes`, `sdk:tests/integration/Sync_test.cpp:14151-14199`).
- Moving a synced item into an excluded place looks to the engine like a deletion. A local move sends the cloud copy to `SyncDebris` in the Rubbish Bin (`sdk:tests/integration/Sync_test.cpp:15069-15131`). A cloud move sends the local copy to the local debris folder (`sdk:tests/integration/Sync_test.cpp:16697-16787`).

## Defaults

- When a sync is enabled and neither the cloud root nor the local root has a `.megaignore` (`Syncs::hasIgnoreFile`, `sdk:src/sync.cpp:15012-15041`), the SDK writes one into the local root (`sdk:src/sync.cpp:4335-4445`). Its content comes from `.megaignore.default` in the SDK's data folder. If that template does not exist, the SDK writes it first from built-in rules (`Syncs::confirmOrCreateDefaultMegaignore`, `sdk:src/sync.cpp:4123-4160`). MEGAsync reads `.megaignore.default` from its own data folder (`megasync:syncs/control/MegaIgnoreManager.cpp:445-448, 491-500`), and its comments say the SDK writes that file (`megasync:syncs/control/MegaIgnoreManager.cpp:572-576`). So for MEGAsync the SDK's data folder and MEGAsync's data folder are the same (inference).
- The built-in rules are commented "Extracted from MEGASync" (`sdk:src/syncfilter.cpp:246-259`). `DefaultFilterChain::generate` (`sdk:src/syncfilter.cpp:389-435`) writes a UTF-8 BOM and then:

  ```
  -:Thumbs.db
  -:desktop.ini
  -:~*
  -:.*
  -:*~.*
  -:*.crdownload
  -:*.sb-????????-??????
  -:*.tmp
  ```

  The file has no `+sync:.megaignore` line, so it stays local (`sdk:src/sync.cpp:4360-4361`). The engine marks it hidden (`sdk:src/sync.cpp:4434-4444`). `-:.*` excludes every dot-file and dot-folder, `.git` included. `*.sb-????????-??????` matches the temporary files macOS apps create during safe saves (inference).
- `DefaultFilterChain` can also emit size limits and `-p:` path exclusions (`sdk:src/syncfilter.cpp:412-430`). Nothing public sets them any more, because the setters that used to feed `mNewSyncFilterChain` (`sdk:include/mega/sync.h:1796-1797`) are now no-ops (next section).
- If the SDK cannot write the root file, a sync is disabled with `COULD_NOT_CREATE_IGNORE_FILE`, while a backup carries on without one (`sdk:src/sync.cpp:4410-4432`; enum at `sdk:include/megaapi.h:8365`).

## MEGAsync's settings-level exclusions

- Settings > Sync (or Backup), then a sync's menu > Manage exclusions (help, exclusion rules), opens `SyncExclusions` on that sync's local folder (`megasync:gui/syncs/SettingsQuickWidgetBase.cpp:97`, `megasync:gui/SyncExclusions/SyncExclusions.cpp:228-251`). It edits that root `.megaignore` through `MegaIgnoreManager` (`megasync:syncs/control/MegaIgnoreManager.cpp:256-343`). The dialog's name, file-type and size settings are just rules in that file. A file type becomes `-:*.<ext>` (`megasync:syncs/control/MegaIgnoreRules.cpp:175-178, 290-297`). On case-sensitive volumes, MEGAsync writes the `G` strategy so its rules match the way the SDK compares names (`megasync:syncs/control/MegaIgnoreManager.cpp:389-402`).
- "Restore defaults" copies `.megaignore.default` over the root file and re-hides it. If no template exists, it deletes the root file and pauses and resumes the sync so the SDK writes a new one (`megasync:syncs/control/MegaIgnoreManager.cpp:567-632`, `megasync:gui/SyncExclusions/SyncExclusions.cpp:253-276`).
- No app-wide exclusion list remains. The old preference keys `excludedSyncNames` and `excludedSyncPaths` are declared but never read (`megasync:control/Preferences/Preferences.cpp:250-251`). The SDK's `setLegacyExcludedNames`, `setLegacyExcludedPaths`, `setLegacyExclusionLowerSizeLimit`, `setLegacyExclusionUpperSizeLimit` and `exportLegacyExclusionRules` are deprecated (`sdk:include/megaapi.h:19484-19512`) and do nothing (`sdk:src/megaapi_impl.cpp:11200-11223`). The help page still mentions an "Apply Rules" button for rules from older app versions (help, exclusion rules). I found no code for it in current MEGAsync (inference from absence).
- MEGAsync's dialog has its own Qt parser (`megasync:syncs/control/MegaIgnoreManager.cpp:49-149, 206-237`; regexes at `megasync:syncs/control/MegaIgnoreRules.cpp:9-16`). It accepts only `k`, `m` and `g` units. Its left-hand-side regex `^#*[+-][]adfsNnpGgRr]*$` does not match `+sync`, so it classes that line as invalid. On save it comments out invalid rules (`megasync:syncs/control/MegaIgnoreManager.cpp:264-267`), so editing exclusions in MEGAsync would probably turn `+sync:.megaignore` into `#+sync:.megaignore` (inference, not run).

## Where the SDK code lives

| What | Where | Compiled in the Swift package? |
|---|---|---|
| `FilterChain` (load a file, match one file's rules), `DefaultFilterChain` (write defaults), `IgnoreFileName` | `sdk:include/mega/syncfilter.h:46-206`, `sdk:src/syncfilter.cpp` | Yes. Neither file has an `ENABLE_SYNC` guard. |
| Rule parsers (file-static `add` functions) | `sdk:src/syncfilter.cpp:889-1229` | Yes, but they are reachable only through `FilterChain::load` |
| `readLines`, `wildcardMatch` | `sdk:src/utils.cpp:3242-3336` | Yes |
| Folder walk (`LocalNode::exclusionState`, `calcExcluded`, `loadFilters`) | `sdk:src/node.cpp:3794-4011` | No, inside `#ifdef ENABLE_SYNC` |
| Per-folder loading and reloading, default file creation, ignore-file sync rules | `sdk:src/sync.cpp` (lines cited above) | No, the whole file is inside `#ifdef ENABLE_SYNC` (from line 29) |

The Swift package defines `ENABLE_CHAT`, `HAVE_LIBUV`, `MEGA_USE_WSUPLOAD` and `USE_POLL`, but not `ENABLE_SYNC` (`sdk:Package.swift:46-59`). It also excludes `src/common/client_adapter_with_sync.cpp` (`sdk:Package.swift:37`). CMake turns `ENABLE_SYNC` on for macOS but off for iOS (`sdk:cmake/modules/sdklib_options.cmake:1-17`). So the Swift package that Kumo's ADR picks has no sync engine at all. All of `MegaApi`'s sync API, the legacy exclusion stubs included, sits inside `#ifdef ENABLE_SYNC` (`sdk:include/megaapi.h:19167-19875`). The Objective-C bindings do not mention ignore rules or exclusions; a search of `bindings/ios` for "megaignore", "exclusion" and "ExcludedNames" found only an unrelated "file-version exclusion" comment in `MEGASdk.h`.

## Can Kumo reuse the SDK's parser?

**Not through the public API.** Neither `MegaApi` nor `MEGASdk` has a call that parses or evaluates rules.

**Possibly through the internal C++ class, from an Objective-C++ shim.** The steps below were read from the code, not built:

1. Create a `mega::MacFileSystemAccess`. Its constructor only sets fields (`sdk:src/osx/fs.cpp:268-273`, `sdk:src/posix/fs.cpp:970-976`).
2. Call `FilterChain::load(fsAccess, LocalPath)` on a `.megaignore` file on disk (`sdk:src/syncfilter.cpp:491-527`). The parsers are file-static, so there is no load-from-string entry point. Kumo would write downloaded rule text to a file in its container first.
3. Set `mLoadSucceeded` to the result yourself, as `LocalNode::loadFilters` does (`sdk:src/node.cpp:3794-3801`). Otherwise `match` returns unknown (`sdk:src/syncfilter.cpp:607, 632`).
4. Call `match(RemotePathPair{name, relativePath}, FILENODE or FOLDERNODE, onlyInheritable)` and `match(size)` (`sdk:include/mega/syncfilter.h:161-167`; `RemotePath` is built from a `std::string`, `sdk:include/mega/filesystem.h:155-222`).
5. Re-implement the walk up the folders from `sdk:src/node.cpp:3803-3864` and `3929-4011`, about 150 lines of C++. That logic is not in the Swift package.

Risks: `FilterChain` is an internal class outside MEGA's documented API, so it can change without notice. Whether the Swift package exports `include/mega/syncfilter.h` to a dependent target (SwiftPM's default public header path would be `include/`) and links these symbols is unverified (inference).

**Re-implementing in Swift** means porting about 600 lines of C++. That covers the line reader, the two rule parsers (`sdk:src/syncfilter.cpp:889-1229`), the matchers and `wildcardMatch`, and the folder walk. My estimate is a few hundred lines of Swift plus tests (inference). The behaviours to copy exactly are:

- Last matching rule wins within a file, and the nearest folder with a match wins.
- `N` rules are not inherited, and path rules match relative to the folder holding the file.
- A folder exclusion is final for its subtree.
- Size rules run first, apply to files only, and apply only before the first sync.
- Any bad line rejects the whole file, and the folder's state becomes unknown.
- Glob `*` crosses `/`. There are no character classes. Case-insensitive globs fold ASCII only.
- Regexes use POSIX extended syntax and must match the whole string.
- Lines and names are compared in NFC.
- `.megaignore` files themselves are exempt from rules, and `+sync:.megaignore` and `-sync:.megaignore` are a separate directive.

For regexes, a small C++ file using `std::regex(extended | icase)` and `regex_match` would match the SDK on macOS, because both use libc++ (inference). Darwin's `regcomp` with `REG_EXTENDED` is the other POSIX option. `NSRegularExpression` uses ICU syntax, which differs from POSIX ERE, for example in how backslashes inside brackets behave.

## Open questions

- Does a target that depends on the `MEGASdkCpp` product see `mega/syncfilter.h` and link `FilterChain`? A short spike would settle reuse versus re-implementation.
- MEGA's web and mobile apps were not checked. If they ignore `.megaignore`, files matching Kumo's rules can still arrive in the cloud from other clients. #22 needs to decide what Kumo shows for those.
- The sync engine treats `+sync:.megaignore` as "share the rules between devices". Kumo is a File Provider, not a mirrored folder, so #22 should decide whether a cloud `.megaignore` counts as rules for Kumo and whether Kumo uploads a local one.
- The help page calls a lower bound above the upper bound invalid, but the code treats it as an in-range exclusion. It is unclear which behaviour MEGA intends to keep.
- Case-insensitive APFS volumes compare names differently from the SDK's ASCII-only glob folding. Whether that matters for non-ASCII names was not tested.
