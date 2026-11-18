# Streaming part of a large file through File Provider

Tested on 2026-10-24 on macOS 27.2 (26B5091g) with the throwaway prototype in `prototypes/fp-partial/` on the branch `prototype/fp-partial-content`. The prototype is a Personal Team signed Drive over a fake cloud with no MEGA. It implements `NSFileProviderPartialContentFetching` and logs every call: the range the system asked for, its alignment and options, the range the extension returned, timings, fetches in flight and cancellations. A non-sandboxed probe reads a Drive's file with `pread` and reports bytes on disk without downloading anything. The readers were `pread`, `dd`, `cat`, mpv 0.41.0, IINA 1.5.0, VLC 3.0.24 and QuickTime Player 10.5, driven from the shell, AppleScript and mpv's IPC socket. Each result comes from one run on one Mac. The branch's README has the steps, logs and screenshots. What Kumo does is decided in [How does Kumo stream part of a large file, and what stays on disk?](https://github.com/ranokay/kumo/issues/42) and ADR-0018. What a MEGA stream costs is in `mega-streaming.md`.

## How the extension answered

The extension's policy decided how much a call returned:

- `exact` returned the requested range rounded out to the alignment.
- `ahead:<MiB>` added that much after it.
- `whole` returned the whole file.
- `stream:<MiB>` simulated a read-ahead in Kumo's app. Each file kept up to 4 regions, one per reader, each growing at the fake cloud's rate toward that many MiB past the last range asked for in it. A call waited only until its own range was in, then returned everything from its start to the end of its region.

"MEGA-like settings" means 400 ms before each fetch's first byte and 3.7 MB/s, the first-buffer time and per-stream rate measured in `mega-streaming.md`. The video `camera.mov` is 578 MiB of H.264 1080p at 20 Mbit/s with its index at the end, as a camera writes it. `web.mp4` is 175 MiB at 12 Mbit/s with its index at the start.

## Which reads call `fetchPartialContents`

