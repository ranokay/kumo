# File Provider APIs behind each v1 feature

Checked on 2026-10-15 against the macOS 27.0 SDK in Xcode 27.0 (build 27A266a) on Darwin 27.2. The SDK headers carry availability annotations, so macOS 26 and macOS 27 additions can be told apart. Kumo's minimum is macOS 26, decided in [What does Kumo v1 include?](https://github.com/ranokay/kumo/issues/5).

Citations of the form `NSFileProviderItem.h:253` point into `MacOSX27.0.sdk/System/Library/Frameworks/FileProvider.framework/Headers/`. URLs point to Apple's documentation, which was read through its JSON endpoint (`developer.apple.com/tutorials/data/documentation/<path>.json`). Anything marked "inference" is a conclusion the cited sources do not state outright.

## Summary

| v1 feature | API | First macOS | Info.plist key or entitlement |
|---|---|---|---|
| Finder thumbnails for Placeholders | `NSFileProviderThumbnailing` | 11.0 | none found |
| Streaming part of a large file | `NSFileProviderPartialContentFetching` | 12.3 | none; `NSExtensionFileProviderDownloadPipelineDepth` tunes concurrency |
| Custom badges | `NSFileProviderItemDecorating` | 11.0 | `NSFileProviderDecorations`, plus an exported UTI conforming to `com.apple.icon-decoration.badge` |
| Finder search | `NSFileProviderSearching`, `NSFileProviderDomain.supportsStringSearchRequest` | 26.0 | none |
| Uploads that stop when the cloud copy changed | `NSFileProviderModifyItemFailOnConflict`, `NSFileProviderErrorLocalVersionConflictingWithServer` | 26.0 | `NSExtensionFileProviderSupportsFailingUploadOnConflict` |
| Rubbish Bin as the Finder trash | `supportsSyncingTrash`, `NSFileProviderTrashContainerItemIdentifier`, `allowsTrashing` | 13.0 / 11.0 | none |
| Get link and Refresh actions | `NSFileProviderCustomAction` | 11.0 | `NSExtensionFileProviderActions` |
| Keep Downloaded | `contentPolicy`, `requestDownloadForItem`, `evictItem` | 13.0 | none |
| Shared with me access levels | `NSFileProviderItemCapabilities`, `fileSystemFlags` | 11.0 | none |
| Ignore rules | `NSFileProviderErrorExcludedFromSync` | 13.0 | none |

The extension's principal class adopts each protocol in the table alongside `NSFileProviderReplicatedExtension`. The exception is `NSFileProviderItemDecorating`, which the item class adopts (inference from the headers cited below).

## Finder thumbnails for Placeholders

**API.** The `NSFileProviderThumbnailing` protocol and its one method, `fetchThumbnails(for:requestedSize:perThumbnailCompletionHandler:completionHandler:)`, are available from macOS 11.0 (`NSFileProviderReplicatedExtension.h:1063-1116`). `NSFileProviderThumbnailing.h:15-16` declares a category with the same selector on `NSFileProviderExtension`. That category is iOS-only (`FILEPROVIDER_API_AVAILABILITY_V2` is `API_UNAVAILABLE(macos)`, `NSFileProviderDefines.h:13`), so Kumo uses the protocol.

**Info.plist.** Neither the header nor the documentation names a key. Implementing the protocol is enough (inference).

**How the system calls it.** The system passes a batch of item identifiers and one requested size. The extension calls the per-thumbnail handler once per identifier, then the final handler (`NSFileProviderReplicatedExtension.h:1069-1082`). Apple's documentation says the system produces thumbnails for local files itself and calls this method only for remote items. It caches the results and asks again only for new items (https://developer.apple.com/documentation/fileprovider/nsfileproviderthumbnailing/fetchthumbnails(for:requestedsize:perthumbnailcompletionhandler:completionhandler:)). The thumbnail prototype later saw Finder ask once per item and content version (`fp-thumbnails.md`).

**Limits and gotchas.**

