# Switched-off Drive prototype

Throwaway prototype for [What happens to Kumo's Drives when the user switches Kumo off in System Settings?](https://github.com/ranokay/kumo/issues/35). It is a writable File Provider over one small fake cloud per Drive, with no MEGA. The extension refuses uploads or keeps them open on request, so the switch can go off with changes waiting and in flight. The host app adds and removes Drives, makes the calls Kumo's app makes, and watches `NSFileProviderDomainDidChange`.

## Run

```sh
./build.sh            # KumoSwitchProto.app into out/ (gitignored)
./build.sh fresh      # KumoSwitchFresh.app, under a bundle ID never switched on, into out-fresh/
./proto.sh install    # registers KumoSwitchProto's extension
./proto.sh watch 2 > evidence/watch.log &   # domain changes, with a 2 s getDomains poll to compare
./proto.sh add alpha first@example.com
```

| Command | What it does |
|---|---|
| `add <id> <display name>`, `remove <id> <mode>` | `NSFileProviderManager.add`, `remove(_:mode:)` with `preserve-dirty`, `preserve-downloaded` or `remove-all` |
| `domains` | `getDomains`, with `userEnabled`, `disconnected` and `hidden` |
| `watch [s]` | calls `getDomains` once, then prints every `NSFileProviderDomainDidChange` and `NSFileProviderPendingSetDidChange`, and any change a poll every `s` seconds sees first |
| `signal`, `signal-resolved`, `url`, `stabilize`, `pending <id>` | `signalEnumerator(for: .workingSet)`, `signalErrorResolved(serverUnreachable)`, `getUserVisibleURL`, `waitForStabilization` (30 s limit), the pending set's items |
| `download`, `evict <id> <path>` | `requestDownloadForItem`, `evictItem`; paths are relative to the Drive root |
| `refuse <id> on\|off` | the extension refuses uploads, new items and deletions with `serverUnreachable` |
| `hold <id> on\|off` | the extension keeps `createItem` and `modifyItem` with contents open until `hold` is off, like Kumo waiting for MEGA (ADR-0012) |
| `cloud-edit <id> <path>` | writes a new version into the fake cloud and signals, like a change on MEGA |
| `show`, `cat <id> [path]` | the fake cloud's tree and an item's cloud contents |
| `snapshot <label>` | the domains, extension processes, `fileproviderctl dump` state, Drive folders, sync state of the test files and pending sets |
| `logs`, `fplogs`, `stream`, `ext-pid`, `evaluate`, `dump`, `storage`, `election` | logs, processes and system state |
| `uninstall` | removes every domain, then unregisters the extension and the app |

Each Drive's fake cloud lives in the app group `2W2K6387KJ.group.dev.ranokay.kumoproto.switchoff` under `PROTOTYPE-fp-switched-off-wipe-me/<id>/`. Its tree: `Kept/` (`read-me.txt` and `edit-me.txt` downloaded before the switch goes off, `open-me.txt` left a Placeholder), `Never opened/Deeper/` (never browsed), `Waiting/` (`refused.txt` and `held.txt`, the changes left unsynced) and `Offline/` (for files created while off).

## The run

- macOS 27.2 (26B5091g), FileProvider.framework 4838.40.92.501.2, MacOSX27.0 SDK. One run on 2026-10-23, 08:15 to 08:36 local time.
- The user flipped the switch in System Settings > General > Login Items & Extensions > File Providers, in the sheet behind KumoSwitchProto's Show Detail button, and pressed Finder's Enable buttons. Everything else came from the host app and Terminal. Finder's sidebar, banners and status labels come from its accessibility tree through cua-driver, which opened each Finder window in the background.
- Evidence in `evidence/`: `watch.log` (the app's view), `ext.log` (every extension call), `steps.log` (each step and its output), `fileproviderd.log` (its domain writes, throttling and removal), a `snapshot` per phase (`1-before-off.txt` to `4-after-finder-enable.txt`), and Finder screenshots.

## What the prototype showed (macOS 27.2)

### Before the switch was ever on

- `add alpha first@example.com` returned without error, with `userEnabled = false`. `fileproviderctl dump` showed the domain as `user-disabled`.
- The Drive's folder `KumoSwitchProto-first@example.com` existed in `~/Library/CloudStorage/` at once, but `ls` on it failed with "Operation timed out" (`ETIMEDOUT`).
- `signalEnumerator` returned no error, the pending set enumerated with 0 items, and `waitForStabilization` never answered.

### The app learns of every change without polling

- `watch` got `NSFileProviderDomainDidChange` within 3 ms of each `add` and `remove`, and within 60 ms of each switch change fileproviderd wrote. Each time `getDomains` already reported the new `userEnabled`. The notification carries no object or user info. The 2 s poll never saw a change before the notification did.
- When the user first turned the switch on (08:19:48.096), the extension started 434 ms later and enumerated the working set.

### Each Drive is on or off by itself

- **System Settings shows one switch, but each click turns one Drive on or off.** With two Drives on, the user's first click turned `second@` off (08:21:45.770) and the second turned `first@` off (08:21:49.125). In a later round with three Drives, two clicks were needed to turn them off, newest first, and three to turn them on, oldest first (08:28:04.993, 08:28:08.799, 08:28:17.184). fileproviderd logged one "writing domain properties" per click, each for one domain. The user found the switch's look unreliable: the first click often seemed to do nothing, and it changed only on the second or third.
- **Finder's Enable button turns on one Drive.** Pressed in `first@`'s window, it turned `first@` on (08:25:50.409) with no prompt and left `third@` off.
- **A new Drive arrives off when every Drive is off.** `third@`, added at 08:24:19 with `first@` and `second@` off, arrived with `userEnabled = false`. Its folder was created all the same. `fourth@`, added after Finder's Enable turned `first@` back on, arrived on. So did every Drive added in the earlier run (`docs/research/drive-labels.md`).
- **Finder's Enable also works the first time.** Under a bundle ID never switched on, `KumoSwitchFresh`'s first Drive arrived off. Finder listed it in the sidebar, and its window showed "Loading…" under the banner "“KumoSwitchFresh” is not enabled. To access “KumoSwitchFresh” click Enable." ([screenshot](evidence/5-never-enabled-drive.png)). Pressing Enable turned it on with no prompt, the extension started, and the next Drive added arrived on.

### While a Drive is off

- **Finder keeps it.** Both Drives stayed in the sidebar, in windows opened before and after the switch went off, and their folders stayed in `~/Library/CloudStorage/`. Every Finder window inside a Drive, its root included, shows the banner "“KumoSwitchProto - first@example.com” is not enabled. To access “KumoSwitchProto - first@example.com” click Enable." with an Enable button ([root](evidence/2-off-second-drive-root.png), [subfolder](evidence/2-off-waiting.png)). A 937-point-wide window cuts the text off; the accessibility tree has it whole.
- **Downloaded files open; nothing else loads.** `cat` read the downloaded `Kept/read-me.txt`. Reading the Placeholder `Kept/open-me.txt` and listing the never-browsed `Never opened/` both failed at once with `ETIMEDOUT`.
- **Edits and new files stay on disk with an error.** An edit to `Kept/edit-me.txt` and a new `Offline/new-while-off.txt` were written. They and the earlier refused `refused.txt` report `isUploaded = 0`, `isUploading = 1` and `uploadingError` NSFileProviderErrorDomain -2011 (`domainDisabled`). Finder's help tag on the error mark reads "Sync is not enabled for “(null)”.", with "(null)" in place of a name. `fileproviderctl dump` showed each job throttled with -2011 and retried on a growing backoff (count 5 to 7, next attempt 25 s to 73 s away).
- **The pending set stays readable.** It listed `refused.txt` and `edit-me.txt`, and for each new file its parent folder (`Offline`, `Kept`) rather than the file, which had no provider identifier yet. `NSFileProviderPendingSetDidChange` kept arriving.
- **The extension isn't stopped.** Neither extension process got `invalidate` or exited when its Drive went off, and nothing ended the open `modifyItem` for `held.txt`. Released after 240 s with the Drive off, it completed normally (`cancelled false`). The system accepted the completion: `held.txt` reported `isUploaded = 1` and left the pending set.
- **The app's calls.** `signalEnumerator`, `signalErrorResolved` and `requestDownloadForItem` returned no error, `getUserVisibleURL` returned the folder, `evictItem` failed with -2008 ("cannot be evicted"), and `waitForStabilization` never answered.
- **Removing a Drive works.** `remove bravo preserve-dirty`, with an unsynced `Kept/new-in-bravo.txt` created while off, returned `KumoSwitchProto-second@example.com (23-10-2026 08:24)`, holding that file and the downloaded `Kept/read-me.txt`. The extension got `invalidate` and exited, as for any removal.
- **Spotlight.** When a click turned `fourth@` off, fileproviderd deleted that domain's Spotlight items (CoreSpotlight `delete-domains`).

### Turning a Drive back on

- Within 30 ms of Finder's Enable turning `first@` on, with no signal from the app, the extension received every change that had waited: `modifyItem` for `refused.txt` (refused before the switch went off), `createItem` for `new-while-off.txt`, `modifyItem` for `edit-me.txt`, then `enumerateChanges`, which picked up the change made in the fake cloud while off. It then fetched `open-me.txt`, whose `requestDownloadForItem` had been made while off, and the new version of the downloaded `read-me.txt`. Each edit had base version 1, so none conflicted. Every test file reported `isUploaded = 1` and the pending set emptied ([snapshot](evidence/4-after-finder-enable.txt)).
- Drives with nothing waiting and no signal sent while off got no call when they came back on. `third@`, never on before, got its first enumeration.

### Not observed

- Whether the system enumerates changes when a Drive comes back on if the app sent no signal while it was off. The run signalled while off.
- What decides a new Drive's state when some Drives are on and the latest click turned one off. Every new Drive arrived off when all were off and on when the latest change turned one on.
- What happens to a switched-off Drive over a restart or a logout, and how long the system keeps retrying held changes.
- Alerts in apps opening a Placeholder from a switched-off Drive. The run read files from Terminal.
