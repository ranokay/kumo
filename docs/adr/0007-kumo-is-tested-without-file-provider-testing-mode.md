# Kumo is tested without File Provider Testing Mode

File Provider Testing Mode lets a test decide when the system calls the extension. Its entitlement needs a paid Apple Developer membership, which Kumo doesn't have, so the system schedules every call and a test can only wait for it. Kumo therefore tests most of its behaviour below File Provider, against an in-memory fake of MEGA behind a Swift protocol Kumo owns. One scenario suite runs against both the fake and the test accounts, so the fake can't drift from MEGA. Only what fileproviderd decides is tested on a live Drive, in a separate debug app, Kumo Dev.

## Consequences

- Every MEGA call goes through Kumo's protocol, never straight to the SDK's Objective-C classes. The fake follows MEGA's handle rules, with a new handle for each version and each move across a share boundary (ADR-0003). It can turn versioning off and act as a second writer.
- Kumo Dev has its own bundle ID, app group, socket, item stores and Drives, and signs in only to the two test accounts. A test build never replaces the user's Kumo or sees their Account. The user turns Kumo Dev on once, with the Enable button in its first Drive's Finder window, and from then on every Drive it adds arrives enabled, even after Kumo Dev is reinstalled (`docs/research/drive-labels.md`, `docs/research/fp-switched-off.md`). Live tests therefore add and remove Kumo Dev Drives, so sign-in and Remove Account run live, and a test deletes any folder a removal preserves in `~/Library/CloudStorage/`. A run that finds a Kumo Dev Drive turned off stops and asks the user to click Enable in its Finder window (ADR-0015).
- Only one Kumo Dev can be installed, so live runs take turns through a lock on the Mac.
- Debug builds of Kumo Dev answer test commands on a second socket in the app group: wait until the Drive is stable, read an item's row, go offline, force an SDK reload or a catch-up, stop at a named point, and sign an Account in again. Release builds leave them out. Waiting uses `waitForStabilization`, whose header names no entitlement, and then Kumo's own queue.
- Tests assert on state (the item store, `fileproviderctl evaluate`, the files on disk, MEGA), not on log lines. A failed live test is never retried. It saves Kumo Dev's Diagnostics export, with names included, beside its results (ADR-0011).
- No agent test runs the release build, so the manual checklist opens a file in the user's own Drive after each release.

## Considered options

- **A fake MEGA server under the SDK.** Rejected: MEGA's protocol is encrypted and undocumented.
- **Stubbing the SDK's classes.** Rejected: `MEGANode` and its siblings come only from a running SDK client.
- **Testing in the user's own Kumo against the test account.** Rejected: a test build would replace the Kumo the user relies on, and a bug could reach their Account.
- **Real faults on the Mac**, such as turning Wi-Fi off or sleeping it. Rejected: they need the user or admin rights, and they disturb the user's own Drives.
