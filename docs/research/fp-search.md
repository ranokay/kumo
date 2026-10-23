# How Finder search finds a Drive's files

Tested on 2026-10-23 on macOS 27.2 (26B5091g), File Provider 4838.40.92.501.2, with the throwaway prototype in `prototypes/fp-search/` on the branch `prototype/fp-search`. The prototype is a Personal Team signed Drive over a fake cloud of 5,064 items, with no MEGA. Finder, the Spotlight panel and System Settings were driven through their accessibility trees. Each result comes from one run on one Mac. The branch's README has the steps, logs and screenshots. What Kumo does is decided in [How does Finder search find files in a Drive?](https://github.com/ranokay/kumo/issues/38).

## Spotlight indexes what is on disk

- Finder's search field, with the scope on This Mac or on the Drive, the Spotlight panel and `mdfind` all find the same items. They find a Drive's item only once the system has created it on disk.
- The system creates a folder's items on disk when the folder is listed: by Finder, by any process reading the folder, by `requestDownloadForItem` on it, or by macOS 27's eager namespace policy. Being in the working set isn't enough. With all 5,063 items in the working set and none of its folders opened, Spotlight held only the root's 5 folders after 7 minutes, while `fileproviderctl dump` counted 5,063 items as indexable and none pending. The headers' claim that working-set items are indexed (`NSFileProviderItem.h:30-37`) holds only for items on disk.
- Items of a listed folder are searchable within about a second. Once every folder was listed, all 5,063 were, and the Drive still took 0 B, because every file stayed a Placeholder.
- An item counts once it is on disk, whether or not it is in the working set.
- Spotlight skips the Drive's `.Trash`, so items in the Rubbish Bin aren't found. It doesn't read a Placeholder's contents.

## Changes

- In a listed folder, a change signalled through the working set reaches search within seconds: a new file in 5.4 s, a rename in 3.8 s, a deletion in 1.5 s.
- A new folder inside a listed folder appears at once, but its own items stay off disk until it is listed in turn.
- `evictItem` on a folder, which Remove Download calls, takes its items back off disk and out of search.

## Listing every folder

- A sandboxed app can't read its own Drive's folder: `FileManager` fails with "you don't have permission to view it". The read-only temporary exception `com.apple.security.temporary-exception.files.home-relative-path.read-only` for `/Library/CloudStorage/` lets it, under Personal Team signing with no provisioning profile.
- `requestDownloadForItem` on a dataless folder needs no file access. The system enumerates the folder one level down, twice, and leaves its files as Placeholders without fetching any content. On a folder whose parent is dataless, the system lists the parent first.
- macOS 27's `namespacePolicy = .materializeEagerly` on the root made the system list one Drive's whole tree by itself, about one level a minute, in 3 minutes. On another Drive it listed nothing past the root for 5 minutes, then took the rest within a minute of another process listing the first level. That process got `EDEADLK` ("Resource deadlock avoided") on the folders the system was listing at the time. The policy doesn't exist on macOS 26.
- After a Drive's first enumeration, the system calls `item(for:)` about 1,000 times, one per item, so that call has to be quick.

## `NSFileProviderSearching`

- With `supportsStringSearchRequest` set on the domain, `fileproviderctl dump` lists the Drive's features as `repl,syncTrash,search`.
- Neither Finder's search field, with either scope, nor the Spotlight panel called `searchEnumerator(for:)`. Neither did anything else during the 10-hour run.
- MEGA has no server-side name search for a client to call. The SDK's `search` filters its own node cache (`MegaApiImpl::searchInNodeManager`, `src/megaapi_impl.cpp:13717` at v10.21.0).

## Turning a Drive off and on

- System Settings > General > Login Items & Extensions > Extensions > By Category > File Providers lists each of an app's Drives under the app, by display name, each with its own switch. A Drive's switch turns that Drive alone off or on. `docs/research/fp-switched-off.md` reached its one switch for the app through the app's own Show Detail button.
- While a Drive was off, for 2 minutes, its items on disk stayed in Spotlight and search still found them. Its indexer reported `enabled: no`.
- Launch Services can't open a turned-off Drive's folder. Finder's sidebar can, and shows the Enable banner. After Enable, the items were still indexed, with no call from the app.

## Not observed

- What decides whether the eager namespace policy starts by itself or waits for a listing.
- Whether the system ever puts working-set items on disk unasked, given longer than 7 minutes.
- Whether any UI calls `NSFileProviderSearching`.
- A Drive turned off for longer than 2 minutes, or across a restart.
- macOS 26.
