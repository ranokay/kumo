# Put Back in a File Provider trash

Tested on 2026-11-04 on macOS 27.2 (26B123), File Provider 4838.41.1, with
Kumo Dev signed in to `kudos-tutu-shady@duck.com`. Each result comes from one
run on one Mac. What Kumo does is decided in
[Renames, moves and the Trash apply on MEGA](https://github.com/ranokay/kumo/issues/65).

## What Finder gates Put Back on

- A file created in `Kumo tests/` and trashed with Cmd-Delete moved to
  `~/Library/CloudStorage/Kumo-kudos-tutu-shady@duck.com/.Trash/`. The domain
  trash is a real File Provider trash, not `~/.Trash`.
- With Kumo's earlier trashed-item capabilities (no `.allowsTrashing`), File >
  Put Back was greyed out in Finder's unified Trash. The same menu invocation
  restored a local trashed file and iCloud Drive's trashed item, so the menu and
  the selection were right.
- Case 1: adding `.allowsTrashing` to a trashed item's capabilities turned File >
  Put Back on. `fileproviderctl evaluate` then reported capabilities
  `536871039` (`0x2000007F`, `rwdpfetT----` for this item) for the trashed item.
- Case 1 was invoked. Finder issued `modifyItem` with `changedFields` raw `4`
  (`parentItemIdentifier` only) and the original folder as the parent
  (`1d5e2711c119c307` for `Kumo tests`). The calls were:

  ```text
  modifyItem call identifier=1db4e6e401cacf9c identifier=1d5e2711c119c307 count=4 flag=false
  app changed an item identifier=1db4e6e401cacf9c identifier=000000869c007c57 flag=false
  ```

  fileproviderd completed the `update-item` with that parent, and
  `kumo-mega list /Kumo tests` showed the file back under `Kumo tests`;
  `kumo-mega rubbish` no longer listed it. The file's `fileproviderctl
  evaluate` then reported `isTrashed = 0` and the original parent.
- A first invocation at 02:00 moved the file locally, but fileproviderd's
  `update-item` for `diffs:parentID` answered `Cocoa 3328` (“feature is not
  supported”) within milliseconds, and MEGA kept the item in the Rubbish Bin.
  On this branch a content-less `modifyItem` cannot return `featureUnsupported`
  (`Extension/ContentsUploading.swift:69-77` forwards a rename or move);
  `main`'s `forwardMetadataModify` does return it for a rename or move
  (`6d67e81:Extension/ContentsUploading.swift:68-76`), so the likely cause is an
  older Kumo Dev extension build that was still serving the call. Which build it
  was is not confirmed. A later invocation after the current extension was
  installed applied the move.
- Cases 2 and 3 were not run: the stop rule was the first case that enables Put
  Back, and case 1 did.

## The earlier extended-attribute experiment

Before testing the capability bit, I tried the put-back marker:

- Adding `com.apple.fileprovider.trash-put-back#PN` to Kumo's extension
  Info.plist, rebuilding, reinstalling and restarting the extension did not
  change the trash call: `modifyItem` still received `changedFields` `4`, no
  `.extendedAttributes`, and no attributes on the item.
- Adding the attribute directly to a trashed Kumo file made fileproviderd call
  `modifyItem` with `changedFields` `512` (`extendedAttributes`). Kumo's
  completion returned an item without it; fileproviderd logged
  `unsupported:…|xattrs|…` and removed the attribute from its item record.
- A temporary build that returned `item.extendedAttributes` on the completion
  made fileproviderd keep the attribute in its FS snapshot, but File > Put Back
  stayed greyed out. That test ran with `.allowsTrashing` still missing, so it
  says nothing about the marker together with the capability bit.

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
  Its capabilities are `805306495` (`0x3000007F`), which includes
  `.allowsTrashing` (bit 4) and a private bit 28 (`0x10000000`).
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

## What the shared cache shows

A short `strings` pass over
`/System/Volumes/Preboot/Cryptexes/OS/System/Library/dyld/dyld_shared_cache_arm64e.*`
found Finder's `FIPutBackOperation`, `fetchOriginalLocationsAndNames`, the
`kPutBackOperation`/`PUTBACK`/`PutBack` strings, and the
`BRAdditions` `br_putBackTrashedItemAtURL:` methods. It did not find a
`canPutBack` or `trash-put-back` gating string in that pass. The gating result
above comes from the capability experiment, not from disassembling the menu
path.

## Conclusion

Finder gates File > Put Back on the trashed item reporting `.allowsTrashing`,
even though it is already in the Trash. With that bit, Finder sends the original
parent in `modifyItem`, so Kumo needs no bookmark or put-back attribute of its
own; the move applies on MEGA. The put-back marker and CloudDocs-private
bookmark are not required for a local File Provider Put Back.
