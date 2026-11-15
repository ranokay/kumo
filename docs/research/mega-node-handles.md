# MEGA node handles across versions, moves and renames

Checked on 2026-10-15 against `github.com/meganz/sdk` master at commit `7e4519cc1d8c42312444482766b761c899894e6f` (2026-10-12), 182 commits after the v10.21.0 tag Kumo pins. Paths and line numbers refer to that commit. Claims marked "(inference)" are reasoned from the code rather than read directly. Nothing here was tested against a live account.

## Short answer

A node handle survives a rename, a move inside the Account's own trees, a move to the Rubbish Bin and a move back out. It does not survive a new version of a file. Every upload that replaces a same-named file creates a new node with a new handle, whether file versioning is on or off. `restoreVersion` also creates a new handle, and so does a move across a share boundary, because the SDK performs that move as a copy followed by a delete.

No value the SDK exposes stays stable across all of these operations. The fingerprint changes with content and mtime and is not unique. The name and parent change on rename and move. A raw handle is therefore not a stable `NSFileProviderItemIdentifier` on its own (inference). With versioning on, the change feed links the old handle to the new one, because the old node is re-parented under the new node, in the same batch as the source intends (whether the server can split the pair is an open question below). With versioning off, the source shows no such link.

## How the change feed reports changes

- `MegaNode` objects are snapshots, not live objects (`include/megaapi.h:543`).
- `MegaGlobalListener::onNodesUpdate` receives the changed nodes. The list is `NULL` "when the full account is reloaded or a large number of server notifications arrives at once" (`include/megaapi.h:10024`). In code, the `NULL` call happens once the node tree becomes current after a load (`src/megaclient.cpp:5817-5818`).
- The server sends three node action packets. `t` adds nodes, `d` deletes a node (with `m:1` when the delete is half of a move), and `u` updates attributes (`src/megaclient.cpp:5960-5987`, `src/megaclient.cpp:9650-9718`).
- `MegaNodePrivate` turns the engine's `Node::changed` bits into the public `CHANGE_TYPE_*` flags (`src/megaapi_impl.cpp:528-597`; flag values at `include/megaapi.h:574-594`).
- The SDK reports changes in batches. `notifypurge` runs when a batch of action packets ends with its `sn` element (`src/megaclient.cpp:5705-5716`), after a command response (`src/megaclient.cpp:2860`), and at the end of each exec pass (`src/megaclient.cpp:3697`). `NodeManager::notifyPurge` reports each queued node once and then clears its change bits (`src/nodemanager.cpp:1810-1860`). A node touched by several packets in one batch therefore arrives once, with the flags combined (inference).
- A `u` packet with new attributes sets `CHANGE_TYPE_ATTRIBUTES` (`src/megaclient.cpp:7049`). `Node::setattr` then compares the old and new name and sets `CHANGE_TYPE_NAME` if it differs (`src/node.cpp:858`). The same comparison sets the favourite, sensitive, description and tags flags (`src/node.cpp:859-868`).
- A `ts` value on a `u` packet updates the node's creation time and sets `CHANGE_TYPE_TIMESTAMP` (`src/megaclient.cpp:7061-7066`). The header documents this flag as "the modification time of the node has changed" (`include/megaapi.h:1520`), but the code ties it to `ctime`. A file's mtime lives inside the fingerprint attribute `c`, so an mtime change arrives as `CHANGE_TYPE_ATTRIBUTES` (inference).
- A move arrives as `d` with `m:1`, which marks the node removed (`src/treeproc.cpp:55-65`), then `t` with the same handle. `readnode` finds the existing handle, clears the removed mark ("node marked for deletion is being resurrected, possibly with a new parent"), re-parents the node and sets `CHANGE_TYPE_PARENT` (`src/megaclient.cpp:11150-11178`). A handle the client has not seen gets `CHANGE_TYPE_NEW` (`src/megaclient.cpp:11239-11242`). For moves made by this client, the SDK processes the `t` together with its `d` before completing the command (`src/megaclient.cpp:6981-6996`).

