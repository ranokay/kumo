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
- `./proto.sh logs 10m` shows the extension's log.
- `./proto.sh uninstall` removes the Drive and the extension.

State lives in the app-group container under `PROTOTYPE-finder-badges-wipe-me/`.

## The sample tree (in every variant)

| Item | State |
|---|---|
| `Photos/` | Keep Downloaded mark on the folder, three pictures inside |
| `Taxes 2025.pdf` | Keep Downloaded mark on the file |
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

**B · Kumo badges.** Custom artwork for every MEGA state. Corner badges: kept, link, Conflicted copy, and the Access level on each Shared folder (eye read-only, tray read/write, pencil full access). Embossed folder badges: people on shared folders, a life ring on Recovered. Each item shows only its first corner badge, so `Team` shows kept, not full access. Actions: Keep Downloaded, Stop Keeping Downloaded, Get Link, Remove Link, Share Folder on mega.nz…, Version History on mega.nz…, Show on mega.nz, Refresh.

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

## Open technical questions this answers

- Whether a badge UTI exported by the host app (Nextcloud's pattern) is enough.
- How the `Sharing` and `FolderStatus` text categories render, and where.
- Whether action rules see `inheritedUserInfo` the way the header describes. The rules test for the key's presence, because subscripting a missing dotted key throws in `NSPredicate`.
- Whether the extension may write the pasteboard.
