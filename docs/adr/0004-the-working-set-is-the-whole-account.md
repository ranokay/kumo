# The working set is the whole Account

Kumo's working set holds every item of the Account: the Cloud Drive, the Rubbish Bin and Shared with me. Apple's headers suggest the other option, where the working set reports only changes under materialized folders. The system reports materialization changes to the extension through `materializedItemsDidChange`, but the app decides what to signal. So the extension would have to send the materialized set to the app after every change, and one lost message would leave a downloaded folder stale, since nothing else refreshes it. With every item in the working set, the app reports every change it writes. Spotlight indexes only items on disk, and the system puts an item on disk only once its folder is listed, so Kumo also lists every folder for Finder search to find any file offline (ADR-0016). Files stay Placeholders, so disk use stays small.

## Consequences

- Each row in the item store holds the Account-wide sequence number of the last change that touched it. A deleted row leaves a tombstone with its own sequence number, and so does a temporary row from a split version. Together the sequence numbers and tombstones form the change journal. Repeated changes to one item collapse into one, so the journal never grows past the Account's items plus its tombstones.
- The working-set sync anchor is the store's epoch, a random value minted when the store is created, plus a sequence number. `enumerateChanges` returns the rows and tombstones above the anchor in sequence order, in batches of `suggestedBatchSize`. Folder, Rubbish Bin and single-item enumerators only list items, so every change reaches Finder through the working set.
- Tombstones are kept for 30 days. An anchor from another epoch, or one older than the oldest kept tombstone, fails with `syncAnchorExpired`, and the system rescans every item it knows. An anchor gets that old only when the system hasn't enumerated the working set for a month, for example while the Drive is turned off in System Settings.
- After a full SDK reload, the app writes each difference between the reloaded tree and the store as an ordinary change. The store's identifiers survive a reload, so anchors stay valid and the system skips the rescan. The epoch changes only when the store is rebuilt, and `reimportItems` handles that case (ADR-0003).
- The app calls `signalEnumerator(for: .workingSet)` 1 second after each store transaction that wrote changes, with at most one signal per Drive in flight. When the two halves of a new version arrive in separate callbacks (ADR-0003), the temporary row usually appears and disappears within that second. The system then enumerates after the merge, and Finder never shows a second file of the same name.
- The first enumeration of a new Drive lists every item, about 8,300 on the user's main Account, and fileproviderd keeps a record of each one. Revisit at about 100,000 items, the threshold already set for the SDK's node cache.
- ADR-0012 adds one exception. An upload that finishes after its call has ended stays out of the change journal until a call picks it up.

## Considered options

- **Only items under materialized folders**, as the headers suggest. Rejected: the extension hears about materialization changes but the app decides what to signal, so the set would have to cross the socket after every change.
- **An append-only log of changes**, coalesced when read. Rejected: it grows with every change and needs compaction, while a sequence number per row stays bounded.
- **Pruning tombstones below the last anchor the system asked for.** This is exact, but the extension would have to record that anchor, which makes it a writer of Kumo's state. ADR-0002 keeps the app as the only writer.
- **Expiring every anchor after an SDK reload.** Rejected: the system would rescan every item, although the store still knows exactly what changed.