## What each operation does

| Operation | Handle | Fingerprint | Flags on the old handle | Flags on the new handle |
| --- | --- | --- | --- | --- |
| Rename | Kept | Kept | `ATTRIBUTES`, `NAME` | None |
| Move inside the Account's own trees | Kept | Kept | `PARENT` | None |
| Move to the Rubbish Bin | Kept | Kept | `PARENT`, plus `ATTRIBUTES` for the `rr` attribute | None |
| Move back out of the Rubbish Bin | Kept | Kept | `PARENT`, plus `ATTRIBUTES` for removing `rr` | None |
| Move across a share boundary, other than between one user's incoming shares | New | Kept (inference) | `REMOVED` | `NEW` |
| New version, versioning on | New | New | `PARENT` (new parent is the new file node) | `NEW` |
| New version, versioning off | New | New | `REMOVED` (inference) | `NEW` |
| Upload of identical content and mtime under the same name, folder of at most 100 children | Kept, no new node | Kept | None | None |
| Upload of identical content with a different mtime, folder of at most 100 children | Kept | mtime part changes | `ATTRIBUTES` (inference) | None |
| `restoreVersion` | New | That of the restored version | `PARENT` on the previous current node (inference) | `NEW` |
| `remove` (permanent delete) | Gone | Gone | `REMOVED`, also for every version | None |

The sections below give the sources for each row.

## Renames

`MegaApi::renameNode` calls `MegaClient::renameNode`, which only sets the `n` attribute on the existing node (`src/megaclient.cpp:10554-10572`). The handle does not change. The update arrives as a `u` packet, which yields `CHANGE_TYPE_ATTRIBUTES` and `CHANGE_TYPE_NAME` (see the change feed section above). The fingerprint attribute `c` is untouched.

## Moves and the Rubbish Bin

`MegaApi::moveNode` (`include/megaapi.h:14902-14939`) refuses moves into or out of the Vault (`src/megaapi_impl.cpp:22197-22201`). It does nothing if the target is the current parent and the name is unchanged (`src/megaapi_impl.cpp:22208-22225`). It refuses to move an old version (`src/megaapi_impl.cpp:22233-22237`). Otherwise it calls `MegaClient::checkmove` (`src/megaapi_impl.cpp:22247`).

When `checkmove` allows the move, `MegaClient::rename` sends `CommandMoveNode` for the existing node, so the handle is kept (`src/megaapi_impl.cpp:22400`, `src/megaclient.cpp:10392-10479`). Moving into the Rubbish Bin adds an `rr` attribute holding the previous parent's handle, and moving out of the Rubbish Bin removes it (`src/megaclient.cpp:10427-10450`). The SDK sends that attribute change, and any new name, before the move (`src/megaclient.cpp:10466-10469`). `MegaNode::getRestoreHandle` reads `rr` (`include/megaapi.h:1386-1396`, `src/megaapi_impl.cpp:423-429`). The SDK has no dedicated restore call, so restoring means `moveNode` to the restore handle (inference from the header's wording "to ease their restoration").

`checkmove` allows a move within one tree, between the Account's own trees such as Cloud Drive and Rubbish Bin, or between incoming shares from the same user (`src/megaclient.cpp:10362-10386`). Any other move fails with `API_EACCESS`. On that failure `moveNode` copies the tree into the target with `putnodes` and then unlinks the source (`src/megaapi_impl.cpp:22247-22396`, `src/megaapi_impl.cpp:16078-16091`). The copy has new handles. This covers moves between Shared with me and the Account's own Cloud Drive or Rubbish Bin. The SDK's integration test states it directly. Moving a file the Account does not own from a share to the Rubbish Bin fires `CHANGE_TYPE_REMOVED` on the source handle, and the test comments "Different handle! the node must have been copied due to differing accounts" (`tests/integration/sdk_test_shares.cpp:850-878`).

`MegaApi::remove` deletes permanently, skips the Rubbish Bin, and deletes previous versions too (`include/megaapi.h:15009-15028`).

## New versions

