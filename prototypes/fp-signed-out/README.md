# Signed-out Drive prototype

Throwaway prototype for deciding what a Drive does while its Account is signed out. It is a real File Provider Drive over a fake tree, with no MEGA. The host app switches it between the two candidate mechanisms and removes it with each removal mode:

- **Mode (a), stay connected and refuse.** `auth-fail on` makes the extension return `NSFileProviderError.notAuthenticated` (-1000) from `fetchContents`, `createItem`, `modifyItem` and `deleteItem`. Enumeration and `item(for:)` keep answering from the local store. `signal-resolved` calls `signalErrorResolved(NSFileProviderError(.notAuthenticated))`.
- **Mode (b), disconnect.** `disconnect` calls `NSFileProviderManager.disconnect(reason:options:)` with options `[]`; `disconnect --temporary` passes `.temporary`. `reconnect` calls `reconnect()`.
- **Remove Account.** `remove preserve-dirty | preserve-downloaded | remove-all` calls `NSFileProviderManager.remove(_:mode:)` and prints the returned `preservedLocation`.

## Run

```sh
./build.sh            # swiftc + codesign with the Personal Team, into out/ (gitignored)
./proto.sh install    # registers the extension and adds the Drive
```

Turn the Drive on once in System Settings > General > Login Items & Extensions > File Providers, where it is listed under the prototype app. It mounts at `~/Library/CloudStorage/KumoSignedOutProto-KumoSigned-outPrototype/`.

| Command | What it does |
|---|---|
| `auth-fail on\|off` | mode (a) switch, stored in the app-group state the extension reads on every call |
| `signal-resolved` | `signalErrorResolved(notAuthenticated)` |
| `disconnect [--temporary] [reason]` | mode (b); the default reason is "Signed out of MEGA. Sign in to Kumo to reconnect." |
| `reconnect` | `reconnect()` |
| `remove <mode>` | `remove(_:mode:)`, printing `preservedLocation` |
| `domains` | `getDomains`, printing `userEnabled`, `isDisconnected` and `hidden` |
| `download <path>`, `evict <path>` | `requestDownloadForItem`, `evictItem`; paths are relative to the Drive root |
| `show`, `cat <path>` | the fake cloud's tree and an item's cloud contents |
| `logs [5m]`, `fplogs [5m]`, `stream` | the extension's log; fileproviderd lines naming the provider |
| `kill-ext` | kills the extension process |
| `evaluate <path>...` | `fileproviderctl evaluate` |
| `uninstall` | `remove remove-all`, then unregisters the extension and the app |

State lives in the app-group container `2W2K6387KJ.group.dev.ranokay.kumoproto.signedout` under `PROTOTYPE-fp-signed-out-wipe-me/`. The extension logs every call at notice level under the subsystem `dev.ranokay.kumoproto.signedout`, with the first line of any uploaded contents so the log shows which edit arrived.

## The sample tree

One folder per experiment, so each step starts from items no earlier step touched: `Baseline/`, `Auth/` (mode a), `Disconnect/` (mode b), `Temporary/` (mode b with `.temporary`). Each holds `open-me.txt` and `open-me-2.txt` (left as Placeholders), `edit-me.txt` and `read-me.txt` (downloaded before the step), and `Never opened/Deeper/` (not browsed before the step). `Removal/` holds `dirty.txt`, `clean.txt` and `placeholder.txt`.

## The run

- macOS 27.2 (26B5091g), FileProvider.framework 4838.40.92.501.2, MacOSX27.0 SDK. One run on 2026-10-22, 07:55 to 08:11 local time.
- File changes came from Terminal (`cat`, `printf >`, `rm`, `ls`). Opening from Finder went through cua-driver, which sends AXOpen to the file's row; Finder hands `.txt` files to TextEdit. Finder's status labels and banner text come from its accessibility tree.
- Item state comes from `fileproviderctl evaluate`. The `*evaluate*.txt` files keep only the sync fields.

Evidence in `evidence/`:

