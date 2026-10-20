# Kumo

Kumo shows MEGA accounts in Finder as drives whose files take disk space only when needed.

## Language

### Accounts and drives

**Account**:
A MEGA account signed in to Kumo. Kumo holds several at once.
_Avoid_: login, profile, user

**Drive**:
One Account's place in Finder's sidebar, labelled with the account's email. It holds the Account's whole Cloud Drive plus its Shared with me folder.
_Avoid_: domain, mount, volume

**Shared with me**:
The top-level folder in a Drive that holds folders other MEGA users share with the Account, under the access level they granted.
_Avoid_: incoming shares, inshares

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

**Keep Downloaded**:
A mark on a file or folder telling Kumo to keep its content on disk, including files later added to a marked folder and new versions of marked files. Matches the Finder menu item of the same name.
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