- POSIX reads did: `pread`, `dd`, `cat`, mpv, IINA and VLC. Every call had no requesting executable, `isFileViewerRequest` false and `isSystemRequest` false.
- QuickTime Player opened `camera.mov` with one `fetchContents` for all 578 MiB and played nothing until it arrived: 161 s at 4 MB/s, with an empty dark window meanwhile ([after the download](https://github.com/ranokay/kumo/blob/prototype/fp-partial-content/prototypes/fp-partial/evidence/01-quicktime-after-whole-download.jpg)). Quick Look, the preview pane and gallery view do the same (`fp-thumbnails.md`).
- `requestDownloadForItem(withIdentifier:requestedRange:)` from the app arrived as `fetchPartialContents` for that range, from fileproviderd, as a system request. Its completion came as soon as the fetch ended, within 10 ms for a fast fake cloud.

## What the system asks for

- The system does no read-ahead of its own. Each read became one call for exactly the bytes read, rounded to a 16 KiB alignment: 16 KiB at a time for `cat`, a few KiB for VLC, 64 KiB to 1 MiB for mpv and `dd`, and 1 byte became 16 KiB.
- Each call costs the reader about 650 ms more than the extension takes. fileproviderd finished its work about 40 ms after the extension answered, then released the reader about 600 ms later. With an extension that answers in 10 ms, `dd` read at 99 KB/s in 64 KiB blocks and 1.5 MB/s in 1 MiB blocks, and `cat` at 25 KB/s.
- The first fetch of a fully dataless file came with `strictVersioning` off. Every later one had it on.
- Players read the start, then the index: mpv, IINA and VLC read `camera.mov`'s last 200 KiB right after its first 128 KiB. A seek jumped straight to the target's offset.
- IINA read each file with two readers at once: playback from the start, and a second that stepped through the file about 6 MiB at a time, likely for its seek bar's thumbnails (inference).
- Fetches of one file ran one at a time. Twelve reads of one file at once became twelve calls in a row, and the last reader waited 61 s behind 5 s calls. Fetches of different files ran side by side, and partial fetches shared the Drive's 8 download slots with whole ones: of 14 files read at once, 8 fetches ran and 6 waited for a slot.

## What a larger range does

- The system accepted any aligned range that covered the request and kept all of it on disk. Reads inside it called nothing and returned in 0 ms. With 8 MiB read-ahead, 16 MiB read in 64 KiB blocks took 2 calls instead of 256.
- A call's bytes reach the reader only when the call completes, so a larger range delays the read that asked for it. At MEGA-like settings with `ahead:16`, mpv started after about 7 s and stalled every 6 to 7 s of video, because each 16 MiB took 5 s and the next call came only when mpv reached it.
- With `stream:16` at the same settings, mpv started `camera.mov` after about 4 s and played 25 s without stalling. A seek to 2:00 resumed in 2 to 3 s, and a seek back to 0:30 in about 2 s. Later calls took 10 to 25 ms each. VLC played the same way, with calls returning 2 to 9 MiB each, and resumed within 2 s of a seek to 2:30.
- With `exact`, mpv never left 0:00 in 25 s at MEGA-like settings, nor with an instant fake cloud.

## Two readers in one file

- A request that arrived while fileproviderd was recording the previous fetch of the same file failed inside fileproviderd with `libfssync.MaterializationError 3 "materializationFailed"`, without calling the extension. fileproviderd then dropped the file's partial state and asked for the whole file with `fetchContents` as a system request ([log](https://github.com/ranokay/kumo/blob/prototype/fp-partial-content/prototypes/fp-partial/evidence/fileproviderd-materialization-failed.log)).
- It happened to IINA in both runs, 27 s and 8 s after it opened the file, with `stream:16` at MEGA-like settings. In the second run, which kept a region per reader, playback froze at 4.3 s while the whole file downloaded. The first run kept one region per file, so IINA's two readers kept replacing each other's region and playback crawled even before the failure ([screenshot](https://github.com/ranokay/kumo/blob/prototype/fp-partial-content/prototypes/fp-partial/evidence/02-iina-one-region.jpg), at 3.6 s). Quitting IINA cancelled the whole download at 574 of 578 MiB.
- Two `dd` processes reading one file hit it on the first try with an instant fake cloud, twice, and once in three tries with `stream:16`. The readers failed with `ETIMEDOUT`. Once, fileproviderd finished the whole download in 296 ms and still left the file dataless.
- Two `dd` processes with `ahead:4` at 400 ms per call, mpv alone, and mpv plus 12 `requestDownloadForItem` ranges did not hit it. Neither did one `dd` plus 30 back-to-back ranges requested by the app (67 calls).

## What stays on disk, and how it shows

- Fetched ranges stayed on disk. Reading one again called nothing and returned in 0 ms. Only a fully downloaded file joined the materialized set. A partly downloaded one never did.
- Finder showed a partly downloaded file with the cloud icon, like a Placeholder ([screenshot](https://github.com/ranokay/kumo/blob/prototype/fp-partial-content/prototypes/fp-partial/evidence/04-finder-partial-files.png)). `fileproviderctl evaluate` reported `isDownloaded = 0` and `isMostRecentVersionDownloaded = 0`. Only `fileproviderctl dump` said `content:partial`.
- The file kept the dataless flag while partly downloaded, and `lseek(SEEK_DATA)` with downloading turned off failed with `EDEADLK`, so the probe could report bytes on disk but not which ranges.

## Remove Download, new versions and Keep Downloaded

- `evictItem` on a partly downloaded file removed every range (48 MiB to 0).
- A new version removed every range at the signal, with no `evictItem` from the app. The next read asked for the new version with `strictVersioning` off. While mpv played the file, its next read failed with "Operation not permitted", no fetch was made, and mpv ended as if the file had ended.
- Keep Downloaded on a partly downloaded file made the system ask for the whole file with `fetchContents`, as a system request. The ranges already on disk weren't reused.

## Failures and cancellations

- `serverUnreachable` and `insufficientQuota` failed the read with `ETIMEDOUT`, and `notAuthenticated` with `EAUTH`, about 100 ms after the call. The first time, the system retried a failed fetch at once, so an error on one try went unnoticed ("fails once"). After `notAuthenticated` and `versionNoLongerAvailable`, the retry was a whole `fetchContents`. Later reads of the same files failed after about 600 ms with one call each.
- `cannotSynchronize` failed the read with `ETIMEDOUT` after 609 ms, with no retry.
- A fetch that never answered held its reader 308 s, then the reader got `ETIMEDOUT`. The system never cancelled the call.
- When the reader quit, the system cancelled its fetch in the same millisecond: a 16 MiB `pread` killed after 3 s, and IINA's whole-file fallback when IINA quit.
- mpv opening `camera.mov` while its index read was refused failed with "moov atom not found… Failed to recognize file format". mpv playing into a refused range played what was on disk, waited, then stopped with "partial file … error reading packet: Operation not permitted" and "End of file".
- QuickTime opening a refused file showed "The document "unreachable.mov" could not be opened. Your device couldn't connect to the server. There may be a problem with the server or network." ([screenshot](https://github.com/ranokay/kumo/blob/prototype/fp-partial-content/prototypes/fp-partial/evidence/03-quicktime-server-unreachable.png)). Through AppleScript, with its Open panel showing, it showed nothing.
- A read past the end of a Placeholder still called the extension, with a range starting past the end. Returning a zero-length range failed the read with `ETIMEDOUT` and left fileproviderd retrying a failing `update-item` job (`EINVAL`, "cannotMaterialize") for that file. Every later read of the file failed in about 620 ms without a call, through a working-set signal and `evictItem`, until a new version cleared it. Returning the file's last 16 KiB block instead, which doesn't cover the request, made the read return 0 bytes, as it does for any file, and later reads worked.

## Kumo Dev's runs (2026-11-18)

- Two `dd` readers of one fresh 80 MiB file at 1 MiB and 60 MiB, started together: the extension was called for both readers' early ranges and served 4 MiB answers. fileproviderd then failed one reader with `Operation timed out` and asked the extension no further question for it; there was no `fetchContents` fallback and no `materializationFailed` in the window (`build/live/2026-11-18T08-09-35Z-live`, `2026-11-18T08-11-08Z-live`). The other reader got its 4 MiB in some runs (`2026-11-18T08-13-08Z-live`, `2026-11-18T11-45-55Z-live`); in others both readers failed with `Operation timed out` and a later single read of the same file failed too, until the file was left alone (`2026-11-18T11-54-38Z-live`). Kumo then began presenting the item version the system asks for while it matches (`Extension/PartialContentsForwarding.swift`, 2026-11-18), so successive matching answers no longer differ; under strict versioning a mismatch is refused, and otherwise the current version is served and presented. With that, the post-fix runs of 2026-11-18 printed 2 of 2 concurrent readers finished once (`build/live/2026-11-18T17-08-55Z-live`, since deleted with the other build output), 1 of 2 once (`build/live/2026-11-18T18-30-22Z-live`), and 0 of 2 in `2026-11-18T17-11-14Z-live`, `2026-11-18T17-33-25Z-live`, `18-37-00Z-live`, `18-40-18Z-live` and `18-43-40Z-live`). Every failing run's answers presented exactly the requested version (for example content `3030…3139…`, metadata `44ae…`, size 83886080 in `2026-11-18T17-11-14Z-live`) and fileproviderd's own `update-item` for the item then ended `cannotMaterialize`. The system also asked for the whole file (`fetch-content … why:materialization|itemChangedRemotely`), and Kumo's `fetchContents` failed it with `could not clone …/Downloads/<domain>/<item>: errno 2` (`2026-11-18T19-43-49Z-live`, `20-08-24Z-live`, `20-12-05Z-live`). So this macOS 27.2 build still fails one or both concurrent readers after Kumo answered; the prototype falls back to a whole fetch, and Kumo's attempt at that fallback fails its clone. Three further attempts on 2026-11-18 did not make it reliable. The extension copying just the answered range into its `temporaryDirectoryURL` instead of the app's clone finished both readers in 0 of 2 in `2026-11-18T19-43-49Z-live` (before the copy's log line) and in 2 of the 4 runs that log the copy (`19-48-25` 2, `19-52-35` 0, `19-56-39` 2, `19-59-52` 0). Adding the moving `Progress` the prototype uses finished both in 3 of 5 (`20-04-12` 2, `20-08-24` 0, `20-12-05` 0, `20-16-03` 2, `20-19-33` 2). The prototype itself at MEGA-like latency on this Mac, in its 22:24–22:28 session, finished both in run q3 only: q1 failed, q2 failed, q3 passed, q4 failed, q5 failed, and a later run s1 passed. With an instant fake cloud, `stream:16` and `blob.bin` at 1 and 60 MiB, it finished both in r1–r5, 5 of 5 (a different setup from the earlier instant-cloud failures in this note). Each Kumo run's `STREAM-6` lines are in its `build/live/<id>/stream6-summary.txt`. The prototype's failing readers got the same `ETIMEDOUT`; in one run fileproviderd then asked for a whole `fetchContents`, which the prototype serves at the Drive's rate, while Kumo's `fetchContents` fails to clone the missing staging file. The failure therefore does not follow from the partial answer alone; the whole-file fallback reaches Kumo and its clone of the missing staging file is the next lead. STREAM-6 asserts that outcome (both readers must reach the extension, a failure must be that ETIMEDOUT, a finished reader gets its bytes) and prints how many finished.
- Remove Download on a partly materialized file while materialization work is in flight leaves fileproviderd failing `requestMaterialization` with POSIX 22 (`libfssync.VFSFileError 33`) for every later read, 16 times in one window, with no extension call for them; `mise run live-reset` clears it. In `2026-11-18T07-30-11Z-live` a landing request for another file was issued 0.4 s before the sample video's `evictItem`. STREAM-7 now evicts about 28 s after the last call, before the read-ahead's 30-second idle stop: the landing request then lands on the evicted item (`2026-11-18T18-43-40Z-live`), the item stays dataless (`isDownloaded = 0`), and the re-read still streams 1 MiB through `fetchPartialContents` at 20:44:33.4. The app-side landing fetch is answered in about 70 ms, so no test yet evicts between the landing request and its answer.

## Not observed

- ~~A real MEGA stream behind `fetchPartialContents`.~~ Observed on 2026-11-18 with Kumo Dev: a POSIX reader and mpv streamed the 602 MB sample video from MEGA through `fetchPartialContents`, and the run log is `build/live/2026-11-18T04-16-36Z-live` (STREAM-7). The fake cloud's rate and latency still stand in for a slow or lossy link in the logic tests.
- What makes the two-reader failure more or less likely, beyond the runs above, and whether macOS 26 has it.
- Apps that read through file coordination other than QuickTime, Quick Look and Finder's previews, such as Preview with a large PDF.
- What Finder shows while a partial fetch runs, and Finder's menu items for a partly downloaded file.
- Whether ranges survive a restart of the Mac.
- macOS 26. This Mac runs macOS 27.2.