File versioning is an account-wide setting. `setFileVersionsOption` changes it (`include/megaapi.h:22188-22201`). If it was never set, `getFileVersionsOption` returns `API_ENOENT` and versioning is on by default (`include/megaapi.h:22236`).

Every `MegaApi::startUpload` passes `UseLocalVersioningFlag` (`src/megaapi_impl.cpp:21009`). `CommandPutNodes` turns that into `vb:1` (versioning on) or `vb:0` (off) from the account flag (`src/commands.cpp:1153-1185`). It also sends `ov`, the handle of the file with the same name in the target folder (`src/commands.cpp:1233-1237`, `src/file.cpp:494-506`, `src/megaclient.cpp:20404-20411`). The SDK documents the server's behaviour in two places (`include/mega/types.h:1187-1197`, `src/file.cpp:500-501`):

- With versioning on (`ClaimOldVersion`), the node named by `ov` "will become the first version of the node put".
- With versioning off (`ReplaceOldVersion`), the node named by `ov` "will be deleted, and this new node takes its place, retaining any version chain". Measured on both test accounts on 2026-11-15 (MEGA-22, `mise run sdk-tests`): a file whose chain was `[v2, v1]` and was replaced while versioning was off listed `[v3, v1]`. `node(v2)` answered `ENOENT` and `v1` was re-parented under `v3`, which is the retained chain the SDK's own comment describes. So a file that had Versions before the setting changed still shows them, and Kumo's re-import treats any fingerprint other than the current Version as an edit when versioning is off (ADR-0005, CONF-12).

In both cases the uploaded file is a new node with a handle the server assigns.

A recorded server packet for a versioned upload is in the unit tests (`tests/unit/sc_streaming_parser_test.cpp:530-531`). It is a `d` on the old handle `r14EgLRY` with `m:1` and `v:1`, then a `t` holding the new node `G0wgRQhS` under the folder in `f`, and the old node `r14EgLRY` in `f2` with parent `G0wgRQhS`. The SDK reads `f2` through the same `readnodes` path (`src/megaclient.cpp:7199-7212`), so the old handle is resurrected with `CHANGE_TYPE_PARENT` and its parent is now a file node. The new handle gets `CHANGE_TYPE_NEW`. `sc_deltree` ignores the `v` field (`src/megaclient.cpp:9650-9718`).

Versions form a chain of file nodes. The current version is the top node in its folder, and each older version is the child of the next newer one. `getVersions` walks that chain from the current node down and returns the current version first (`src/megaapi_impl.cpp:19994-20028`, `include/megaapi.h:20347-20368`). An old version keeps its own handle, and `getParentHandle` on it returns the next newer version's handle (`src/megaapi_impl.cpp:521`, inference for the public value).

The integration test `SdkNodesOnDemandVersions` uploads `file`, then uploads a different `file` to the same folder. Both clients get `CHANGE_TYPE_NEW`, the path now has two versions, and favourite and sensitive marks carry over to the new version (`tests/integration/SdkTest_test.cpp:15693-15797`).

SDK uploads copy five attributes from the replaced node into the new version: `fav`, `lbl`, `sen`, description and tags (`src/node.cpp:45-50`, `src/megaclient.cpp:1810-1823`, used at `src/file.cpp:461` and `src/megaclient.cpp:10018`). Custom attributes set with `setCustomNodeAttribute` (stored with a `_` prefix) are not in that list, so they do not follow the file to its new version.

The SDK's own sync engine treats each upload as a new handle. After an upload it points the local record at the upload's result handle (`src/sync.cpp:3048`).

`restoreVersion` copies the chosen old version into a new node with `ov` set to the current node and `ClaimOldVersion` (`src/megaapi_impl.cpp:22719-22787`, `include/megaapi.h:15064-15081`). The restored file gets a new handle, and the previous current node becomes a version.

## Uploads that create no new node

Before uploading, `startUpload` looks for a node with the same name in the target folder, if the folder has at most 100 children (`src/megaapi_impl.cpp:20739-20745`, `include/megaapi_impl.h:4394`). If that node has the same content (fingerprint and MAC, ignoring mtime):

