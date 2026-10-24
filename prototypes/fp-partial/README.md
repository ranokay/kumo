# Partial content prototype

Throwaway prototype for [How does Kumo stream part of a large file, and what stays on disk?](https://github.com/ranokay/kumo/issues/42). It is a File Provider over one fake cloud per Drive, with no MEGA, that implements `NSFileProviderPartialContentFetching` and logs every call: the range the system asked for, its alignment and options, the requesting app, the range the extension returned, how long it took, how many fetches ran at once, and every cancellation. It also logs each change to the materialized set. A non-sandboxed `probe` reads a Drive's file the way a POSIX reader does and reports what is on disk without downloading anything.

The prototype reuses the bundle ID of the switched-off prototype (`dev.ranokay.kumoproto.switchoff`), which the user had already turned on, so its Drives arrive on.

## Run

```sh
./build.sh            # makes the videos, zip and noise once (ffmpeg), then KumoPartialProto.app and probe into out/ (gitignored)
./proto.sh install    # registers the extension; run again after every build
./proto.sh add p partial@example.com
./proto.sh calls      # the extension's fetches in the last 2 minutes, or since HH:MM:SS
```

| Command | What it does |
|---|---|
| `add <id> <display name>`, `remove <id>`, `domains`, `show <id>`, `url <id> [path]` | adds a Drive over a fresh fake cloud, removes one, lists them, prints a cloud's tree, prints a path on disk |
| `policy <id> exact\|ahead:<MiB>\|chunk:<MiB>\|whole\|stream:<MiB>` | how much a partial fetch returns (see below) |
| `latency <id> <ms>`, `rate <id> <MB/s>` | the wait before each fetch's first byte and the download speed, to mimic MEGA |
| `mode <id> <path> ok\|fail:<error>\|failonce:<error>\|failafter:<MiB>:<error>\|hang\|stale` | how fetches answer for one file |
| `version <id> <path>`, `keep <id> <path> on\|off` | a new version on the fake MEGA, or Keep Downloaded's content policy, followed by a working-set signal |
| `download <id> <path> [offset length]`, `evict <id> <path>`, `materialized <id>` | `requestDownloadForItem` with or without a range, `evictItem`, and the materialized set as the app sees it |
| `probe stat\|ranges\|read …` | size, bytes on disk and the dataless flag; extents on disk; one timed `pread` |
| `mpv <path>`, `mpvcmd <json>`, `mpvget <property>…` | mpv in the background with no window, driven over its IPC socket |
| `logs`, `fplogs`, `stream`, `ext-pid`, `evaluate`, `dump` | logs and system state |

The policies:

- `exact` returns the minimal range rounded out to the alignment. Every policy answers a range past the end of the file with the file's last aligned block.
- `ahead:<MiB>` adds that much after the minimal range, and `chunk:<MiB>` rounds the range out to chunks of that size.
- `whole` returns the whole file.
- `stream:<MiB>` simulates the read-ahead Kumo's app could run with the SDK. Each file keeps up to 4 regions, one per reader. Each region grows at the Drive's rate toward a target that many MiB past the last range asked for in it. A call waits only until its own range is in, then returns everything from its start to the end of its region. A range outside every region starts a new one after the Drive's latency.

The fake cloud holds `Videos/` and a second copy in `Videos again/`, each with `camera.mov` (578 MiB, H.264 1080p at 20 Mbit/s with a 440 Hz tone, index at the end as a camera writes it), `web.mp4` (175 MiB at 12 Mbit/s, index at the start) and `clip.mov` (4.9 MiB). `Answers/` holds copies of `camera.mov` that answer with each `mode`, and `Other/` holds a 200 MB stored zip and 256 MiB of noise.

## The run

- macOS 27.2 (26B5091g), MacOSX27.0 SDK. One run on 2026-10-24 from 08:14 to 08:33 and from 12:10 to 12:32 local time.
- Readers: `pread` from `probe`, `dd`, `cat`, mpv 0.41.0, IINA 1.5.0 (installed for this run, which opened its first-launch windows once), VLC 3.0.24 (installed for this run) and QuickTime Player 10.5. QuickTime, IINA and VLC were opened with AppleScript or `open -a`, and the Mac's sound was muted while they played.
- Unlike in earlier sessions, the agent's shell could list and read the Drive's folders, so every POSIX reader ran from the shell.
- MEGA-like settings are 400 ms latency and 3.7 MB/s, the first-byte time and per-stream rate in `docs/research/mega-streaming.md`.
- The run's own mistakes: a full-screen screenshot caught the user's terminal and was deleted at once. Returning an empty range for a read past the end of two files left fileproviderd retrying a failing job on each; a new version cleared it (below).
- Evidence in `evidence/`: screenshots, `ext-stream.log` with every extension call and its time, and `fileproviderd-materialization-failed.log`. Call numbers restart when the extension restarts.

## What the prototype showed (macOS 27.2)

### Which reads call `fetchPartialContents`

- POSIX reads did: `pread`, `dd`, `cat`, mpv, IINA and VLC. Every call had no requesting executable, `isFileViewerRequest` false and `isSystemRequest` false.
- QuickTime Player opened `camera.mov` with one `fetchContents` for all 578 MiB and played nothing until it arrived: 161 s at 4 MB/s, with an empty dark window meanwhile ([after the download](evidence/01-quicktime-after-whole-download.jpg)). Quick Look, the preview pane and gallery view do the same (`docs/research/fp-thumbnails.md`).
- `requestDownloadForItem(withIdentifier:requestedRange:)` from the app arrived as `fetchPartialContents` for that range, from fileproviderd, as a system request. Its completion came as soon as the fetch ended, within 10 ms for a fast fake cloud.

### What the system asks for

- The system does no read-ahead of its own. Each read became one call for exactly the bytes read, rounded to a 16 KiB alignment: 16 KiB at a time for `cat`, a few KiB for VLC, 64 KiB to 1 MiB for mpv and `dd`, and 1 byte became 16 KiB.
- Each call costs the reader about 650 ms more than the extension takes. fileproviderd finished its work about 40 ms after the extension answered, then released the reader about 600 ms later. With an extension that answers in 10 ms, `dd` read at 99 KB/s in 64 KiB blocks and 1.5 MB/s in 1 MiB blocks, and `cat` at 25 KB/s.
- The first fetch of a fully dataless file came with `strictVersioning` off. Every later one had it on.
- Players read the start, then the index: mpv, IINA and VLC read `camera.mov`'s last 200 KiB right after its first 128 KiB. A seek jumped straight to the target's offset.
- IINA read each file with two readers at once: playback from the start, and a second that stepped through the file about 6 MiB at a time, likely for its seek bar's thumbnails (inference).
- Fetches of one file ran one at a time. Twelve reads of one file at once became twelve calls in a row, and the last reader waited 61 s behind 5 s calls. Fetches of different files ran side by side, and partial fetches shared the Drive's 8 download slots with whole ones: of 14 files read at once, 8 fetches ran and 6 waited for a slot.

### What a larger range does

- The system accepted any aligned range that covered the request and kept all of it on disk. Reads inside it called nothing and returned in 0 ms. With 8 MiB read-ahead, 16 MiB read in 64 KiB blocks took 2 calls instead of 256.
- A call's bytes reach the reader only when the call completes, so a larger range delays the read that asked for it. At MEGA-like settings with `ahead:16`, mpv started after about 7 s and stalled every 6 to 7 s of video, because each 16 MiB took 5 s and the next call came only when mpv reached it.
- With `stream:16` at the same settings, mpv started `camera.mov` after about 4 s and played 25 s without stalling. A seek to 2:00 resumed in 2 to 3 s, and a seek back to 0:30 in about 2 s. Later calls took 10 to 25 ms each. VLC played the same way, with calls returning 2 to 9 MiB each, and resumed within 2 s of a seek to 2:30.
- With `exact`, mpv never left 0:00 in 25 s at MEGA-like settings, nor with an instant fake cloud.

### Two readers in one file

- A request that arrived while fileproviderd was recording the previous fetch of the same file failed inside fileproviderd with `libfssync.MaterializationError 3 "materializationFailed"`, without calling the extension. fileproviderd then dropped the file's partial state and asked for the whole file with `fetchContents` as a system request ([log](evidence/fileproviderd-materialization-failed.log)).
- It happened to IINA in both runs, 27 s and 8 s after it opened the file, with `stream:16` at MEGA-like settings. In the second run, which kept a region per reader, playback froze at 4.3 s while the whole file downloaded. The first run kept one region per file, so IINA's two readers kept replacing each other's region and playback crawled even before the failure ([screenshot](evidence/02-iina-one-region.jpg), at 3.6 s). Quitting IINA cancelled the whole download at 574 of 578 MiB.
- Two `dd` processes reading one file hit it on the first try with an instant fake cloud, twice, and once in three tries with `stream:16`. The readers failed with `ETIMEDOUT`. Once, fileproviderd finished the whole download in 296 ms and still left the file dataless.
- Two `dd` processes with `ahead:4` at 400 ms per call, mpv alone, and mpv plus 12 `requestDownloadForItem` ranges did not hit it. Neither did one `dd` plus 30 back-to-back ranges requested by the app (67 calls).

### What stays on disk, and how it shows

- Fetched ranges stayed on disk. Reading one again called nothing and returned in 0 ms. Only a fully downloaded file joined the materialized set. A partly downloaded one never did.
- Finder showed a partly downloaded file with the cloud icon, like a Placeholder ([screenshot](evidence/04-finder-partial-files.png)). `fileproviderctl evaluate` reported `isDownloaded = 0` and `isMostRecentVersionDownloaded = 0`. Only `fileproviderctl dump` said `content:partial`.
- The file kept the dataless flag while partly downloaded, and `lseek(SEEK_DATA)` with downloading turned off failed with `EDEADLK`, so the probe could report bytes on disk but not which ranges.

### Remove Download, new versions and Keep Downloaded

- `evictItem` on a partly downloaded file removed every range (48 MiB to 0).
- A new version removed every range at the signal, with no `evictItem` from the app. The next read asked for the new version with `strictVersioning` off. While mpv played the file, its next read failed with "Operation not permitted", no fetch was made, and mpv ended as if the file had ended.
- Keep Downloaded on a partly downloaded file made the system ask for the whole file with `fetchContents`, as a system request. The ranges already on disk weren't reused.

### Failures and cancellations

- `serverUnreachable` and `insufficientQuota` failed the read with `ETIMEDOUT`, and `notAuthenticated` with `EAUTH`, about 100 ms after the call. The first time, the system retried a failed fetch at once, so an error on one try went unnoticed ("fails once"). After `notAuthenticated` and `versionNoLongerAvailable`, the retry was a whole `fetchContents`. Later reads of the same files failed after about 600 ms with one call each.
- `cannotSynchronize` failed the read with `ETIMEDOUT` after 609 ms, with no retry.
- A fetch that never answered held its reader 308 s, then the reader got `ETIMEDOUT`. The system never cancelled the call.
- When the reader quit, the system cancelled its fetch in the same millisecond: a 16 MiB `pread` killed after 3 s, and IINA's whole-file fallback when IINA quit.
- mpv opening `camera.mov` while its index read was refused failed with "moov atom not found… Failed to recognize file format". mpv playing into a refused range played what was on disk, waited, then stopped with "partial file … error reading packet: Operation not permitted" and "End of file".
- QuickTime opening a refused file showed "The document "unreachable.mov" could not be opened. Your device couldn't connect to the server. There may be a problem with the server or network." ([screenshot](evidence/03-quicktime-server-unreachable.png)). Through AppleScript, with its Open panel showing, it showed nothing.
- A read past the end of a Placeholder still called the extension, with a range starting past the end. Returning a zero-length range failed the read with `ETIMEDOUT` and left fileproviderd retrying a failing `update-item` job (`EINVAL`, "cannotMaterialize") for that file. Every later read of the file failed in about 620 ms without a call, through a working-set signal and `evictItem`, until a new version cleared it. Returning the file's last 16 KiB block instead, which doesn't cover the request, made the read return 0 bytes, as it does for any file, and later reads worked.

## Not observed

- A real MEGA stream behind `fetchPartialContents`. The fake cloud's rate and latency stand in for it, and `stream:16` stands in for an app-side read-ahead with the SDK.
- What makes the two-reader failure more or less likely, beyond the runs above, and whether macOS 26 has it.
- Apps that read through file coordination other than QuickTime, Quick Look and Finder's previews, such as Preview with a large PDF.
- What Finder shows while a partial fetch runs, and Finder's menu items for a partly downloaded file.
- Whether ranges survive a restart of the Mac.
- macOS 26. This Mac runs macOS 27.2.
