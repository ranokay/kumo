# What the live runs showed

The dated results of Kumo Dev's live runs and of the checks made in the real Finder, moved out of `docs/testing.md` on 2026-11-11 so that file holds the rules and the scenario tables. Each paragraph is as it was written when the run was made, and names its run folder under `build/live/`, which is not in git. The commits they name are on `main`'s history or were squashed into the PR that carried the scenario.

## CONF: name collisions and names that clash on the Mac

From the runs for [Name collisions with MEGA, and names that clash on the Mac](https://github.com/ranokay/kumo/issues/67).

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

### Moves and deletions on both sides

From the run for [Moves and deletions on both sides never discard an edit](https://github.com/ranokay/kumo/issues/69).

CONF-7 and CONF-8 passed live on 2026-11-14 (`build/live/2026-11-14T21-39-35Z-live`, and
`2026-11-14T20-32-20Z-live`, `19-45-31Z-live`, `19-19-40Z-live` and `18-32-35Z-live`):

- CONF-7, a save against a permanent deletion. A folder and the file inside it
  were placed through the app, `upload-commit` held the Mac's save, and
  `kumo-mega remove` then deleted the folder and the file for good. Releasing
  the save answered its call with `noSuchItem`, and fileproviderd sent the
  edited file back as a create:
  `extension received a create identifier=b6b1497d7288e942 name=conf7-39ED710E.txt flag=false flag=true`
  (`kumo-window.log:2178`). Kumo reused the deleted identifier and re-created
  the folder at its path. The store row, `kumo-mega list` and `download` all
  showed the Mac's bytes at the original path, and `versions` showed the
  re-upload is a new file, not a Version of the deleted node. The create's
  template is the deleted item's identifier and its parent is the deleted
  folder's identifier, which is why the tombstone path (`tombstones.name` and
  `parent_identifier`) is enough to rebuild the folder. fileproviderd then also
  sends the deleted folder's own `createItem` with `.deletionConflicted`; Kumo
  answers it with the row another create already restored, or the row a second
  writer's folder has, rather than creating or merging the folder again. The
  run at `2026-11-14T21-39-35Z-live` added that case: before it, the folder's
  own create merged into the restored folder and the reappearing file could not
  be found at its path.
- CONF-7, a permanent delete after a newer Version. With the working-set signal
  held, `kumo-mega version <name> <file> --rubbish` gave a trashed file a new
  Version, and a delete from the Trash arrived with Finder's older version. The
  app answered `deletionRejected` with the row's current item
  (`kumo-dev.log:273`, `app sent refused deletion … identifier=1787aa9d2fa4c48e`),
  and the system put the item back on disk:
  `CONF-7: conf7delete-CAC1043C.txt came back as a Placeholder at …/.Trash/…`,
  and `waitForStabilization` then answered in 1.1 s. The test deleted the
  restored item from the Trash, which carried the new Version and went through.
  The six earlier runs (`2026-11-14T18-06-18Z-live` through `19-15-59`) built
  the error as a bare `NSFileProviderError.deletionRejected`, and the Placeholder
  never came back: `fileproviderctl evaluate` found nothing at `.Trash/<name>`
  for 90 s, fileproviderd kept retrying the stale delete, and the Drive's
  `waitForStabilization` went unanswered while the item stayed in the bin. The
  header says to build this code with
  `fileProviderErrorForRejectedDeletionOfItem:` so the system has the item's
  latest metadata (`NSFileProviderError.h:51-54`, `197`), and that is what fixed
  it. Signals were not the cause: a working-set signal and a `.trashContainer`
  signal were both tried without the item and restored nothing.
- CONF-8: `rm` of a folder holding `unseen-743E6F.txt`, a file the test CLI
  added so no Finder window had enumerated it, moved the folder to the Rubbish
  Bin. `kumo-mega rubbish` listed the folder, `node` still answered for the
  child with the folder as its parent, and the store kept the child's row, so
  nothing was deleted for good.

### A content edit on both sides

From the run for [Content edited on both sides becomes a Conflicted copy](https://github.com/ranokay/kumo/issues/68).

CONF-1, CONF-2 and UPLOAD-7 passed live on 2026-11-14
(`build/live/2026-11-14T13-27-39Z-live`, and the earlier
`2026-11-14T11-18-31Z-live` and `2026-11-14T09-22-26Z-live`), in the same run as
CONF-10, CONF-11, CONF-13 and the UPLOAD scenarios. Each scenario seeded a file in the run folder,
downloaded it, armed `upload-commit`, saved the Mac's edit through the app, and
then wrote another writer's Version with the runner's own client while the
staged upload was held.

- CONF-1: `conflict-51AC492C (Conflicted copy 2026-11-14 15.28).txt` kept
  identifier `37a3c76382183cb6`, and MEGA's version came back as
  `conflict-51AC492C.txt` with identifier `5422e577d923facc`. The copy's
  `kumo-mega versions` listed only its own handle, the cloud version kept its
  name and node, and `fileproviderctl evaluate` named both items.
- CONF-2: the edit made while `upload-commit` held the staged transfer was
  caught before the copy; MEGA's version `0000889e15672c93` stayed current and
  the Mac's edit became the copy.
- UPLOAD-7: a Version written right after the copy's row appeared did not
  collide. The test sampled the file on disk, `getUserVisibleURL`'s name through
  `readLocalName`, and the cloud row's first appearance: the disk showed the
  renamed file at 1794662907.6340, the name signal changed at .6449 (10.9 ms
  later), and the cloud row appeared at .6490. The earlier runs showed the same
  order (.5047/.5188/.5291 and .6899/.6995/.7070). The folder then held exactly
  `conflict-C6CA5661 (Conflicted copy 2026-11-14 15.28).txt` and
  `conflict-C6CA5661.txt`, with no bounced name. So `getUserVisibleURL` reports
  the copy's name only after Finder renamed the file, which is the signal the
  publication waits for.

## UPLOAD: when changes from the Mac complete

From the runs for ADR-0012's open questions and for [Uploads outlive their calls](https://github.com/ranokay/kumo/issues/66).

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

UPLOAD-18 ran again on 2026-11-11 and 2026-11-12, on the change that makes quit wait for every engine's shutdown ([#121](https://github.com/ranokay/kumo/issues/121)). The first version answered `applicationShouldTerminate` with `.terminateLater` and replied from a main-actor task. On `build/live/2026-11-11T20-15-12Z-live` the debug socket's `quit` was answered at 22:19:34.989 and Kumo Dev never exited: it kept sending upload progress until at least 22:20:17, and the test failed with "Kumo Dev did not quit normally". The debug socket calls `NSApplication.terminate` from a block on the main dispatch queue, and the reply task, which needs that queue, did not run while AppKit waited. That AppKit's wait leaves the main dispatch queue undrained in this case is inferred from the run, not read from a header. The second version runs the shutdowns off the main actor and replies with `CFRunLoopPerformBlock` in the common modes. On `build/live/2026-11-12T01-12-01Z-live` Kumo Dev quit, the extension started it again 0.6 s later, and the upload resumed at the same 1,310,720 of 134,217,728 bytes and committed.

That second run did not show what it seemed to. From that change until the fix on 2026-11-13, every quit of Kumo Dev aborted before any engine shut down. `applicationShouldTerminate` passed `[@Sendable () async -> Void]` from the app target, where approachable concurrency makes each closure `nonisolated(nonsending)`, to `EngineShutdown.run` in the logic package, which takes the `@concurrent` type. Swift converted the array element by element at run time (`_arrayForceCast`), the cast failed, and the app aborted with `Could not cast value of type 'nonisolated(nonsending) @Sendable () async -> ()' to '@Sendable () async -> ()'`. The crash reports from 2026-11-12 03:12 onward show it, and so does the live run of 2026-11-13 at every scenario's quit. UPLOAD-18 passed because it only waited for the process to end, and the upload resumed from the transfer cache the SDK had written while the upload ran. Both closure types now say `@concurrent`. The live runner fails a run on any crash report from Kumo Dev, and UPLOAD-18 fails on one after its own quit. On `build/live/2026-11-13T09-21-36Z-live`, with the fix, the SDK joined its threads (`~MegaClientAsyncQueue() joining threads`) before Kumo Dev exited, no crash report was written, the extension started Kumo Dev again 5.6 s after the quit instead of 0.6 s, and the upload resumed at 1,310,720 of 134,217,728 bytes and committed. Destroying the SDK client sends its internal `DELETE` request and ends the running transfer with `Access denied`, which Kumo logs as `app upload failed`. The transfer stays in the SDK's cache, and nothing else records the failure. UPLOAD-18 needs a minute since the extension last started Kumo Dev: on `build/live/2026-11-13T09-19-40Z-live`, which ran OPEN-2 just before it, the extension refused the relaunch under its one-minute limit.

## MOVE: renames, moves and the Trash

From the runs for [Renames, moves and the Trash apply on MEGA](https://github.com/ranokay/kumo/issues/65).

MOVE-1, MOVE-2 and MOVE-3 passed live on 2026-11-01 (`build/live/2026-11-01T11-25-50Z-live`): a rename and a move in Finder, a move to the Trash that reached the Rubbish Bin, a move out of the Trash through fileproviderd that restored it, an `rm` that moved an item to the bin, and a delete from the Trash that deleted it for good. Each was checked with `kumo-mega list` or `kumo-mega rubbish`. The Finder check used `rm` and Option-Cmd-Delete on an already-trashed item. Delete Immediately **outside** the Trash was not run in real Finder; the live test covers that case through `FileManager.removeItem`, which reaches the same `deleteItem` call.

Finder in the real UI enables **File > Put Back** for Kumo's trashed items because they report `.allowsTrashing`; without that bit the menu item is greyed out (`docs/research/put-back.md`). A real Finder Put Back on 2026-11-04 issued `modifyItem` with only `parentItemIdentifier` changed and the original folder as the parent, and the app moved the item on MEGA; `kumo-mega list` then showed it back under `Kumo tests` and `kumo-mega rubbish` no longer held it. The same move out still arrives through fileproviderd when a caller moves an item out of the Trash; MOVE-2 drives that call from the domain's Trash folder.

The other two calls were made in the real Finder on 2026-11-01. Cmd-Delete on `/Kumo tests/finder-check/budget.csv` arrived as `app received socket request answer=modify` and `app changed an item … flag=true`, and `kumo-mega rubbish` then listed the file with its handle under the Rubbish Bin. Option-Cmd-Delete on that trashed item, confirmed in Finder's alert, arrived as `app received socket request answer=delete` and `app deleted an item for good`, after which `kumo-mega rubbish` no longer listed it. The app log lines are in `/usr/bin/log show --info --predicate 'subsystem == "dev.ranokay.kumo.dev"'` around 13:31 and 13:48.

## CONF-12: a lost item store rebuilt, and the files on disk

From [A lost item store is rebuilt without losing edits](https://github.com/ranokay/kumo/issues/71).

CONF-12 ran live on 2026-11-15 (`build/live/2026-11-15T06-19-46Z-live`), on the change that adds `reimportItems` to the app and `.mayAlreadyExist` handling to the extension:

- `reimportItems(below: .rootContainer)` logged `reimporting the root item, dropping the database` and re-offered 63–73 items. The scan covers what the Drive's backing store had cached on disk: the root and its children, and the children of folders it knew. A materialized subfolder's own children were offered later, by the system's background disk import, which a coordinated read of that folder forces (`NSFileProviderReplicatedExtension.h:895-916`).
- The rebuilt identifiers were adopted: `fileproviderctl evaluate` on the unchanged file reported the rebuilt row's identifier and kept `isDownloaded = 1` with the same content version. The stale file's bytes and content version became MEGA's new Version, so `shouldFetchContent` alone replaced it; the app makes no download request of its own.
- An edit that was on disk and held by the system survived. It was written while the Account answered every request `serverUnreachable` (`setOffline`), so its `modifyItem` failed and the bytes stayed; after the rebuild and coming back online the re-import made the Conflicted copy (`edited-… (Conflicted copy 2026-11-15 08.20).txt`) with the Mac's bytes, and the cloud version came back under the item's name as a Placeholder.
- A call carrying an identifier from the store the rebuild replaced was answered `serverUnreachable`, not `noSuchItem`: the app logged `app refused an identifier from an earlier store identifier=0426fbd72b46ed7e` for a `modify` and a `delete` the runner sent over the extension socket. `noSuchItem` would have made fileproviderd drop the file on disk, edits included.
- Versioning off is not a chain of one: on both test accounts, replacing a file that already had a chain while versioning was off listed the earlier Version under the replacement (MEGA-22's SDK run). Kumo's re-import therefore reads the Account's setting and treats any fingerprint other than the current Version as an edit, so bytes that match a leftover Version become a Conflicted copy rather than a fetch.
- A `.mayAlreadyExist` create for a **dataless** file with no row must not be retried: answering earlier runs' leftovers left `fileproviderd`'s disk import waiting forever, which is the stall [issue #131](https://github.com/ranokay/kumo/issues/131) describes. `fileproviderctl dump` showed `i:docID(198399) create-item: … count:7 error:'NSError: FP -1005 "The file doesn't exist."'` and `disk import: yes` with `creation reason: reimportRoot`, and `waitForStabilization` never answered afterwards. The extension now answers `noSuchItem` for a dataless orphan, which drops the empty placeholder, and `mise run live-reset` clears a Drive that is already stuck.