- The cache is keyed on `itemVersion.contentVersion`. A thumbnail refreshes only when the content version changes (`NSFileProviderReplicatedExtension.h:1088-1089`, `NSFileProviderItem.h:93-98`).
- The per-thumbnail handler may be called from several threads at once (`NSFileProviderReplicatedExtension.h:1091-1095`).
- For an item with no thumbnail, pass `nil` data and a `nil` error. A global error passed to the final handler applies to every identifier not yet answered (`NSFileProviderReplicatedExtension.h:1075-1082`).
- The system cancels through the returned `NSProgress`. The extension must then call the completion handler with `NSUserCancelledError` (`NSFileProviderReplicatedExtension.h:1097-1101`). The execution-time paragraph allows "a few tens seconds" but describes "services", which looks like text copied from `NSFileProviderServicing` (`NSFileProviderReplicatedExtension.h:1103-1108`).
- Apple suggests PNG for text and vector art, JPEG for opaque photos and JPEG 2000 for photos with transparency. Any format `NSImage` reads is accepted (same documentation page).
- MEGA stores a small thumbnail and a larger preview per image (`docs/research/mega-sdk.md`). Picking one by `requestedSize` is Kumo's choice (inference).

## Streaming part of a large file

**API.** `NSFileProviderPartialContentFetching` with `fetchPartialContents(for:version:request:minimalRange:aligningTo:options:completionHandler:)` is available from macOS 12.3 (`NSFileProviderReplicatedExtension.h:1218-1339`, `FILEPROVIDER_API_AVAILABILITY_V4_1` at `NSFileProviderDefines.h:29`). Without it the system falls back to `fetchContents` (`NSFileProviderReplicatedExtension.h:1222-1223`).

**Info.plist.** None required. `NSExtensionFileProviderDownloadPipelineDepth`, an integer from 1 to 128, caps concurrent downloads per Drive (`NSFileProviderReplicatedExtension.h:1251-1256`).

**How the system calls it.** A read of a Placeholder asks for a minimal range plus a power-of-two alignment. The extension may return any aligned range that covers the request, including the whole file, and reports it as `retrievedRange` (`NSFileProviderReplicatedExtension.h:1229-1237`). Kumo can also request a range itself with `requestDownloadForItem(withIdentifier:requestedRange:)`. The system then calls `fetchPartialContents` instead of `fetchContents` (`NSFileProviderManager.h:561-563`).

**Limits and gotchas.**

