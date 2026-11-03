# Put Back in a File Provider trash

Tested on 2026-11-04 on macOS 27.2 (26B123), File Provider 4838.41.1, with
Kumo Dev signed in to `kudos-tutu-shady@duck.com`. Each result comes from one
run on one Mac. What Kumo does is decided in
[Renames, moves and the Trash apply on MEGA](https://github.com/ranokay/kumo/issues/65).

## What Finder does with Kumo's trash

- A file created in `Kumo tests/` and trashed with Cmd-Delete moved to
  `~/Library/CloudStorage/Kumo-kudos-tutu-shady@duck.com/.Trash/`. The domain
  trash is a real File Provider trash, not `~/.Trash`.
- **File > Put Back** is disabled for that item in Finder's unified Trash. The
  same menu invocation is enabled for a local trashed file and for iCloud
  Drive's item below, so the menu and the selection are right.
- Trashing calls `modifyItem` with `changedFields` raw value `4`
  (`parentItemIdentifier` only), `.extendedAttributes` false, and no extended
  attributes on the item. The app answers with the row and no put-back data.
- The trashed file carries only `com.apple.macl` and `com.apple.provenance`.
  `fileproviderctl evaluate` reports
  `parentItemIdentifier = NSFileProviderTrashContainerItemIdentifier`,
  `isTrashed = 1`, and capabilities `536871023` (`rwdpfet-----`).
- Kumo's extension declares no
  `NSExtensionFileProviderAdditionalSyncableExtendedAttributes`.

## iCloud Drive, for comparison

- A file created in `~/Library/Mobile Documents/com~apple~CloudDocs` and
  trashed with Cmd-Delete moved to `~/Library/Mobile Documents/.Trash/`
  (iCloud's domain trash, not `~/.Trash`). `fileproviderctl evaluate` reports
  `parentItemIdentifier = NSFileProviderTrashContainerItemIdentifier` and
  `isTrashed = 1`.
- The trashed file carries
  `com.apple.fileprovider.trash-put-back#PN = a1` (two bytes) and
  `com.apple.clouddocs.private.trash-parent-bookmark#B =
  com.apple.CloudDocs/root/1bcc07653002fe61436f823fdfbcd41cc59b44b8`.
  Its capabilities are `805306495` (`rwdpfetTP---`).
- iCloud's
  `com.apple.CloudDocs.iCloudDriveFileProvider.appex/Contents/Info.plist`
  lists both attributes under
  `NSExtensionFileProviderAdditionalSyncableExtendedAttributes`, along with
  other CloudDocs-private attributes.
- **File > Put Back** is enabled for the iCloud item in the same unified Trash.
  Invoking it restored the file to `com~apple~CloudDocs`. Trashing it again
  brought the two attributes back.

## Google Drive, which could not be compared

The `com.google.drivefs.fpext/gdrive-…` domain is registered and
`~/Library/CloudStorage/GoogleDrive-yuuta.dev@gmail.com` exists, but Google
Drive.app is not installed and no `drivefs` process runs. A file copied into
`My Drive` is not a provider item: `fileproviderctl evaluate` answers
`NSFileProviderErrorDomain -1005, "The file doesn't exist"`, and Finder's Move
to Trash is disabled. The domain therefore cannot show a comparable trash.

## The extended-attribute experiment

- Adding `com.apple.fileprovider.trash-put-back#PN` to Kumo's extension
  Info.plist, rebuilding, reinstalling and restarting the extension did not
  change the trash call: `modifyItem` still received `changedFields` `4`, no
  `.extendedAttributes`, and no attributes on the item.
- Adding the attribute directly to a trashed Kumo file (the system's own value
  `a1`) made fileproviderd call `modifyItem` with `changedFields` `512`
  (`extendedAttributes`), `.extendedAttributes` true, and the attribute in
  `item.extendedAttributes`. Kumo's completion returned an item without it;
  fileproviderd logged `unsupported:…|xattrs|…` and removed the attribute from
  its item record.
- A temporary build that returned `item.extendedAttributes` on the completion
  made fileproviderd keep the attribute in its FS snapshot
  (`xa:…r.t#PN:{2}`, with no `xattrs` in the unsupported list). File > Put Back
  stayed disabled. The build was reverted.

## Conclusion

The system does not give a File Provider the original location of a trashed
item. It only round-trips extended attributes the provider already supports.
iCloud stores that location itself, in a CloudDocs-private original-parent
bookmark, and marks the item with `com.apple.fileprovider.trash-put-back#PN`.
The generic marker alone is not enough for Finder to offer Put Back. Enabling
it for Kumo would mean supplying and persisting a confirmed location format,
which the File Provider API does not document; a move out of the Trash through
`modifyItem` still works and is what MOVE-2 drives through fileproviderd.
