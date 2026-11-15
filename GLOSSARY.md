# Kumo

Kumo shows MEGA accounts in Finder as drives whose files take disk space only when needed.

## Language

### Accounts and drives

**Account**:
A MEGA account added to Kumo, signed in or not. Kumo holds several at once.
_Avoid_: login, profile, user

**Session**:
What Kumo keeps for an Account instead of its password, so it can stay signed in.
_Avoid_: token, login, credentials

**Signed out**:
An Account whose Session has ended, through Sign Out or by MEGA. Its Drive stays in Finder.
_Avoid_: logged out, disconnected

**Locked**:
An Account MEGA holds until its user verifies their email address. It stays signed in, and unlocks once verified.
_Avoid_: blocked, suspended

**Suspended**:
An Account MEGA has closed to its user, for breaking MEGA's terms or because a business administrator disabled or removed it. Its Session ends, so it is also Signed out.
_Avoid_: blocked, banned, terminated

**Download limit**:
MEGA's cap on how much an Account can download before the allowance resets. Once it is reached, downloads wait until the reset.
_Avoid_: transfer quota, bandwidth quota

**Drive**:
One Account's place in Finder's sidebar. It holds the Account's whole Cloud Drive plus its Shared with me folder. A lone Drive is labelled "Kumo", and once there are several, each is labelled "Kumo - " and its Account's email.
_Avoid_: domain, mount, volume

**Turned off**:
A Drive the user has switched off. Finder still lists it and opens its downloaded files, but nothing syncs until the user turns it on again.
_Avoid_: disabled, not enabled, disconnected

**Shared with me**:
The top-level folder in a Drive that holds the Account's Shared folders.
_Avoid_: incoming shares, inshares

**Shared folder**:
A folder another MEGA user shares with the Account. It appears in Shared with me, and its Access level decides what the Account can change in it.
_Avoid_: share, incoming share, inshare

**Access level**:
What the owner of a Shared folder lets the Account do in it: read-only, read/write (add items but change none), or full access.
_Avoid_: permission, rights

**Recovered folder**:
A folder in the Account's own Cloud Drive that holds files Kumo couldn't upload where they were, such as edits in a Shared folder the Account lost access to.
_Avoid_: rescue folder, lost and found

**Rubbish Bin**:
An Account's MEGA trash, shown as the Trash in Finder. Items moved there can be restored; deleting one from there is permanent.
_Avoid_: recycle bin, deleted files

### File states

**Placeholder**:
A file Finder shows whose content is not on disk.
_Avoid_: dataless file, stub

**Download**:
Bringing a Placeholder's content onto disk, either when it is opened or on request.
_Avoid_: hydrate, materialize, fetch

**Streaming**:
Reading part of a Placeholder from MEGA as an app reads it, without downloading the whole file. Finder still shows the file as a Placeholder.
_Avoid_: partial download, range fetch, progressive download

**Upload**:
Sending a new file or a saved edit from the Mac to MEGA. A change counts as synced only once MEGA has it. Until then, Finder shows the file as uploading and won't remove its download.
_Avoid_: sync up, push

**Keep Downloaded**:
A mark on a file or folder telling Kumo to keep its content on disk, including files later added to a marked folder and new versions of marked files. Set and cleared with Kumo's own Finder actions, Keep Downloaded and Stop Keeping Downloaded, named after Finder's item for iCloud Drive.
_Avoid_: pin, available offline, offline file

**Remove Download**:
Discarding a file's local content so it becomes a Placeholder again. Matches the Finder menu item of the same name.
_Avoid_: evict, offload, free up space

### Sync

**Version**:
One state of a file's content on MEGA. Saving a changed file creates a new version; MEGA keeps the earlier ones when file versioning is on for the Account.
_Avoid_: revision

**Conflicted copy**:
A file Kumo creates when a file's content changed both on the Mac and on MEGA before syncing. It holds the Mac's edit, next to the cloud version, which keeps the original name.
_Avoid_: duplicate, conflict file

**Package**:
A folder the Mac shows as one document, because its extension's type conforms to `com.apple.package` (`.rtfd`, `.pages`). Renaming or adding a file inside one breaks the document, so a conflict inside a package resolves at the outermost package: the Mac's package is renamed whole into the Conflicted copy and the cloud version comes back under the original name (ADR-0005, CONF-9).
_Avoid_: bundle, document folder

**Name collision**:
Two items in one folder whose names the Mac treats as the same, ignoring case, Unicode normalization and the other foldings `docs/research/apfs-name-folding.md` measured. A file collision makes the system rename the Mac's file; two folders merge under the existing folder's identifier. Kumo never renames MEGA's items to resolve one: MEGA keeps both names, and the name the system gives one of them stays on the Mac. The one exception is a save whose name the SDK's upload lookup reaches on another file, which renames its own file first (ADR-0005, CONF-15).
_Avoid_: duplicate name, conflict name

**Paused**:
Kumo's state in which uploads and Keep Downloaded downloads wait, for every Account, while files the user opens still download and renames, moves and MEGA's changes keep syncing.
_Avoid_: syncing paused, suspended, offline

**Ignore rule**:
A line in a `.megaignore` file naming files or folders that don't sync between the Mac and MEGA.
_Avoid_: exclusion, exclusion rule, filter

**Ignored item**:
A file or folder an Ignore rule keeps out of sync. One on the Mac stays only on the Mac, and Finder labels it Ineligible. One on MEGA stays out of the Drive.
_Avoid_: excluded item, unsynced file

### Troubleshooting

**Diagnostics export**:
A zip of Kumo's logs and state, saved from Settings to look into a problem. It never holds a Session, password or key, and hides names and email addresses unless the user includes them.
_Avoid_: bug report, log bundle, sysdiagnose
