# A turned-off Drive is turned on in Finder

The user can turn Kumo's Drives off in System Settings > General > Login Items & Extensions. Under Extensions, the File Providers sheet of the By Category view lists each Drive with its own switch. Kumo's own sheet in the By App view has one switch, and each click turns one Drive on or off without showing which (`docs/research/fp-search.md`). Finder shows a banner with an Enable button in every window of a turned-off Drive, and that button turns the Drive on with no prompt, even the first time (`docs/research/fp-switched-off.md`). Kumo therefore treats each Drive as on or off by itself, and sends the user to the Drive's Finder window to turn it on, never to System Settings. While a Drive is off, the system holds its changes and sends them once it is back on, and an upload already running finishes, so Kumo keeps nothing of its own for it.

## Consequences

- The app calls `getDomains` at launch and re-reads it on each `NSFileProviderDomainDidChange`, which reports every switch, Finder's Enable and every added or removed Drive. Kumo never polls.
- The panel pins an error banner for each turned-off Drive, with the action Show in Finder, which opens the Drive's folder. With one Account it reads "Your Drive is turned off. Downloaded files still open, and changes upload once you click Enable in its Finder window." With several, it begins "`<email>`'s Drive is turned off." Ordering, chip filtering and the cap of three follow ADR-0014, and the menu bar image shows an error. No macOS notification is posted, because only the user turns a Drive off. The Notifications tab logs the banner when it clears, like any other.
- At sign-in, a new Drive that reports `userEnabled == false` gets a step saying to click Enable at the top of its Finder window, with Show in Finder. The window moves on when `NSFileProviderDomainDidChange` reports the Drive on. This replaces the step that sent the user to System Settings. A first Drive arrives off, and so does a Drive added while every other Drive is off.
- While a Drive is off, its Account's SDK client keeps running and the item store keeps recording MEGA's changes (ADR-0004). Signals return no error. When a Drive turns on, Kumo signals its working set again, because the run left open whether the system catches up without a signal.
- Changes made on the Mac while a Drive is off wait with Finder's error "Sync is not enabled for “(null)”.", worded by the system. The system sends them within a second of the Drive turning on. Kumo shows no count, because the pending set lists a new file made while off as its folder, and Transfers gets no rows. An upload that is running when the Drive turns off finishes, and its completion counts, so ADR-0012's calls need nothing more. Kept downloads Kumo requests while a Drive is off download once it is on.
- Remove Account works on a turned-off Drive as in ADR-0010.
- `waitForStabilization` never answers for a turned-off Drive, so a live run checks every Kumo Dev Drive first and stops if one is off (ADR-0007).

## Considered options

- **Sending the user to System Settings.** Rejected: the By App view's switch turns on only one Drive per click and can look on while others are still off. The By Category view has a switch per Drive, but it sits four levels deep, while Finder's Enable button is in the window where the user finds the Drive off.
- **One banner for all turned-off Drives.** Rejected: ADR-0014 gives each per-Account state its own banner, and each Drive is turned on in its own window.
- **A notification when a Drive turns off.** Rejected: it would tell the user what they had just done.
- **Counting the changes that wait.** Rejected: a file created while the Drive is off counts as its folder, so the number would be wrong.
