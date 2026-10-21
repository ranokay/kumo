# Badges and Finder actions prototype

Throwaway prototype for [Which badges and Finder actions does Kumo show?](https://github.com/ranokay/kumo/issues/19). It is a real File Provider Drive with a fake tree, no MEGA. Three variants sit side by side as top-level folders, each holding the same sample items, so one Finder window in list or column view compares them.

## Run

```sh
./build.sh            # swiftc + codesign with the Personal Team, into out/ (gitignored)
./proto.sh install    # registers the extension and adds the "Badges prototype" Drive
```

Turn the Drive on once in System Settings > General > Login Items & Extensions > File Providers ("Kumo Badges Prototype"). It appears in Finder's sidebar under Locations.

- `./proto.sh download-kept` asks the system to download everything the seed marks as Keep Downloaded.
- `./proto.sh reset` restores the sample tree after experiments.
- `./proto.sh republish` makes Finder reread every item after a code change. Close and reopen the Finder window to redraw badges.
- `./proto.sh logs 10m` shows the extension's log.
- `./proto.sh uninstall` removes the Drive and the extension.

State lives in the app-group container under `PROTOTYPE-finder-badges-wipe-me/`.

The top-level folder `X` and the commands `show`, `exclude-late`, `hide`, `block-upload`, `rules` and `resolve-excluded` belong to the excluded-from-sync spike. See [EXCLUDED.md](EXCLUDED.md).

## The sample tree (in every variant)

| Item | State |
|---|---|
| `Photos/` | Keep Downloaded mark on the folder, three pictures inside |
| `Taxes 2025.pdf` | Keep Downloaded mark on the file, and a public link |
| `Invoice 0142.pdf` | has a public link |
| `Projects/` | a folder the Account shares with others |
| `Report.docx` | has three versions |
| `Report (Conflicted copy 2026-10-21 1432).docx` | a Conflicted copy |
| `Holiday.mp4`, `Notes.txt` | plain Placeholders |
| `Recovered/Design/Brief.pdf` | the Recovered folder |
| `Shared with me/Design/` | Alice's Shared folder, read-only |
| `Shared with me/Uploads/` | Bob's Shared folder, read/write (add only) |
| `Shared with me/Team/` | Carol's Shared folder, full access, also kept downloaded; `Budget.xlsx` inside has a link |

Every item in a Shared folder reports `isShared` and its owner, in all three variants, so Finder's own sharing display shows wherever it exists.

## Variants

**A · Finder only.** One badge, Apple's own pin (`com.apple.icon-decoration.badge.pinned`), on marked items. Nothing else is badged; sharing relies on what Finder shows for `isShared`. Actions: Keep Downloaded, Stop Keeping Downloaded, Copy Link, Refresh.

**B · Kumo badges.** The user's choice. Custom corner badges for kept, Conflicted copy, link, and each Shared folder's Access level (eye read-only, tray read/write, pencil full access), in that priority. An item with one of these states shows its badge. An item with several shows a stacked badge: the first state in front, the second state's colour peeking out behind, and a label listing every state, filled from the item's `userInfo` (`Taxes 2025.pdf`, `Shared with me/Team`). The Recovered folder gets an embossed life ring. Shared folders get no badge of Kumo's: Finder already embosses them and writes "Shared by Alice" or "Shared by Me" under them. Actions: Keep Downloaded, Stop Keeping Downloaded, Get Link, Remove Link, Share Folder on mega.nz…, Version History on mega.nz…, Show on mega.nz, Refresh.

**C · Words.** Text beside the icon instead of pictures (`Sharing` category): "Alice · Read-only" on Shared folders, "Added by Carol" inside them, "Shared by you", "Public link". System pin and warning badges for kept items and Conflicted copies. It also tries iCloud Drive's undocumented `FolderStatus` category, "12.4 GB available on MEGA". Actions use MEGA's name: Copy MEGA Link, Show on mega.nz, Refresh from MEGA, plus the two Keep Downloaded actions.

## Alerts

Moving an item out of a Shared folder, or out of `Projects`, asks first, and so does moving one to the Trash. Each variant words it differently:

- A uses Apple's iCloud Drive phrasing: "Are you sure you want to move “Brief.pdf” out of “Team”?"
- B names the owner and the cost: "Move “Budget.xlsx” out of Carol’s folder?", and separately "Stop sharing “Plan.md”?" for `Projects`.
- C is short, and also warns when moving one of the Account's files into someone's Shared folder, because it then counts against the owner's storage.

## Things to look at

- Badges next to Finder's cloud icon on Placeholders, and on downloaded files after `download-kept`, in icon, list, column and gallery view.
- Right-click menus: which actions appear on which items, where they sit next to Finder's Download Now and Remove Download, and that items inside `Photos` offer neither Keep Downloaded action.
- Keep Downloaded and Stop Keeping Downloaded: the badge should follow within a second or two.
- Copy Link: the extension tries the pasteboard itself (logged), then the host app copies the link and posts a notification.
- Drag a file out of `Shared with me/Team` into the variant folder for the alert.

## What the prototype showed (macOS 27.2)

- A badge type exported by the host app with `UTTypeIconFile` works, as in Nextcloud. Finder draws custom badges in the same fixed slot as Apple's, so artwork can only grow by filling that slot: the circle fills the canvas and the glyph takes 60% of it.
- The system caches a badge type's icon by identifier. New artwork for an existing identifier doesn't show; a new identifier does.
- `FolderBadge` art whose type conforms to `com.apple.icon-decoration.badge`, as the header asks, is drawn as a small corner glyph. Conforming to `com.apple.icon-decoration.emboss` embosses it on the folder.
- With two `Badge` decorations, Finder drew the second, not the first as the header says. Kumo returns one per category.
- A badge's `Label` can be filled from the item's `userInfo`. Finder resolves it into the icon's accessibility description: VoiceOver reads `Taxes 2025.pdf` as "Taxes 2025.pdf, Kept downloaded, Public link".
- `isShared` and `ownerNameComponents` alone give a folder Apple's shared emboss and a "Shared by Carol" line (`com.apple.FileProvider.SharedByOther`); `isSharedByCurrentUser` gives "Shared by Me".
- Finder adds its own lock badge to a folder the Account can't write to, such as `Shared with me`.
- The system evaluates action rules with `inheritedUserInfo` as the header describes: Keep Downloaded shows on `Notes.txt`, Stop Keeping Downloaded on the marked `Photos`, and neither on a picture inside it. The rules test whether `kd.inherited` is present, because `NSPredicate` throws when a subscripted dotted key is missing.
- `fileproviderctl evaluate <path>` prints an item's decorations and evaluates every action rule against it.
