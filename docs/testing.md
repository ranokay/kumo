# Testing Kumo

How agents test Kumo, and the scenarios build tickets cite by ID. The layers, gates and first scenarios come from [How do agents test Kumo without File Provider Testing Mode?](https://github.com/ranokay/kumo/issues/20), recorded in ADR-0007. Later ADRs named more scenarios, and each row cites its source. The seams were agreed in the [Kumo v1 build spec](https://github.com/ranokay/kumo/issues/50).

A build ticket adds the scenarios it needs to its area's table, with the next free ID, and cites the IDs it covers. An ID is never reused, and a dropped scenario keeps its row marked as dropped.

## Layers

File Provider Testing Mode needs a paid Apple Developer membership, so the system schedules every call and a test can only wait for it (ADR-0007). Kumo therefore tests most of its behaviour below File Provider. A scenario goes in the lowest layer that can show it.

| Layer | Runs | Against | Covers |
|---|---|---|---|
| Logic | `swift test` on Kumo's logic package, with no SDK and no File Provider | the in-memory fake MEGA | the item store, the change journal, identifier re-keying, conflict, access-level and ignore rules, each item's decorations and `userInfo`, and what the panel and Transfers window show |
| SDK | Kumo's SDK adapter, with no File Provider | the two test accounts | that MEGA does what the fake does. The same scenario suite runs against both. |
| Extension | the extension class in a test process, with a fake app on the socket and no fileproviderd | temporary item stores | what the extension reads from the item store and sends over the socket. This ticket's extension tests read only the store; the fake app's socket tests arrive with the forwarding tickets. |
| Live | Kumo Dev installed, with the real fileproviderd | the test accounts' Drives | what only fileproviderd decides |
| Finder visual | cua-driver reading Finder's accessibility tree | Kumo Dev's Drives | badge labels and the alerts before an item leaves a Shared folder |
| Manual | the user | | what an agent can't do |

Tests use Swift Testing.

## Seams

Tests enter Kumo at four seams. Each is an interface Kumo has anyway, so no test needs a hook of its own.

1. **Kumo's MEGA protocol.** A Swift protocol for everything the app asks of MEGA: node reads, change batches, transfers, streamed reads, moves and copies, version chains, access levels, links, images, account state and the Session. It speaks in plain values. The SDK adapter implements it over Kumo's Objective-C++ layer (ADR-0019), and the fake MEGA implements it in memory. One contract suite runs against both, so the fake can't drift from MEGA.
2. **The Account engine.** The app's per-Account core, the highest seam. Logic tests send it the same request messages the extension sends over the socket, without the transport, plus the app's own events: sign-in and Sign Out, wake, network changes, Pause and Resume, settings changes and Drive changes. They read the results through the item store reader the extension uses and through the app's status snapshot: banners, the menu bar image, Account chips, Transfers rows and Notifications entries. Under the engine sit the fake MEGA, a File Provider manager that records every signal, download request and domain change, a clock, and a fake Mac that reports the network, wake and free disk space.
3. **The extension class.** Extension tests create it in a test process against temporary item stores, a fake app on the socket and no fileproviderd. They cover what it lists and looks up from the store, what it refuses on its own from app-group state, and what it forwards. This ticket's extension tests use only the store; the fake app's socket tests arrive with the forwarding tickets. The class does run there: `mise run extension-tests` instantiates `KumoFileProviderExtension` under `xctest`, lists a folder and looks up an item from a temporary store (BROWSE-4, 2026-10-29), and the suite is part of the `mise run gate-full` merge gate.
4. **Kumo Dev's debug socket.** Live tests drive Kumo Dev through its test commands and assert on state.

## The fake MEGA

- It gives a new handle for each version and each move across a share boundary (ADR-0003), can turn versioning off, and can act as a second writer (ADR-0007).
- It holds Shared folders at each Access level, links, MEGA's images, storage states, the Download limit, and Locked, Suspended and business states, so each refusal in ADR-0014 can be tested in the logic layer.
- A fake MEGA server under the SDK was rejected because MEGA's protocol is encrypted and undocumented. Stubbing the SDK's classes was rejected because they come only from a running SDK client (ADR-0007).

## Kumo Dev

- Kumo Dev is the build under test. It has its own bundle ID, app group, socket, item stores, keychain service name and Drives, and signs in only to the two test accounts in the login keychain (`kumo-test-mega`, `kumo-test-mega-2`). A test build never replaces the user's Kumo or sees their Account (ADR-0007, ADR-0010).
- The user turns Kumo Dev on once, with the Enable button in its first Drive's Finder window. From then on every Drive it adds arrives enabled, even after a reinstall, so live tests add and remove Kumo Dev Drives, and sign-in and Remove Account run live. A test deletes any folder a removal preserves in `~/Library/CloudStorage/` (ADR-0007, `docs/research/drive-labels.md`).
- Debug builds answer test commands on a second socket in the app group: wait until the Drive is stable, read an item's row, go offline, force an SDK reload or a catch-up, stop at a named point such as just before an upload commits, sign an Account in again, and save a Diagnostics export with names included. Release builds leave them out. Waiting uses `waitForStabilization`, then Kumo's own queue (ADR-0007, ADR-0011). For signing in again, the unsandboxed test runner reads the password from the login keychain.
- The socket is `<app group>/kd.sock`, beside `kumo.sock`, and its typed protocol lives in `KumoLogic`. This ticket's commands are `signIn`, `driveStates`, `waitUntilStable`, `readRow`, `evictItem` (Finder's Remove Download for the download scenarios), `forceCatchUp`, `forceReload`, the FEED named stop point's `holdWorkingSetSignal` and `releaseWorkingSetSignal`, which hold and release one Drive's working-set signal, `uploadStates`, `setUploadSpeed`, `showQuitPrompt` and `quit`. `forceCatchUp` runs the same per-Account catch-up a wake or network change runs, timeout included; `forceReload` asks the SDK for the whole tree again and reconciles the store. `setUploadSpeed` caps the SDK's upload speed and, in debug builds only, also pauses and resumes uploads on a duty cycle when a native transfer ignores that cap; `showQuitPrompt` opens the Quit dialog for a live text check; `quit` calls the same `NSApplication.terminate` the dialog's Quit button does, and the app commits every SDK transfer cache in `applicationWillTerminate`. Later tickets add the rest. A debug build reads `DebugSwitches.json` in the app group, and each macOS 27 branch keeps `if #available(macOS 27, *), !forceMacOS26` at the branch site so the compiler's availability refinement stays.
- Two-writer scenarios use a test CLI built on Kumo's SDK adapter, signed in as its own session to either test account. MEGAcmd stays for seeding and inspecting by hand. The MEGA web app is for manual checks only.
- Each `if #available(macOS 27, *)` branch gets a debug switch that forces the macOS 26 path, so tests cover both paths on this Mac, which runs macOS 27. System behaviour that differs on macOS 26 stays unobserved.

