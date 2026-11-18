# Research notes

Read the matching note before re-investigating MEGA, the MEGA SDK, File Provider, Finder, signing or diagnostics.

Spike code is not on `main`. A note that names a path under `spikes/` means that path at the tag `archive/spikes`, unless it names a `research/` or `prototype/` branch. `git worktree add ../kumo-spikes archive/spikes` checks the tag out beside this checkout.

- `docs/research/air-live-drive.md` covers how Air Live Drive (the closest existing product) and MEGAsync integrate with Finder, and which File Provider features Air Live Drive lacks.
- `docs/research/mega-sdk.md` covers MEGA SDK facts: license, Swift package, ranged reads, thumbnails, change feed.
- `docs/research/signing.md` covers which signatures macOS accepts for a File Provider and which keychain that signing allows (spikes in `spikes/fp-signing/` and `spikes/keychain-session/`).
- `docs/research/mega-sdk-build.md` covers building the MEGA SDK on macOS (the patch its Swift package needs, its outdated prebuilt dependencies, and MEGA's CMake and vcpkg build packaged as xcframeworks), running it sandboxed, and its resume time and memory per node (spike in `spikes/mega-sdk-cli/`).
- `docs/research/finder-decorations.md` covers how Finder draws File Provider badges, action rules and move alerts, where it departs from Apple's headers, and how to inspect them (prototype on the branch `prototype/finder-badges`).
- `docs/research/diagnostics.md` covers what the MEGA SDK logs at each level and which secrets and names it leaks, how MEGAsync logs, and what a sandboxed app signed without a profile can read of unified logs, `fileproviderctl` and crash reports.
- `docs/research/fp-excluded-items.md` covers items a File Provider refuses with `excludedFromSync`: what Finder shows, the calls around a late exclusion, and how they behave in the Trash (prototype on the branch `prototype/fp-excluded`).
- `docs/research/drive-labels.md` covers how Finder labels a Drive in the sidebar, the path bar and `~/Library/CloudStorage/` with one domain and with several, and when a new domain arrives enabled (prototype on the branch `prototype/drive-labels`).
- `docs/research/fp-switched-off.md` covers turning a File Provider's domains off and on in System Settings and Finder: what Finder shows, what happens to downloaded files, waiting changes and running calls, and how the app learns of it (prototype on the branch `prototype/fp-switched-off`).
- `docs/research/fp-search.md` covers how Finder search and Spotlight find a Drive's items: only items on disk are indexed, the ways to list a Drive's folders, what `NSFileProviderSearching` gets called for, and what turning a Drive off does to search (prototype on the branch `prototype/fp-search`).
- `docs/research/fp-thumbnails.md` covers which thumbnails Finder asks a Drive for and when: one 2048 px image per content version, what it caches, how it treats `nil`, errors and slow answers, and that the preview pane, gallery view and Quick Look download the whole file (prototype on the branch `prototype/fp-thumbnails`).
- `docs/research/fp-api-feature-map.md` covers which File Provider API, Info.plist key and entitlement backs each v1 feature, and since which macOS.
- `docs/research/put-back.md` covers what makes Finder enable Put Back on Kumo's trashed items, the real Finder restore that reached MEGA, and the comparison with iCloud Drive.
- `docs/research/fp-extension-lifetime.md` covers when fileproviderd starts and ends an extension, its memory limits, its processes per domain, and how the app wakes it.
- `docs/research/mega-node-handles.md` covers which operations keep a MEGA node's handle (renames, moves, the Rubbish Bin) and which give it a new one (new versions).
- `docs/research/mega-version-batches.md` covers how MEGA delivers a new Version's two halves, the worst observed gap between them, and the harness in `spikes/version-batches/` that reruns the measurement (MEASURE-1).
- `docs/research/mega-sdk-resume-and-accounts.md` covers how the SDK resumes from its cache, what its change markers and `catchup` promise, and running several Accounts in one process.
- `docs/research/megaignore.md` covers `.megaignore` syntax and evaluation order, and the SDK's `FilterChain` parser.
- `docs/research/mega-thumbnails.md` covers the thumbnails and previews MEGA keeps, which clients make them, and what fetching and attaching them costs.
- `docs/research/fp-partial-content.md` covers which reads of a Placeholder call `fetchPartialContents`, what the system asks for and keeps on disk, what a larger range and a read-ahead do for video playback, the failure when two readers share a file, and what errors, new versions, Remove Download and Keep Downloaded do to a partly downloaded file (prototype on the branch `prototype/fp-partial-content`).
- `docs/research/mega-gfx-processor.md` covers handing the MEGA SDK a graphics processor on macOS: why the bindings can't, what an ImageIO and QuickLook processor costs per file, which uploads get images, and the images the SDK adds on download (spike on the branch `research/mega-gfx-processor`).
- `docs/research/mega-streaming.md` covers how `startStreaming` fetches a byte range, its speed, memory and Download limit, and the SDK's file service.
- `docs/research/apfs-name-folding.md` covers how APFS on the Drive's volume folds names: which pairs it treats as one name by case and by Unicode normalization, and the test that measured it (MEASURE-5).
- `docs/research/live-run-findings.md` covers what Kumo Dev's live runs and the checks in the real Finder showed for name collisions (CONF-10, CONF-11, CONF-13), uploads (UPLOAD-1 to UPLOAD-5, UPLOAD-17, UPLOAD-18) and renames, moves and the Trash (MOVE-1 to MOVE-3), with each run's folder and log lines.
- `docs/research/macos-packages.md` covers which extensions the system declares as `com.apple.package` (and that `UTType(filenameExtension:)` misses them), how `isPackage` reads through a File Provider item, and what makes a hand-made `.rtfd` open in TextEdit.
- `docs/research/app-group-socket.md` covers whether the sandboxed extension reaches the sandboxed app over a Unix-domain socket in the app group under Personal Team signing, and how Kumo Dev's debug Drive proved it.
- `docs/research/mega-two-factor.md` covers MEGA's `multiFactorAuthLogin`, what a probe with a dummy pin on an Account without two-factor showed, and the adapter's mapping of each answer, including the wrong-code half that no test account can verify.
