# The menu-bar app runs the MEGA SDK

The menu-bar app runs one MEGA SDK client per Account, all in its own process, and the File Provider extension links no SDK. Each client has its own cache folder in the app-group container. The SDK is stateful. A client resumes with a network round trip, then replays every change made since it last ran. A File Provider extension exits about 20 seconds after its last request, so an SDK inside it would repeat that resume on most bursts of Finder activity, while the user waits on a file. MEGA's change feed also needs a process that stays running, and the extension can't be one. With the SDK in the app, each Account has one client, one cache and one process that writes Kumo's state.

This accepts the IPC hop that ADR-0001 held against the .NET design: the extension forwards transfers and edits to the app. Two choices keep Finder usable when the app is down. The extension reads metadata without the app, and it starts the app when it needs it.

## Consequences

- Each Account has an item store, a SQLite database in the app-group container that holds every node of the Account. Only the app writes it. The extension reads it directly to list folders, look up items and read the change journal, so browsing a Drive works while the app is quit, offline or busy.
- For downloads, uploads, edits, thumbnails and custom actions, the extension connects to the app over a Unix-domain socket in the app-group container. File contents move as files in that container. The app downloads into a download staging folder there, and the extension makes an APFS clone of an upload's source file into a separate upload staging folder, the only folder the SDK's graphics processor renders from (ADR-0019). Apple's `NSFileProviderService` XPC was rejected because the connection runs from the app to the extension, and the app can't tell when a new extension process starts (`docs/research/fp-extension-lifetime.md`).
- When the socket doesn't answer, the extension starts the app with `NSWorkspace`, at most once a minute. Otherwise it returns `serverUnreachable`, and the app calls `signalErrorResolved` once it runs. Thumbnail requests wait for the app instead (ADR-0017). Quitting the app stops MEGA's change feed only until Finder next needs a file's content or a change uploaded.
- The app is a menu-bar agent, and the system must not quit it when it looks idle: `App/Info.plist` turns `NSSupportsAutomaticTermination` off. AppKit's automatic termination quit Kumo Dev during a live run while its SDK and socket were idle (2026-11-04), and the change feed, transfers and the extension's socket all need the process to stay up.

## Considered options

- **The SDK in each extension.** Rejected: most extension launches would pay a resume and a catch-up, and the app would still need a second client for the change feed.
- **A client in both.** The app watches the change feed and the extension does transfers and edits. Rejected: each Account gets two caches and two catch-ups, both processes write Kumo's item store, and the app's feed sees the extension's uploads as remote changes. The two clients can't share one cache, because the SDK keeps a SQLite write transaction open.
- **A separate background agent** registered with `SMAppService`, which launchd would start on demand. Rejected for v1: it adds a third target, the menu-bar app would fetch everything it shows over XPC, and neither the agent nor a sandboxed extension's Mach lookup has been tested under Personal Team signing. Settings already keeps the app open at login.
