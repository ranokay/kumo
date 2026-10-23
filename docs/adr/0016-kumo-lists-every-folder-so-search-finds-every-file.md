# Kumo lists every folder so search finds every file

Finder's search field and the Spotlight panel search the Spotlight index, and the system adds a Drive's item to it only once the item is on disk. That happens when its folder is listed. Being in the working set isn't enough (`docs/research/fp-search.md`), so ADR-0004's whole-Account working set alone leaves most of an Account unsearchable. Kumo's app therefore lists every folder of each Drive with `requestDownloadForItem`. That call makes the system enumerate the folder one level down and leaves its files as Placeholders. Every item of the Account, Shared with me included, is then searchable offline, and the Drive still takes no space for file contents. Kumo doesn't implement `NSFileProviderSearching`. No UI called it, and MEGA has no server-side search, so it could only search names Spotlight already holds.

## Consequences

- The app lists a Drive's folders after each full fetch: at sign-in, after an SDK reload and after the item store is rebuilt. It also lists each folder that becomes new to the Drive, whether created on MEGA, moved in or restored from the Rubbish Bin, as it writes the folder to the item store.
- Remove Download on a folder, or the system evicting one, takes its items back out of search. The app repairs this by comparing the folders in its item store with `enumeratorForMaterializedItems()` and listing the ones missing. It runs the repair at launch, on wake, when a Drive is turned back on, and when the extension passes on `materializedItemsDidChange`, at most once a minute. A lost message delays the repair only until the next launch or wake. A repaired folder comes back as Placeholders, so it takes no space.
- Listing reads only the item store and moves no file content. It runs while Paused, Signed out, Locked and at the Download limit, and skips Drives that are turned off. The app sends one listing at a time at background priority, apart from the 4 slots kept downloads use. ADR-0013's and ADR-0014's limits on `requestDownloadForItem` apply to files only.
- macOS 26 and 27 share this code path. Kumo doesn't use macOS 27's eager namespace policy, as for Keep Downloaded.
- Ignored items on MEGA never enter the Drive (ADR-0008), so search never finds them. Items in the Rubbish Bin aren't found either, because Spotlight skips the Drive's `.Trash`, as it skips the Mac's own Trash.
- A turned-off Drive's items stay in search. A Placeholder found there opens only once the Drive is turned on again (ADR-0015).
- The domain leaves `supportsStringSearchRequest` off, and search sends nothing over the socket (ADR-0002).
- Kumo Dev (ADR-0007) checks two things live. `mdfind` must find a file in a folder nobody opened within 60 seconds of a test Account's first full fetch. It must find that file again after its folder's download is removed and repaired.

## Considered options

- **Accepting that search finds only files in folders someone opened.** Rejected: most of an Account sits in folders never opened on this Mac, and Finder search is a v1 feature.
- **Walking the Drive with `FileManager`.** Rejected: the sandboxed app can read its own Drive only with a temporary exception for `~/Library/CloudStorage/`, and it would work by path where the app knows identifiers.
- **macOS 27's eager namespace policy on the root.** Rejected: it listed one Drive by itself but stalled on another until something listed a folder, and macOS 26 lacks it.
- **Implementing `NSFileProviderSearching`.** Rejected: no UI called it. With no server-side search on MEGA, it could only search the item store, whose names Spotlight holds anyway once every folder is listed.
- **Making the Rubbish Bin searchable.** Rejected: only the extension's own search could do it, and the Mac's own Trash isn't searchable either.
