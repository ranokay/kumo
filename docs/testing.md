# Testing Kumo

How agents test Kumo, and the scenarios build tickets cite by ID. The layers, gates and first scenarios come from [How do agents test Kumo without File Provider Testing Mode?](https://github.com/ranokay/kumo/issues/20), recorded in ADR-0007. Later ADRs named more scenarios, and each row cites its source. The seams were agreed in the [Kumo v1 build spec](https://github.com/ranokay/kumo/issues/50).

A build ticket adds the scenarios it needs to its area's table, with the next free ID, and cites the IDs it covers. An ID is never reused, and a dropped scenario keeps its row marked as dropped.

## Layers

File Provider Testing Mode needs a paid Apple Developer membership, so the system schedules every call and a test can only wait for it (ADR-0007). Kumo therefore tests most of its behaviour below File Provider. A scenario goes in the lowest layer that can show it.

| Layer | Runs | Against | Covers |
|---|---|---|---|
| Logic | `swift test` on Kumo's logic package, with no SDK and no File Provider | the in-memory fake MEGA | the item store, the change journal, identifier re-keying, conflict, access-level and ignore rules, each item's decorations and `userInfo`, and what the panel and Transfers window show |
| SDK | Kumo's SDK adapter, with no File Provider | the two test accounts | that MEGA does what the fake does. The same scenario suite runs against both. |
| Extension | the extension class in a test process, with a fake app on the socket and no fileproviderd | temporary item stores | what the extension reads from the item store and sends over the socket. |
| Live | Kumo Dev installed, with the real fileproviderd | the test accounts' Drives | what only fileproviderd decides |
| Finder visual | cua-driver reading Finder's accessibility tree | Kumo Dev's Drives | badge labels and the alerts before an item leaves a Shared folder |
| Manual | the user | | what an agent can't do |

Tests use Swift Testing.

## Seams

Tests enter Kumo at four seams. Each is an interface Kumo has anyway, so no test needs a hook of its own.

1. **Kumo's MEGA protocol.** A Swift protocol for everything the app asks of MEGA: node reads, change batches, transfers, streamed reads, moves and copies, version chains, access levels, links, images, account state and the Session. It speaks in plain values. The SDK adapter implements it over Kumo's Objective-C++ layer (ADR-0019), and the fake MEGA implements it in memory. One contract suite runs against both, so the fake can't drift from MEGA.
2. **The Account engine.** The app's per-Account core, the highest seam. Logic tests send it the same request messages the extension sends over the socket, without the transport, plus the app's own events: sign-in and Sign Out, wake, network changes, Pause and Resume, settings changes and Drive changes. They read the results through the item store reader the extension uses and through the app's status snapshot: banners, the menu bar image, Account chips, Transfers rows and Notifications entries. Under the engine sit the fake MEGA, a File Provider manager that records every signal, download request and domain change, a clock, and a fake Mac that reports the network, wake and free disk space.
3. **The extension class.** Extension tests create it in a test process against temporary item stores, a fake app on the socket and no fileproviderd. They cover what it lists and looks up from the store, what it refuses on its own from app-group state, and what it forwards. The class does run there: `mise run extension-tests` instantiates `KumoFileProviderExtension` under `xctest`, lists a folder and looks up an item from a temporary store (BROWSE-4, 2026-10-29), and the suite is part of the `mise run gate-full` merge gate.
4. **Kumo Dev's debug socket.** Live tests drive Kumo Dev through its test commands and assert on state.

## The fake MEGA

- It gives a new handle for each version and each move across a share boundary (ADR-0003), can turn versioning off, and can act as a second writer (ADR-0007).
- It holds Shared folders at each Access level, links, MEGA's images, storage states, the Download limit, and Locked, Suspended and business states, so each refusal in ADR-0014 can be tested in the logic layer.
- A fake MEGA server under the SDK was rejected because MEGA's protocol is encrypted and undocumented. Stubbing the SDK's classes was rejected because they come only from a running SDK client (ADR-0007).

## Kumo Dev

- Kumo Dev is the build under test. It has its own bundle ID, app group, socket, item stores, keychain service name and Drives, and signs in only to the two test accounts in the login keychain (`kumo-test-mega`, `kumo-test-mega-2`). A test build never replaces the user's Kumo or sees their Account (ADR-0007, ADR-0010).
- The user turns Kumo Dev on once, with the Enable button in its first Drive's Finder window. From then on every Drive it adds arrives enabled, even after a reinstall, so live tests add and remove Kumo Dev Drives, and sign-in and Remove Account run live. A test deletes any folder a removal preserves in `~/Library/CloudStorage/` (ADR-0007, `docs/research/drive-labels.md`).
- Debug builds answer test commands on a second socket in the app group: wait until the Drive is stable, read an item's row, go offline, force an SDK reload or a catch-up, stop at a named point such as just before an upload commits, sign an Account in again, and save a Diagnostics export with names included. Release builds leave them out. Waiting uses `waitForStabilization`, then Kumo's own queue (ADR-0007, ADR-0011). For signing in again, the unsandboxed test runner reads the password from the login keychain.
- The socket is `<app group>/kd.sock`, beside `kumo.sock`, and its typed protocol lives in `KumoLogic`. Its commands are `signIn`, `driveStates`, `waitUntilStable`, `readRow`, `evictItem` and `evictIdentifier` (Finder's Remove Download for the download scenarios, by path or by item identifier), `forceCatchUp`, `forceReload`, the FEED named stop point's `holdWorkingSetSignal` and `releaseWorkingSetSignal`, which hold and release one Drive's working-set signal, `armStopPoint`, `waitForStopPoint` and `releaseStopPoint` for the named stop points (`upload-commit`: the staged transfer has finished and the server-side copy that commits the edit has not started, so CONF-2 can change MEGA between them), `readLocalName` (the name `getUserVisibleURL` reports for an item, which UPLOAD-7 compares with the file on disk), `placeItem` (a coordinated write into the Drive's Finder folder, which the sandboxed runner cannot make), `changeItem` (a rename or move through the same folder), `armEdit` (the next rename or move of an item answers another name or parent, for UPLOAD-1 and UPLOAD-2), `uploadStates`, `setUploadSpeed`, `setNotificationSwitches` (Settings › General's two notification switches), `deliveredNotifications` (the macOS notifications Kumo has delivered and the system's authorization status), `deleteItemStore` (deletes an Account's item store, rebuilds it from the SDK with new identifiers and a new epoch, and asks the system to re-import the items on disk, for CONF-12), `setOffline` (answers the Account's extension requests retryably while the app keeps its Session, so an edit stays on disk and never reaches MEGA, for CONF-12), `showQuitPrompt`, the GUI checks' `showTransfersWindow` and `showSignInWindow` (whose `step` is `credentials`, `code` or `wrong-code`) and `quit`. `forceCatchUp` runs the same per-Account catch-up a wake or network change runs, timeout included; `forceReload` asks the SDK for the whole tree again and reconciles the store. `setUploadSpeed` caps the SDK's upload speed and, in debug builds only, also pauses and resumes uploads on a duty cycle when a native transfer ignores that cap; `showQuitPrompt` opens the Quit dialog for a live text check; `quit` calls the same `NSApplication.terminate` the dialog's Quit button does, and the app answers the termination only once every engine has committed its SDK transfer cache. Later tickets add the rest. A debug build reads `DebugSwitches.json` in the app group, and each macOS 27 branch keeps `if #available(macOS 27, *), !forceMacOS26` at the branch site so the compiler's availability refinement stays.
- Two-writer scenarios use a test CLI built on Kumo's SDK adapter, signed in as its own session to either test account. MEGAcmd stays for seeding and inspecting by hand. The MEGA web app is for manual checks only.
- Each `if #available(macOS 27, *)` branch gets a debug switch that forces the macOS 26 path, so tests cover both paths on this Mac, which runs macOS 27. System behaviour that differs on macOS 26 stays unobserved.

## Running tests

- `mise run test` runs the logic suite against the fake MEGA, with no SDK and no File Provider.
- `mise run build-release` clean-builds Kumo in Release into `build/DerivedData/KumoRelease`, the build MAN-2 installs. `mise run gate-full` builds Kumo and Kumo Dev in Release too, because Debug never compiles the code that leaves `KUMO_DEBUG` out.
- `mise run test-stress` runs the logic suite 20 times and stops at the first failure, so the timing budgets can be checked under load before CI relies on them.
- `mise run extension-tests` runs the extension class against temporary item stores, in a test process with no fileproviderd.
- `mise run sdk-tests` runs the SDK suite against `kumo-test-mega` and `kumo-test-mega-2`. It reads each password from the login keychain through `/usr/bin/security`, so no GUI prompt appears. Before writing, it deletes run folders older than a day, then creates `/Kumo tests/<run id>/`; it deletes that folder for good (never to the Rubbish Bin) and logs out every session it opens.
- `mise run live-reset` quits Kumo Dev, removes `kumo-debug` and every Account domain in its `Accounts.json`, and relaunches it so resume re-adds each Account's domain with the same identifier and item store. That recovery path is untested until its first real use (see [the stall's issue](https://github.com/ranokay/kumo/issues/131)).
- `mise run live-tests` runs the live suite against Kumo Dev installed at `~/Applications/Kumo Dev/Kumo.app`. Add `-- --release-gate` to run the `large`-tagged scenarios. Add `-- --only OPEN-1,FEED` to run only the named scenarios and areas, which is how the merge gate runs the areas a change touches. It takes the live lock, builds and installs Kumo Dev from its own worktree, asks the running app for every Drive's `userEnabled` over the debug socket before any scenario work, and stops naming each turned-off Drive and its Finder folder. It reads `kumo-test-mega`'s password from the login keychain, sends it to the app's `signIn` command, and never retries a failed test. It saves `/usr/bin/log show --info` for the run window to `build/live/<run id>/kumo-window.log` beside its results.
- `mise run cli -- list kumo-test-mega /Documents` signs in as its own session, lists that folder, and logs out; add `--recursive` to walk below it. `mise run cli -- versions kumo-test-mega "/Kumo tests/<run>/<file>"` lists a file's Version chain, current first, through MEGA's `getVersions`. `mise run cli -- sessions kumo-test-mega` lists the account's sessions, including the CLI's own. `mise run cli -- mkdir|add|version|rename|move|remove ...` are the write commands a second writer uses; `version` uploads a local file as a new Version of the file at the path. Each refuses any path outside `/Kumo tests/`, so the read-only fixtures cannot be changed or deleted. `scripts/run-live-tests.sh` builds this CLI before the live suite, and `KUMO_MEGA_CLI` overrides its path.
- Each SDK or live run works only inside `/Kumo tests/<run id>/` in the test account's Cloud Drive, and deletes that folder for good when done. Each run first deletes run folders older than a day.
- The sample tree and the three sample Shared folders from [Create a test MEGA account for agents](https://github.com/ranokay/kumo/issues/10) are read-only fixtures. A scenario that changes or revokes access makes a fresh Shared folder from the second account, named with the run ID, so its rescue lands in its own `Recovered/<name>`.
- One live run at a time. `mise run live-tests` takes `~/Library/Caches/dev.ranokay.kumo/live.lock` outside `~/Library/CloudStorage/`, then installs Kumo Dev from its own worktree. A second session waits up to 30 minutes, printing the holder's worktree and PID, then fails. A release-gate run waits up to two hours to acquire the lock, then holds it for the command's duration, because UPLOAD-4 measures an upload that runs for over half an hour.
- A live run first asks the app's debug socket for every Kumo Dev Drive's state, and stops and asks the user to click Enable if one is turned off, because `waitForStabilization` never answers for a turned-off Drive (ADR-0015).
- A live run launches Kumo Dev and signs in once, and every test borrows that app. A test that quits Kumo Dev leaves the next one to launch it and sign in again. Each test first waits until the Drive is stable. A healthy Drive answers in a few seconds, so the run's first wait allows 90 seconds and later ones 120. Once a wait goes unanswered, every remaining test fails at once with that reason instead of waiting out its own limit.
- Tests assert on state: the item store through the debug socket, `fileproviderctl evaluate`, the files on disk, and MEGA through the test CLI. They never assert on log lines, with one exception: the STREAM live tests' per-item request-kind check, which the supervisor asked for because the socket log names the command but not the item. Each live run saves `/usr/bin/log show --info` for its window beside its results, outside `~/Library/CloudStorage/`.
- The runner never retries a failed live test. A test that passes on a second try is waiting on the wrong thing, or Kumo has a race. A failed live test saves Kumo Dev's Diagnostics export, with names included, beside its results (ADR-0011).
- An unanswered wait is a failed run, not a retry. On 2026-11-04 one Drive's `waitForStabilization` stayed unanswered across restarts until the Drive was removed and the Account signed in again. [The stall's issue](https://github.com/ranokay/kumo/issues/131) holds what was seen and what to record when it happens again, including whether `mise run live-reset` recovers the Drive.
- Scenarios that move the 602 MB video or another large file carry a `large` tag and run only at the release gate. Conflicts during a long upload use the debug stop point instead.

## Gates

| Gate | When | Runs |
|---|---|---|
| Pre-commit | an hk hook, check-only, on staged files filtered by glob | every linter in `hk.pkl`: `typos`, editorconfig-checker, `shellcheck`, `shfmt`, `clang-format`, `rumdl`, the em-dash check, `ryl`, `tombi`, the JSON check, `jactionlint`, `zizmor`, `pkl` and `gitleaks`, plus `swift format lint --strict`, SwiftLint and `plutil` on macOS |
| Pre-push | an hk hook, when the pushed commits touch Swift sources, the layer's Objective-C++ sources or headers, `Config/`, `project.yml`, `mise.toml` or `scripts/build-mega-sdk.sh` | `mise run pre-push`: it links the cached SDK, incrementally builds every target, the test CLI and the test bundles without cleaning, runs the logic tests, and runs swift-format and SwiftLint |
| Merge | before a build PR merges and its ticket closes | `mise run gate-full`: it clean-builds every target, the CLI and the test bundles, builds Kumo and Kumo Dev in Release as well, runs the logic and extension suites, all seven `swiftlint analyze` passes, swift-format, SwiftLint and Clang's static analyzer; then the whole SDK suite, and the live scenarios for the areas the change touches. A change to decorations or Finder actions adds the Finder visual checks. MEGA being down or out of quota fails the gate, and a skip needs a note on the PR. |
| Release | before a build becomes the user's daily Kumo | everything: the full SDK and live suites with `large`, the Finder visual checks, and the manual checklist |

- A supervisor runs `mise run gate-full` before approving a PR; the SDK and live requirements in the Merge row still apply.
- A new clone runs `mise run setup` once to install the pinned tools and the git hooks.
- `hk.pkl` runs the platform-independent steps and the Swift linters in `pre-commit`. Its `pre-push` hook runs `mise run pre-push` only when a pushed commit touches Swift sources, the layer's Objective-C++ sources or headers, `Config/`, `project.yml`, `mise.toml` or `scripts/build-mega-sdk.sh`. `mise run check` and the Check workflow's Linux job keep running only the platform-independent steps. The Check workflow's `swift` job on `macos-26` runs `mise run check-swift` for pull requests, and a small Linux job skips it when the diff touches no Swift source, Package file, `project.yml`, `Config/`, `mise.toml` or Swift lint config. `mise run mega-sdk` builds the pinned MEGA SDK into the shared cache and links `vendor/megasdk`. Pre-push and `mise run sdk-tests` run it first, and a cached pin links in seconds, because the layer, the CLI and the SDK suite cannot build without it. It is not a gate of its own; `mise run sdk-tests` is the SDK suite's gate at merge.
- The hosted `swift` job runs only the logic suite and the two Swift linters. `mise run check-swift`, which it and pre-push call, runs the suite one test at a time, because parallel runs on the hosted runner timed out tests that wait on the wall clock (#156). The Personal Team certificate, the enabled Drives and the test accounts' keychain items exist only on this Mac, so the SDK, extension, live and Finder checks stay local.
- `mise run fmt` runs every formatter and fixer in `hk.pkl` over the whole tree. No hook writes files, so a failed format check is fixed with it.
- Every Xcode target and the logic package treat warnings as errors (`Config/Base.xcconfig`, `Logic/Package.swift`). A deliberate exception names its warning group at the declaration, as `@diagnose(DeprecatedDeclaration, as: ignored)` does on `FileProviderItem.capabilities` for `allowsEvicting` (ADR-0013). `KumoMegaSDK.mm` ignores warnings inside MEGA's `megaapi.h`, which is MEGA's code.
- `mise run analyze` runs Clang's static analyzer over KumoMega and KumoRegex, the C-family code, and fails on any finding. `mise run gate-full` runs it last.
- Each file type has one formatter, configured at the repo root. clang-format (`.clang-format`, Google style at 100 columns) formats the Objective-C++ and C++. shfmt formats the shell scripts with the settings in `.editorconfig`. rumdl (`.rumdl.toml`) lints and formats the Markdown, ryl (`.ryl.toml`) the YAML, and tombi the TOML; tombi also checks `mise.toml` and `_typos.toml` against their JSON schemas. editorconfig-checker holds every file to `.editorconfig`. The JSON check requires each file to hold exactly one JSON document and leaves layout alone, because Xcode writes its asset catalogs in its own layout.
- swift-format owns Swift layout. SwiftLint runs with its layout rules off (`opening_brace`, `trailing_comma`, `vertical_whitespace`, `line_length` and the like). It starts from its defaults and adds `force_unwrapping`, `implicitly_unwrapped_optional`, `unhandled_throwing_task`, `unowned_variable_capture`, `weak_delegate`, `fatal_error_message` and `async_without_await`. `swiftlint analyze` runs `unused_import` and `unused_declaration` from the `mise run gate-full` build's compiler log. Its size limits are set in `.swiftlint.yml` where a violation is an outlier, not at SwiftLint's defaults: `file_length` 500, `function_body_length` 80, `type_body_length` 320, `function_parameter_count` 7 and `cyclomatic_complexity` 13 with `case` statements left out. Code past a limit carries its own `swiftlint:disable` with the reason beside it.
- The Finder visual checks take over a Finder window on the user's screen, which is why they run only at the merge and release gates. Finder keeps old badges until a window reopens, so each check closes and reopens the window first.
- An SDK bump runs the whole SDK suite and every live scenario (ADR-0009).
- Before a build ticket closes, `mise run scenarios` lists each scenario below that no test cites, with the open tickets that name it. A test cites its ID in its name or doc comment. An ID with neither a test nor an open ticket is a gap, and `mise run scenarios -- --strict` fails on it.

## Scenarios

ADR-0010, ADR-0014 and ADR-0015 name no scenarios of their own beyond ACCOUNT-1, ACCOUNT-2 and the turned-off check under Running tests. The build tickets for Account states and turned-off Drives start the STATE and DRIVE tables.

### FEED: MEGA changes reaching Finder

From [How do MEGA changes reach Finder?](https://github.com/ranokay/kumo/issues/15) and ADR-0004.

| ID | Scenario | Layers |
|---|---|---|
| FEED-1 | A child arrives before a parent folder that changed after it, and the system accepts it | Live |
| FEED-2 | After wake or a network change, catch-up brings in changes made meanwhile | Logic, SDK, Live |
| FEED-3 | A forced SDK reload reaches Finder without an expired anchor | Logic, Live |
| FEED-4 | A file added, renamed, moved and removed with the test CLI reaches Finder within 5 seconds of its row changing in the store | Live |
| FEED-5 | A downloaded file renamed or moved with the test CLI keeps its bytes and content version, without a second download | Live |
| FEED-6 | Each row and tombstone takes its own sequence number; a replay writes nothing; repeated changes collapse; a node outside the Drive leaves tombstones with its descendants | Logic, Extension |
| FEED-7 | The working set pages changes by `suggestedBatchSize` with an exact anchor and `moreComing`; only another epoch or the pruned floor expires an anchor | Logic, Extension |
| FEED-8 | Tombstones prune after 30 days on the injected clock | Logic, Extension |
| FEED-9 | The working-set signal comes 1 second after a change, with at most one in flight per Drive | Logic |
| FEED-10 | A batch delivered during sign-in's fetch is held until the store write; one delivered during resume's fetch lands in the existing store | Logic |
| FEED-11 | A new Version from elsewhere with versioning on keeps the item's identifier and takes the new handle as its content version | Logic, SDK |
| FEED-12 | With versioning off, a file removed and a file of the same name added in the same folder and batch keep the identifier | Logic, SDK |
| FEED-13 | The two halves in separate callbacks, in either order, leave one live item with the original identifier within the 1-second signal; an unpaired old node is tombstoned | Logic |
| FEED-14 | A downloaded file given a new Version with the test CLI keeps its identifier, read through the debug socket | Live |

### CONF: conflicts

From [How does Kumo detect conflicts and create Conflicted copies?](https://github.com/ranokay/kumo/issues/16) and ADR-0005.

| ID | Scenario | Layers |
|---|---|---|
| CONF-1 | Content edited on both sides | Logic, Live |
| CONF-2 | Content edited on MEGA during a long upload, with the debug stop point | Logic, SDK, Live |
| CONF-3 | Matching fingerprints | Logic |
| CONF-4 | A rename on one side and an edit on the other | Logic |
| CONF-5 | Renames and moves on both sides, and a move cycle | Logic |
| CONF-6 | An edit against a move to the Rubbish Bin | Logic |
| CONF-7 | An edit against a permanent deletion, both ways | Logic, Live |
| CONF-8 | `rm` of a folder holding files the Mac never saw | Logic, Live |
| CONF-9 | A conflict inside a package | Logic, Live |
| CONF-10 | A new file whose name MEGA already has | Logic, Live |
| CONF-11 | Two MEGA items whose names differ only in case or Unicode normalization, or are the same: both show in Finder, one under a local name. MEGA keeps both names and handles, and the store rows keep MEGA's names. A save makes a Version of its file, after the CONF-15 rename where the lookup reaches a twin. A Finder rename of the local name reaches the store and MEGA with the same identifier and handle, and the other item stays untouched | Logic, Live |
| CONF-12 | Re-import of a stale file and of an edited one | Logic, Live |
| CONF-13 | A new folder whose name MEGA already has merges under the existing folder's identifier; children land inside it, an exact replay answers the same folder, and a folder meeting a file of the same name, either way, is a collision | Logic, Live |
| CONF-14 | A rename or move onto a name the Mac treats as taken is refused with the collision error, including a save that also carries content; a case-only rename of the item itself and a move to the Trash are not refused | Logic |
| CONF-15 | A save whose name the SDK's upload lookup reaches on another file in its folder (the lookup puts both names in NFC and compares them byte for byte, and folders are skipped) renames its own file on MEGA to a free NFC name first, then uploads the save under it. The other file keeps its name, handle and Versions, a second save is an ordinary Version, a case-only twin is never reached, and with versioning off the twin survives | Logic, SDK, Live (CONF-11's edit check) |

CONF-10 and CONF-13's file checks ask MEGA for the folder's children, not only the
item store, so an item the change feed has not delivered still counts. A node
another item's running upload or unclaimed marker owns is left alone: the call
answers `serverUnreachable` and the system retries once that item has settled.
Kumo's rule folds names the way the volume does, which
[apfs-name-folding](research/apfs-name-folding.md) measured; it is stricter than
MEGA's own byte-exact comparison, so a Mac file that differs from a MEGA item
only in case or normalization is a collision and Finder renames it.

A content edit uploads its clone to the Account's one staging folder under a
reserved name, checks again, and commits by a server-side copy of the staged
node into the cloud version's current folder (ADR-0012, MEGA-21): under the
item's own name the copy becomes its new Version, and under the Conflicted
copy's name it is a new file with no history. The staged node is deleted for
good afterwards, and nothing under the staging folder ever reaches the store.
The cloud version is written with the copy's transaction, and its row waits
for the copy's rename, read through `getUserVisibleURL`, then requests its
download; the store's feed, fetch and reload keep the pending cloud version and
any newer Version out until then, across a restart (UPLOAD-7).

CONF-10, CONF-11 and CONF-13 ran live on 2026-11-06 and 2026-11-07, and
[live-run-findings](research/live-run-findings.md) holds what each run showed.
Three results shape the code:

- The system bounces the **Mac's file** to a free name and retries the create
  under the **original** name, so the retry needs the pending row's `collided`
  mark and the free-name plan (CONF-10).
- MEGA stores a name in NFC, so a normalization pair is an exact-name pair on
  MEGA. Which member a Version of such a pair replaces is not decided by the
  name, and the cause is unknown; the contract asserts only that one member is
  replaced (MEGA-20), and CONF-15's rename keeps a save away from the other.
- A write to a Placeholder waits for its contents, so the live harness reads a
  Placeholder and waits for `isDownloaded` before it writes.

Two things are untested: a rename made in Finder itself for CONF-11, where the
only evidence is the system's `modifyItem` with `.filename` set, and the cause
of one MOVE-2 failure on 2026-11-07 whose log was lost.

CONF-7 and CONF-8 ran live on 2026-11-14, and
[live-run-findings](research/live-run-findings.md) holds the run. CONF-5 and
CONF-6 are Logic only. What the run settled:

- A working-set deletion that meets a local edit arrives as `createItem` with
  `NSFileProviderCreateItemDeletionConflicted`, its template is the deleted
  item's identifier, and its parent is the deleted folder's identifier. Kumo
  re-creates the folder from its tombstone, then uploads the file, so the edit
  lands at its old path. The folder's own `.deletionConflicted` create, which
  follows, is answered with the row already restored; a folder a second writer
  made at that path is used through the row it already has (CONF-7).
- A permanent delete from the Trash whose version moved on answers
  `deletionRejected` built with `fileProviderErrorForRejectedDeletionOfItem:`
  and the row's current item (`NSFileProviderError.h:51-54`, `197`). The system
  then puts the item back on disk as a Placeholder and the Drive answers
  `waitForStabilization`; without the item in the error it stays off disk and
  retries the delete. CONF-7's live test checks both.
- A recursive `rm` of a folder holding a file the Mac never saw only moves the
  folder to the Rubbish Bin; the child keeps its row and its node (CONF-8).

CONF-9 ran live on 2026-11-15. The test seeds a TextEdit `.rtfd` package on MEGA with a document file and an unchanged attachment, holds the Mac's save at
`upload-commit`, lands MEGA's `TXT.rtf` while it is held, and then checks both
packages. What it settled:

- The conflict reaches Kumo as an edit of the file inside the package, and the
  resolution runs at the package: the Mac's package row kept its identifier and
  took the copy's name, every item below it kept its identifier, and the cloud
  package came back under the original name with new identifiers after the
  copy's rename. Both packages opened in TextEdit: the copy showed the Mac's
  text and the cloud version MEGA's.
- A `.rtfd` folder written by hand must hold a real RTF document in `TXT.rtf`
  for TextEdit to open it; plain text there fails before Kumo is involved
  (`docs/research/macos-packages.md`).
- The system materializes a Placeholder's contents before a write to it, so a
  live test reads the package's files first: a slow download must not look like
  a failed save.
- An item's content version is its MEGA handle (`ItemPresentation.present`), and
  the copy puts every row on a node of its own. A file whose bytes did not
  change keeps the version Finder already holds in `items.presented_content_version`,
  so the system never downloads an unchanged attachment again; a later save or
  MEGA Version changes the handle and clears it.

CONF-12 ran live on 2026-11-15. The test downloads three files, gives one a new
Version on MEGA while the working-set signal is held, edits a second while the
Account answers retryably (`setOffline`), then loses the store and comes back
online. What it settled:

- `reimportItems(below: .rootContainer)` drops fileproviderd's database and
  re-imports what it has cached on disk: the Drive root and its children, and
  the children of the folders it knew. The deeper items arrive only when the
  system's background disk import runs, so a live test reads the run folder
  through a coordinated read to force it (`NSFileProviderReplicatedExtension.h:895-916`).
- The rebuilt rows' identifiers were adopted on disk: `fileproviderctl evaluate`
  reported the new identifier for the unchanged file, which stayed downloaded
  with the same content version, and the stale file's bytes and content version
  became the new Version. `shouldFetchContent` alone replaced the stale file, so
  the app requests no download of its own.
- The call the system still held for an identifier from before the rebuild was
  answered `serverUnreachable`, never `noSuchItem`: the app logged "app refused an
  identifier from an earlier store", and the edited file's bytes survived into
  the Conflicted copy.
- An edit that the system still held was written while the Account answered
  retryably; its `modifyItem` failed and the bytes stayed on disk. After the
  rebuild and coming back online, the re-import compared the file's fingerprint
  with the Version chain and made the Conflicted copy, and the cloud version
  came back under the item's name as a Placeholder.
- The rebuild marker covers the window between deleting the store and the system
  accepting the re-import. While it is up every store-backed entry point answers
  `serverUnreachable`, writes included, and a read that fails is retryable rather
  than `noSuchItem`. That call's completion comes when the import is *initiated*,
  not when it ends (`NSFileProviderManager.h`), so the window runs on inside
  fileproviderd's disk import. Every answer therefore checks the store itself: a
  store written over a lost one carries a `rebuilt` mark, and an identifier it
  never minted answers `serverUnreachable` from `item(for:)`, `fetchContents`,
  `fetchThumbnails`, `item(for:)` of a container, `modifyItem`, `deleteItem` and
  the app's own request gate. A store that was never rebuilt still answers
  `noSuchItem`, which CONF-7's retries depend on.
- A rebuild holds the change feed before it reads the tree, so a batch that
  arrives during the snapshot cannot be lost with the store it applied to. A run
  that died between writing the store and the system taking the re-import leaves
  its marker, and resume finishes that re-import rather than leaving the Drive
  answering retryably for good.
- A Trash item gets the same fingerprint decision as any other: a materialized
  file edited in the Trash becomes a Conflicted copy there, and a stale one is
  replaced by the cloud version.
- With versioning off there is no chain a re-import may trust: MEGA keeps the
  Versions a replaced node already held, so a fingerprint that matches one of
  them is still the Mac's own edit. `fingerprintMatch` reads
  `fileVersioning()` and answers a Conflicted copy for every fingerprint that is
  not the current Version; a failed read retries.
- A `.mayAlreadyExist` create whose parent identifier the store never minted is
  matched by its bytes alone: the name must be unique and the file's
  fingerprint must be the row's current or an older Version. A folder, a
  dataless file, an ambiguous name and bytes no Version holds all retry, so a
  file from one folder can never adopt a row in another. A failed fingerprint or
  Version-chain read makes no decision and no copy: it retries, so a network
  error cannot turn an in-sync file into a Conflicted copy.
- One dataless file in the Trash whose MEGA node had been deleted for good kept
  fileproviderd's disk import pending (`fileproviderctl dump` showed
  `create-item … error:'FP -1005'` retried with backoff), so `waitForStabilization`
  did not answer after the run. `mise run live-reset` clears it; the finding is in
  `docs/research/live-run-findings.md`.

### SHARE: Shared folders and Access levels

From [How do Shared with me access levels map to what Finder allows?](https://github.com/ranokay/kumo/issues/18) and ADR-0006.

| ID | Scenario | Layers |
|---|---|---|
| SHARE-1 | Read/write is add-only | Logic, SDK, Live |
| SHARE-2 | The Access level changes while an edit is pending | Logic, SDK, Live |
| SHARE-3 | A revoked Shared folder holds an unsynced edit, which goes to the Recovered folder | Logic, Live |
| SHARE-4 | Moves across a share boundary | Logic, SDK, Live |
| SHARE-5 | Two items in a Shared folder whose names differ only in case or Unicode normalization | Logic, Live |

### DECO: badges and Finder actions

From [Which badges and Finder actions does Kumo show?](https://github.com/ranokay/kumo/issues/19).

| ID | Scenario | Layers |
|---|---|---|
| DECO-1 | Each item's decorations and Finder action rules | Logic, Live (`fileproviderctl evaluate`) |
| DECO-2 | Badge labels in Finder's accessibility tree, and the alerts before an item leaves a Shared folder | Finder visual |

Badge tooltips on hover are MAN-1.

### IGNORE: ignore rules

From ADR-0008 and ADR-0009.

| ID | Scenario | Layers |
|---|---|---|
| IGNORE-1 | Kumo's matcher passes the filter cases in the SDK's `Sync_test.cpp` | Logic |
| IGNORE-2 | A MEGA item arrives at the path of a Mac file a size rule ignores, and Finder's collision rename moves the Mac file aside | Live |

### UPLOAD: when changes from the Mac complete

From ADR-0012, which leaves these to Kumo Dev because the header leaves them open.

| ID | Scenario | Layers |
|---|---|---|
| UPLOAD-1 | A completion returning another name or parent moves the file on disk | Live |
| UPLOAD-2 | The same, when the parent is a folder the system hasn't enumerated yet | Live |
| UPLOAD-3 | What the system does when a file is saved again during its upload | Live |
| UPLOAD-4 | Whether, and when, the system interrupts a slow upload that still reports progress | Live |
| UPLOAD-6 | Whether Finder shows Kumo's own text for each error code, a paused upload's included | Live |
| UPLOAD-7 | A cloud version written right after a renaming completion doesn't collide with the file before Finder renames it | Live |
| UPLOAD-8 | A file and a folder created in the Drive upload; `createItem` completes only after MEGA has the node and the store holds its handle, and the answer's content version is that handle | Logic, Extension, Live |
| UPLOAD-9 | A creation replayed with the same template identifier finds the same pending row and identifier | Logic |
| UPLOAD-10 | The node feed reporting Kumo's own upload, before or after its call completes, writes nothing and requests no download; a new Version does the same with versioning on and off | Logic |
| UPLOAD-11 | A saved edit uploads a new Version, keeps the identifier, and MEGA keeps the earlier Version when versioning is on | Logic, SDK, Live |
| UPLOAD-12 | A new folder uploads; a content-less change MEGA hasn't answered within 10 seconds fails its call with `serverUnreachable` while the request carries on, and the retry completes | Logic |
| UPLOAD-13 | While an upload's call is open, Finder reports it uploading with its progress and refuses Remove Download | Live |
| UPLOAD-14 | An upload with no progress for 30 seconds fails its call with `serverUnreachable` while the SDK carries on; a repeated byte count does not reset the clock, and the retry attaches to the running upload and applies its rename | Logic |
| UPLOAD-15 | An upload finishing with no call stays out of every store read path until a call claims it, across a restart and a feed change or reload; a creation no call claims in 24 hours goes to the Rubbish Bin with a Notifications entry, and a late retry uploads again | Logic |
| UPLOAD-16 | `deleteItem` waits for a running, timed-out or resumed upload, then the Rubbish Bin holds the finished node | Logic |
| UPLOAD-17 | Kumo holds one `PreventUserIdleSystemSleep` assertion while any Account's upload runs and releases it when none does | Logic |
| UPLOAD-18 | Quitting Kumo Dev during a 128 MB upload lets the extension start it again, and the SDK resumes the upload at the bytes it already sent | Logic, Extension, Live |
| UPLOAD-19 | A staged edit's node and the feed's reports of it, its copy and its delete write no row, journal entry or download request; the staging folder and everything below it stay out of the store, enumeration and search; a deleted or renamed staging folder is found again or recreated; cleanup deletes committed, superseded and unrecorded nodes older than 24 hours; a resumed staged upload is claimed by the retry | Logic |

UPLOAD-1 to UPLOAD-5, UPLOAD-17 and UPLOAD-18 ran live between 2026-11-01 and 2026-11-04, and [live-run-findings](research/live-run-findings.md) holds each run. What they settled:

- UPLOAD-1, UPLOAD-2: Finder moves the file on disk to the name or parent a completion returns, including a parent no Finder window had opened.
- UPLOAD-3: a second save blocks until the first save's call ends, then becomes the current Version.
- UPLOAD-4: the system does not interrupt a slow upload that keeps reporting progress. A 256 MB file at 128 KB/s ran for 2724.7 s.
- UPLOAD-5: the system's default is 4 upload slots. Kumo sets 4 explicitly, and the download depth stays 8.
- UPLOAD-17: `pmset -g assertions` listed Kumo's `PreventUserIdleSystemSleep` assertion while an upload ran, and it was gone once the upload finished.
- UPLOAD-18: after a quit, the extension starts Kumo again and the SDK resumes the upload at the bytes it already sent.

UPLOAD-6 ran on 2026-11-15 and again on 2026-11-16 (`build/live/2026-11-15T20-34-43Z-live/ui/upload6-finder.txt` and `upload6-finder-with-reason.txt`) by making Kumo Dev answer each write with one code and reading Finder's accessibility tree in the Drive folder:

- The first run's extension sent a bare `NSFileProviderError`: `cannotSynchronize` showed Finder's own "The operation couldn't be completed. (NSFileProviderErrorDomain error -2005.)".
- The extension now carries Kumo's reason in every upload, modify and delete error's `userInfo`. On the rerun, `cannotSynchronize` showed Kumo's own text: "Kumo Dev refused the write for UPLOAD-6".
- `serverUnreachable`, `notAuthenticated` and `insufficientQuota` showed no error text while the system retried, and each file stayed on disk with `isUploaded = 0`.
- UPLOAD-6 answers that Finder shows the provider's reason for `cannotSynchronize` when the error carries one, and no text for the codes the system retries. The paused-upload row is left to #86.

The question from #25, whether a failure reason in an error's `userInfo` reaches the opening app's alert, was answered in the same run (`build/live/2026-11-15T20-34-43Z-live/ui/userinfo-answer.txt`): a failed `fetchContents` carrying "the Account is offline" in `NSLocalizedDescriptionKey` and `NSLocalizedFailureReasonErrorKey` reached TextEdit's alert as "The document "q3.rtf" could not be opened. the Account is offline", followed by TextEdit's own network sentence. A reason in `userInfo` reaches the app, unlike Finder's upload text.

After an upload the system propagates the local modification date as a `modifyItem` with no content. Kumo acknowledges it with its own row and no second upload, and a rename or move without content applies on MEGA (UPLOAD-8, MOVE-1).

### MOVE: renames, moves and the Trash

From [Renames, moves and the Trash apply on MEGA](https://github.com/ranokay/kumo/issues/65), ADR-0005 and ADR-0012. MEGA's Rubbish Bin is the Drive's Trash: the working set and the Trash enumerator list its direct children, and only a delete inside it deletes for good.

| ID | Scenario | Layers |
|---|---|---|
| MOVE-1 | A rename and a move in Finder apply on MEGA, keep the item's identifier and handle, and Finder shows the name and parent the completion returned | Logic, SDK, Live |
| MOVE-2 | A move to the Trash moves the item to the Rubbish Bin, the working set and the Trash enumerator list it, and a move out of the Trash restores it on MEGA | Logic, Extension, SDK, Live |
| MOVE-3 | `rm` and Delete Immediately outside the Trash move the item to the Rubbish Bin; only deleting from the Trash deletes it for good, descendants included | Logic, Extension, Live |
| MOVE-4 | A rename, move, trash or bin-delete MEGA hasn't answered in 10 seconds fails its call with `serverUnreachable` while the request carries on | Logic |

MOVE-1, MOVE-2 and MOVE-3 passed live on 2026-11-01, and Cmd-Delete, Option-Cmd-Delete and Put Back were made in the real Finder; [live-run-findings](research/live-run-findings.md) holds the runs. Finder enables **File > Put Back** for Kumo's trashed items because they report `.allowsTrashing` (`docs/research/put-back.md`), and a Put Back arrives as a `modifyItem` with only `parentItemIdentifier` changed. Delete Immediately **outside** the Trash was not run in real Finder: the live test covers it through `FileManager.removeItem`, which reaches the same `deleteItem` call.

### TRANSFER: Pause and Cancel

From ADR-0013.

| ID | Scenario | Layers |
|---|---|---|
| TRANSFER-1 | Ending a system-requested fetch with `NSUserCancelledError` leaves no error badge on the item | Live |
| TRANSFER-2 | Rows are Uploading, Waiting with a reason and no Retry, Failed grouped by Drive with one Retry each, and Streaming; a cancelled download and a finished transfer are in the 24-hour history. Unresolved Failed rows outlive the history, and one Drive's Retry clears only its own rows | Logic, Live |
| TRANSFER-3 | The Transfers tab lists live transfers with Cancel; the window lists in-progress transfers, failed uploads with Retry and the last 24 hours, filtered by Account; every upload row except a Failed one has Cancel | Logic |
| TRANSFER-4 | Cancel on an upload cancels its SDK transfer and loses its progress; the call and its retries fail with `cannotSynchronize`, "Upload cancelled", the file stays on the Mac unsynced, MEGA keeps its previous Version, no notification posts, and the Drive's Retry restarts it | Logic, Live |
| TRANSFER-5 | Cancel on a download the user opened cancels the SDK download, throws its bytes away, ends the call with `NSUserCancelledError`, leaves a Placeholder and adds a Cancelled row to the history; a kept download has no Cancel | Logic, Live |

TRANSFER-2, TRANSFER-4 and TRANSFER-5 ran live on 2026-11-15 (`build/live/2026-11-15T20-34-43Z-live`). What they settled:

- Cancel on an upload failed its call with `cannotSynchronize`, "Upload cancelled"; the file stayed on the Mac unsynced, `fileproviderctl evaluate` reported `isUploaded = 0`, MEGA's Version chain still had the earlier node first, and no notification was delivered. The Drive's Retry then uploaded the new Version, which MEGA kept after the earlier one.
- Two cancelled uploads on one Drive formed one Failed group, and one Retry restarted both.
- The real Transfers window was driven for the same flow: its Cancel produced the Drive's Failed group, "Upload cancelled", and its Retry restarted the upload; the accessibility-tree reads and screenshots are in `build/live/2026-11-15T20-34-43Z-live/ui/transfers-gui-check.txt`. The row shows the user's file name, not the staging clone a saved edit uploads.
- A reader still closing after a cancelled download can ask for the file again; each Cancel ends its own call with `NSUserCancelledError`, and once the reader is gone the file stays a Placeholder with a Cancelled row in the history. The test cancels those extra calls rather than letting the reader rematerialize the file.

### OPEN: opening and downloading a file

From [Opening a Placeholder downloads it](https://github.com/ranokay/kumo/issues/59), ADR-0002, ADR-0012 and ADR-0013. A download writes `<app group>/Downloads/<item identifier>`; the extension gets an APFS clone in `Downloads/Handoff/<fetch id>` and fileproviderd clones and unlinks that, so Kumo keeps the source for a second fetch (`NSFileProviderReplicatedExtension.h:344-356`).

| ID | Scenario | Layers |
|---|---|---|
| OPEN-1 | Opening a Placeholder downloads it; `fileproviderctl evaluate` reports `isDownloaded = 1` | Live |
| OPEN-2 | With Kumo quit, opening a Placeholder starts it and the file downloads | Live |
| OPEN-3 | Remove Download turns the file back into a Placeholder, and opening it downloads it again | Live |
| OPEN-4 | Cancelling a fetch cancels the SDK download, deletes its staged bytes and ends the call with `NSUserCancelledError`; the file stays a Placeholder. Live, quitting the reading app cancels its fetch | Logic, Extension, Live |
| OPEN-5 | A download with no progress for 30 seconds fails its call with `serverUnreachable` while the SDK carries on; one that finishes with no call waiting lands through `requestDownloadForItem`, unless the item changed or left the Drive. The same rule covers a download the SDK resumed after a restart | Logic |
| OPEN-6 | When the socket doesn't answer, the extension starts the app that contains its `.appex` at most once a minute, across extension processes, and otherwise answers `serverUnreachable`; a launch that brings the app up inside the bounded wait returns the staged file | Extension |
| OPEN-7 | A call whose row moved on returns the downloaded content version; a second fetch of a landed download answers from the staged file without another download | Logic, Extension |

### PANEL: the menu-bar panel and Settings

From [The menu-bar panel and Settings window](https://github.com/ranokay/kumo/issues/63) and ADR-0014. The status model is a pure value in, value out seam in `KumoLogic`; the views render its snapshot.

| ID | Scenario | Layers |
|---|---|---|
| PANEL-1 | Banners show errors before warnings, and the newest first within a level | Logic |
| PANEL-2 | At most three banners show, with a "Show N more" row carrying the rest; expanding shows all | Logic |
| PANEL-3 | An Account's chip keeps that Account's banners and the banners that belong to no single Account | Logic |
| PANEL-4 | A banner carries an email only when Kumo has several Accounts | Logic |
| PANEL-5 | The menu bar state picks error over warning over the grey paused dot over normal | Logic |
| PANEL-6 | The header lists All and one chip per Account, and the footer has one row per Account with storage and MEGA's storage tone | Logic |
| PANEL-7 | Appearance defaults to System and keeps a saved choice | Logic |
| PANEL-8 | The engine publishes an Account's details and storage state at sign-in and resume, and republishes it when MEGA reports a storage-state change. A failed storage read leaves the figures unknown and still signs in or resumes; a later event fills them | Logic |
| PANEL-9 | An Account has a chip and a footer row from its record alone, before resume and after a failed resume, with storage unavailable | Logic |

### NOTIF: notifications and the Notifications tab

From [The Notifications tab and macOS notifications](https://github.com/ranokay/kumo/issues/74), ADR-0014 and ADR-0015. The status model decides what posts; the app adapter posts through `UNUserNotificationCenter`, and its delivered notifications are read back over the debug socket.

| ID | Scenario | Layers |
|---|---|---|
| NOTIF-1 | An error posts one macOS notification when it starts, and a repeated start posts nothing; Session expired posts, while a warning, a turned-off Drive and Sign Out post nothing; a clear posts nothing. The same error starting again after its clear posts again, and a clear with no matching start logs nothing | Logic |
| NOTIF-2 | Clearing a problem logs how long it lasted and what resumed, such as "MEGA reachable again after 2 h." | Logic |
| NOTIF-3 | The conflicts-and-errors switch gates errors and Conflicted copies, and the finished-uploads switch gates finished uploads, each exactly as named, while the history records every entry | Logic |
| NOTIF-4 | The Notifications tab lists synced items, Conflicted copies, strays and cleared problems, newest first, and the Account chips filter it | Logic |
| NOTIF-5 | With notification authorization granted, a finished upload posts a macOS notification only with its finished-uploads switch on, read back through `deliveredNotifications`. The switch-off half watches for a bounded interval before saying no post arrived, and the check fails at once, naming the authorization status, when the app cannot deliver one | Live |
| NOTIF-6 | Settings › General's two switches default to on and off and keep a saved value | Logic |
| NOTIF-7 | Several failed uploads within a minute post one macOS notification, a failure a minute later posts again, and the conflicts-and-errors switch gates it | Logic |

### ACCOUNT: signing in and out

From [How do agents test Kumo without File Provider Testing Mode?](https://github.com/ranokay/kumo/issues/20), whose manual checklist ADR-0007 moved to live runs once Kumo Dev's Drives arrive enabled, and ADR-0010.

| ID | Scenario | Layers |
|---|---|---|
| ACCOUNT-1 | Remove the second test account with an upload unfinished: the warning, a preserved folder, MEGA untouched. Then add the account back. | Live |
| ACCOUNT-2 | Sign Out and sign back in | Live |
| ACCOUNT-3 | The first launch shows the sign-in window; a wrong password shows an error and stores no Session, item store or Drive | Logic, Live |
| ACCOUNT-4 | Relaunching resumes each Account from its Session without the password or the sign-in window | Logic, Live |
| ACCOUNT-5 | A sign-in to a two-factor Account without a code reports that a code is needed and stores no Session, item store or Drive | Logic |
| ACCOUNT-6 | A wrong two-factor code shows an error and stores nothing | Logic |
| ACCOUNT-7 | The right two-factor code signs in | Logic |

The window renders `SignInForm` in `KumoLogic`, the same pure-value seam the panel's `StatusModel` uses. ACCOUNT-5 to ACCOUNT-7 test the engine's failures at the fake MEGA, and `SignInFormTests` tests the window's side: it asks for the code with the credentials it already has, shows a refused code, shows progress while the Account loads, and drops the password on success, on refused credentials and on close. The window's rendering of those states is observed in Kumo Dev: on 2026-11-17 its frame and typed text stayed put while Finder was activated and while Kumo Dev was activated again, in the credentials step and in the code step (`build/live/2026-11-17T21-40-00Z-signin-ui/`). No test account has two-factor on, so the code step was put in place through the debug socket rather than by MEGA's answer; `docs/research/mega-two-factor.md` says what that leaves untested.

### BROWSE: the first full fetch and browsing from the store

From [Browse an Account's Cloud Drive in Finder](https://github.com/ranokay/kumo/issues/55), ADR-0003, ADR-0004 and ADR-0010.

| ID | Scenario | Layers |
|---|---|---|
| BROWSE-1 | A full fetch fills the item store before the Drive's domain is added; a failed fetch adds no Drive and logs its Session out | Logic, Live |
| BROWSE-2 | Item store lookup, keyset paging in a stable order, and identifiers that are 16 hex characters and never reused | Logic |
| BROWSE-3 | An item's content version is its current MEGA handle and its metadata version is identical across processes and launches | Logic |
| BROWSE-4 | The extension lists the working set and a folder in pages, reports the current anchor, expires another epoch, and looks up single items from a temporary store | Logic, Extension |
| BROWSE-5 | Finder lists the sample tree, including folders never opened, while Kumo Dev is quit | Live |
| BROWSE-6 | Kumo Dev's debug socket signs a test Account in, waits until stable, reads an item's row in a folder the live test never opened, and the row matches `fileproviderctl evaluate` on the item's path | Live |
| BROWSE-7 | The 602 MB video's row is listed; tagged `large`, so it runs only at the release gate | Live |

### SEARCH: Finder search

From ADR-0016.

| ID | Scenario | Layers |
|---|---|---|
| SEARCH-1 | `mdfind` finds a file in a folder nobody opened within 60 seconds of a test Account's first full fetch | Live |
| SEARCH-2 | `mdfind` finds that file again after its folder's download is removed and repaired | Live |

### THUMB: thumbnails

From ADR-0017.

| ID | Scenario | Layers |
|---|---|---|
| THUMB-1 | Which image Kumo returns: MEGA's preview, its thumbnail when there is no preview, or none | Logic, Extension |
| THUMB-2 | A request waits in each state that blocks it and is answered once the state clears | Logic |
| THUMB-3 | A request the system cancels ends with `NSUserCancelledError` and drops its fetch | Logic, Extension |
| THUMB-4 | A failure for one file is that file's error, and the call's other images still arrive | Logic, Extension |
| THUMB-5 | Thumbnails aren't transfers: a request answers while transfer work is pending, and adds no pending work or Transfers row | Logic |

### STREAM: streaming part of a large file

From ADR-0018.

| ID | Scenario | Layers |
|---|---|---|
| STREAM-1 | The range each partial call returns: everything fetched from its start once its own range is in, the whole file for one of 16 MiB or less, and a call whose range has not arrived in 30 seconds fails with `serverUnreachable` while its read-ahead carries on | Logic, Extension |
| STREAM-2 | A read-ahead per reader, up to 4 per file and 8 per Account, the ninth stops the one used least recently even while its call waits (that call fails as stopped, and the extension answers serverUnreachable), and each read-ahead runs one `startStreaming` read at a time | Logic |
| STREAM-3 | A call for a range past the end of the file gets the last block aligned to the call's own alignment, never a zero-length answer | Logic |
| STREAM-4 | Landing the bytes a stopped read-ahead fetched beyond its last returned range, the cache going once the landing fetch is served or its 60-second bound passes, nothing landing when nothing was fetched extra, a cancel that races the call answering cancelled, one reader's failed stream leaving another reader's cache and calls alone, and a new Version dropping that version's read-aheads and cache | Logic |
| STREAM-5 | A partial call at the Download limit | Logic |
| STREAM-6 | Two readers of one file, whose read-aheads overlap | Live |
| STREAM-7 | A POSIX reader streams a fresh file from MEGA through `fetchPartialContents`, Remove Download at the read-ahead's idle stop and the same read succeed, mpv starts the evicted sample video within seconds through its own identifier, and the Streaming row shows with no history | Live |
| STREAM-8 | A partial answer presents the version the system asked for while its content version matches; a content version the store no longer holds is refused with `versionNoLongerAvailable` before the app is called only under strict versioning, and is otherwise served and presented as the current version | Extension |

STREAM-6 and STREAM-7 ran live on 2026-11-18 (`build/live/2026-11-18T15-46-12Z-live` and the runs below). What they settled:

- STREAM-6: two `dd` readers of a fresh 80 MiB upload at 1 MiB and 60 MiB, started together, both readers' own ranges reached the extension (a served range at 1 MiB and at 60 MiB for the file's identifier) and the run printed `path taken fetchPartialContents`. Kumo presents the version the system asked for while it matches; under strict versioning a mismatch is refused, and otherwise the current version is served and presented. On 2026-11-18 the post-fix runs printed 2 of 2 readers finished once (`2026-11-18T17-08-55Z-live`, since removed with the other build output), 1 of 2 once (`2026-11-18T18-30-22Z-live`), and 0 of 2 in `2026-11-18T17-11-14Z-live`, `2026-11-18T17-33-25Z-live`, `2026-11-18T18-37-00Z-live`, `2026-11-18T18-40-18Z-live` and `2026-11-18T18-43-40Z-live`. Every failing run's answers presented exactly the requested content and metadata version and the item's size, and fileproviderd's own `update-item` for the item then ended `cannotMaterialize`. The system did ask for the whole file (`fetch-content … why:materialization|itemChangedRemotely`) and Kumo's `fetchContents` failed it with `could not clone …/Downloads/<domain>/<item>: errno 2` (`19-43-49`, `20-08-24`, `20-12-05`); no `materializationFailed` appeared. So the fallback is attempted and Kumo does not serve it. Three further attempts did not make it reliable: the copy build's first run (`19-43-49`, before the copy's log line) finished 0 of 2, and the runs that log the copy finished both in 2 of 4 (`19-48-25` 2, `19-52-35` 0, `19-56-39` 2, `19-59-52` 0); adding the prototype's moving `Progress` finished both in 3 of 5 (`20-04-12` 2, `20-08-24` 0, `20-12-05` 0, `20-16-03` 2, `20-19-33` 2); the prototype itself at MEGA-like latency finished both in 1 of 5 runs in its 22:24–22:28 session, and one later run passed, while separate instant-cloud runs finished both in 5 of 5. Each run's `STREAM-6` lines are in `build/live/<id>/stream6-summary.txt`. The prototype's failing readers got the same `ETIMEDOUT`; the system then asked for a whole `fetchContents`, which the prototype serves and Kumo fails on the missing staging file. So the partial answers are not the whole cause; the fallback's failed clone is the next Kumo lead. The two-reader failure is [#157](https://github.com/ranokay/kumo/issues/157)'s, recorded with the run numbers in `docs/research/fp-partial-content.md`; STREAM-6 keeps asserting the reachable outcome (both readers reached the extension, any failure is that ETIMEDOUT, a reader that finished got its 4 MiB) and printing how many finished, and is tightened to require both readers' bytes, or the served fallback, once #157 lands.
- STREAM-7: a fresh 24 MiB upload gave the POSIX reader ranges fileproviderd had never seen; its 4 MiB matched the file and it stayed a Placeholder. Transfers showed one row, "Streaming", with the Account and the bytes fetched, no Cancel, and the row went 30 seconds after its last call with no history entry. Remove Download ran 27.5 s after the row check (about 28 s after the last call), before the read-ahead's 30-second idle stop, so the landing request then landed on the evicted item; the same 4 MiB read again succeeded through `fetchPartialContents` with the file's bytes. In `2026-11-18T18-43-40Z-live` the item was evicted at 20:44:29.8, the landing was requested at 31.8 and answered at 31.9, the re-read was served 1 MiB at 33.4, and `evaluate` reported `isDownloaded = 0`. mpv then started the 602 MB sample video, evicted first, in 3.2 to 4.1 s; the run counted 2 to 3 served ranges for that file's identifier and no whole fetch for it.
- STREAM-6 and STREAM-7 assert on log lines for the request kind and the served ranges, the exception named under Running tests. STREAM-6 is the suite's last test because two readers that both fail can leave fileproviderd unable to materialize that file again in the same app session; STREAM-7 runs first so mpv's video is unaffected.
- A read started in the seconds after a file arrives can lose its row when MEGA's own change for that file lands. A row the store cannot see for a moment leaves the read-ahead running; a partial read of it answers `serverUnreachable`. The cause of the re-key itself is not known and no test covers it; it belongs with the feed's handling of a Kumo upload (UPLOAD-10).
- Remove Download on a partly materialized file used to leave fileproviderd failing `requestMaterialization` with POSIX 22 for every later read, 16 times in one window, when a landing request was issued 0.4 s before the eviction (`2026-11-18T07-30-11Z-live`, `docs/research/fp-partial-content.md`). STREAM-7 now evicts before the read-ahead's idle stop and no longer waits for the row or for stabilization; the landing request then hits the evicted item and the re-read still streams from MEGA (`2026-11-18T18-43-40Z-live`). The app-side landing fetch is answered in about 70 ms, so no test evicts between that request and its answer.
- The SDK can end one buffered read with `API_EINCOMPLETE`. Kumo retries that read twice, then fails its read-ahead's calls and leaves another reader's cache and calls alone (STREAM-4's Logic test).

### GFX: the graphics processor

From ADR-0019.

| ID | Scenario | Layers |
|---|---|---|
| GFX-1 | Every listed kind, staged as the extensionless clone the extension makes, renders once through QuickLook: a 200 px square thumbnail with the SDK's crop and a preview inside 1000 px, JPEG at 0.85 except a transparent thumbnail, with no metadata. The list strings end in a dot and the SDK's own matcher accepts every entry, uppercase names included. | Logic |
| GFX-2 | The processor refuses a path outside the upload staging folder: a sibling sharing the prefix, a `..` path and a symlink pointing out | Logic |
| GFX-3 | A render past the deadline is cancelled, returns false and isn't retried; a completion that arrives late can't reach the next file. An upload whose render passes the deadline finishes with neither image, and the same client's next upload gets both. | Logic, SDK |
| GFX-4 | A new file and a new Version upload with both images | SDK |
| GFX-5 | A file uploaded from outside the staging folder gets no images, and downloading it adds none well past the fill-in's 1.3 s | SDK, Live |
| GFX-6 | Photo, camera RAW, video and PDF get both images through the real format lists; a text file and an unreadable photo get none; uppercase cloud names get both | SDK |
| GFX-7 | A photo placed in Kumo Dev's Drive uploads with both images, which the test CLI reads back | Live |
| GFX-8 | Two Accounts render at once, each on its own processor: a barrier holds each render until the other has started, and each Account's preview is its own file's | SDK |
| GFX-9 | A client released during a render keeps its renderer alive until the render finishes | SDK |

The samples are in `TestSamples/`, and `TestSamples/README.md` records where each comes from and its licence. GFX-8's barrier-free measurement runs only while `$TMPDIR/kumo-gfx-measure` exists, so a normal suite run skips its extra uploads; the numbers it printed are in `docs/research/mega-gfx-processor.md`.

### DIAG: diagnostics

From ADR-0011.

| ID | Scenario | Layers |
|---|---|---|
| DIAG-1 | Upload and download a file with a canary name, export with names hidden, and find the name nowhere in the zip | SDK |
| DIAG-2 | The scrubber removes each secret kind, in Kumo's line shapes and the SDK's, from the written file; 16-hex identifiers, node handles and prose survive | Logic |
| DIAG-3 | A stalled writer drops the oldest lines without blocking the caller and records the exact count | Logic |
| DIAG-4 | Logs roll at midnight and at 10 MB, rolled files pass `gzip -t`, and tidy deletes logs past 14 days or 200 MB | Logic |
| DIAG-5 | Names, paths, emails and user handles reach the file only as typed fields, never inside the message | Logic |
| DIAG-6 | A sign-in and resume write SDK lines through Kumo's pipeline with no password, Session string, session ID, `uh` or cache database name | SDK |
| DIAG-7 | An SDK line the SDK does not prefix, logged on a client's worker thread, carries that Account's non-personal label | SDK |

### MEGA: the protocol seam

From [Sign in to MEGA through Kumo's MEGA protocol](https://github.com/ranokay/kumo/issues/54), ADR-0007, ADR-0010 and ADR-0019. One contract suite, `Logic/Tests/KumoLogicTests/Mega/MegaContract.swift`, runs against the fake in the logic layer and against the SDK adapter with both test accounts.

| ID | Scenario | Layers |
|---|---|---|
| MEGA-1 | Signing in with a wrong password is refused and mints no Session | Logic, SDK |
| MEGA-2 | A Session resumes on another client, and is refused after logout | Logic, SDK |
| MEGA-3 | A full `fetchNodes` reports monotonic progress ending complete, then the root, a folder's children and a node by handle with name, kind, size, creation date, modification date and fingerprint | Logic, SDK |
| MEGA-4 | The Account's user handle and email | Logic, SDK |
| MEGA-5 | Account, root, children and node reads are refused before `fetchNodes` and work after it | Logic, SDK |
| MEGA-6 | `createFolder` puts a folder under its parent, and permanent `remove` deletes it from the parent; the fake keeps it out of the Rubbish Bin | Logic (remove and the bin), SDK (parent) |
| MEGA-7 | A test run deletes run folders older than a day, creates `/Kumo tests/<run id>/`, keeps a fresh run folder, and deletes its own run folder for good | Logic, SDK |
| MEGA-8 | The current session reads `Kumo/<version> (macOS <version>)` in MEGA's session list | SDK |
| MEGA-9 | A download writes the file's bytes and reports monotonic progress that ends complete | Logic, SDK |
| MEGA-10 | A cancelled download stops and leaves no complete file | Logic, SDK |
| MEGA-11 | Both test accounts report storage used > 0 and storage total > used, because each holds the sample tree. The fake serves fixture values of the same shape. | Logic, SDK |
| MEGA-12 | Both test accounts report MEGA's storage state as green, because each is far from full. The fake runs the same body and a fake-only test sets orange, red and the paywall state and shows each reaches a signed-in client. | Logic, SDK |
| MEGA-13 | A new file uploads with monotonic progress that ends complete, and MEGA lists it in its folder | Logic, SDK |
| MEGA-14 | A second upload of the same name becomes a new Version with a new handle, one file in the folder, and the earlier Version kept under it when versioning is on | Logic, SDK |
| MEGA-15 | A new folder uploads and holds a file | Logic, SDK |
| MEGA-16 | `getPreview` and `getThumbnail` write MEGA's image for a file with both, and `API_ENOENT` is the answer for a file with neither | Logic, SDK |
| MEGA-17 | A rename and a move keep the node's handle and change its name or parent | Logic, SDK |
| MEGA-18 | The Rubbish Bin is a root beside the Cloud Drive; a move into it and back keeps the handle | Logic, SDK |
| MEGA-19 | Two files in one folder whose names differ only in case, and a second pair that differ only in Unicode normalization, are both listed by `children` with their exact names | Logic, SDK |
| MEGA-20 | A new Version uploaded under one member's name of a pair that clashes on the Mac replaces exactly one member: the named one for a case pair, and either one for a normalization or exact pair, which carry one name on MEGA | Logic, SDK |
| MEGA-21 | A server-side copy resolves the file it replaces by name when it commits: under an existing file's name it becomes that file's new Version, and under a free name it is a new file with no Version chain. A local file's fingerprint is its node's. | Logic, SDK |
| MEGA-22 | A file's Versions, current first: versioning on keeps the earlier node behind the current one; versioning off replaces the current node and moves the Versions it already held under the replacement, so a file that had a chain still lists them; and a file with one Version lists only itself. | Logic, SDK |
| MEGA-23 | A two-factor Account refuses a sign-in without a code and a wrong code, and signs in with the right one; no Session exists until then | Logic |
| MEGA-24 | `startStreaming` reads deliver exactly the range's bytes in file order, and a range past the file's end fails instead of answering | Logic, SDK |

MEGA-23 runs against the fake only. Both test accounts have two-factor off, and turning it on is a change to the accounts, not to this repository, so the SDK adapter has no row for it. `docs/research/mega-two-factor.md` records a probe with a dummy pin on an Account without two-factor, the adapter's mapping of each MEGA answer, and the wrong-code half that stays unverified until a test account has two-factor on.

## Measured once

Each runs once, in the build ticket for its feature, and its result goes into a research note. None is a test.

| ID | Measurement | Source |
|---|---|---|
| MEASURE-1 | How often the two halves of a new version arrive more than 1 second apart | [#15](https://github.com/ranokay/kumo/issues/15), ADR-0004 |
| MEASURE-2 | On macOS 27, whether `.downloadEagerlyAndKeepDownloaded` downloads a folder's tree without Kumo's requests | [#17](https://github.com/ranokay/kumo/issues/17) |
| MEASURE-3 | Whether `requestDownloadForItem` on a file brings in parent folders that haven't been enumerated | [#17](https://github.com/ranokay/kumo/issues/17) |
| MEASURE-4 | Whether a sandboxed extension reaches the sandboxed app over a Unix-domain socket in the app group under Personal Team signing | [#13](https://github.com/ranokay/kumo/issues/13), ADR-0002 |
| MEASURE-5 | How APFS on the Drive's volume folds names, including case, normalization and the pairs in [apfs-name-folding](research/apfs-name-folding.md) | [#67](https://github.com/ranokay/kumo/issues/67), ADR-0005 |
| UPLOAD-5 | The default number of upload slots when Info.plist sets none | [#64](https://github.com/ranokay/kumo/issues/64), ADR-0012 |

UPLOAD-5 ran on 2026-11-01: with no pipeline depth set, the system ran at
most 4 uploads at a time, and Kumo now sets 4 explicitly. The run is in
[live-run-findings](research/live-run-findings.md).

MEASURE-1 ran on 2026-11-01: 40 new Versions, 20 in each versioning mode, all
arrived in one callback and none more than 1 second apart. The method, the
harness and the raw output are in
[mega-version-batches](research/mega-version-batches.md).

MEASURE-5 ran on 2026-11-06 on the boot data volume (`Macintosh HD - Data`, APFS,
case-insensitive, macOS 27.2). The volume treats `café`/`cafe\u{0301}`,
`ß`/`ss`, `ς`/`σ`, `K`/`k` and `ﬁ`/`fi` as one name, and `ı`/`i` as two, which
is Unicode full case folding plus canonical normalization. The table and method
are in [apfs-name-folding](research/apfs-name-folding.md), and `MacName`'s test
carries the pairs.

## Manual checklist

The user runs it at the release gate.

| ID | Check | Source |
|---|---|---|
| MAN-1 | Hover over a badge with the pointer. Its tooltip lists every state the item has. | [#19](https://github.com/ranokay/kumo/issues/19), [#20](https://github.com/ranokay/kumo/issues/20) |
| MAN-2 | Install the release build from `mise run build-release`, then open and save one file in your own Drive. Kumo Dev has a different bundle ID and app group, so this is the only check of the release build's signing and container. | ADR-0007 |

## Settled during the build

- `waitForStabilization` works for a Personal Team signed app. Measured 2026-10-30 on macOS 27.2 (26B5091g) with Kumo Dev signed by `Apple Development: apple@ranokay.com`, no provisioning profile: the live suite's `waitUntilStable` answered in 0.44 s, and the app logged `drive stabilized id=06ea9fe1-7395-430d-b204-da6106d4c31c` (`build/live/2026-10-30T09-24-20Z-live/kumo-window.log`). Live waits call it with a timeout, then wait Kumo's pending work, and fail at the timeout; the runner does not poll.
- The extension class runs in a test process outside fileproviderd (measured 2026-10-29). `KumoExtensionTests` instantiates `KumoFileProviderExtension` under `xctest`, lists a folder and looks up an item from a temporary store, so the Extension layer stays and its suite runs in the `mise run gate-full` merge gate.
- Release builds link since 2026-11-11. Before that no gate built one, and the first attempt failed: Release also builds x86_64, which the arm64-only SDK (ADR-0009) lacks. `Config/Base.xcconfig` now sets `ARCHS = arm64` for every configuration.
- Kumo Dev's bundle ID is `dev.ranokay.kumo.dev`. Its app group is `2W2K6387KJ.group.dev.ranokay.kumo.dev`; the socket and item store live in that group, and its keychain service is `dev.ranokay.kumo.dev.session`.
- MEGA-10 cancels the first test account's 602 MB `/Videos/large-test-pattern.mp4`, because a cancel needs a download still running. `kumo-test-mega-2` has no file large enough (its largest sample is 183,681 bytes), so the SDK suite runs MEGA-10 against the first account only, and the fake suite runs it against the first account's fixture. MEGA-9 runs against both accounts.
