# Kumo mints its own item identifiers

Each item's File Provider identifier is a random 64-bit value, written as 16 hex characters, that Kumo mints and stores as the primary key of the Account's item store. The row also holds the item's current MEGA handle. A handle survives renames and moves, but every new version of a file gets a new one, and so does a move across a share boundary. `modifyItem` can't change an item's identifier. Returning a different one makes the system merge the two items and delete one of them from disk. The identifier therefore has to outlive the handle, and the app re-keys the row when the handle changes.

## Consequences

- The app keeps the identifier when the handle changes in four cases. The first is Kumo's own upload of a new version. The second is a new version from elsewhere with versioning on, where the old handle is re-parented under the new file node. The third is a new version with versioning off, seen as a file removed and a file of the same name added in the same folder in one batch. The fourth is Kumo's own move across a share boundary, which pairs the copied descendants with the originals by relative path, using the fingerprint to tell same-named files apart. A move across a share boundary made elsewhere carries no link, so Finder sees a delete and a create.
- A file created on the Mac gets its identifier in `createItem`, before MEGA assigns a handle. Its pending row records the system's template identifier, so a creation replayed after a crash finds the same row.
- Anything keyed by identifier, such as a Keep Downloaded mark, follows a file to its new versions.
- On a conflict the identifier stays with the Mac's edited file, which becomes the Conflicted copy, and the cloud version gets a new identifier (ADR-0005).
- MEGA's older versions are not items. The item store holds every item, not every node as ADR-0002 put it, and Kumo asks the SDK for version chains when it needs them.
- A rebuilt store never reuses an identifier, because identifiers are random. If the item store is lost, the app rebuilds it from the SDK with new identifiers and calls `reimportItems(below: .rootContainer)` before the extension reads it. The system then calls `createItem(.mayAlreadyExist)` for every item on disk, and Kumo matches each to its row by parent and filename. Downloaded and edited files survive. Keep Downloaded marks are lost.

## Considered options

- **The current handle.** Rejected: every saved edit creates a new handle, and `modifyItem` can't change the identifier.
- **The first handle Kumo saw for the item**, mapped to the current handle. Most identifiers would equal the current handle, which keeps logs readable. Rejected: code that passes an identifier to the SDK as a handle works for every unversioned file and reads an old version's content for a versioned one, and a new file has no identifier until its upload finishes.
- **The oldest handle in the file's version chain**, which Kumo could recompute from MEGA after losing its store. Rejected: the chain breaks when versioning is off, when someone removes versions, and on a move across a share boundary.