- `ext.log`: every extension call from `log stream`, with `###` lines marking each step.
- `fileproviderd.log`: fileproviderd's lines on job results, throttling, disconnection and removal.
- Screenshots of the Finder windows and alerts, and listings of each removal's preserved folder.

Bit values in the log: `createItem` fields 1479 are contents, filename, parent, creation date, modification date, file system flags, and type and creator. `modifyItem` fields 129 are contents and content modification date, 128 is the content modification date alone, and 8 is the last used date. `deleteItem` options 1 is `Recursive`.

## What the prototype showed (macOS 27.2)

### 1. Baseline

- Opening the Placeholder `Baseline/open-me.txt` from Finder called `fetchContents` (07:56:52.852), then `modifyItem` with the last used date. TextEdit showed the cloud contents ([screenshot](evidence/1-baseline-placeholder-opened.png)).
- Overwriting the downloaded `Baseline/edit-me.txt` from Terminal reached `modifyItem` with fields 129 0.2 s later, carrying the new contents ([evaluate](evidence/1-baseline-evaluate.txt)).

### 2. Mode (a): connected, extension answers `notAuthenticated`

- **Opening a Placeholder from Finder.** `fetchContents` returned -1000, and TextEdit showed an alert with only an OK button: "The document "open-me.txt" could not be opened. You need to authenticate before accessing this item." with the secondary text "You need to authenticate before accessing this item." ([screenshot](evidence/2a-open-placeholder-dialog.png)). The alert does not name Kumo and offers no way to sign in.
- **Reading a Placeholder from Terminal.** `cat` failed at once with "Need authenticator" (`EAUTH`).
- **Edits and new files stay on disk with an error.** After an edit to the downloaded `edit-me.txt` and a new `new-while-auth.txt`, Finder's status column shows a cloud with an exclamation mark, labelled "Error", with the help tag "You need to authenticate before accessing this item." ([screenshot](evidence/2a-finder-auth-folder.png)). The same mark appears on the Placeholder whose download failed, because the system's last-used-date update to it was refused too, and on the parent folder `Auth` at the Drive's root, whose modification date update was refused ([screenshot](evidence/2a-finder-root.png)).
- **`evaluate` state.** These items report `isUploaded = 0`, `isUploading = 1` and `uploadingError` NSFileProviderErrorDomain -1000 "You need to authenticate before accessing this item." ([evaluate](evidence/2a-evaluate.txt)). The refused Placeholder reports an upload error, not a download error.
- **Deletion.** `rm` of a Placeholder succeeded on disk. `deleteItem` got -1000 and stayed pending.
- **Browsing and downloaded files still work.** The extension enumerated `Auth/Never opened`, a folder never browsed before, and its contents listed. Downloaded files read normally.
- **Sidebar.** The Drive's sidebar entry looks the same as when signed in. No notification banner appeared.
- **Retries without a signal.** The system retried each refused `modifyItem`, `createItem` and `deleteItem` on its own, with the gap doubling each time: about 5, 10, 20, 40 and 80 s (ext.log 07:58:57 to 08:01:54). It never retried a refused `fetchContents`. A Placeholder downloads again only when something opens it again.
- **After `signalErrorResolved`.** With the extension accepting again, `signalErrorResolved(notAuthenticated)` at 08:02:49.922 made the system re-send every pending change within 0.2 s, without user action. The last-used date came at +53 ms, the folder date at +133 ms, `deleteItem` at +138 ms, `modifyItem` for `edit-me.txt` with the edit at +184 ms, and `createItem` for `new-while-auth.txt` at +191 ms. Both files reached the fake cloud, `evaluate` reports `isUploaded = 1`, and Finder cleared the errors ([screenshot](evidence/2a-finder-after-resolved.png), [evaluate](evidence/2a-evaluate-after-resolved.txt), [fileproviderd](evidence/fileproviderd.log)).

### 3. Mode (b): `disconnect(reason:options: [])`

