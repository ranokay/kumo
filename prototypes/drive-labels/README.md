# Drive label prototype

Throwaway prototype for [How does Finder label each Drive?](https://github.com/ranokay/kumo/issues/30). It is a read-only File Provider over a fixed two-level tree, with no MEGA. The host app adds, renames and removes domains, and `build.sh` builds the same code under different names, so Finder's labels show which name each place reads.

## Run

```sh
./build.sh split      # or: shipping, dev
./proto.sh install    # registers the extension
./proto.sh add 7F3A2C first.account@example.com
```

Turn the app on once in System Settings > General > Login Items & Extensions > File Providers.

| Variant | App file | `CFBundleName` | `CFBundleDisplayName` | Extension's `CFBundleDisplayName` |
|---|---|---|---|---|
| `split` | `Kumo Proto.app` | KumoBundleName | Kumo Display Name | Kumo Ext Display |
| `shipping` | `Kumo.app` | Kumo | Kumo | Kumo |
| `dev` | `Kumo Dev.app` | Kumo Dev | Kumo Dev | Kumo Dev |

The executable is `KumoLabelsProto` in every variant. The bundle ID is `dev.ranokay.kumoproto.labels`.

| Command | What it does |
|---|---|
| `add <identifier> <display name>` | `NSFileProviderManager.add`; an existing identifier gets the new display name |
| `add-hidden <identifier> <display name>` | the same with `isHidden = true` |
| `remove <identifier>`, `remove-all` | `remove(_:mode: .removeAll)` |
| `domains` | `getDomains`, with `userEnabled`, `hidden` and each root's user-visible URL |
| `storage` | lists `~/Library/CloudStorage/` |
| `logs [5m]`, `fplogs [5m]` | the extension's log; fileproviderd lines naming the provider |
| `uninstall` | removes every domain, then unregisters the extension and the app |

## The run

- macOS 27.2 (26B5091g), FileProvider.framework 4838.40.92.501.2, MacOSX27.0 SDK, Xcode 27.0. One run on 2026-10-23, 06:12 to 07:01 local time.
- Finder's labels come from its accessibility tree through cua-driver, which opened each window in the background. Screenshots are in `evidence/`.
- Air Live Drive was installed with one domain. `fileproviderctl dump` obfuscates its display name as `M{17}y.com`, and its folder is `AirLiveDrive-Mega-mega@ranokay.com`.

## What the prototype showed

### Where the label comes from

- **One domain.** The sidebar, the path bar and the root's window title say "Kumo Proto", the app's file name ([screenshot](evidence/1-one-drive.png)). System Settings lists the app as "Kumo Proto" too. The domain's display name, `CFBundleName`, `CFBundleDisplayName`, the extension's display name and the executable name appear nowhere. Air Live Drive, with one domain, is "Air Live Drive" in the sidebar.
- **Several domains.** With two or more, every label becomes the file name, " - " and the domain's display name: "Kumo Proto - first.account@example.com" in the sidebar, the path bar and the window title ([screenshot](evidence/2-two-drives.png)). Built as `Kumo.app`, the labels read "Kumo - renamed@example.com" ([screenshot](evidence/7-kumo-app-two-drives.png)).
- **Truncation.** At the sidebar's default width Finder shows about 15 characters: "Kumo Proto - sec…", "Kumo - renamed…". The path bar and window title show the whole label.
- **Back to one.** After removing the other domains, the sidebar and path bar of the remaining Drive returned to "Kumo Proto" ([screenshot](evidence/4-back-to-one-drive.png)).
- **Order.** Each new domain appeared at the top of the provider's entries, right after iCloud Drive. A third domain added with the alphabetically first name and the lowest identifier went first, so the order follows neither.
- **Empty display name.** A domain added with `""` is labelled "Kumo Proto" even beside others.

### The `~/Library/CloudStorage/` folder

- The folder is the app's file name without spaces, "-" and the display name without spaces: `KumoProto-first.account@example.com`, `KumoProto-second+tag@example.co.uk`, `Kumo-mega.user.with.a.long.address@example.com`. An empty display name gives `KumoProto`.
- Finder's listing of `~/Library/CloudStorage/` shows each folder by its label, "Kumo Proto - renamed@example.com", not by its name on disk ([screenshot](evidence/6-hidden-domain-cloudstorage.png)). A leftover `GoogleDrive-yuuta.dev@gmail.com` folder with no provider behind it shows its raw name.
- `getUserVisibleURL(for: .rootContainer)` returns the folder's path.

### Changing a name

- **The display name.** Adding `7F3A2C` again with "renamed@example.com" moved its folder to `KumoProto-renamed@example.com` within a second, with the same creation time. A window open inside the Drive followed the move, and its path bar showed the new label. Its sidebar kept the old label; a window opened afterwards showed the new one in the sidebar, path bar and title ([screenshot](evidence/3-renamed-drive-root.png)). The Drive kept its place in the sidebar.
- **The app's file name.** Rebuilding as `Kumo.app` with the same bundle ID kept the domain, still enabled, and its label became "Kumo". Its folder kept the old name, `KumoProto-renamed@example.com`. A domain added afterwards got `Kumo-…`.

### A hidden domain

- `add-hidden C0FFEE "hidden-sentinel"` added a domain with `hidden = true`. The sidebar showed no entry for it, but it counted as a second domain: the one visible Drive, in a newly opened window, was labelled "Kumo Proto - renamed@example.com" ([screenshot](evidence/5-hidden-domain-sidebar.png)).
- Its folder `KumoProto-hidden-sentinel` exists, Finder lists it in `~/Library/CloudStorage/` as "Kumo Proto - hidden-sentinel", and `ls` inside it lists the extension's tree.

### Enabling

- The first domain arrived with `userEnabled = false`, until the user turned on "Kumo Proto" in System Settings.
- A second domain with a new identifier (`B91E04`), added after the switch was on, reported `userEnabled = true` straight away, as did a third (`0A11CE`), the hidden one, and one added after rebuilding as `Kumo.app`.
- `uninstall` removed every domain, unregistered the extension with `pluginkit -r` and the app with `lsregister -u`, and left no Kumo folder in `~/Library/CloudStorage/`. After `install` again, a domain with a new identifier (`E4D5C6`) reported `userEnabled = true`. The System Settings switch belongs to the bundle ID and survives reinstalling.

### Not observed

- What turning the app's switch off does to existing domains, and whether a domain added while it is off arrives disabled.
- Whether the switch survives a new signing certificate, a restart, or a reset of the extension's election with `pluginkit -e`.
- What fileproviderd names a folder whose name is already taken by an unrelated folder in `~/Library/CloudStorage/`.
- Display names containing `/` or `:`.
- Labels in the Open and Save panels, Spotlight and Get Info.