- With the same mtime, the transfer finishes at once with the existing handle and nothing changes in the cloud (`src/megaapi_impl.cpp:20709-20737`, `src/megaapi_impl.cpp:20799-20804`).
- With a different mtime, the SDK rewrites the existing node's `c` attribute with the new mtime and keeps its handle (`src/megaapi_impl.cpp:20782-20797`, `src/megaclient.cpp:10146-10174`). The header documents this (`include/megaapi.h:18062-18066`).

If a node with the same content exists elsewhere, the SDK copies it on the server instead of uploading. That copy is still sent with `ov` and the account's versioning flag, so it follows the version rules above and gets a new handle (`src/megaapi_impl.cpp:20909-20977`, `src/megaclient.cpp:19944-19978`). Media and PDF files that lack a thumbnail or preview can force a real upload (`src/megaapi_impl.cpp:10028-10040`).

## Fingerprints

A fingerprint holds the file size, four CRC32 values and the mtime (`include/mega/filefingerprint.h:46-56`). Files up to 8192 bytes are hashed in full, and larger files are sampled (`src/filefingerprint.cpp:228-258`). `MegaNode::getFingerprint` returns the `c` attribute with a size prefix, or `NULL` if the node has no valid fingerprint (`src/megaapi_impl.cpp:304-310`, `include/megaapi.h:1147-1158`). The original fingerprint `c0` exists only when an app sets it for a file modified before upload (`include/megaapi.h:1160-1174`).

Renames and moves leave `c` alone, so the fingerprint is kept. A new version carries the fingerprint of the newly uploaded file (`src/file.cpp:466-470`). Fingerprints are not unique, since `getNodesByFingerprint` returns a list (`include/megaapi.h:21052`). They identify content, not a file.

## What stays stable

No single SDK value is stable across every case:

- The handle changes on a new version, on `restoreVersion`, and on a move across a share boundary.
- The fingerprint changes whenever content or mtime changes, and several files can share one.
- The name and parent change on rename and move.
- The attributes copied into new versions (`fav`, `lbl`, `sen`, description, tags) are user-visible fields, not an identifier slot. Custom attributes are not copied.
- The oldest handle in a version chain stays put only while versioning is on and nobody removes versions with `removeVersion` or `removeVersions` (`include/megaapi.h:15030-15062`) (inference).

Consequences for Kumo (inference):

- If Kumo uses handles, it needs its own mapping from item identifier to current handle, re-keyed when a file gets a new version.
- With versioning on, one `onNodesUpdate` batch shows the re-key. The old handle has `CHANGE_TYPE_PARENT` and its new parent is a file node, which is the new current version.
- With versioning off, the batch shows only a removed handle and a new handle with the same parent and name.
- Moves across Shared with me show up as a removed handle plus a new handle and need the same treatment.
- A Keep Downloaded mark must follow a file to its new versions (**Keep Downloaded** in `GLOSSARY.md`), so it has to survive the handle change too.

## Open questions

- With versioning off, does the replaced node arrive as a plain `d` (so `CHANGE_TYPE_REMOVED`) in the same batch as the `t` for the new node? The source documents the server's intent but holds no recorded packet.
- Do other MEGA clients (web, MEGAsync, mobile) always send `ov` when they replace a same-named file, and do they carry `fav`, `lbl`, description and tags? That is server and client behaviour outside this SDK.
- Are the `d` and `t` packets of one move or version always in a single action-packet batch, so one `onNodesUpdate` carries both? Notifications flush when a batch ends, but the server can split delivery with `ir:1`, and nothing here shows whether a pair can straddle that split.
- Move with rename, and move to the Rubbish Bin, send an attribute command and a move command separately. Do they reach the app as one callback or two?
- Does the server ever send `ts` on `u` packets, which would make `CHANGE_TYPE_TIMESTAMP` fire in practice?
- What does `v:1` on a `d` packet mean? The SDK ignores it.