- **The call.** `disconnect` returned without error. `getDomains` reported `isDisconnected = true` straight away. The extension got `invalidate` at the same moment and its process exited. fileproviderd logged "user-enabled is being disconnected, switching to a dead-end backend", and the provider's state became `enabled,permDisconnected`.
- **Finder's banner.** Every Finder window inside the Drive, its root included, shows a banner above the file list with the reason text, "Signed out of MEGA. Sign in to Kumo to reconnect.", and one button, "Delete "KumoSignedOutProto"…" ([root](evidence/3b-finder-root.png), [subfolder](evidence/3b-finder-disconnect-folder.png)). A 935-point-wide window cuts the reason text off; the accessibility tree has it whole. There is no reconnect or sign-in button. The sidebar entry looks the same as when connected.
- **The Delete button.** It opens a Finder alert: "Do you want to delete all the data for "KumoSignedOutProto"? Before proceeding, copy any items you want to keep." with the secondary text "You can't undo this action." and the buttons Cancel and Delete ([screenshot](evidence/3b-delete-button-dialog.png)). Pressing Delete at 08:11:02 made fileproviderd remove the domain on Finder's behalf with mode `removeAll`. No folder was preserved, the disconnected extension got no call, and `getDomains` returned no domains afterwards.
- **Finder names the Drive by the app's file name.** The banner, the sidebar and the path bar all say "KumoSignedOutProto", the file and executable name of `KumoSignedOutProto.app`. The app's `CFBundleName` and `CFBundleDisplayName` and the domain's display name are all "Kumo Signed-out Prototype", which Finder shows nowhere. The `~/Library/CloudStorage/` folder name joins the file name and the display name without spaces.
- **Browsing.** Folders populated before the disconnection list normally. A folder never opened before (`Disconnect/Never opened/Deeper`) shows "Loading…" and "0 items" in Finder and stayed that way ([screenshot](evidence/3b-finder-never-opened-folder.png)). `ls` on it failed at once with "Operation timed out" (`ETIMEDOUT`). fileproviderd failed its `populate-directory` job with -1004 without calling the extension, then kept the job as throttled.
- **Downloaded files open normally.**
- **Opening a Placeholder.** From Finder, TextEdit showed an OK-only alert: "The document "open-me.txt" could not be opened. Signed out of MEGA. Sign in to Kumo to reconnect." with the secondary text "Your device couldn't connect to the server. There may be a problem with the server or network." ([screenshot](evidence/3b-open-placeholder-dialog.png)). The reason passed to `disconnect` became part of the alert's first line. From Terminal, `cat` failed at once with `ETIMEDOUT`.
- **The extension is not called while disconnected.** ext.log has nothing between `invalidate` at 08:03:21.599 and `init` at 08:06:17.633, although in that time Finder and Terminal populated a folder, opened two Placeholders, edited a file and created one.
- **Edits and new files stay on disk with an error.** An edit to the downloaded `edit-me.txt` and a new `new-while-disconnected.txt` show Finder's "Error" status, with the help tag "Your device couldn't connect to the server. There may be a problem with the server or network." So do the Placeholder whose open failed and the folder `Never opened` ([screenshot](evidence/3b-finder-after-edits.png)). `evaluate` reports `isUploaded = 0`, `isUploading = 1` and `uploadingError` -1004 (`serverUnreachable`), whose `NSLocalizedFailureReason` is the disconnect reason and whose `NSFileProviderErrorDomainDisconnectionStateKey` is 4 ([evaluate](evidence/3b-evaluate.txt)).
- **The disconnection outlives the processes.** The extension process had already exited after `invalidate`, and the host app runs only for each command. Afterwards `getDomains` still reported `isDisconnected = true`, and reading a Placeholder still failed.
- **After `reconnect()`.** `reconnect` at 08:06:17.510 returned without error and `isDisconnected` became false. fileproviderd logged "user-enabled is being re-connected, enabling extension". The extension started 123 ms later and received, within 32 ms of starting, `createItem` for `new-while-disconnected.txt` and `modifyItem` for `edit-me.txt` with base version 1 and the disconnected edit. Both reached the fake cloud with no conflict (`hasUnresolvedConflicts = 0`, no conflicted copy). The banner and the errors went away ([screenshot](evidence/3b-finder-after-reconnect.png), [evaluate](evidence/3b-evaluate-after-reconnect.txt)).
- **A folder that failed to load stays stuck until it is accessed again.** After `reconnect`, the never-opened folder still showed "Loading…" ([screenshot](evidence/3b-finder-deeper-loading-after-reconnect.png)). The extension got `enumerateItems` for it only when `ls` touched the folder 26 s later, and Finder then listed its file.

