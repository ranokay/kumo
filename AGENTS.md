# Kumo

Kumo is a macOS app that puts a MEGA account in Finder through Apple's File Provider framework. Cloud files appear as dataless placeholders, download when opened, and can be kept downloaded for offline use. It is built for one user on their own Mac.

Build tickets are the sub-issues of the [Kumo v1 build spec](https://github.com/ranokay/kumo/issues/50). The next ticket is the first open one, in order, with no open blocker and no assignee.

Tests follow `docs/testing.md`: its layers, seams, gates and the scenario IDs build tickets cite. Read it before writing or running a test.

Spawn every subagent with effort `xhigh`. `.claude/settings.json` makes Claude Haiku 5.5 their default model. A T3 `delegate_task` child takes `claude-haiku-5-5` with `{"effort": "xhigh"}`.

## Assets

App icons, menu bar images, and branding live in `assets/brand/`. Read
[the asset guide](assets/brand/README.md) before wiring or changing them.

## Prior findings

Read the matching note before re-investigating:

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
- `docs/research/app-group-socket.md` covers whether the sandboxed extension reaches the sandboxed app over a Unix-domain socket in the app group under Personal Team signing, and how Kumo Dev's debug Drive proved it.
- `mise run mega-sdk` (`scripts/build-mega-sdk.sh`) builds the MEGA SDK at the pin (v10.21.0, `d1c0cb7`) once per pin into `~/Library/Caches/dev.ranokay.kumo/megasdk/<key>/`, keyed on the SDK commit, the vcpkg commit and the script's content. Every worktree links it at `vendor/megasdk` (gitignored), and each build deletes the keys that no checkout of Kumo links to, unless it can't read every worktree's link. A worktree whose folder is missing keeps its key only if `git worktree lock` locks it, so lock one on a volume that isn't always mounted. The SDK and vcpkg clones and vcpkg's binary cache sit under the same cache root and are shared. The spike's own clones live in the main checkout: `spikes/mega-sdk-cli/vendor/sdk-cmake` unpatched and `spikes/mega-sdk-cli/vendor/sdk` as the patched Swift package; `fetch-sdk.sh` and `build-cmake.sh` there recreate them.

## Constraints

- Sign every build with the Personal Team identity `Apple Development: apple@ranokay.com` (team `2W2K6387KJ`). Ad-hoc signatures lose the app-group container. App-group IDs take the form `2W2K6387KJ.group.<bundle-id>`, and no provisioning profile is needed.
- A File Provider app's first domain arrives disabled, and no API enables it: ask the user to click Enable in the banner in the Drive's Finder window. `docs/research/drive-labels.md` and `docs/research/fp-switched-off.md` cover when later domains arrive enabled and what each switch does.
- Keep source, build output and test data outside `~/Library/CloudStorage/`. Folders there belong to File Provider domains, which evict files and sync whatever lands in them.
- Air Live Drive is a behavioural reference: compare against its observable behaviour and bundle metadata, and write Kumo's code from Apple's documentation and the MEGA SDK.
- Inspect File Provider state with `fileproviderctl evaluate <path>` and `/usr/bin/log show`. In zsh, plain `log` is a shell builtin.
- Use REA (the `reverse-engineer-anything` skill) for claims about shipped binaries such as Air Live Drive or MEGAsync.

## Agent skills

### Issue tracker

Issues live in the private GitHub repo `ranokay/kumo`, managed with the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

The five default triage labels are used unchanged. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: `GLOSSARY.md` and `docs/adr/` at the repo root. See `docs/agents/domain.md`.
