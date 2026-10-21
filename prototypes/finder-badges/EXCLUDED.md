# Excluded-from-sync spike

Facts for the ticket [How do ignore rules decide what Kumo syncs?](https://github.com/ranokay/kumo/issues/22): how macOS treats `NSFileProviderErrorExcludedFromSync` (-2010). No recommendations.

## Setup

- macOS 27.2 (26B5091g), File Provider 4838.40.92.501.2 (from `fileproviderctl dump`), MacOSX27.0 SDK. One run on 2026-10-21, 06:00 to 06:15.
- This prototype's Drive, rebuilt with a top-level folder `X` of plain test files (full access, no variant badges).
- The extension's rule: names ending `.tmp`, and folders named `ignored`. `createItem` refuses a match with -2010. `modifyItem` refuses with -2010 when the filename changes into a match, or when the item is flagged for late exclusion.
- New `proto.sh` commands: `show`, `exclude-late`, `hide`, `unhide`, `block-upload`, `unblock-upload`, `rules on|off`, `resolve-excluded`, `download`, `evict`. Paths are relative to the Drive root, such as `X/late-folder`.
- File changes came from Terminal (`echo`, `touch`, `xattr`, `mv`, `mkdir`, `rm`), from Finder and TextEdit through AppleScript, and from `open -a TextEdit`.
- Item state comes from `fileproviderctl evaluate`. Finder's status labels come from its accessibility tree, read with cua-driver.

Evidence in `excluded/`:

- `ext.log`: every extension call, from `log stream`. Its timestamps run about 20 ms later than `log show` for the same events.
- `fileproviderd.log`: fileproviderd's snapshot deletions and its -2010 and -2005 job results, from `log show`.
- Screenshots of the Finder windows.

Bit values in the log:

- createItem fields 1479 are contents, filename, parent, creation date, modification date, file system flags, and type and creator.
- modifyItem fields 128 is the content modification date, and 2 is the filename.
- createItem options 2 is `DeletionConflicted`. deleteItem options 1 is `Recursive`.

## 1. Finder display of an excluded local item (observed)

`echo hello > X/a.tmp` sent `createItem` (template id `__fp/fs/docID(169662)`, options 0), and the extension returned -2010. The file stays on disk with its contents.

- `fileproviderctl evaluate` reports `isExcludedFromSync = 1`, `isUploaded = 0`, `isUploading = 1`, and `uploadingError` -2010. A synced file reports 0, 1 and 0.
- In list view, Finder puts a crossed-out cloud in the status column (`excluded/q1-list-terminal.png`). Its accessibility label and help tag are "Ineligible". Placeholders in the same window read "Not Downloaded".
- Icon view draws the same glyph after the name (`excluded/q1-icon-view.png`). The icon's accessibility description is "renamed.tmp, The operation couldn't be completed. (NSFileProviderErrorDomain error -2010.)".
- The file icon is the normal one for its type. Get Info has no sync line (`excluded/q1-getinfo-terminal.png`).
- A copy made by Finder (`finder.tmp`, Finder `duplicate` through AppleScript) went the same way: `createItem`, -2010, "Ineligible".
- `mkdir X/ignored` with `inner.txt` inside sent `createItem` for the folder only. `inner.txt` got no call, and `evaluate` on it answers "No item for URL" (-1005). Finder shows `inner.txt` with a plain cloud outline labelled "Waiting to Update" (`excluded/q1-ignored-folder-child.png`).
- After each refusal, fileproviderd removes the item from its file-system snapshot: `delete-children<id:docID(169662) recursive why:recursive deletion, already unbound in FP continuation>`.

When does the system send `createItem` again? Each case below changed `a.tmp` once (ext.log 06:03:02 to 06:04:12). Every repeat call carried the same template id.

| Change on disk | `createItem` again? |
|---|---|
| Content edit (`echo more >>`) | yes |
| Modification date only (`touch -m`) | yes |
| Extended attribute only (`xattr -w`) | no call within 20 s |
| Rename to `b.tmp` | yes, with the new name |
| Move into `X/sub/` | yes, with the new parent |
| Rename to `a.txt` | yes. The rule no longer matched, so the extension created the item and it synced (`isUploaded = 1`) |

Without a change, the system did not retry. `a.tmp` got no call between 06:01:01 and the edit at 06:03:02. `finder.tmp` got none between 06:04:48 and the `signalErrorResolved` at 06:11:23.

Not tested: TextEdit saving a new document as `.tmp`. TextEdit's sandbox refused the scripted `save in` path ("You don't have permission"), so the file never reached the Drive.

## 2. Late exclusion (observed)

`proto.sh exclude-late <path>` flags the item and calls `requestModification(of: [.contentModificationDate], forItemWithIdentifier:options:)`. Each time, `modifyItem` came within a second with fields 128 only, and the extension returned -2010.

| Case | Calls (ext.log) |
|---|---|
| (a) downloaded `late-downloaded.txt` | 06:07:14.627 `modifyItem`, -2010. 06:07:14.950 `deleteItem` id `9b17f85a`, options 1. No `fetchContents`. |
| (b) Placeholder `late-placeholder.txt` | 06:07:33.753 `modifyItem`, -2010. 06:07:33.780 `fetchContents`. 06:07:34.439 `deleteItem`, options 1. |
| (c) `late-folder/` holding downloaded `downloaded.txt` and Placeholder `placeholder.txt` | 06:07:47.346 `modifyItem` on the folder, -2010. 06:07:47.374 `fetchContents placeholder.txt`. 06:07:47.970 `deleteItem` on the folder only, options 1. Then `item(for:)` on both children, which the prototype answered with `noSuchItem`. |

- **Placeholders downloaded first.** The system downloaded the Placeholders before `deleteItem`, in (b) and (c).
- **One `deleteItem`.** The system sent one `deleteItem` for the excluded item, always with the `Recursive` option, even for a single file. Descendants got no `deleteItem`. fileproviderd logged `FP snapshot mutation: delete<id:45cb5cfa why:deleted not reconciled>` for each child.
- **What stays on disk.** Everything stays, all downloaded (`ls -lO` no longer shows `dataless`).
- **System state.** `evaluate` on each excluded item gives the same answer as for `a.tmp`: excluded, uploading, -2010. On the folder's children it answers "No item for URL".
- **Finder.** Finder shows the crossed-out cloud ("Ineligible") on the three items (`excluded/q2-after-late-exclusion.png`), and "Waiting to Update" on the folder's children (`excluded/q2-late-folder-children.png`).

Related observations:

- The `deleteItem` after an exclusion carries options 1 and the base version. A plain `rm` of a synced file (06:15:03) arrived as the same `deleteItem` with options 1.
- Renaming a synced file into the rule (`sub/a.txt` to `sub/renamed.tmp`, 06:14:47) gave `modifyItem` fields 2, then -2010, then `deleteItem` options 1 0.2 s later. That is the same sequence as a requested late exclusion. The file stayed on disk, excluded.
- Editing a late-excluded file (06:14:33) sent `createItem` with options 0 and a new `__fp/fs/` template id. The prototype created the item, because its name rule does not match `.txt`.

## 3. Hiding a cloud item through the working set (observed)

`proto.sh hide <path>` keeps the item in the fake cloud, reports it in `didDeleteItems` on the working set, and signals the working set.

- **(a) Placeholder `hide-placeholder.txt`.** The system removed the file from disk. The extension saw only the change enumeration. The Drive's `.Trash` stayed empty. `~/.Trash` was not checked.
- **(b) Downloaded, unedited `hide-downloaded.txt`.** Same as (a): the system removed the file from disk.
- **(c) Downloaded `hide-edited.txt` with a pending local edit.** The setup and result:
  - `block-upload` made `modifyItem` with contents fail with `cannotSynchronize` (-2005). The local edit at 06:09:22 gave `modifyItem` fields 129 and -2005.
  - Hiding it at 06:09:33 brought `createItem` with options 2 (`DeletionConflicted`), the old identifier `2ab84e4a` as template id, and content version 1. The prototype returned -2010.
  - The edited file stays on disk with its contents.
  - fileproviderd logged `FS snapshot mutation: delete<id:docID(169656) why:deleted on both sides>` and `FP snapshot mutation: delete<id:2ab84e4a why:deleted on both sides>`.
  - `evaluate` now reports `isExcludedFromSync = 0`, `isUploaded = 0`, `isUploading = 0`, and no error. That differs from every other -2010 item. These flags and the capabilities value (536871103) match Finder's `.DS_Store`.
  - Finder shows an error cloud whose help text is "The operation couldn't be completed. (NSFileProviderErrorDomain error -2005.)", the earlier upload error. The same showed after closing and reopening the window (`excluded/q3-after-hide.png`).
  - `signalErrorResolved` with -2010 at 06:11:23 did not send it again within 50 s. A later edit (06:12:13) did, as `createItem` with options 0 and template `__fp/fs/docID(169656)`.

## 4. Lifting the exclusion (observed)

`proto.sh rules off`, then `proto.sh resolve-excluded`, which calls `signalErrorResolved` with -2010 (06:11:23).

- Within 0.15 s, `createItem` came for every item refused by `createItem` or `modifyItem`: `ignored`, `late-folder`, `late-placeholder.txt`, `finder.tmp` and `late-downloaded.txt`. The question 2 items were included.
- After their folders were created, `createItem` came for `ignored/inner.txt`, `late-folder/downloaded.txt` and `late-folder/placeholder.txt`. The extension had never seen `inner.txt` before.
- Every call had options 0 and a new `__fp/fs/` template id, never the extension's old identifier.
- `hide-edited.txt`, refused in a `DeletionConflicted` create, got no call within 50 s.

## 5. Junk files (observed)

- **`.DS_Store`.** Finder created `X/.DS_Store` at 06:03:57 and updated it at 06:04:53, 06:08 and 06:12:47. The last update followed an AppleScript icon-size change on `X/sub`. Finder stored that folder's settings in `X/.DS_Store` and wrote no `sub/.DS_Store`.
  - The extension never got a call for it.
  - fileproviderd logged nothing with its inode (156942653).
  - `evaluate` knows it as an item with `isUploaded = 0`, `isUploading = 0` and `isExcludedFromSync = 0`.
- **TextEdit.** `open -a TextEdit X/sub/a.txt`, then an AppleScript set-text and `save` (06:13:36).
  - TextEdit's own log names a sibling temp file, `a.txt.sb-222b66f8-k80G`, in `sub`. fileproviderd saw `sub` go to 2 children and back to 1 within 50 ms.
  - The extension got `modifyItem` on `sub` (fields 128), then `modifyItem` on `a.txt` (fields 649: contents, last used date, modification date and extended attributes).
  - The extension got no `createItem` for the temp file.

## 6. Moving an excluded item to the Trash

Second run, 2026-10-21 09:31 to 09:41. Evidence: `excluded/ext-q6.log` (extension calls, from `log stream`) and `excluded/fileproviderd-q6.log`.

### Trash support in the prototype (observed)

- The host app never sets `supportsSyncingTrash`, which defaults to YES (`NSFileProviderDomain.h:240-255`). `fileproviderctl dump` lists the domain with `features: repl,syncTrash`, and the Drive has a `.Trash` folder at its root.
- The extension answers `item(for: .trashContainer)` and enumerates the trash container's children.
- The trash container's capabilities were read-only, so the Drive's `.Trash` was `dr-x`. A Finder Move to Trash of a synced file then stalled. Finder showed "Moving 'q6-synced.txt' to 'Trash'" indefinitely, the extension got no call, and fileproviderd logged only an `NSFileCoordinator requested ... to provide item` (options 0x20000000).
- Finder's stop button did not end the stalled move. `NSFileProviderManager.remove` waited until Finder was relaunched, then finished.
- Fix: the trash container now reports `allowsAddingSubItems` and `allowsWriting`. After rebuilding and re-adding the domain, `.Trash` is `drwx`. The domain came back enabled without any action in System Settings.
- Baseline after the fix: Finder's Move to Trash (Finder `delete` through AppleScript) of a synced file gave `modifyItem` with fields 4 (parent). The file moved to the Drive's `.Trash`.

### Move to Trash (observed)

Test items: `X/trash-me.tmp`, refused in `createItem`, and `X/q6/ignored/inside.txt`. The folder `X/q6/ignored` was refused, and `inside.txt` never reached the extension.

| Item | Extension calls | Where the file went |
|---|---|---|
| `trash-me.tmp` | none for the file. Only `modifyItem` on `X` (fields 128) | `~/.Trash/trash-me.tmp`, the user's home Trash. Finder's AppleScript result was `document file trash-me.tmp of item .Trash of folder ranokay`. `evaluate` there answers "No item for URL". |
| `q6/ignored/inside.txt` | `createItem ignored` again, refused. Then `createItem inside.txt` with parent `NSFileProviderTrashContainerItemIdentifier`, options 0, template `__fp/fs/docID(169696)` | The Drive's `.Trash`. The extension accepted the item (`.txt` matches no rule), so it now exists in the fake cloud's trash. `evaluate` reports `isTrashed = 1`, `isUploaded = 1`, `isExcludedFromSync = 0`. |

fileproviderd tracks the children of an excluded folder as "ignored". The log shows `itemIgnoreStateChanged(.main(docID(169696)), isIgnored: true)` when `ignored` is refused. While Finder moved `inside.txt` out, the folder flipped `isIgnored: false` and back to `true`.

Finder's Trash window lists items from the home Trash and the Drive's trash together. `trash-me.tmp` shows no status glyph there.

### Put Back (observed)

Put Back used File > Put Back on the item, selected in Finder's Trash window, through cua-driver `invoke_menu`.

- **`trash-me.tmp`** returned to `X`. The system sent `createItem` with the same template id as before trashing (`__fp/fs/docID(169695)`) and the original parent. The extension refused it, so the file is excluded again: `isExcludedFromSync = 1`, -2010, the same as before.
- **`inside.txt`** returned to `X/q6/ignored/`. The system sent `createItem ignored` again (refused), then `deleteItem` for the trashed copy's identifier `165561fd`, options 1. Afterwards `evaluate` on `inside.txt` answers "No item for URL" again, its state before trashing. The prototype passed that `deleteItem` to its fake cloud, which removed the trashed copy.

### Delete Immediately (substitute observed, Finder command not tested)

- Not tested in Finder: "Delete Immediately…" is the Option-key alternate of Move to Trash.
  - Pressing it through accessibility did nothing.
  - ⌥⌘⌫ sent to Finder's process in the background failed to deliver.
  - Foreground keyboard control of the desktop was not used.
- Substitute: a coordinated delete. It runs `NSFileCoordinator` `coordinate(writingItemAt:options: .forDeleting)`, then `FileManager.removeItem`, with no Trash.
- **`trash-me.tmp`.** The file is gone from disk and is in neither trash. The extension got nothing for it, only `modifyItem` on `X` (fields 128).
- **`q6/ignored/inside.txt`.** The file is gone from disk. The extension got `createItem ignored` again (refused) and nothing for `inside.txt`.

## Prototype limits

- After the rule was lifted, the extension created new identifiers for items whose old nodes it still kept hidden. The fake cloud ignores the name clash.
- `item(for:)` returns `noSuchItem` for hidden items. The system's behaviour with a different answer was not tested.
- These results come from one run on one Mac, with no repetition.
