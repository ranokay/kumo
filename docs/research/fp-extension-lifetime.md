# File Provider extension lifetime, limits and wake-up

Researched on 2026-10-15 for [#8](https://github.com/ranokay/kumo/issues/8). The Mac runs macOS 27.2 (`sw_vers`) with Xcode 27.0. Header citations point into `FileProvider.framework/Headers/` of the macOS 27.0 SDK (`xcrun --sdk macosx --show-sdk-path`). Every API cited here has existed since macOS 13 or earlier, so it applies to macOS 26. No source found describes a lifetime change in macOS 26 or 27. Forum citations are first-party Apple staff posts only. Air Live Drive's extension was observed passively, through `ps` and `/usr/bin/log show`.

## Short answer

- fileproviderd launches a replicated extension on demand. Apple expects the system to terminate it once it has no outstanding completion handlers. On Air Live Drive the process exited about 20 seconds after its last request.
- Apple documents no memory or CPU limit for File Provider extensions on macOS. The 20 MB limit that Apple staff cite applies to iOS only. RunningBoard set no memory limit on Air Live Drive's extension.
- Each domain gets its own extension instance. Since macOS 14.4 each domain also gets its own process, but Apple calls the process mapping an implementation detail.
- The extension can open network connections while it runs. No Apple source says a long-poll keeps it running, so it can't own MEGA's change feed (inference, see Long-lived network connections).
- The host app wakes the extension with `signalEnumerator(for: .workingSet)`, with `NSFileProviderManager` requests, or by opening an `NSFileProviderService` XPC connection.
- Without your own push server, Apple's sample says the app should detect remote changes itself, for example by polling, and then call `signalEnumerator`.

## Launch and termination

- The system starts the extension when it needs something from it. The WWDC21 session says the extension's "life cycle is driven by user actions" (https://developer.apple.com/videos/play/wwdc2021/10182/). Calls to `NSFileProviderManager` from the app also cause the framework to "invoke your file provider extension in response to those calls if appropriate" (`NSFileProviderManager.h:48-49`).
- An Apple engineer wrote in May 2024: "It is expected that the system will terminate extensions which have no outstanding completion handlers. Or after a timeout, if there are outstanding completion handlers which are taking too long to be called (on iOS only)." (https://developer.apple.com/forums/thread/756084)
- The headers bound each call's duration instead of the process's. Metadata calls such as `itemForIdentifier` should finish in "a few seconds", and the system calls `cancel` on the returned progress if they take too long (`NSFileProviderReplicatedExtension.h:300-307`). Enumeration pages and change batches carry the same "few seconds" expectation (`NSFileProviderEnumerating.h:158-166`, `192-199`). Downloads and uploads get "enough time", but the system interrupts them when they stop making progress (`NSFileProviderReplicatedExtension.h:405-410`, `572-578`).
- On iOS, Apple's tech talk adds that if a cancelled upload takes too long to wind down, "your extension will be terminated" (https://developer.apple.com/videos/play/tech-talks/10067/).
- The system may discard an extension instance and create a new one. It calls `invalidate` first (`NSFileProviderReplicatedExtension.h:256-265`). It also invalidates instances when it rebuilds a domain's backing store (`NSFileProviderDomain.h:234-236`). Calling `reimportItems(below:)` on the root "will cause the system to stop the extension process" (`NSFileProviderManager.h:427-431`).
- The system treats crashes as transient and retries the operation (`NSFileProviderReplicatedExtension.h:187-188`). After `notAuthenticated` or `serverUnreachable` it backs off "until the next time it is signalled" (`NSFileProviderReplicatedExtension.h:181-185`).

### Idle time observed on Air Live Drive

Air Live Drive's host app stayed running throughout. Its extension (`com.airlivedrive.air-live-drive.fileprovider`, one domain) ran as six separate processes in six hours:

| PID | Launched | fileproviderd closed its connection | Process exited | Lifetime |
|---|---|---|---|---|
| 7473 | before 17:34:57 | 18:38:28.7 | 18:38:38.9 | at least 64 min |
| 16070 | 18:38:51.1 | 19:10:48.3 | 19:10:59.3 | 32 min |
| 87293 | 19:26:41.6 | 19:26:51.9 | 19:27:02.9 | 21 s |
| 95648 | 20:10:17.9 | 20:10:28.3 | 20:10:39.3 | 21 s |
| 12385 | 20:14:34.9 | 20:14:45.3 | 20:14:56.3 | 21 s |
| 21820 | 20:16:55.3 | 20:17:05.4 | 20:17:16.4 | 21 s |

Each run followed the same sequence:

1. fileproviderd launched the extension through ExtensionKit, and launchd logged "Successfully spawned AirLiveDriveFileProvider[pid] because launch job demand".
2. fileproviderd took two RunningBoard assertions: a launch request (`BackgroundAppExtension`, `HandleMessage`) and "fileproviderd extension keepalive" (`FileProviderBackground`).
3. About 5 seconds after the last request, fileproviderd dropped the launch-request assertion, and the process role fell from `UserInteractiveNonFocal` to `NonUserInteractive`.
4. Another 5 seconds later, fileproviderd cancelled its XPC connection to the extension.
5. About 11 seconds after that, the process exited with status 0. RunningBoard logged the exit context as `voluntary`, and fileproviderd logged its keepalive assertion as invalidated after the exit.

The idle allowance was therefore about 20 seconds after the last request. This matches the Apple engineer's statement (inference: fileproviderd holds the connection while completion handlers are outstanding and releases it shortly after). The voluntary exit probably comes from the system's extension runtime rather than from Air Live Drive's code, but the logs do not show which (inference).

## Memory and CPU

- The headers and documentation state no memory or CPU budget for macOS.
- On iOS, an Apple engineer's accepted answer says "FileProvider app extension processes have a 20 MB memory limit on iOS" (https://developer.apple.com/forums/thread/739839). An October 2025 thread reports the same limit on iOS and no problem on macOS. Apple DTS only asked for a feedback report there (https://developer.apple.com/forums/thread/804378).
- RunningBoard logged `Memory Limits: active 0 inactive 0` when launching Air Live Drive's extension. When the role dropped, it logged "prevented from droping Memory Limits from 0 to -1". Inference: macOS 27.2 applies no jetsam memory limit to this extension. Nothing documents this, so it may change.
- The system limits work by concurrency instead of CPU time. It runs at most one working-set enumeration at a time, and it caps concurrent downloads, uploads and metadata-only uploads per domain. Info.plist keys tune those caps from 1 to 128 (`NSFileProviderReplicatedExtension.h:227-246`).
- Background work such as importing on-disk items "may be delayed, for instance in low-power situations, or when the system is under heavy load" (`NSFileProviderReplicatedExtension.h:885-889`).

## Domains, instances and processes

- The system creates one extension instance per domain (`NSFileProviderDomain.h:88-91`). Apple's sample article says "macOS and iOS create one extension instance for each domain, so all the domains work independently" (https://developer.apple.com/documentation/fileprovider/synchronizing-files-using-file-provider-extensions).
- One process can host several instances (the several-domains case applies before macOS 14.4, see below), "either because the user has several active domains, or because an instance got discarded and a new one is created by the system" (`NSFileProviderReplicatedExtension.h:259-263`). The `invalidate()` page repeats that the extension "must handle multiple active copies of the File Provider extension in the same process" (https://developer.apple.com/documentation/fileprovider/nsfileproviderreplicatedextension/invalidate()).
- An Apple engineer wrote in May 2024: "As of macOS 14.4, the system will create one extension process per domain. Prior to macOS 14.4, the system would create a single extension process for all domains in a given provider." (https://developer.apple.com/forums/thread/756084)
- Apple DTS (Ziqiao Chen, June 2025, about iOS) would not assume each extension object gets its own process, "because that is an implementation details of the system, and hence is subject to change" (https://developer.apple.com/forums/thread/786956).
- Air Live Drive has a single domain on this Mac, so the per-domain process split could not be observed. Its launchd job carries `_MultipleInstances = true`.

## Long-lived network connections

- The extension may use the network while it runs. Apple's sample extension makes a JSON call to its server when the system requests items (https://developer.apple.com/documentation/fileprovider/synchronizing-files-using-file-provider-extensions).
- No Apple source says that an open socket or a pending long-poll keeps the extension alive. Termination depends on outstanding completion handlers (https://developer.apple.com/forums/thread/756084), and the observed processes exited about 20 seconds after the last request. Inference: a long-poll opened in the extension stops when the process exits, which will happen within seconds of going idle. The extension cannot be the place that listens for MEGA's changes.
- Holding a completion handler open to stay alive would break each call's documented "few seconds" contract, and the system cancels slow calls (`NSFileProviderReplicatedExtension.h:300-307`, `NSFileProviderEnumerating.h:158-166`).
- No Apple source on whether an extension may extend its own lifetime, for example with `ProcessInfo.beginActivity`, was found. A forum question about `invalidate` arriving during a slow server wait has no Apple reply (https://developer.apple.com/forums/thread/745189).

## Waking the extension from the host app

`NSFileProviderManager` works from the extension, the main app, sibling extensions, and executables inside the app bundle that share the document group (`NSFileProviderManager.h:33-46`).

### `signalEnumerator` on the working set

- For a replicated extension, call `signalEnumerator(for: .workingSet)`. The system ignores other container identifiers and updates the UI by itself (`NSFileProviderManager.h:85-89`).
- After a signal, the system calls `enumerateChanges(for:from:)` on the working-set enumerator, starting from the last sync anchor (`NSFileProviderEnumerating.h:175-178`, `217-219`). "If a change arrives and you don't have an active enumerator, the system requests a new one" (https://developer.apple.com/documentation/fileprovider/defining-your-file-provider-s-content). Inference: a signal launches the extension when no process is running.
- Apple engineers confirm that `signalEnumerator` with the working set "is the correct way to signal that there is new metadata to the system" (https://developer.apple.com/forums/thread/736734, https://developer.apple.com/forums/thread/810711). For changed content, enumerate the item again with a new `contentVersion` (https://developer.apple.com/forums/thread/775786).
- Delivery can lag. On iOS, "the system may delay the actual refresh depending on the situation, like battery state or whether the user is currently looking at their files" (https://developer.apple.com/videos/play/tech-talks/10067/). Apple's answer to a macOS report of slow `enumerateChanges` calls was to file feedback (https://developer.apple.com/forums/thread/736734).
- The working-set sync anchor must not expire casually. An expired anchor causes "a very expensive scan of all the items known by the system" (`NSFileProviderReplicatedExtension.h:149-150`).

### Service sources over XPC

- The extension adopts `NSFileProviderServicing` and returns `NSFileProviderServiceSource` objects from `supportedServiceSources(for:completionHandler:)` (`NSFileProviderReplicatedExtension.h:1033-1061`). Each source vends an `NSXPCListenerEndpoint` from an anonymous `NSXPCListener` that the extension owns (`NSFileProviderService.h:27-37`).
- The host app calls `NSFileProviderManager.getService(named:for:)`, available since macOS 13 (`NSFileProviderService.h:67-77`, `NSFileProviderDefines.h:35`). Other apps use `FileManager.getFileProviderServicesForItem(at:)`. Kevin Elliott (DTS) describes the flow: the app's call "would (eventually) cause the system to call supportedServiceSourcesForItemIdentifier in your File Provider extension", which starts the XPC channel (https://developer.apple.com/forums/thread/788641). Inference: this call launches the extension if it is not running.
- A service is restricted by default, per Kevin Elliott in the same thread. A restricted service is open only to processes that can manage the domain, through `getService(named:for:)` (`NSFileProviderService.h:41-48`). That suits the host app.
- The tech talk lists this as the route for "tasks that cannot be expressed as file system manipulations" (https://developer.apple.com/videos/play/tech-talks/10067/).
- No source says whether an open service connection keeps the extension process alive. See open questions.

### Other `NSFileProviderManager` calls

- `-requestDownloadForItemWithIdentifier:requestedRange:completionHandler:` makes the system call `fetchContents` "at the earliest convenient time" (`NSFileProviderManager.h:553-575`).
- `-requestModificationOfFields:forItemWithIdentifier:options:completionHandler:` schedules a `modifyItem` call, with "no guarantee as to when" (`NSFileProviderManager.h:446-458`).
- `-signalErrorResolved:completionHandler:` lifts throttling after `notAuthenticated`, `serverUnreachable`, `insufficientQuota`, `cannotSynchronize` or `excludedFromSync` (`NSFileProviderManager.h:251-262`).
- `enumeratorForMaterializedItems()` and `enumeratorForPendingItems()` return enumerators that the system provides, not the extension (https://developer.apple.com/documentation/fileprovider/replicated-file-provider-extension).

## Picking up remote changes without a push server

- File Provider pushes come from your own server through APNs. The server sends to topic `<bundle id>.pushkit.fileprovider` with a payload naming the working set, and the system turns the push into `signalEnumerator` (https://developer.apple.com/documentation/fileprovider/using-push-notifications-to-signal-changes, `NSFileProviderManager.h:91-98`). MEGA's servers will not send these for Kumo.
- Apple's macOS capability table shows Push notifications for "ADP" and "Developer ID" memberships but not for the free "Apple Developer" membership that Kumo signs with (https://developer.apple.com/help/account/reference/supported-capabilities-macos). So Kumo cannot receive File Provider pushes at all.
- Apple's sample article gives the alternative: "The app detects that there are pending server-side changes (by using remote push notifications or polling, for example), and triggers an enumeration by calling signalEnumerator(for:completionHandler:)." The sample's own server skips PushKit, and the macOS app listens for a distributed notification and triggers an enumeration (https://developer.apple.com/documentation/fileprovider/synchronizing-files-using-file-provider-extensions).
- Signals are needed only for changes whose item or parent is materialized, if the extension tracks the materialized set. Otherwise the working set must cover every remote item (https://developer.apple.com/documentation/fileprovider/synchronizing-the-file-provider-extension, `NSFileProviderReplicatedExtension.h:909-943`).
- Materialized folders have "no alternative cache invalidation mechanism" (`NSFileProviderReplicatedExtension.h:903-907`). Inference: if nothing signals, a downloaded or expanded folder keeps showing stale contents. A dataless folder is enumerated when it is next opened.
- The header suggests treating `materializedItemsDidChange` as a flag and doing the follow-up work "as a timed task rather than performing any work directly" (`NSFileProviderReplicatedExtension.h:945-947`).

## What this means for Kumo

All of this section is inference from the sources above.

- The menu-bar app should own MEGA's change feed (`MegaGlobalListener::onNodesUpdate`, see `docs/research/mega-sdk.md`). It should run as a login item, keep the feed open, and call `signalEnumerator(for: .workingSet)` on the affected Drive's manager when a change touches the materialized set.
- The extension should answer `enumerateChanges` from state it can read quickly, such as changes the app has recorded in the app-group container since the requested anchor. It should not wait on a network catch-up longer than a few seconds.
- The extension will relaunch for most bursts of Finder activity, so its startup cost matters. That includes opening the MEGA SDK, an open question in `docs/research/mega-sdk.md`.
- Each Drive should be one extension instance with its own MEGA client and cache, and the code must tolerate several instances in one process.
- Content transfers should stream to and from disk. macOS showed no memory limit, but nothing guarantees one won't be set.
- If the menu-bar app is not running, remote changes to materialized folders wait until it starts again.

## Reproduce

```sh
ps -axo pid,etime,rss,command | grep -i airlivedrive
/usr/bin/log show --last 6h --style compact --predicate 'process == "AirLiveDriveFileProvider"'
/usr/bin/log show --last 6h --style compact --predicate 'process == "runningboardd" AND eventMessage CONTAINS "airlivedrive.air-live-drive.fileprovider"'
/usr/bin/log show --last 6h --style compact --predicate 'process == "fileproviderd" AND category == "extension-keepalive"'
```

## Open questions

- Does an open `NSFileProviderService` connection from the host app keep the extension process alive past the roughly 20 second idle exit? Test it in a spike.
- Does fileproviderd ever enumerate the working set without a signal on macOS, and how often?
- How long does a `signalEnumerator` call take to reach `enumerateChanges` when no extension process is running, and does the system delay it on battery?
- Can the menu-bar app and the extension both run a MEGA SDK client on the same session and cache in the app-group container, or must one process own the SDK and serve the other?
- Is the roughly 20 second idle allowance a system constant, or does it depend on the extension? Only Air Live Drive was observed.
- Does macOS 27 still run one process per domain? Air Live Drive has one domain here, so a two-domain spike would confirm it.
