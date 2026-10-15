# Air Live Drive and MEGAsync teardown

Findings from 2026-10-15, gathered with REA (engine-free Mach-O, plist, signature and managed-metadata inspection), `nm`, `strings`, and `fileproviderctl`. REA had no disassembler configured (Ghidra, Hopper, IDA), so nothing was decompiled. Air Live Drive's main assembly is obfuscated with anti-tamper checks; it was left unread beyond its metadata names.

Air Live Drive is a behavioural reference for Kumo. Kumo's code comes from Apple's documentation and the MEGA SDK.

## Air Live Drive 1.0.2 (build 13)

Bundle `com.airlivedrive.air-live-drive`, team `37W2V4LKG8`, minimum macOS 13.0. Extension binary SHA-256 `f1f03b07408eb1bc00deeb5048507664287a706698cfaa26cb388e413e7561b4`.

### Architecture

- The host app is .NET for macOS (CoreCLR, `Microsoft.macOS` 13.3). Its assembly is `Contents/MonoBundle/.xamarin/osx-arm64/Air Live Drive.dll`.
- The File Provider extension (`AirLiveDriveFileProvider.appex`) is a small native Swift binary. Its types are `FileProviderExtension`, `FileProviderEnumerator`, `FileProviderItem`, `IpcClient`, `IpcRequest`, `IpcResponse`, `IpcEvent` and `ItemMetaDTO`.
- The extension forwards every File Provider call to the host app over `NWConnection` on a Unix-domain socket. When the socket is unreachable it logs `host unreachable at %s` and launches the host app (`openApplicationAtURL`). The extension has no cloud logic of its own.
- The host app owns domain management through `NSFileProviderManager` (metadata names `AddDomainAsync`, `RemoveDomainAsync`, `ReconnectDomainAsync`, `SignalEnumerator`, `EvictItemAsync`) and serves the socket through `UnixDomainSocketEndPoint`.
- No MEGA SDK library ships in the bundle. The app also carries AWS S3, Azure Blob and SSH.NET clients, so it is a multi-cloud product that probably implements MEGA's protocol itself in C# (inference).
- Item identifiers are opaque 32-hex strings, such as `090328b9ec094dbcb8bfdc0a8c01391d`, rather than MEGA node handles. Item versions are 15-character hex strings. Both suggest a local identifier mapping table (inference).

### Extension declaration (Info.plist)

- `NSExtensionPointIdentifier` is `com.apple.fileprovider-nonui`, with `NSExtensionFileProviderReplicatedExtension` and `NSExtensionFileProviderSupportsEnumeration` set.
- `NSExtensionFileProviderDocumentGroup` is `37W2V4LKG8.group.com.airlivedrive`.
- Custom actions: Refresh, Share link, and Play Online Video (audiovisual content only).
- Entitlements: app sandbox, the app group, and network client.

### Observed runtime state

`fileproviderctl evaluate` on items in the user's MEGA domain:

- Files are dataless placeholders until opened (`stat` flags `0x40000060`, zero blocks for an 85 MB file).
- Effective content policy is 1, download lazily.
- `Decorations:` is empty on every item.
- Capabilities lack `allowsTrashing` (bit 4). A folder reports `0x2400006F`, a file `0x2000002F`.
- `Provider supports upload with fail on conflict: no`.

### Features Air Live Drive lacks

Each was checked against the extension's strings and selectors and its Info.plist:

- Thumbnails (`NSFileProviderThumbnailing`)
- Partial content fetching (`NSFileProviderPartialContentFetching`), which streams part of a large file. Air Live Drive offers a "Play Online Video" action instead.
- Custom Finder decorations (`NSFileProviderItemDecorating`, `NSFileProviderDecorations`)
- A service source for app-to-extension communication (`NSFileProviderServiceSource`)
- Search (`NSFileProviderSearching`, macOS 26)
- Fail-on-conflict uploads (macOS 26 sync controls)
- Trashing capability on items

It does implement `materializedItemsDidChange` and `pendingItemsDidChange`, the working-set enumerator, and `contentPolicy` on items.

## MEGAsync 6.6.2

Bundle `mega.mac`. A Qt application that mirrors folders to local disk. Its only Finder integration is `MEGAShellExtFinder.appex`, a Finder Sync extension that draws badges. It has no File Provider extension.

## Reproduce

```sh
pluginkit -m -v -p com.apple.fileprovider-nonui
plutil -p "/Applications/Air Live Drive.app/Contents/PlugIns/AirLiveDriveFileProvider.appex/Contents/Info.plist"
codesign -d --entitlements :- "/Applications/Air Live Drive.app/Contents/PlugIns/AirLiveDriveFileProvider.appex"
fileproviderctl evaluate "<path inside ~/Library/CloudStorage/AirLiveDrive-...>"
```
