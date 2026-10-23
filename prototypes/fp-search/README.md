# Finder search prototype

Throwaway prototype for [How does Finder search find files in a Drive?](https://github.com/ranokay/kumo/issues/38). It is a File Provider over one fake cloud per Drive, with no MEGA. Each cloud holds 5,064 items: needles at several depths, in Shared with me, in the Trash and outside the working set, plus 5,000 bulk files to time indexing. The working set reports every item except `Beyond/beyond-needle-<id>.txt`. The extension also implements `NSFileProviderSearching` and logs each query. The host app adds Drives with or without `supportsStringSearchRequest`, makes changes in the fake clouds followed by a working-set signal, and lists folders two ways.

The prototype reuses the bundle ID of the switched-off prototype (`dev.ranokay.kumoproto.switchoff`), which the user had already turned on, so its Drives arrive on.

## Run

```sh
./build.sh            # KumoSearchProto.app into out/ (gitignored)
./proto.sh install    # registers the extension; run again after every build
./proto.sh add a nosearch@example.com
./proto.sh add b search@example.com search    # sets supportsStringSearchRequest
./proto.sh until-found deep-needle-a 120      # polls Spotlight and prints how long a name took to appear
```

| Command | What it does |
|---|---|
| `add <id> <display name> [search]`, `remove <id>`, `domains` | adds a Drive with `supportsSyncingTrash` and optionally `supportsStringSearchRequest`, removes one with `removeAll`, lists them |
| `find <name>...`, `until-found <name> [s]`, `until-gone <name> [s]` | what Spotlight returns for a name (`mdfind -name` and `kMDItemDisplayName`), and how long it takes to appear or disappear |
| `cloud-add <id> <folder or /> <name>`, `cloud-rename <id> <path> <name>`, `cloud-delete <id> <path>` | a change on the fake cloud followed by `signalEnumerator(for: .workingSet)`; a name ending in `/` adds a folder |
| `walk <id>` | lists every folder of the Drive with `FileManager` from the sandboxed app |
| `download <id> <path>`, `evict <id> <path>` | `requestDownloadForItem` and `evictItem` on an item, folders included |
| `signal`, `url`, `show`, `logs`, `fplogs`, `stream`, `ext-pid`, `evaluate`, `dump`, `storage` | the working-set signal, the root URL, the fake cloud's tree, logs and system state |
| `uninstall` | removes every Drive, then unregisters the extension and the app |

`finder.py` drives a background Finder window through cua-driver's accessibility tree: `open <path>`, `search <window id> <text>`, `rows <window id>`.

Drive `c` and `d` return `namespacePolicy = .materializeEagerly` on their root (macOS 27). The app gets `com.apple.security.temporary-exception.files.home-relative-path.read-only` for `/Library/CloudStorage/` so `walk` can read its own Drives; the extension gets only the sandbox and the app group.

## The run

- macOS 27.2 (26B5091g), FileProvider.framework 4838.40.92.501.2, MacOSX27.0 SDK. One run on 2026-10-23, from 11:14 to 21:30 local time.
- Finder windows, the Spotlight panel, System Settings and Finder's Enable button were driven through cua-driver. The Spotlight panel took foreground keyboard input, with the user's permission. Everything else ran in the background.
- Evidence in `evidence/`: a text file per step, `ext.log` (every extension call, with `item(for:)` counted rather than listed) and screenshots.

## What the prototype showed (macOS 27.2)

### Spotlight indexes only what is on disk

- After `add`, the system enumerated the 5,063-item working set in about 20 s and listed the root. `fileproviderctl dump` then reported `total-indexable-count: 5063 (donatable: 5063)` and nothing pending. Yet Spotlight held 5 items for the Drive, the root's folders. `mdfind` found no item in a folder the system hadn't listed, after 7 minutes ([evidence](evidence/3-after-listing.txt)).
- Finder's search field found nothing either, with the scope on This Mac ([screenshot](evidence/2-finder-search-deep-needle-a.png)) or on the Drive ([screenshot](evidence/4-finder-search-deep-needle-b-drive-scope.png)). The same search for "Never opened", a root folder, found both Drives' folders ([screenshot](evidence/2-finder-search-never-opened.png)), so Finder searches the same index as `mdfind`.
- Listing a folder put its items in Spotlight within 0.5 to 1.2 s ([evidence](evidence/3-after-listing.txt)). An item outside the working set but in a listed folder was indexed too. What counts is being on disk.
- A walk of the whole Drive from Terminal took 33.6 s for 5,065 entries, and within 20 s Spotlight held all 5,063 working-set items. The Drive still took 0 B, every file a Placeholder ([evidence](evidence/6-walk.txt)). Finder's search then listed `deep-needle-a.txt`, `deep-needle-b.txt` and `deep-needle-c.txt` ([screenshot](evidence/11-finder-search-after-walk.png)).
- The Trash's item was never found. Spotlight skips the Drive's `.Trash` folder.
- Spotlight never read a Placeholder's contents. A word only inside a listed Placeholder wasn't found.

### Changes

- In a listed folder, a file added on the fake cloud appeared 5.4 s after the signal, a rename 3.8 s after (the old name gone 0.6 s later), and a deletion was gone 1.5 s after ([evidence](evidence/7-changes.txt)). A file added to a folder never listed wasn't found after 60 s.
- A folder added on the fake cloud inside a listed folder appeared in 0.55 s, but a file inside it wasn't found after 60 s, because the new folder itself wasn't listed ([evidence](evidence/8-new-folder.txt)).
- `evictItem` on two listed folders, which is what Remove Download calls, took their 104 items back out of Spotlight within 15 s ([evidence](evidence/13-evict-folder.txt)).

### Listing from the app

- `FileManager` from the sandboxed app failed on its own Drive's root: "you don't have permission to view it". With the read-only temporary exception for `/Library/CloudStorage/`, signed with the Personal Team and no profile, `walk b` listed 5,066 entries in 46.7 s with no errors, and Spotlight then held 5,064 items ([evidence](evidence/10-app-walk.txt)).
- `requestDownloadForItem` on a dataless folder made the system enumerate it one level down, twice, and fetched no contents. Its files stayed Placeholders and were indexed. Called on a folder whose parent was dataless, it listed the parent first ([evidence](evidence/14-request-download-folder.txt), [evidence](evidence/15-request-download-orphan.txt)). It needs no file access and works by identifier.

### macOS 27's eager namespace policy

- `fileproviderctl evaluate` reported Namespace Policy 2 on the eager roots and Effective Namespace Policy 2 on their folders, so the system read the policy.
- On Drive `d` the system listed the whole tree by itself, about one level a minute, every folder twice, and Spotlight held all 5,063 items 3 minutes after `add`. It fetched no contents ([evidence](evidence/12-eager-cascade.txt)).
- On Drive `c` it listed nothing beyond the root for 5 minutes. Once `du` listed the first level, the system listed the other 104 folders within a minute, and `du` got `EDEADLK` ("Resource deadlock avoided") on each folder the system was listing ([evidence](evidence/9-eager-root.txt)).

### `NSFileProviderSearching`

- With `supportsStringSearchRequest` set, `fileproviderctl dump` listed the Drive's features as `repl,syncTrash,search`.
- Neither Finder's search field, with either scope, nor the Spotlight panel called `searchEnumerator(for:)` ([screenshot](evidence/5-spotlight-deep-needle-b.png)). The extension logged no query in the whole run, and fileproviderd logged no provider search.

### Turning a Drive off and on

- System Settings > General > Login Items & Extensions > Extensions > By Category > File Providers listed each of KumoSearchProto's Drives under the app, by display name, each with its own switch ([screenshot](evidence/17-file-providers-sheet.png)). Pressing `eager2@example.com`'s switch turned off Drive `d` alone.
- While `d` was off, its indexer reported `enabled: no`, but Spotlight kept all 5,063 of its items, and `mdfind` still found `deep-needle-d.txt` ([evidence](evidence/18-turned-off.txt)).
- Launch Services wouldn't open the turned-off Drive's folder, so its window was reached through Finder's sidebar. It showed "“KumoSearchProto - eager2@example.com” is not enabled. To access “KumoSearchProto - eager2@example.com” click Enable." ([screenshot](evidence/19-turned-off-drive-window.png)). Pressing Enable turned `d` on, and its 5,063 items stayed in Spotlight, with no call from the app ([evidence](evidence/20-turned-on.txt)).

### Other

- After each Drive's first enumeration, the system called `item(for:)` about 1,000 times, once per item, for 999 or 1,000 of its items ([log](evidence/ext.log)).
- The prototype re-reads a 5,000-node JSON file on every call, so its walk times overstate what Kumo's item store would take.

## Not observed

- What decides whether the eager policy starts by itself, as on Drive `d`, or waits for a listing, as on Drive `c`.
- Whether the system ever creates working-set items on disk by itself, given more than 7 minutes.
- Whether any UI calls `NSFileProviderSearching`. Only Finder's search field and the Spotlight panel were tried.
- Spotlight's index of a Drive turned off for longer than 2 minutes, or across a restart.
- Which switch System Settings shows in the By App view for an app with several Drives.
- macOS 26 behaviour. This Mac runs macOS 27.2.