## Running tests

- `mise run test` runs the logic suite against the fake MEGA, with no SDK and no File Provider.
- `mise run test-stress` runs the logic suite 20 times and stops at the first failure, so the timing budgets can be checked under load before CI relies on them.
- `mise run extension-tests` runs the extension class against temporary item stores, in a test process with no fileproviderd.
- `mise run sdk-tests` runs the SDK suite against `kumo-test-mega` and `kumo-test-mega-2`. It reads each password from the login keychain through `/usr/bin/security`, so no GUI prompt appears. Before writing, it deletes run folders older than a day, then creates `/Kumo tests/<run id>/`; it deletes that folder for good (never to the Rubbish Bin) and logs out every session it opens.
- `mise run live-reset` quits Kumo Dev, removes `kumo-debug` and every Account domain in its `Accounts.json`, and relaunches it so resume re-adds each Account's domain with the same identifier and item store. That recovery path is untested until its first real use.
- `mise run live-tests` runs the live suite against Kumo Dev installed at `~/Applications/Kumo Dev/Kumo.app`. Add `-- --release-gate` to run the `large`-tagged scenarios. Add `-- --only OPEN-1,FEED` to run only the named scenarios and areas, which is how the merge gate runs the areas a change touches. It takes the live lock, builds and installs Kumo Dev from its own worktree, asks the running app for every Drive's `userEnabled` over the debug socket before any scenario work, and stops naming each turned-off Drive and its Finder folder. It reads `kumo-test-mega`'s password from the login keychain, sends it to the app's `signIn` command, and never retries a failed test. It saves `/usr/bin/log show --info` for the run window to `build/live/<run id>/kumo-window.log` beside its results.
- `mise run cli -- list kumo-test-mega /Documents` signs in as its own session, lists that folder, and logs out; add `--recursive` to walk below it. `mise run cli -- versions kumo-test-mega "/Kumo tests/<run>/<file>"` lists a file's Version chain, current first, through MEGA's `getVersions`. `mise run cli -- sessions kumo-test-mega` lists the account's sessions, including the CLI's own. `mise run cli -- mkdir|add|version|rename|move|remove ...` are the write commands a second writer uses; `version` uploads a local file as a new Version of the file at the path. Each refuses any path outside `/Kumo tests/`, so the read-only fixtures cannot be changed or deleted. `scripts/run-live-tests.sh` builds this CLI before the live suite, and `KUMO_MEGA_CLI` overrides its path.
- Each SDK or live run works only inside `/Kumo tests/<run id>/` in the test account's Cloud Drive, and deletes that folder for good when done. Each run first deletes run folders older than a day.
- The sample tree and the three sample Shared folders from [Create a test MEGA account for agents](https://github.com/ranokay/kumo/issues/10) are read-only fixtures. A scenario that changes or revokes access makes a fresh Shared folder from the second account, named with the run ID, so its rescue lands in its own `Recovered/<name>`.
- One live run at a time. `mise run live-tests` takes `~/Library/Caches/dev.ranokay.kumo/live.lock` outside `~/Library/CloudStorage/`, then installs Kumo Dev from its own worktree. A second session waits up to 30 minutes, printing the holder's worktree and PID, then fails. A release-gate run waits up to two hours to acquire the lock, then holds it for the command's duration, because UPLOAD-4 measures an upload that runs for over half an hour.
- A live run first asks the app's debug socket for every Kumo Dev Drive's state, and stops and asks the user to click Enable if one is turned off, because `waitForStabilization` never answers for a turned-off Drive (ADR-0015).
- A live run launches Kumo Dev and signs in once, and every test borrows that app. A test that quits Kumo Dev leaves the next one to launch it and sign in again. Each test first waits until the Drive is stable. A healthy Drive answers in a few seconds, so the run's first wait allows 90 seconds and later ones 120. Once a wait goes unanswered, every remaining test fails at once with that reason instead of waiting out its own limit.
- Tests assert on state: the item store through the debug socket, `fileproviderctl evaluate`, the files on disk, and MEGA through the test CLI. They never assert on log lines. Each live run saves `/usr/bin/log show --info` for its window beside its results, outside `~/Library/CloudStorage/`.
- The runner never retries a failed live test. A test that passes on a second try is waiting on the wrong thing, or Kumo has a race. A failed live test saves Kumo Dev's Diagnostics export, with names included, beside its results (ADR-0011).
- On 2026-11-04 one live run left its Drive's `waitForStabilization` unanswered (`build/live/2026-11-04T16-12-26Z-live`). UPLOAD-3 was running, and its first `waitUntilStable` timed out at 18:17:53. fileproviderd had logged `FSTree stable` and `FPTree stable` at 18:16:14, then `waiting for db stabilization ... mode 0` and `waiting for engine stabilization`, and never logged `engine is stable and flushed`. The upload before it, UPLOAD-13, had committed at 18:16:13 after a 2 min 27 s `update-item`; the extension answered both `enumerateChanges` calls (`count=2`, then `count=0`) and had no call outstanding. The wait stayed unanswered across app and fileproviderd restarts and every later run's first wait (`16-20`, `16-27`, `16-36`, `16-41`) until the Drive was removed and the Account signed in again. The same UPLOAD-13 on `66b6a1c`, run from a temporary worktree, committed after a 58 s `update-item` and the next `waitUntilStable` answered in 3.5 s, so `origin/main` did not reproduce it in that run. The stuck state is fileproviderd's engine stabilization after a long edit, not a Kumo call: the only request Kumo had outstanding was `waitForStabilization` itself. Recovery by hand was removing the Drive's domain, the step Remove Account takes, then signing in again so a fresh Drive arrived, and the live suite then passed. `mise run live-reset` instead removes `kumo-debug` and every Account domain listed in Kumo Dev's `Accounts.json`, then relaunches Kumo Dev so resume adds each Account's domain back with the same `domainIdentifier` and item store. That re-add has not been run against this wedge, so it is untested until its first real use. An unanswered wait is a failed run, not a retry.
- Scenarios that move the 602 MB video or another large file carry a `large` tag and run only at the release gate. Conflicts during a long upload use the debug stop point instead.

## Gates

| Gate | When | Runs |
|---|---|---|
| Pre-commit | an hk hook, check-only, on staged files filtered by glob | `shellcheck`, `typos`, `gitleaks`, `jactionlint`, `pkl`, `swift format lint --strict` and SwiftLint |
| Pre-push | an hk hook, when the pushed commits touch Swift sources, the layer's Objective-C++ sources or headers, `Config/`, `project.yml`, `mise.toml` or `scripts/build-mega-sdk.sh` | `mise run pre-push`: it links the cached SDK, incrementally builds every target, the test CLI and the test bundles without cleaning, runs the logic tests, and runs swift-format and SwiftLint |
| Merge | before a build PR merges and its ticket closes | `mise run gate-full`: it clean-builds every target, the CLI and the test bundles, runs the logic and extension suites, all seven `swiftlint analyze` passes, swift-format and SwiftLint; then the whole SDK suite, and the live scenarios for the areas the change touches. A change to decorations or Finder actions adds the Finder visual checks. MEGA being down or out of quota fails the gate, and a skip needs a note on the PR. |
| Release | before a build becomes the user's daily Kumo | everything: the full SDK and live suites with `large`, the Finder visual checks, and the manual checklist |

- A supervisor runs `mise run gate-full` before approving a PR; the SDK and live requirements in the Merge row still apply.
- A new clone runs `mise run setup` once to install the pinned tools and the git hooks.
- `hk.pkl` runs the platform-independent steps and the Swift linters in `pre-commit`. Its `pre-push` hook runs `mise run pre-push` only when a pushed commit touches Swift sources, the layer's Objective-C++ sources or headers, `Config/`, `project.yml`, `mise.toml` or `scripts/build-mega-sdk.sh`. `mise run check` and the Check workflow's Linux job keep running only the platform-independent steps. The Check workflow's `swift` job on `macos-26` runs `mise run check-swift` for pull requests, and a small Linux job skips it when the diff touches no Swift source, Package file, `project.yml`, `Config/`, `mise.toml` or Swift lint config. `mise run mega-sdk` builds the pinned MEGA SDK into the shared cache and links `vendor/megasdk`. Pre-push and `mise run sdk-tests` run it first, and a cached pin links in seconds, because the layer, the CLI and the SDK suite cannot build without it. It is not a gate of its own; `mise run sdk-tests` is the SDK suite's gate at merge.
- The hosted `swift` job runs only the logic suite and the two Swift linters. The Personal Team certificate, the enabled Drives and the test accounts' keychain items exist only on this Mac, so the SDK, extension, live and Finder checks stay local.
- swift-format owns layout. SwiftLint runs with its layout rules off (`opening_brace`, `trailing_comma`, `vertical_whitespace`, `line_length` and the like). It starts from its defaults and adds `force_unwrapping`, `implicitly_unwrapped_optional`, `unhandled_throwing_task`, `unowned_variable_capture`, `weak_delegate`, `fatal_error_message` and `async_without_await`. `swiftlint analyze` runs `unused_import` and `unused_declaration` from the `mise run gate-full` build's compiler log.
- The Finder visual checks take over a Finder window on the user's screen, which is why they run only at the merge and release gates. Finder keeps old badges until a window reopens, so each check closes and reopens the window first.
- An SDK bump runs the whole SDK suite and every live scenario (ADR-0009).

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

CONF-10 and CONF-13 ran live on 2026-11-06 (`build/live/2026-11-06T19-02-54Z-live`):

- CONF-10: the working-set signal was held while `kumo-mega add` put
  `conflict-3F557879.txt` on MEGA and the store held it as `c4360c3f5e118cd6`.
  The Mac's copy was then written into the Drive. fileproviderd bounced the
  **Mac's file** to `conflict-3F557879 2.txt`, and the retry uploaded under that
  name: the store and Finder held it there, `kumo-mega list` held both files,
  `versions` printed one Version for each, and MEGA's item kept its name and
  handle with no `update-item`. The earlier attempts renamed MEGA's item
  instead; the run at `build/live/2026-11-06T18-09-20Z-live` has those
  `bounce-item` and `create-item ... orig-name` lines, and the fixed retry is
  the one that uses the system's free name.
  The retry carries the **original** name, not the bounced one. On
  `build/live/2026-11-06T21-08-55Z-live` (`d83a435`, CONF-10 passed) the window
  log shows `extension received a create … name=conflict-<hash>.txt` at
  23:09:18.268, then `app sent collision` (23:09:18.307), then the same create
  again with the original name (23:09:18.324). Kumo uploaded under
  `conflict-<hash> 2.txt` (`Transfer (UPLOAD) starting`, 23:09:18.355). Its
  completion `c{15}B 2.txt` was applied to the Mac's file
  (`FS snapshot mutation: update … n:"c{15}B 2.txt"`, 23:09:18.966). So the
  retry needs `collided` and the free-name plan. `91fa237` had neither, so the
  original-name retry collided on MEGA's own node again
  (`app sent collision … identifier=b9e41a11a7ce342a` in
  `build/live/2026-11-06T18-09-20Z-live/kumo-dev.log`), and fileproviderd then
  bounced that node (`bounce-item(bounced:<b9e41a…>` in its window log). The
  `2f43ca9` commit message says the retry carries the bounced name. That was
  wrong, and this paragraph replaces it.
- CONF-13: `merged-117616F3` merged under the MEGA folder's identifier
  `bff1e9bea5a997d2`; MEGA held `mega.txt` with its original handle and one
  Version, and `local.txt` beside it.

CONF-11 ran live on `build/live/2026-11-06T21-06-23Z-live`, on `d83a435` (the
save rename of CONF-15 included). All three pairs reached the store, and Finder
showed both items of each: one of each pair bounced on disk (`Case-… 2.txt`,
`café-… 2.txt`, `duplicate-… 2.txt`). MEGA held both names and handles, which
`kumo-mega list` checked by bytes. The store rows kept MEGA's names, and nothing
changed on disk after a 5 s wait. Each pair's Finder rename reached the store and
MEGA with the same identifier and handle, and the other item stayed untouched
(`modify received … flag=true flag=false flag=false` at the rename, in the
window log). The first save of each exposed file renamed it to a free name
first (CONF-15); a second save of the same file was an ordinary Version. A
control placeholder that no clash touches also took a Version. Earlier runs:
`build/live/2026-11-06T20-38-44Z-live` passed all three pairs before the CONF-15
rename (`d0ae907`), and `build/live/2026-11-06T20-18-13Z-live` failed at the
first edit, because a write to a placeholder waits for its contents. The
harness now reads a placeholder and waits for `isDownloaded` before the write
(`materialize`, LiveTests/NameCollisionLiveTests.swift).

Run `build/live/2026-11-07T00-36-00Z-live` (`5d57e94`, `CONF,MOVE,UPLOAD`) failed
CONF-11 at the normalization pair, and the cause was a harness race. Its on-disk
snapshot listed the second item as `temporary-E30462ED.txt` while MEGA already
held `café-FE855D46.txt`, so the harness took that item for the local one. By
the time `checkFinderRename` renamed it, the file had moved on, and the app
answered `NSCocoaErrorDomain 4`, the source does not exist
(`kumo-dev.log`, 02:40:22). The harness now waits for the on-disk names to hold
still for three seconds before it reads the local item, and each pair records
its own failure, so the other pairs still run.

That run's window log was deleted by the runner's secret check.

MOVE-2 also failed once in that run, with `b020452378d81336 never reached the
Trash` (`EditLiveTests.swift`). Its window log is gone, so the cause is
unexplained. The later runs on `4dcc268`, `build/live/2026-11-07T06-11-10Z-live`
and `build/live/2026-11-07T06-21-07Z-live`, passed MOVE-2. This is recorded as
a single unexplained failure, not as a fix.

Fetch times in that run, from `kumo-dev.log`: `fetchContents` answered 02:39:31.662
and the download finished at 02:39:32.003 for the control (0.34 s); the clash
files took 0.28 s and 0.40 s (02:39:51 and 02:39:57). No `reqstat` retry (CURLcode
90) falls between 02:39:31 and 02:39:58. The retries cluster at 02:36 to 02:38,
during earlier tests. The 240 s allowance in `materialize` was not used.

A real Finder rename was not performed on this run. The Mac's screen was locked
(`CGSSessionScreenIsLocked` true), so the rename was refused, and Kumo cannot
drive Finder until the user unlocks it. The debug `changeItem` rename is not a
Finder rename. Its only evidence is the system's `modifyItem` with `.filename`
set (`modify received … flag=true flag=false flag=false`, run
`build/live/2026-11-06T21-06-23Z-live`). A rename made in Finder itself is
untested.

On the SDK, MEGA stores a name in NFC: an NFD upload is stored as NFC, so the
normalization pair is an exact-name pair on MEGA, which is why both live names
print as `café-…`. MEGA-20 records which node each Version replaces. Every upload carries
its own bytes, so the SDK cannot take it for a duplicate. The `sdk-tests` run on
`4dcc268` (gate log `20261107T060620Z-98deb7b861ec`) gave, for each row, two
Versions per account, one per member:
- case: the named member in all four.
- normalization: the named member in three of four. The first account's
  member 0 replaced the other member.
- exact: the named member in one of four. The other member in three.

At most one member was replaced in every row. The normalization and exact pairs
carry one name on MEGA, so the name does not say which member a Version replaces,
and the cause is unknown. The contract asserts only that one member is replaced
for those rows. CONF-15 renames the saved file before its upload, so a save does
not reach the other member.

The earlier table (`3bbce73`) uploaded identical bytes. Its refusals and its
case rows measured the SDK's duplicate detection, not the landing rule. The fake
keeps each spelling as sent, so it cannot hold an exact pair, and its
normalization member lands on the first matching node. The contract asserts
only what each row can show.

FEED ran live on this branch's head and on `092de8f` on 2026-11-06. Head
(`build/live/2026-11-06T18-50-36Z-live`) and base
(`build/live/2026-11-06T19-33-38Z-live`) both passed FEED-1, FEED-2, FEED-3,
FEED-4, FEED-5 and FEED-14; the CLI add reached Finder in 0.09 s on head and
0.45 s on base. The second-writer feed therefore works on both, so the missing
CONF-11 rows were the test's own path bug, not the environment, and no forced
reload belongs in these scenarios.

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
| UPLOAD-5 | The default number of upload slots | Live |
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

UPLOAD-5 measured 2026-11-01: with `NSExtensionFileProviderUploadPipelineDepth` absent from the extension's Info.plist, eight 8 MB files placed at once ran at most 4 uploads at a time (`build/live/2026-11-01T05-52-05Z-live/kumo-window.log`). The system's default is 4, and Kumo sets 4 explicitly; the download depth stays 8.

UPLOAD-3, UPLOAD-4 and UPLOAD-18 ran live on 2026-11-04. Kumo Dev's `setUploadSpeed` command caps the SDK with `setMaxUploadSpeed`; the pinned SDK's native transfer ignored that cap in these runs, so the debug command also pauses and resumes uploads on a 10-second duty cycle, compiled out of release builds. The upload still reported progress inside Kumo's 30-second stall rule.

- UPLOAD-4 (`build/live/2026-11-04T11-12-30Z-live`): a 256 MB file at 128 KB/s ran for 2724.7 s without an interruption. The system neither failed the call nor fetched the file again, so a slow upload that keeps reporting progress is fine.

- UPLOAD-3 (`build/live/2026-11-04T17-03-46Z-live`): a 64 MB file at the 1 MB/s throttle kept its create call open. Saving the file again blocked the write until the first call ended (130.6 s after the first observation), then the second, smaller content became the current Version. The row and `kumo-mega list` held the second bytes; the first save was never replaced while its call was open.
- UPLOAD-18 (`build/live/2026-11-04T17-03-46Z-live`): a 128 MB upload was throttled until `uploadStates` last saw 1,310,720 bytes, then Kumo Dev was quit through its own quit path. The extension started it again (a new pid answered within 0.6 s; the extension logged `app relaunched for an open upload`). `uploadStates` reported the SDK resumed at the same 1,310,720 of 134,217,728 bytes, and the upload committed at handle `000003bc59563c72` without starting from zero.

UPLOAD-17 and the Quit wording were observed in Kumo Dev on 2026-11-04 while a 256 MB upload ran (`build/live/2026-11-04T11-12-30Z-live`):

- `pmset -g assertions` listed `pid 96207(Kumo): … PreventUserIdleSystemSleep named: "Kumo is uploading a file to MEGA"` (`pmset-during-upload.txt`), and the assertion was gone once the upload finished (`pmset-after-upload.txt`).
- The Quit dialog read "Quit Kumo Dev? … Kumo Dev will start again to finish 1 unfinished upload." (`quit-dialog.txt`, `quit-dialog.png`). Choosing Keep Running left the upload running.

UPLOAD-1 and UPLOAD-2 ran live on 2026-11-01 (`build/live/2026-11-01T11-25-50Z-live`). A Kumo Dev-only debug command arms the next rename or move of an item to apply another name or existing parent on MEGA and return it, so each run proves what the header leaves open:

- UPLOAD-1: the rename asked for `upload1-FA7BC3B8.txt-asked.txt`, the armed answer was `upload1-FA7BC3B8.txt-returned.txt`, and Finder moved the file to the returned name. The old path was gone, `evaluate` reported the returned name and the item's identifier, and `kumo-mega list` showed MEGA holding the returned name.
- UPLOAD-2: the move asked for `asked-47A393/`, the armed answer was `hidden-28A198/target-36356E/`, a folder the test CLI created under a folder no Finder window had opened. Finder moved the file into that parent on disk, the store row named it, and `kumo-mega list` showed MEGA holding it there.

After an upload the system propagates the local modification date as a `modifyItem` with no content. Kumo acknowledges it with its own row and no second upload, and a rename or move without content applies on MEGA (UPLOAD-8, MOVE-1).

### MOVE: renames, moves and the Trash

From [Renames, moves and the Trash apply on MEGA](https://github.com/ranokay/kumo/issues/65), ADR-0005 and ADR-0012. MEGA's Rubbish Bin is the Drive's Trash: the working set and the Trash enumerator list its direct children, and only a delete inside it deletes for good.

| ID | Scenario | Layers |
|---|---|---|
| MOVE-1 | A rename and a move in Finder apply on MEGA, keep the item's identifier and handle, and Finder shows the name and parent the completion returned | Logic, SDK, Live |
| MOVE-2 | A move to the Trash moves the item to the Rubbish Bin, the working set and the Trash enumerator list it, and a move out of the Trash restores it on MEGA | Logic, Extension, SDK, Live |
| MOVE-3 | `rm` and Delete Immediately outside the Trash move the item to the Rubbish Bin; only deleting from the Trash deletes it for good, descendants included | Logic, Extension, Live |
| MOVE-4 | A rename, move, trash or bin-delete MEGA hasn't answered in 10 seconds fails its call with `serverUnreachable` while the request carries on | Logic |

MOVE-1, MOVE-2 and MOVE-3 passed live on 2026-11-01 (`build/live/2026-11-01T11-25-50Z-live`): a rename and a move in Finder, a move to the Trash that reached the Rubbish Bin, a move out of the Trash through fileproviderd that restored it, an `rm` that moved an item to the bin, and a delete from the Trash that deleted it for good. Each was checked with `kumo-mega list` or `kumo-mega rubbish`. The Finder check used `rm` and Option-Cmd-Delete on an already-trashed item. Delete Immediately **outside** the Trash was not run in real Finder; the live test covers that case through `FileManager.removeItem`, which reaches the same `deleteItem` call.

Finder in the real UI enables **File > Put Back** for Kumo's trashed items because they report `.allowsTrashing`; without that bit the menu item is greyed out (`docs/research/put-back.md`). A real Finder Put Back on 2026-11-04 issued `modifyItem` with only `parentItemIdentifier` changed and the original folder as the parent, and the app moved the item on MEGA; `kumo-mega list` then showed it back under `Kumo tests` and `kumo-mega rubbish` no longer held it. The same move out still arrives through fileproviderd when a caller moves an item out of the Trash; MOVE-2 drives that call from the domain's Trash folder.

The other two calls were made in the real Finder on 2026-11-01. Cmd-Delete on `/Kumo tests/finder-check/budget.csv` arrived as `app received socket request answer=modify` and `app changed an item … flag=true`, and `kumo-mega rubbish` then listed the file with its handle under the Rubbish Bin. Option-Cmd-Delete on that trashed item, confirmed in Finder's alert, arrived as `app received socket request answer=delete` and `app deleted an item for good`, after which `kumo-mega rubbish` no longer listed it. The app log lines are in `/usr/bin/log show --info --predicate 'subsystem == "dev.ranokay.kumo.dev"'` around 13:31 and 13:48.

### TRANSFER: Pause and Cancel

From ADR-0013.

| ID | Scenario | Layers |
|---|---|---|
| TRANSFER-1 | Ending a system-requested fetch with `NSUserCancelledError` leaves no error badge on the item | Live |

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

### ACCOUNT: signing in and out

From [How do agents test Kumo without File Provider Testing Mode?](https://github.com/ranokay/kumo/issues/20), whose manual checklist ADR-0007 moved to live runs once Kumo Dev's Drives arrive enabled, and ADR-0010.

| ID | Scenario | Layers |
|---|---|---|
| ACCOUNT-1 | Remove the second test account with an upload unfinished: the warning, a preserved folder, MEGA untouched. Then add the account back. | Live |
| ACCOUNT-2 | Sign Out and sign back in | Live |
| ACCOUNT-3 | The first launch shows the sign-in window; a wrong password shows an error and stores no Session, item store or Drive | Logic, Live |
| ACCOUNT-4 | Relaunching resumes each Account from its Session without the password or the sign-in window | Logic, Live |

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
| STREAM-1 | The range each partial call returns | Logic |
| STREAM-2 | A read-ahead per reader, up to 4 per file | Logic |
| STREAM-3 | A call for a range past the end of the file | Logic |
| STREAM-4 | Landing the fetched bytes once a reader stops | Logic |
| STREAM-5 | A partial call at the Download limit | Logic |
| STREAM-6 | One file read by two readers at once | Live |
| STREAM-7 | A POSIX reader streams a large file from MEGA through `fetchPartialContents`, untested until Kumo Dev runs it | Live |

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

## Measured once

Each runs once, in the build ticket for its feature, and its result goes into a research note. None is a test.

| ID | Measurement | Source |
|---|---|---|
| MEASURE-1 | How often the two halves of a new version arrive more than 1 second apart | [#15](https://github.com/ranokay/kumo/issues/15), ADR-0004 |
| MEASURE-2 | On macOS 27, whether `.downloadEagerlyAndKeepDownloaded` downloads a folder's tree without Kumo's requests | [#17](https://github.com/ranokay/kumo/issues/17) |
| MEASURE-3 | Whether `requestDownloadForItem` on a file brings in parent folders that haven't been enumerated | [#17](https://github.com/ranokay/kumo/issues/17) |
| MEASURE-4 | Whether a sandboxed extension reaches the sandboxed app over a Unix-domain socket in the app group under Personal Team signing | [#13](https://github.com/ranokay/kumo/issues/13), ADR-0002 |
| MEASURE-5 | How APFS on the Drive's volume folds names, including case, normalization and the pairs in [apfs-name-folding](research/apfs-name-folding.md) | [#67](https://github.com/ranokay/kumo/issues/67), ADR-0005 |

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
| MAN-2 | Install the release build, then open and save one file in your own Drive. Kumo Dev has a different bundle ID and app group, so this is the only check of the release build's signing and container. | ADR-0007 |

## Left to the build

- `waitForStabilization` works for a Personal Team signed app. Measured 2026-10-30 on macOS 27.2 (26B5091g) with Kumo Dev signed by `Apple Development: apple@ranokay.com`, no provisioning profile: the live suite's `waitUntilStable` answered in 0.44 s, and the app logged `drive stabilized id=06ea9fe1-7395-430d-b204-da6106d4c31c` (`build/live/2026-10-30T09-24-20Z-live/kumo-window.log`). Live waits call it with a timeout, then wait Kumo's pending work, and fail at the timeout; the runner does not poll.
- The extension class runs in a test process outside fileproviderd (measured 2026-10-29). `KumoExtensionTests` instantiates `KumoFileProviderExtension` under `xctest`, lists a folder and looks up an item from a temporary store, so the Extension layer stays and its suite runs in the `mise run gate-full` merge gate.
- Kumo Dev's bundle ID is `dev.ranokay.kumo.dev`. Its app group is `2W2K6387KJ.group.dev.ranokay.kumo.dev`; the socket and item store live in that group, and its keychain service is `dev.ranokay.kumo.dev.session`.
- `.swiftlint.yml` turns off the layout rules swift-format owns (`closing_brace`, `closure_parameter_position`, `colon`, `comma`, `control_statement`, `empty_enum_arguments`, `empty_parameters`, `empty_parentheses_with_trailing_closure`, `leading_whitespace`, `line_length`, `opening_brace`, `return_arrow_whitespace`, `statement_position`, `trailing_comma`, `trailing_semicolon`, `trailing_whitespace`, `vertical_parameter_alignment`, `vertical_whitespace`), adds the seven opt-in rules above, and runs `unused_import` and `unused_declaration` from the `mise run gate-full` compiler log. It keeps SwiftLint's default metrics: `file_length` 400/1000, `function_body_length` 50/100, `type_body_length` 250/350, `cyclomatic_complexity` 10/20, `function_parameter_count` 5/8, `nesting` 1/2 and `large_tuple` 2/3.
- MEGA-10 cancels the first test account's 602 MB `/Videos/large-test-pattern.mp4`, because a cancel needs a download still running. `kumo-test-mega-2` has no file large enough (its largest sample is 183,681 bytes), so the SDK suite runs MEGA-10 against the first account only, and the fake suite runs it against the first account's fixture. MEGA-9 runs against both accounts.
- `mise run check` runs only the platform-independent steps, and the Check workflow's Linux job calls it. `mise.toml` marks the macOS-only tools with `os = ["macos"]`, so the Linux install skips them; the Check workflow's `swift` job runs `mise run check-swift` on `macos-26`. The fast local gate is `mise run pre-push`, and the merge gate is `mise run gate-full`.
