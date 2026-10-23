# A change made on the Mac is done when MEGA has it

`createItem`, `modifyItem` and `deleteItem` call their completion handlers only once MEGA has the change and the app has written the resulting row to the item store. That holds for new files, edits, renames, moves, trashing and new folders. Apple's header allows completing earlier, once the change is stored locally, if the item reports `isUploaded = false` until its upload finishes. Kumo doesn't, because the system would then stop treating the item as unsynced. Kumo would need its own durable upload queue, retries and error display. Its content version could no longer be the MEGA handle (ADR-0003), which doesn't exist until the upload finishes. The pending set, which Sign Out and Remove Account count (ADR-0010), would miss Kumo's unsent changes. Completing late leaves queueing, retries, and Finder's progress and error display to the system.

## Consequences

- While a call is open, the item is dirty in the system's pending set. It can't be evicted, and Remove Account with `preserveDirtyUserData` keeps it. Sign Out and Remove Account count waiting changes from the pending set. Finder shows the call's progress, which the extension feeds with the app's byte counts from the socket.
- The returned content version is MEGA's new handle, the one the store holds. When the working set reports Kumo's own upload, nothing changes and nothing downloads again. A later `modifyItem` has Kumo's own handle as its base, so it is never a false conflict.
- Kumo keeps no upload queue. Each upload starts when its call arrives, so the Drive's upload slots (`NSExtensionFileProviderUploadPipelineDepth`, fixed in Info.plist) set how many run at once. Changes without content have their own slots and never wait behind an upload.
- An upload outlives its call. Kumo doesn't wait for the system to interrupt a call. An upload with no progress for 30 seconds fails its call with `serverUnreachable`, and so does a rename, move, trash or new folder that MEGA hasn't answered within 10 seconds. The upload or request carries on, and the SDK resumes uploads after Kumo restarts. The system's retry of the same item with the same content picks up the running upload, then applies the call's other changes, such as a rename.
- An upload that finishes with no call waiting stays out of the change journal until a call picks it up, an exception to ADR-0004. An edit always gets a later call: a retry, a newer save or a `deleteItem`. A new file that no call picks up within 24 hours goes to the Rubbish Bin, because the user probably deleted it before the system retried, and the Notifications tab says so.
- `deleteItem` on an item whose upload is running waits for that upload, then moves the item to the Rubbish Bin, so the Rubbish Bin holds the last save.
- Each failure returns one of these:
  - `serverUnreachable` when Kumo isn't running and can't be started, or MEGA is unreachable or busy. Kumo calls `signalErrorResolved` once it runs or MEGA answers again.
  - `notAuthenticated` while the Account is Signed out (ADR-0010).
  - `insufficientQuota` when the Account's storage is full, or the owner's for an upload into a Shared folder. Kumo signals once space frees up.
  - `cannotSynchronize`, with Kumo's reason, when MEGA refuses the request as invalid, encryption fails, the file can't be read, or an unknown error has failed the same item 5 times in a row. It waits until the user presses Retry or the file changes.
  - A transient error for anything else, which the system retries on its own with doubling waits.
  - Refused access, ignored items, missing parents, collisions and cycles keep the answers in ADR-0005, ADR-0006 and ADR-0008.
  - A Locked or Suspended Account, an expired business subscription, the paywall and the Download limit get the answers in ADR-0014, which also says how Kumo knows each state has cleared.
- Kumo's second conflict check (ADR-0005) runs while `modifyItem` is still open. A conflict found there commits the upload as the Conflicted copy, and the completion returns the copy's name. If the copy fails to upload, the file keeps its name with Finder's error, and the cloud version appears once the copy has uploaded.
- A rescue to the Recovered folder (ADR-0006) keeps its call open until the rescue commits, then returns the item under `Recovered/`. A `.megaignore` saved on the Mac changes the rules when its call arrives (ADR-0008).
- The Transfers window shows each upload as Uploading, Waiting or Failed. Waiting covers `serverUnreachable`, `insufficientQuota` and `notAuthenticated`, with the reason and no Retry, because a pinned banner carries the action and Kumo's signal clears the row. Failed covers `cannotSynchronize`. `signalErrorResolved` retries every item a Drive failed the same way, so failed rows are grouped by Drive with one Retry each. The app records each call it fails and drops the record when a later call for the item succeeds or the item is deleted. Unresolved rows outlive the 24-hour history. Failed uploads post a macOS notification, one for several that fail within a minute.
- Kumo Dev checks on a live Drive (ADR-0007) what the header leaves open:
  - (a) that a completion returning another name or parent moves the file on disk;
  - (b) the same when the parent is a folder the system hasn't enumerated yet;
  - (c) what the system does when a file is saved again during its upload;
  - (d) whether, and when, it interrupts a slow upload that still reports progress;
  - (e) the default number of upload slots;
  - (f) whether Finder shows Kumo's own text for each error code;
  - (g) that a cloud version written right after a renaming completion doesn't collide with the file before Finder renames it.

## Considered options

- **Completing once the app has stored the change**, as the header suggests, with `isUploaded = false` until the upload finishes. Rejected: Kumo would rebuild the system's queue, retries and error display, and mint content versions instead of using handles. New files would lose Finder's progress display once the call returned, and the pending set would stop counting Kumo's unsent changes.
- **Cancelling the upload when its call ends.** Rejected: every dropped connection or restart of Kumo would start a large upload again from zero.
- **Renaming a Conflicted copy before it uploads**, by returning the new name with its content still pending. Rejected: it needs a row for a copy with no handle, and the system doesn't say when it sends the content it deferred.
- **Cancelling an upload when `deleteItem` arrives**, and moving MEGA's previous version to the Rubbish Bin. Rejected: it discards bytes the user wrote (ADR-0005).