### 3. Mode (b) with `.temporary`

- With reason "Kumo is updating. The Drive reconnects in a moment.", the banner shows the reason and no Delete button ([screenshot](evidence/3t-finder-temporary-folder.png)). The provider's state is `enabled,tempDisconnected`, and the errors carry `NSFileProviderErrorDomainDisconnectionStateKey` 3 instead of 4 ([evaluate](evidence/3t-evaluate.txt)).
- Everything else matched the non-temporary disconnection. The extension got `invalidate` and no calls. Opening a never-opened folder or a Placeholder failed with `ETIMEDOUT`, and downloaded files read normally. An edit and a new file got -1004 with the reason. `reconnect` re-sent `createItem` and `modifyItem` within 135 ms, and both landed ([evaluate](evidence/3t-evaluate-after-reconnect.txt)).

### 4. Remove Account: `remove(_:mode:)`

Before each removal, `Removal/dirty.txt` was downloaded and edited, and `Removal/new-dirty.txt` created, while the extension refused uploads with -1000, so both had `isUploaded = 0`. `Removal/clean.txt` was downloaded and synced, and `Removal/placeholder.txt` was a Placeholder.

- **A domain added again comes back enabled.** After each removal, `add` with the same identifier gave `userEnabled = true` with no trip to System Settings. The switch there belongs to the app, not to each domain.
- **`preserveDirtyUserData` keeps every downloaded file, not only dirty ones.** `preservedLocation` was `~/Library/CloudStorage/KumoSignedOutProto-KumoSigned-outPrototype (22-10-2026 08:08)`, next to the Drive's folder and named after it with the removal's date and time. It holds the Drive's folder tree with every file that had contents on disk: the two unsynced files, `clean.txt`, and the 12 synced files earlier steps had downloaded or created, plus Finder's `.DS_Store`. Placeholders and folders without a downloaded file are left out. The files are ordinary files. Synced ones keep the provider's modification date, and unsynced ones keep the local edit time. fileproviderd logged "removing FPFS domain data with mode preserveDirtyUserData", then "preserve all files", then "preserving dirty user data" ([listing](evidence/4-preserve-dirty-listing.txt)).
- **`preserveDownloadedUserData` kept the same set.** `preservedLocation` was `~/Library/CloudStorage/KumoSignedOutProto-KumoSigned-outPrototype (22-10-2026 08:08) 2`, with " 2" added because the first name was taken. It held `dirty.txt`, `new-dirty.txt`, `clean.txt` and the one other downloaded file, `Baseline/read-me.txt`, in their folders, and no Placeholders. fileproviderd logged mode `preserveUserData` and "preserve all files" ([listing](evidence/4-preserve-downloaded-listing.txt)). In this run the two preserving modes behaved the same.
- **`removeAll` loses unsynced changes.** `preservedLocation` was nil. The Drive's folder disappeared with the unsynced edit and the unsynced file, nothing went to `~/.Trash`, and no alert appeared ([notes](evidence/4-remove-all.txt)).
- **No call and no UI.** None of the removals called the extension or showed anything on screen. The preserved folders stay in `~/Library/CloudStorage/` until someone moves them.

### Not observed

- How long the system waits after a resolved `notAuthenticated` if the app never calls `signalErrorResolved`. The run turned the refusal off and signalled in the same second. The doubling backoff suggests the next retry would have come about 160 s after the previous one.
- Whether a disconnection survives logging out, restarting the Mac, or fileproviderd restarting. The run killed only the extension and the host app.
- Alerts from apps other than TextEdit. TextEdit built both open-failure alerts from the error the system returned, so other apps may word them differently.
