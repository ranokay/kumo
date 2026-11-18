<img src="assets/brand/Logo/Kumo-Logo-Light.svg" alt="Kumo" width="96">

# Kumo

A macOS File Provider app for MEGA. Your whole MEGA drive appears in Finder as placeholders that take no disk space. Files download when you open them, and you can keep chosen files or folders downloaded for offline use.

Status: v1 is being built. The [Kumo v1 build spec](https://github.com/ranokay/kumo/issues/50) lists the build tickets, done and open, and `AGENTS.md` says where the decisions and the test rules live.

[Brand assets](assets/brand/README.md)

## Working on Kumo

Kumo needs macOS 26 or later, Xcode, and mise. On a new clone:

1. `mise run setup` installs the pinned tools and the git hooks.
2. `mise run mega-sdk` builds the pinned MEGA SDK into a cache shared by every clone and worktree, then links it into `vendor/megasdk`. The first build takes a while; later clones and worktrees only link the cached copy.
3. `mise run build` generates `Kumo.xcodeproj` from `project.yml` and builds Kumo and Kumo Dev. Every build signs with the Personal Team identity named in `AGENTS.md`.

`docs/testing.md` covers the test layers, the two test accounts, and the gates that run before a push and before a merge. `mise run check` lints every file as CI does, `mise run fmt` formats every file in place, and a compiler warning fails every build. `mise tasks` lists every task.

| Folder | What it holds | Target |
|---|---|---|
| `App` | The menu-bar app, which runs the MEGA SDK and answers the extension | Kumo, Kumo Dev |
| `AppStub`, `AppDebug` | Kumo's debug hooks, which do nothing, and Kumo Dev's, which open the test-command socket | Kumo, Kumo Dev |
| `Extension` | The File Provider extension, which reads the item store and calls the app | KumoExtension, Kumo Dev Extension |
| `ExtensionDebug` | Kumo Dev's extension hooks | Kumo Dev Extension |
| `MegaSDK` | KumoMega, the Objective-C++ layer over the MEGA SDK (ADR-0019) | KumoMega |
| `MegaAdapter` | The Swift adapter from KumoMega to Kumo's MEGA protocol | Kumo, Kumo Dev, kumo-mega, test bundles |
| `Logic` | The Swift package with Kumo's logic, the fake MEGA, and the logic tests | used by every target |
| `ExtensionTests`, `SDKTests`, `LiveTests` | The extension, SDK, and live test suites | KumoExtensionTests, KumoSDKTests, KumoLiveTests |
| `Tools` | `kumo-mega`, the test CLI, and the code the test bundles share with it | kumo-mega |
| `TestSamples` | Files the tests upload and render | |
| `Config` | xcconfigs and entitlements | |
| `scripts` | The SDK build and the live-test runners that mise tasks call | |
| `docs` | ADRs, research notes, the test plan, and the agents' tracker notes | |
| `assets` | Icons, menu-bar images, and branding | |
