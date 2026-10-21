# Excluded items in a File Provider Drive

Tested on 2026-10-21 on macOS 27.2 (26B5091g), File Provider 4838.40.92.501.2, with the throwaway prototype in `prototypes/finder-badges/` on the branch `prototype/fp-excluded`. The prototype is a Personal Team signed Drive with a fake tree and no MEGA. Its extension refuses names ending `.tmp` and folders named `ignored` with `NSFileProviderErrorExcludedFromSync` (-2010). Each result comes from one run on one Mac. The branch's `EXCLUDED.md` has the full log excerpts and screenshots. What Kumo does is decided in [How do ignore rules decide what Kumo syncs?](https://github.com/ranokay/kumo/issues/22).

## A new item the extension refuses

- The file stays on disk with its contents. `fileproviderctl evaluate` reports `isExcludedFromSync = 1`, `isUploaded = 0`, `isUploading = 1` and `uploadingError` -2010.
- Finder shows a crossed-out cloud whose label is "Ineligible". In icon view the glyph follows the name, and the icon's accessibility text includes the raw "-2010" error. The file icon is normal, and Get Info says nothing about sync.
- A refused folder's children never reach the extension. `evaluate` answers "No item for URL", and Finder labels them "Waiting to Update". fileproviderd tracks them as ignored (`itemIgnoreStateChanged(..., isIgnored: true)`).
- The system sends `createItem` again after a content edit, a modification-date change, a rename or a move, with the same template identifier. An xattr-only change sent nothing. Without a change, the system never retried.

## Late exclusion

`requestModification(of: [.contentModificationDate], forItemWithIdentifier:options:)` brought a `modifyItem` within a second, which the extension refused with -2010. Renaming a synced file into the rule gave the same sequence.

- The system downloads Placeholders first. `fetchContents` came before `deleteItem` for a Placeholder file and for a Placeholder inside a refused folder.
- Then one `deleteItem` arrives for the refused item, always with the `Recursive` option, even for a single file. Its descendants get none. The extension can't tell this `deleteItem` from a plain `rm`, which arrives with the same options.
- Everything stays on disk, downloaded. The refused items show "Ineligible", and a refused folder's children show "Waiting to Update".

## Removing a synced item through the working set

Reporting a synced item in `didDeleteItems` on the working set:

- removes a Placeholder from disk, with no extension call beyond the enumeration.
- removes a downloaded, unedited file from disk the same way.
- turns a file with an edit the extension hasn't accepted into a `createItem` with `DeletionConflicted`, its old identifier as the template, and its old content version. Refusing that call with -2010 leaves the file on disk in a state unlike any other refused item. `evaluate` reports it neither excluded nor uploading, like `.DS_Store`, and Finder keeps showing the earlier upload error. `signalErrorResolved` didn't bring it back. Only a later edit did.

## Lifting an exclusion

`signalErrorResolved` with -2010 brought `createItem` within 0.15 s for every item refused in `createItem` or `modifyItem`, late exclusions included. Once their folders were created, their children followed, including ones the extension had never seen. Every call had a new `__fp/fs/` template identifier, never the extension's old one.

## The Trash

- The domain syncs its trash by default (`supportsSyncingTrash`). The trash container must allow adding sub-items and writing. With a read-only trash container, Finder's Move to Trash of a synced file hung indefinitely with no extension call, and removing the domain finished only after Finder was relaunched.
- A refused file moved to the Trash goes to the home `~/.Trash`, with no extension call. Put Back sends `createItem` with its old template identifier and original parent.
- A file inside a refused folder goes to the Drive's Trash instead. The system sends `createItem` for it with the trash container as parent. If the extension accepts it, the file is synced into the trash. Put Back then sends `deleteItem` for that trashed copy.
- A coordinated delete (`NSFileCoordinator` with `.forDeleting`) of either file removed it with no extension call for the file. Finder's Delete Immediately itself wasn't tested.

## Files that never reach the extension

- Finder writes `.DS_Store` into the Drive, and the extension never gets a call for it. `evaluate` knows it as an item that is neither uploaded nor excluded.
- When TextEdit saves an existing document, it writes a temporary sibling such as `a.txt.sb-222b66f8-k80G`. The extension sees only `modifyItem` on the document and its folder.

## Not tested

- Saving a new document from a sandboxed app under a refused name. TextEdit's sandbox refused the scripted save path.
- What the system does when `item(for:)` returns an item, rather than `noSuchItem`, for something the extension has hidden.