- Among reads of a file, Apple's documentation says only POSIX reads trigger a partial download. The provider's own range request, above, is the other trigger. A file clone or a coordinated read downloads the whole file (https://developer.apple.com/documentation/fileprovider/nsfileproviderpartialcontentfetching). The partial content prototype found that mpv, IINA, VLC, `dd` and `cat` read with POSIX calls and QuickTime Player downloads the whole file (`fp-partial-content.md`).
- The returned file must hold the bytes at their real offsets, on the same volume as the Drive. Use `temporaryDirectoryURL()` for that location (`NSFileProviderReplicatedExtension.h:1239-1249`). Content outside the range may be sparse.
- The alignment value can change across reboots (`NSFileProviderReplicatedExtension.h:1234-1235`).
- The system always names a version. With `NSFileProviderFetchContentsOptionsStrictVersioning` set, a provider that cannot serve that version must fail with `NSFileProviderErrorVersionNoLongerAvailable`. The reading app then gets `ESTALE`, and a retry asks for the new version (`NSFileProviderReplicatedExtension.h:1225-1227`, `1298-1305`, `NSFileProviderError.h:129-136`). If MEGA gives a new file version a new node handle (open question in `docs/research/mega-sdk.md`), Kumo's identifiers and versions must still tie the old Placeholder to the new content.
- Before Kumo requests a range from a newer version of a partly downloaded file, it must call `evictItem` (`NSFileProviderManager.h:564-566`).
- `NSFileProviderMaterializationFlagsKnownSparseRanges` marks the whole file as downloaded. It works only when the range covers the whole file, and only from macOS 13.3 (`NSFileProviderReplicatedExtension.h:84-94`).

## Custom badges

**API.** The item class adopts `NSFileProviderItemDecorating` and returns `decorations`, an array of identifiers declared in Info.plist. It is available from macOS 11.0 (`NSFileProviderItemDecoration.h:63-72`).

**Info.plist.** Add `NSFileProviderDecorations` to the extension's `NSExtension` dictionary. It is an array of dictionaries with `Identifier`, `BadgeImageType`, `Category`, and a title (`NSFileProviderItemDecoration.h:15-46`):

- `Identifier` is the string the item returns, for example `$(PRODUCT_BUNDLE_IDENTIFIER).hasComments`.
- `BadgeImageType` is a UTI that must conform to `com.apple.icon-decoration.badge` (`NSFileProviderItemDecoration.h:48-49`). Apple's documentation says to declare that UTI and set its icon (https://developer.apple.com/documentation/fileprovider/nsfileprovideritemdecorating). The WWDC21 session says the artwork comes from "a UTType declared in your app" (https://developer.apple.com/videos/play/wwdc2021/10182/). Whether the host app's or the extension's Info.plist must export it is not stated.
- `Category` is `Badge` (over the icon), `Sharing` (next to the icon) or `FolderBadge` (embossed on folders only). Each category shows only its first decoration (`NSFileProviderItemDecoration.h:55-59`). The badges prototype later saw Finder draw the second of two `Badge` decorations (`finder-decorations.md`), so return at most one per category.

**How the system calls it.** Finder reads `decorations` from the items the extension returns, so a badge changes when the extension publishes an updated item (inference). `fileproviderctl evaluate <path>` prints a `Decorations:` line per item (`docs/research/air-live-drive.md`).

**Limits and gotchas.**

- The title key is inconsistent. The header's key table names `Label`, but its sample uses `LocalizedTitle` with `NSStringFormat` and `NSStringFormatValues` (`NSFileProviderItemDecoration.h:28-45`). Apple's documentation repeats both. Test both.
- The sources disagree on `Sharing`. The header shows a string taken from `Label` (`NSFileProviderItemDecoration.h:58`). The documentation says it shows the badge image below the icon.
- Text can come from item data through `NSStringFormatValues` such as `item.userInfo.unreadCommentCount` (`NSFileProviderItemDecoration.h:30-35`). The set of badges is fixed at build time.
- Finder already shows Download and upload state with its own cloud and progress icons (WWDC21 session above). Custom badges are for states Finder does not track.

## Finder search

**API.** `NSFileProviderSearching` has one method, `searchEnumerator(for:)`, that receives an `NSFileProviderStringSearchRequest` and returns an `NSFileProviderSearchEnumerator`. Results conform to `NSFileProviderSearchResult`. All are macOS 26.0 and macOS-only (`NSFileProviderSearch.h:14-118`, `FILEPROVIDER_API_AVAILABILITY_SEARCH` at `NSFileProviderDefines.h:52`).

**Info.plist.** None. The opt-in is a domain property: set `supportsStringSearchRequest = true` on the `NSFileProviderDomain` before adding it. It defaults to `false` (`NSFileProviderDomain.h:272-279`).

**How the system calls it.** When the user searches, the system calls the search method for every Account the user chose to search. It then calls `enumerateSearchResults(for:startingAt:)` until it has enough results or all of them, or the user changes or cancels the query (https://developer.apple.com/documentation/fileprovider/nsfileprovidersearching). The request carries the typed string and `desiredNumberOfResults`, a hint the extension may exceed (`NSFileProviderSearch.h:100-110`). Each result carries an item identifier usable with the replicated-extension calls, plus filename, dates, content type and size (`NSFileProviderSearch.h:14-34`).

**Limits and gotchas.**

- Returning more results in one page than `maximumNumberOfResultsPerPage` crashes the extension (`NSFileProviderSearch.h:60-66`).
- Page tokens are limited to 500 bytes. A larger token interrupts the enumeration (`NSFileProviderSearch.h:41-49`).
- The system does not retry a failed search. The extension retries internally or reports the error (`NSFileProviderSearch.h:51-57`).
- `invalidate` arrives when the user edits the query. The extension should cancel the MEGA request then (`NSFileProviderSearch.h:73-83`).
- Items in the working set are already in the local Spotlight index (`NSFileProviderItem.h:30-37`). The documentation says this protocol is only needed to search content beyond the working set. The search prototype later found this holds only for items on disk (`fp-search.md`).
- A result can name an item the system has never enumerated. Kumo's `item(for:)` must resolve any identifier the search returns (inference).
- The header calls the caller "the system search UI" (`NSFileProviderSearch.h:103`). Whether that means Finder's search field, Spotlight or both is not stated.

## Uploads that stop when the cloud copy changed

**API.** `NSFileProviderModifyItemFailOnConflict` is a `modifyItem` option, and `NSFileProviderErrorLocalVersionConflictingWithServer` (-2015) is the error to return. Both are macOS 26.0 (`NSFileProviderModifyItemOptions.h:16-29`, `NSFileProviderError.h:187-191`, `FILEPROVIDER_API_AVAILABILITY_SYNC_CONTROLS` at `NSFileProviderDefines.h:54`).

**Info.plist.** Set `NSExtensionFileProviderSupportsFailingUploadOnConflict` to `true` in the `NSExtension` dictionary (`NSFileProviderModifyItemOptions.h:20-28`). `fileproviderctl evaluate` reports the result as `Provider supports upload with fail on conflict` (`docs/research/air-live-drive.md`).

**How the system calls it.** `modifyItem` receives `baseVersion`, the last version on disk. With the option set, the extension fails if `baseVersion` differs from the server's version, and "it will be up to the system to merge the conflict and call modifyItem again with an updated baseVersion" (`NSFileProviderReplicatedExtension.h:726-729`).

**Limits and gotchas.**

- The headers do not say when the system sets this option: on every upload once the key is present, or only for some writers. Kumo cannot rely on receiving it.
- Kumo can detect conflicts without the option on any macOS version. It compares `baseVersion` with MEGA's version in `modifyItem` and returns the resolved item. Returning the server's `contentVersion` makes the system download the cloud version (`NSFileProviderReplicatedExtension.h:645-665`). That route implements the v1 rule that the cloud version keeps the name and the local edit becomes a Conflicted copy.
- How "the system merges the conflict" relates to Kumo's Conflicted copy is undocumented. The system might create its own copy, which would produce two copies.
- Apple's documentation page for this error repeats the `excludedFromSync` text (https://developer.apple.com/documentation/fileprovider/nsfileprovidererror/code/localversionconflictingwithserver). The header comment above is the accurate description.
- The same macOS 26 group adds `NSFileProviderModifyItemIsImmediateUploadRequestByPresentingApplication`. With it, Kumo calls the completion handler only once the upload is on the server (`NSFileProviderModifyItemOptions.h:30-33`).

## Rubbish Bin as the Finder trash

**API.** `NSFileProviderDomain.supportsSyncingTrash` is available from macOS 13.0 and defaults to `true` (`NSFileProviderDomain.h:240-255`). Trashed items have `NSFileProviderTrashContainerItemIdentifier` as their parent (`NSFileProviderItem.h:53-61`). Items need the `allowsTrashing` capability, bit 4 (`NSFileProviderItem.h:146-147`).

**Info.plist.** None.

**How the system calls it.**

- On macOS the system shows this trash as Finder's Trash. With `supportsSyncingTrash` on, a file trashed in Finder is reparented to the trash container (`NSFileProviderDomain.h:242-247`). The extension sees that as `modifyItem` with a changed `parentItemIdentifier` (inference from the reparenting wording). Put Back is the reverse move (inference).
- Emptying the Trash or deleting from it calls `deleteItem` (`NSFileProviderReplicatedExtension.h:773-778`).
- The extension must enumerate the trash container (`NSFileProviderItem.h:58-59`). An extension without trash support must fail that enumeration with `NSFeatureUnsupportedError` (`NSFileProviderReplicatedExtension.h:171-174`).

**Limits and gotchas.**

- `isTrashed` is iOS-only (`NSFileProviderItem.h:516-525`, `FILEPROVIDER_API_AVAILABILITY_V2`). On macOS the parent identifier alone marks an item as trashed.
- Items that reach MEGA's Rubbish Bin from another device must appear in the working set with the trash container as parent (inference).
- With `supportsSyncingTrash` off, "the system will decide how to handle the trashing operation (not guaranteed by API contract)" (`NSFileProviderDomain.h:248-249`).
- Air Live Drive sets no `allowsTrashing` bit, so trashing its files deletes them (`docs/research/air-live-drive.md`).
- Directory deletion is non-recursive unless `NSFileProviderDeleteItemRecursive` is passed. A non-empty folder without that flag must fail with `NSFileProviderErrorDirectoryNotEmpty` (`NSFileProviderReplicatedExtension.h:783-786`, `814-820`).

## Get link and Refresh actions

**API.** `NSFileProviderCustomAction.performAction(identifier:onItemsWithIdentifiers:completionHandler:)`, macOS 11.0 (`NSFileProviderReplicatedExtension.h:1118-1140`). Its actions run without UI. An action that needs UI goes in a separate File Provider UI extension (`FPUIActionExtensionViewController`, https://developer.apple.com/documentation/fileprovider/nsfileprovidercustomaction).

**Info.plist.** `NSExtensionFileProviderActions` in the File Provider extension's `NSExtension` dictionary, in the same format as File Provider UI actions (`NSFileProviderReplicatedExtension.h:1125-1127`). Each entry has three keys (https://developer.apple.com/documentation/fileproviderui/adding-actions-to-the-context-menu):

- `NSExtensionFileProviderActionIdentifier`, a unique string.
- `NSExtensionFileProviderActionName`, the localizable menu title.
- `NSExtensionFileProviderActionActivationRule`, a required predicate. Without it the action never shows. `TRUEPREDICATE` always shows it.

The predicate receives `fileproviderItems`, the selected items. It can test item properties, `userInfo`, keys ending in `.inherited` from ancestors, and `domainUserInfo` from `NSFileProviderDomainState` (`NSFileProviderItem.h:601-636`, `NSFileProviderReplicatedExtension.h:1201-1214`). Apple's key reference page lists only iOS, but the article says File Provider extensions define these actions from macOS 11. Air Live Drive and Nextcloud's macOS client both ship them (`docs/research/air-live-drive.md`; https://github.com/nextcloud/desktop/blob/7aab1c5c60c6bb4ec60e3fa11177a1ef1691a922/shell_integration/MacOSX/NextcloudIntegration/FileProviderExt/Info.plist).

**How the system calls it.** When the user picks the menu item, the system calls `performAction` with the action identifier and the selected item identifiers. Cancellation goes through the returned `NSProgress` (`NSFileProviderReplicatedExtension.h:1129-1133`).

**Limits and gotchas.**

- The completion handler only takes an error, so Get link has no return path to the user. Nextcloud's extension asks its main app over XPC to copy the link (`FileProviderExtension+CustomActions.swift` at the commit above). That XPC channel is `NSFileProviderServicing` and `NSFileProviderServiceSource` (`NSFileProviderReplicatedExtension.h:1033-1061`, `NSFileProviderService.h:18-79`). Whether the extension may write to `NSPasteboard` itself is untested.
- For Refresh, a replicated extension may signal only the working set. Other container identifiers are ignored (`NSFileProviderManager.h:85-89`). Refresh therefore fetches from MEGA, publishes changes on the working set, and calls `signalEnumerator(for: .workingSet)`.
- Showing Get link only for items Kumo can share means exposing that state through `userInfo` (inference).

## Keep Downloaded

**API.**

- `NSFileProviderItem.contentPolicy` is available from macOS 13.0 (`NSFileProviderItem.h:833-836`). Its values are described at `NSFileProviderItem.h:253-289`:
  - `inherited` is the default for every item except the root.
  - `downloadLazily` is the root's default on macOS.
  - `downloadLazilyAndEvictOnRemoteUpdate`.
  - `downloadEagerlyAndKeepDownloaded` downloads before any read, downloads remote updates as they arrive, and blocks Remove Download under disk pressure. An item moved into a folder with this policy gets a scheduled Download.
- `NSFileProviderManager.requestDownloadForItem(withIdentifier:requestedRange:)` is available from macOS 13.0. In Swift, `requestedRange` defaults to `nil`, which means the whole file (`NSFileProviderManager.h:551-576`; `FileProvider.swiftmodule/arm64e-apple-macos.swiftinterface:15-20`).
- `NSFileProviderManager.evictItem(identifier:)` performs Remove Download (`NSFileProviderManager.h:463-492`).

**Info.plist.** None needed. `NSExtensionFileProviderAllowsUserControlledEviction = false` hides the user's Remove Download command but keeps eviction by the system and the provider (`NSFileProviderItem.h:162-164`). `NSExtensionFileProviderAllowsContextualMenuDownloadEntry = 0` hides Finder's Download Now item (`NSFileProviderItem.h:708-710`).

**How the system's Keep Downloaded state reaches the provider.** No API in the SDK delivers it. No callback exists, `NSFileProviderItemFields` has no content-policy bit (`NSFileProviderItem.h:205-217`), and no modify option carries one. The policy flows one way: the extension sets `contentPolicy` on items it returns, and the system acts on it.

Finder has its own "Keep Downloaded" menu item. `Finder.app/Contents/Resources/en.lproj/LocalizableMerged.strings` on this Mac holds it under keys `N153.7_V1` and `N153.8_V1`, next to "Download Now" (`N153.3`) and "Remove Download" (`N153.4_V1`). A secondary source reports that Finder records the pin on iCloud Drive files as a protected xattr, `com.apple.fileprovider.pinned`, and that third-party apps cannot read or set it (https://eclecticlight.co/2026/10/13/pin-files-in-icloud-drive/). The system passes only syncable xattrs to the provider in `extendedAttributes` (`NSFileProviderItem.h:430-445`). Whether Finder shows its item for third-party Drives, and whether the provider sees anything when the user picks it, is unverified.

**Limits and gotchas.**

- `downloadEagerlyAndKeepDownloaded` blocks `evictItem`. An Apple engineer confirmed this and suggested a one-off `requestDownloadForItem` for files that should stay removable (https://developer.apple.com/forums/thread/739295). Nextcloud's code notes that "macOS refuses `evictItem` on items whose `contentPolicy` is `.downloadEagerlyAndKeepDownloaded`".
- The policy inherits down the tree. Removing Keep Downloaded from one file under a marked folder does nothing while an ancestor still has the policy. Nextcloud handles this by clearing the policy on the ancestors and setting it on their other children (`Item+KeepDownloaded.swift:121-140` at the commit above).
- `requestDownloadForItem` on a folder enumerates only one level. Its children stay Placeholders (`NSFileProviderManager.h:568-571`). macOS 27 adds `namespacePolicy` with `materializeEagerly`, which keeps a folder fully enumerated (`NSFileProviderItem.h:291-317`, `838-841`). It is unavailable on macOS 26. On macOS 26, Kumo must enumerate a marked folder's subtree itself and request a Download per file (inference). Nextcloud does this with a breadth-first walk of the server tree.
- A changed policy reaches the system only when the extension publishes the item again. Nextcloud calls `requestModification(of: [.lastUsedDate], forItemWithIdentifier:)` to make the system call `modifyItem` and read the fresh item (`Item+KeepDownloaded.swift:113-119`). Publishing the updated item on the working set should also work, since that is how the provider reports changes (`NSFileProviderReplicatedExtension.h:217-219`; inference that it applies to `contentPolicy`).
- The practical design, which Nextcloud ships, is a Kumo custom action named "Keep Downloaded" plus a matching "Remove Download" action. The mark lives in Kumo's database and drives `contentPolicy`. The undocumented predicate key `isRecursivelyDownloaded` can drive their activation rules (`NSFileProviderItem.h:743`).

## Shared with me access levels

**API.** `NSFileProviderItem.capabilities`, an option set available from macOS 11.0 (`NSFileProviderItem.h:126-197`, `408-414`):

| Bit | Capability | Meaning |
|---|---|---|
| 0 | `allowsReading` | open a file; on a folder, same as `allowsContentEnumerating` |
| 1 | `allowsWriting` | write a file; on a folder, same as `allowsAddingSubItems` |
| 2 | `allowsReparenting` | move |
| 3 | `allowsRenaming` | rename |
| 4 | `allowsTrashing` | move to Trash |
| 5 | `allowsDeleting` | delete |
| 6 | `allowsEvicting` | deprecated after macOS 13; use `contentPolicy` |
| 7 | `allowsExcludingFromSync` | user may exclude the item, macOS 11.3 |

Related properties are `isShared`, `isSharedByCurrentUser`, `ownerNameComponents` and `mostRecentEditorNameComponents` (`NSFileProviderItem.h:567-575`), and `fileSystemFlags` with POSIX `UserReadable`, `UserWritable` and `UserExecutable` bits (`NSFileProviderItem.h:219-239`, `416-423`).

**Info.plist.** None. `NSFileProviderUserInteractions` can show alerts before a move, copy, trash or delete matches a predicate, for example moving an item into a shared folder (`NSFileProviderItem.h:638-711`).

**How the system uses it.** Capabilities control which actions Finder offers on that item only. Children do not inherit them (`NSFileProviderItem.h:408-412`).

**Limits and gotchas.**

- Capabilities gate the UI only. Changes made in Terminal still arrive as `createItem`, `modifyItem` or `deleteItem` (`NSFileProviderReplicatedExtension.h:504-506`, `641-643`, `791-793`). Kumo must enforce access levels in those calls too.
- A rejected delete returns `NSFileProviderErrorDeletionRejected`, and the system puts the item back (`NSFileProviderReplicatedExtension.h:805-812`).
- Refusing a creation by returning a `nil` item deletes the local file (`NSFileProviderReplicatedExtension.h:483-486`). That loses data in a read-only share.
- Clearing `UserWritable` in `fileSystemFlags` should make read-only files read-only on disk, which also stops Terminal writes (inference from the POSIX-permission wording).
- A file the user cannot read fails `fetchContents` with `NSFileReadNoPermissionError`, which the system shows to the user (`NSFileProviderReplicatedExtension.h:378-380`).
- Mapping MEGA's access levels to these bits belongs to the MEGA SDK ticket.

## Ignore rules

**API.** `NSFileProviderErrorExcludedFromSync` (-2010), available from macOS 13.0 (`NSFileProviderError.h:138-160`). The extension returns it from `createItem` or `modifyItem` (`NSFileProviderReplicatedExtension.h:488-492`, `549-554`, `731-736`). The headers have no ignore-rule or file-pattern API. The rules live in Kumo.

**Info.plist.** None.

**How the system calls it.**

- **A new local file that matches a rule.** `createItem` returns `excludedFromSync`. The item stays on disk and is not synced. The system calls `createItem` again whenever the item's metadata changes on disk, so a rename out of the pattern starts a sync (`NSFileProviderReplicatedExtension.h:488-492`, `NSFileProviderError.h:145-147`).
- **A synced item that a new rule now matches.** Kumo calls `requestModificationOfFields(_:forItemWithIdentifier:options:)`, which schedules a `modifyItem`, and returns `excludedFromSync` from it. The system then makes sure the item and its descendants are downloaded, and calls `deleteItem` for it (`NSFileProviderError.h:141-143`, `155-158`; `NSFileProviderManager.h:446-458`).
- **A rule removed.** `signalErrorResolved(_:)` with `excludedFromSync` makes the system send `createItem` again for excluded items (`NSFileProviderError.h:149-153`, `NSFileProviderManager.h:251-262`).
- **A matching cloud item.** No API hides it, because none is needed. The system knows only the items the extension enumerates (`NSFileProviderReplicatedExtension.h:213-219`, `317-318`). Kumo leaves matching cloud items out of folder and working-set enumerations. Items reported earlier are removed with `didDeleteItems(withIdentifiers:)` on the working set (`NSFileProviderEnumerating.h:81-84`). If the local copy has edits, the system calls `createItem` with `NSFileProviderCreateItemDeletionConflicted` instead of deleting it (`NSFileProviderReplicatedExtension.h:462-470`). Kumo then returns `excludedFromSync` again (inference). The excluded-items prototype later found that refusing that `createItem` leaves the file stuck (`fp-excluded-items.md`). ADR-0008 removes only Placeholders this way and excludes downloaded items through `modifyItem`.

**Limits and gotchas.**

- The `deleteItem` that follows a late exclusion asks Kumo to forget the item. The request carries no marker that separates it from a user delete. If Kumo passes it to MEGA, the cloud copy goes to the Rubbish Bin. Kumo must remember which identifiers it just excluded (inference).
- `NSFileProviderFileSystemHidden` only hides an item from file viewers. The item still exists and still syncs (`NSFileProviderItem.h:230-235`), so it does not implement ignore rules.
- The `allowsExcludingFromSync` capability is a different feature. It lets the user exclude an item in Finder, after which "the system stops monitoring changes for the item and its children, and removes the item from the file provider" (https://developer.apple.com/documentation/fileprovider/nsfileprovideritemcapabilities/allowsexcludingfromsync). User interactions can warn on it through the `ExcludeFromSync` action (`NSFileProviderItem.h:664`).
- Neither the SDK, Apple's documentation nor the WWDC21 session says how Finder shows an excluded item. Check it in the spike with Finder and `fileproviderctl evaluate`.
- An excluded local file and a cloud file can share a path. The extension can resolve the collision itself or return `NSFileProviderErrorFilenameCollision`. With that error, the system renames one of them (`NSFileProviderReplicatedExtension.h:477-481`).

## macOS 26 and 27 additions, and other APIs the scope missed

Apple's "File Provider updates" page stops at June 2024 (https://developer.apple.com/documentation/updates/fileprovider). The list below comes from the availability macros in `NSFileProviderDefines.h:52-56`.

- **macOS 26, search.** Covered above.
- **macOS 26, sync controls.** Covered above: fail-on-conflict, the immediate-upload option, and error -2015. The group also adds `NSFileProviderUserInfoExperimentIDKey`, a domain `userInfo` number from 0 to 31. It tags Apple's telemetry and does not affect Kumo (`NSFileProviderDomain.h:299-315`).
- **macOS 27, namespace policy.** `NSFileProviderNamespacePolicy` and `namespacePolicy` (`NSFileProviderItem.h:291-317`, `838-841`; https://developer.apple.com/documentation/fileprovider/nsfileprovidernamespacepolicy). On macOS 27 this keeps a Keep Downloaded folder's tree enumerated. Kumo needs `if #available(macOS 27, *)` and a manual fallback.

Older APIs the scope does not name, but v1 needs:

- **Unfinished uploads before removing an Account.** `enumeratorForPendingItems()` lists items that have waited at least one second. The set has a size cap, and a brand-new upload is not listed (`NSFileProviderReplicatedExtension.h:955-1002`, `NSFileProviderManager.h:326-371`). `globalProgress(for: .uploading)` gives totals (`NSFileProviderManager.h:264-291`). Removal can use `NSFileProviderManager.remove(_:mode:)` with `preserveDirtyUserData` to keep unsynced edits on disk (`NSFileProviderManager.h:20-31`, `236-239`).
- **The menu-bar app talking to the extension.** `NSFileProviderServicing` with an `NSXPCListenerEndpoint`, and `NSFileProviderManager.getService(named:for:)` on the app side (`NSFileProviderService.h:18-79`). Get link and ignore rules set in Kumo's settings both need this channel or a shared app-group store.
- **Concurrency and atomicity keys.** `NSExtensionFileProviderDownloadPipelineDepth`, `NSExtensionFileProviderUploadPipelineDepth` and `NSExtensionFileProviderMetadataOnlyUploadPipelineDepth` each accept 1 to 128. `NSExtensionFileProviderAppliesChangesAtomically` skips the system's race checks (`NSFileProviderReplicatedExtension.h:158-160`, `227-246`).
- **Request origin.** `NSFileProviderRequest.isFileViewerRequest` and `isSystemRequest`. Both are valid only for enumeration and `fetchContents` (`NSFileProviderRequest.h:16-38`).
- **Testing modes.** These need the `com.apple.developer.fileprovider.testing-mode` entitlement (`NSFileProviderDomain.h:209-218`), which requires a paid membership (`docs/research/signing.md`). Kumo cannot use them.

## Open questions

- Does Finder show its own "Keep Downloaded" item for a third-party Drive on macOS 26 and 27? If it does, does the provider see anything: a `modifyItem` call, an xattr in `extendedAttributes`, or a changed `contentPolicy`? Kumo's custom action would otherwise sit next to Finder's item of the same name.
- When does the system pass `NSFileProviderModifyItemFailOnConflict` once `NSExtensionFileProviderSupportsFailingUploadOnConflict` is set? What does "the system merges the conflict" produce on disk, and does it work with Kumo's Conflicted copy?
- How does Finder show an item excluded with `NSFileProviderErrorExcludedFromSync`?
- Which UI calls `NSFileProviderSearching`: Finder's search field, Spotlight or both?
- Must the badge UTI be exported from the host app's Info.plist or the extension's? Is the decoration title key `Label` or `LocalizedTitle`?
- Can the extension write a link to `NSPasteboard` directly, or must Get link go through the menu-bar app?
- Which players read video with POSIX reads, so that partial fetching applies, and which use coordinated reads that download the whole file?
- On macOS 26, does `downloadEagerlyAndKeepDownloaded` on a folder enumerate its subfolders before access, or must Kumo walk the tree?
