# Finder badges, actions and alerts from a File Provider

Tested on 2026-10-21 on macOS 27.2 (Darwin 27.2), Xcode 27.0, with the throwaway prototype in `prototypes/finder-badges/` on the branch `prototype/finder-badges`. The prototype is a Personal Team signed Drive with a fake tree and no MEGA. What Kumo shows is decided in [Which badges and Finder actions does Kumo show?](https://github.com/ranokay/kumo/issues/19).

## Badges

Badges are entries in `NSFileProviderDecorations` in the extension's `NSExtension` dictionary, each with `Identifier`, `Category`, `BadgeImageType` and `Label`. Items return the identifiers they carry from `decorations` (`NSFileProviderItemDecorating`).

- **Artwork.** The host app's Info.plist exports one type per badge in `UTExportedTypeDeclarations`, with `UTTypeIconFile` naming an `.icns` file in the app's Resources. This is Nextcloud's pattern, and it works under Personal Team signing.
- **System artwork.** `BadgeImageType` can also name a badge macOS ships, such as `com.apple.icon-decoration.badge.pinned`, `.locked`, `.drop-folder`, `.warning`, `.private-folder`, `.syncing`, `.checkmark`, `.comments`, `.heart`, `.in-review`, `.trending`, `.locked-by-collaborator` or `.locked-by-user` (`/System/Library/CoreServices/CoreTypes.bundle/Contents/Info.plist`).
- **Size.** Finder draws custom badges in the same fixed slot as its own. Artwork grows only by filling the canvas edge to edge.
- **Icon cache.** The system caches a badge type's icon by type identifier. New artwork under an existing identifier doesn't appear, even after the extension is registered again. A new identifier does.
- **One per category.** With two `Badge` decorations on one item, Finder drew the second. The header says only the first is displayed (`NSFileProviderItemDecoration.h:55-59`). Return at most one decoration per category.
- **`FolderBadge`.** A type conforming to `com.apple.icon-decoration.badge`, as the header asks (`NSFileProviderItemDecoration.h:48-49`), is drawn as a small black glyph in the corner. A type conforming to `com.apple.icon-decoration.emboss` is embossed on the folder.
- **Labels.** `Label` takes `NSStringFormat` plus `NSStringFormatValues` key paths such as `item.userInfo.bl`. Finder shows the resolved text as a tooltip when the pointer is over the badge, and puts it in the icon's accessibility description: "Taxes 2025.pdf, Kept downloaded, Public link". The set of badges is fixed at build time, but its text follows the item.
- **Redrawing.** Once the system has an item's new decorations, an open Finder window keeps drawing the old badges until it's closed and reopened.

## What Finder shows by itself

- An item with `isShared` and `ownerNameComponents` gets the decoration `com.apple.FileProvider.SharedByOther`. Folders get Apple's shared emboss, and the name has "Shared by Carol" under it.
- `isSharedByCurrentUser` gives `com.apple.FileProvider.SharedByMe`, shown as "Shared by Me".
- `Shared with me`, which the Account can't write to, got Finder's lock badge in the leading corner. The read-only Shared folder `Design`, which carried a Kumo badge, showed no lock.
- Placeholders keep Finder's cloud icon beside the name. Custom badges sit on the icon, so the two don't collide.

## Finder actions

- `NSExtensionFileProviderActions` rules receive `fileproviderItems`. A rule of the form `SUBQUERY(fileproviderItems, $i, <condition>).@count > 0` shows the action when any selected item matches.
- `inheritedUserInfo` holds the `*.inherited` keys of an item's ancestors, as the header describes (`NSFileProviderItem.h:604-634`).
- A subscripted dotted key such as `$i.inheritedUserInfo["kd.inherited"]` throws inside `NSPredicate` when the key is missing. Test for its presence instead: `NOT ("kd.inherited" IN $i.inheritedUserInfo.@allKeys)`.
- `performAction` reports only an error, so anything the user sees, such as a copied link, goes through the app. The prototype's extension launched its sandboxed host app with `NSWorkspace.openApplication`, and the app copied the link and posted a notification.

## Alerts

`NSFileProviderUserInteractions` declares alerts for `Move`, `MoveOut`, `MoveIn`, `Copy`, `Trash`, `Delete`, `Rename` and others (`NSFileProviderItem.h:640-744`). Rules read `sourceItem`, `destinationItem` and `sourceItemsCount`, and alert text takes values such as `firstMatchingItem.filename` and `matchingItemsCount`.

iCloud Drive's extension is a full working example of rules and wording. Its rules are in `/System/Library/PrivateFrameworks/CloudDocs.framework/PlugIns/com.apple.CloudDocs.iCloudDriveFileProvider.appex/Contents/Info.plist`, and its English text is under the `en-macos` key of `InfoPlist.loctable` beside it. It identifies a share by a short `userInfo` key and compares `sourceItem.userInfo.sr != destinationItem.userInfo.sr`, which the prototype copied.

## MEGA

Creating or removing a public link needs owner access. `MegaClient::exportnode` checks `checkaccess(n, OWNER)` (`src/megaclient.cpp:14978`, SDK v10.21.0), so no access level in a Shared folder allows it.

## Inspecting

- `fileproviderctl evaluate <path>` prints an item's decorations, sharing state and content policy. It also evaluates every action rule against the item, ending each line in `YES` or `NO`.
- `screencapture -l <window>` failed here for lack of Screen Recording permission. cua-driver's `get_window_state` returned the Finder window's screenshot and the icons' accessibility descriptions, badge labels included.
- The extension's `Logger.info` messages don't persist. Read them soon after a run with `/usr/bin/log show --info`.

## Reproduce

```sh
git switch prototype/finder-badges
cd prototypes/finder-badges
./build.sh && ./proto.sh install   # then turn the Drive on in System Settings
./proto.sh download-kept
./proto.sh uninstall               # afterwards
```
