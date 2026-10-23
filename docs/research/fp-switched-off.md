# Switching a File Provider off and on

Tested on 2026-10-23 on macOS 27.2 (26B5091g), File Provider 4838.40.92.501.2, with the throwaway prototype in `prototypes/fp-switched-off/` on the branch `prototype/fp-switched-off`. The prototype is a Personal Team signed, writable Drive over a fake cloud, with no MEGA. The user flipped the switch in System Settings and pressed Finder's Enable buttons. Each result comes from one run on one Mac. The branch's README has the timeline, logs and screenshots. What Kumo does is decided in [What happens to Kumo's Drives when the user switches Kumo off in System Settings?](https://github.com/ranokay/kumo/issues/35).

## Each domain is on or off

- In System Settings > General > Login Items & Extensions, the app's own detail sheet, behind its Show Detail button, has one switch. Each click on that switch turns one domain on or off: the newest first when turning off, the oldest first when turning on. With three domains it took three clicks to turn them all on. The switch's look didn't follow each click, so the user couldn't tell how many domains were on. A later run found that the File Providers sheet of the By Category view lists each domain with its own switch (`docs/research/fp-search.md`).
- Every Finder window inside a disabled domain, its root included, shows a banner naming the Drive by its label, "“KumoSwitchProto - first@example.com” is not enabled. To access “KumoSwitchProto - first@example.com” click Enable.", with an Enable button. The button turns that domain on, with no prompt, and leaves the app's other domains as they are.
- Finder's Enable also turns on a domain that has never been on. A new app's first domain is listed in the sidebar, and its window shows "Loading…" under the banner.
- A domain added while every other domain is off arrives disabled, and its folder in `~/Library/CloudStorage/` is created all the same. A domain added while one is on arrives enabled. No API enables a domain.

## The app's view

- `NSFileProviderDomainDidChange` arrives within 60 ms of each domain turning on or off, and within 3 ms of each `add` and `remove`, once the app has called `getDomains`. It carries no object or user info; `getDomains` then reports each domain's `userEnabled`. A 2-second poll never saw a change first.
- While a domain is off, `getDomains` still lists it, `signalEnumerator`, `signalErrorResolved` and `requestDownloadForItem` return no error, `getUserVisibleURL` returns its folder, `evictItem` fails with -2008, and `waitForStabilization` never answers.
- The pending set stays readable. It lists edits by item, but a file created while off appears as its parent folder, because the system hasn't created the item yet.

## A disabled domain

- It stays in Finder's sidebar and in `~/Library/CloudStorage/`. Downloaded files open. Placeholders and folders never browsed fail at once with `ETIMEDOUT`.
- Edits and new files are written to disk and wait with `uploadingError` -2011 (`NSFileProviderErrorDomainDisabled`). Finder's help tag on the error mark reads "Sync is not enabled for “(null)”." fileproviderd keeps each job throttled and retries it on a growing backoff.
- The extension isn't told. Its process keeps running, gets no `invalidate`, and a call it holds open isn't cancelled. A `modifyItem` held for 240 s and completed while the domain was off counted: the item reported `isUploaded = 1` and left the pending set.
- `remove(_:mode: .preserveDirtyUserData)` works as for an enabled domain, keeping unsynced and downloaded files.
- fileproviderd deletes the domain's Spotlight items (CoreSpotlight `delete-domains`) when it turns off. Items already on disk stay in Spotlight, and search still finds them (`docs/research/fp-search.md`).

## Turning it back on

- Within 30 ms of a domain turning on, with no signal from the app, the system sent every change that had waited: an edit refused before the switch went off, a file created while off and an edit made while off. It then enumerated changes, picking up one the fake cloud made while off and signalled, downloaded a file whose `requestDownloadForItem` came while off, and downloaded the new version of a downloaded file. No edit conflicted.
- A domain with nothing waiting and no signal sent while off got no call when it came back on.

## Not observed

- Whether the system enumerates changes on turning a domain back on if the app sent no signal while it was off.
- Which state a new domain takes when some domains are on and the latest click turned one off.
- A disabled domain across a restart or logout, how long the system keeps retrying, and how apps word a failed open of a Placeholder.
