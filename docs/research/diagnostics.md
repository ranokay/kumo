# Logs and diagnostics

Tested on 2026-10-22 and 2026-10-23 on macOS 27.2 with Xcode 27. The SDK facts come from MEGA SDK v10.21.0 (paths below are relative to its source tree, which `mise run mega-sdk` keeps at `~/Library/Caches/dev.ranokay.kumo/megasdk/src/sdk-<commit>`) and a throwaway copy of the `spikes/mega-sdk-cli` tool, from the tag `archive/spikes`, run against both test accounts. The sandbox facts come from small command-line tools and one app bundle, sandboxed, signed with the Personal Team identity without a provisioning profile, and run from `/tmp`. Neither throwaway tool was kept. What Kumo does with these facts is decided in [What does Export Diagnostics collect, and what must it redact?](https://github.com/ranokay/kumo/issues/27) and ADR-0011.

## MEGA SDK logging

- Logging is process-wide. `setLogLevel`, `addLoggerObject`, `setLogJSON`, `setMaxPayloadLogSize` and `setLogExtraForModules` are static (`include/megaapi.h:14447-14612`, `src/logging.cpp:31-52`). The Objective-C `addLoggerDelegate:` is an instance method but registers globally (`bindings/ios/MEGASdk.mm:420-421`), and one delegate received both accounts' lines.
- Levels run 0 fatal, 1 error, 2 warning, 3 info, 4 debug, 5 max. The default is info (`logging.cpp:52`). Debug works in a release build despite the header's note, because the filter is a runtime check (`logging.h:840-850`).
- The callback is `log(time, level, source, message)` (`megaapi.h:529`). `time` is `HH:MM:SS` in UTC with no date, and `source` is `file.cpp:line`. The Objective-C wrapper exposes none of `setLoggingName`, `setLogJSON`, `setMaxPayloadLogSize` and `setLogExtraForModules`, so they need a `getCPtr` shim.
- The callback runs synchronously on whichever thread logs, under one global recursive mutex (`logging.cpp:130-146`). With a 10 ms delay per line at debug, login went from 451 to 925 ms, fetching nodes from 241 to 1,748 ms, and a main-thread tree walk from 2 to 450 ms. Logging from inside the callback trips an assert.
- `setLoggingName` prefixes only some lines: request start and finish, HTTP channel names, download completion (`src/megaapi_impl.cpp:7754-7764`). It tagged 22% of a two-account debug run. Each `MegaApi` has its own worker thread, which separated the two accounts' lines; the rest came from the main thread during construction.

### Secrets

- The only redaction is `getSafeUrl` (`src/utils.cpp:3193-3222`), which masks the first `sid=` value on the debug "target URL" line (`src/posix/net.cpp:913-914`). Searching for censor, redact, obfuscate and mask finds nothing else.
- At debug, JSON payloads are logged in full up to 10,240 bytes (`setLogJSON` defaults to sent, received and consumed). The login request carries the email and `uh`, a key derived from the password that MEGA checks at login (`megaclient.cpp:12409-12428`). A two-factor code goes in the same request as `mfa` (`commands.cpp:1826-1829`). The response carries `csid`, `privk`, `k` and `sek`. A resume logs `privk` and `sek`.
- cURL's verbose output reaches the logger only with `setLogExtraForModules(networking: true)` at max (`net.cpp:61-64, 1198-1236`). Its request headers then carry the raw session ID: 12 lines in a login run.
- The SDK's cache database name embeds bytes 16 to 42 of the session ID (`megaclient.cpp:12771-12778`), and debug lines about database transactions log it (`src/db/sqlite.cpp:128, 964, 977, 991`).
- Raw URLs are logged on HTTP retries (`megaclient.cpp:2396, 2426, 2447`) and invalid requests (`net.cpp:1263`). One max-level line logs a public Set link with its key (`megaapi_impl.cpp:29477`).
- At every level, with and without network logging, the `dumpSession` string and the master key never appeared.

### Personal data

- Error, every run: the full container path, macOS username included, in `Unable to FileAccess::fopen('<basePath>/jid')` (`src/filesystem.cpp:933`).
- Info: `Transfer (<type>) starting. File: <name>` and `finished. File: <name>` (`megaapi_impl.cpp:19162, 18672`). An upload logs the MEGA name it is given. A download to a full local path logs that file's local name (`megaapi_impl.cpp:4060-4080`), and a ranged read logs the node's name (`:21310`).
- Debug: the Account's own email, name and handle in login and user-data payloads; other users' emails in contact alerts and fetchnodes; `Download complete: <handle> <name>` (`src/transfer.cpp:1030`); local paths. Node names in fetchnodes payloads are encrypted.
- Max: full local paths in transfer updates (`megaapi_impl.cpp:19172`) and moves (`fs.cpp:1211`).

### Volume

On kumo-test-mega with 34 nodes, one run of login, fetch, walk, one small download and 5 s idle, in lines / message bytes:

| Level | Login run | Resume run |
|---|---|---|
| warning | 4 / 423 | 6 / 533 |
| info | 23 / 1,158 | 28 / 1,410 |
| debug | 315 / 45,635 | 229 / 28,123 |
| max | 382 / 51,665 | 266 / 30,632 |
| max with network logging | 891 / 86,728 | 584 / 52,554 |

Fetching nodes was 30,744 of debug's 45,635 bytes, mostly the JSON payload. Larger accounts and long runs weren't measured.

## MEGAsync

From its source (meganz/MEGAsync at `22e72f5`): one exclusive logger at max level, handing lines to a writer thread (`MegaSyncLogger.cpp:482-483`). It writes `logs/MEGAsync.log` in the app's data folder, rotating at 10 MB into 50 gzipped files (`:40-42, 291-306`). Its debug mode turns on network logging (`MegaApplication.cpp:4286-4300`), so the raw session ID reaches that log. It redacts nothing but IP addresses, and only outside debug mode (`:3075-3092`). Its bug report joins the rotated logs into `<date>_<account email>.gz` and uploads it to MEGA support (`Utilities.cpp:1184-1231`, `BugReportController.cpp:252-292`).

## Unified logging from the sandbox

- `OSLogStore(scope: .currentProcessIdentifier)` works in a plain sandbox. It returns only this process's entries since it launched, at notice, error and info, without debug. Two runs never saw each other's entries. A File Provider extension that the system ends and starts again therefore can't read its earlier runs.
- `OSLogStore.local()` fails in the sandbox ("Connection to logd failed", `deny mach-lookup com.apple.logd.admin`). The `com.apple.logging.local-store` entitlement gets the process killed at launch without a profile ("No matching profile found", -413).
- With temporary exceptions for a global mach lookup of `com.apple.logd.admin` and read-only access to `/private/var/db/diagnostics/` and `/private/var/db/uuidtext/`, `local()` works without a profile and returns every process's entries; fileproviderd gave the same 312 entries for 5 minutes as an unsandboxed run. Without the `uuidtext` path it returns none. The store is `root:admin 0750`, so this needs an admin user. It was tested in a command-line tool with an embedded Info.plist, not in an app bundle.
- Other processes' private values stay `<private>`. A process's own `.private` values are redacted too, in `log show` and in its own store, unless its Info.plist sets `OSLogPreferences` → `<subsystem>` → `DEFAULT-OPTIONS` → `Enable-Private-Data`. That worked in an app bundle without a profile or `sudo`, and the same key raised the persisted level to debug. `log config` on macOS 27 has no private-data mode.
- Measured 2026-10-30 on macOS 27.2 (26B5091g) with Kumo Dev's app and `.appex` both carrying `<subsystem> = dev.ranokay.kumo.dev`, `Enable-Private-Data = true` and `Persist = debug`: after the extension process ended, `log show --info --debug` printed the extension's `.private` fields in clear, so `Enable-Private-Data` applies in an `.appex`. It did not include the extension's debug-level line, so `Persist = debug` did not take effect there.
- `OSLogStore(url:)` reads a `.logarchive` inside the app's container. `log collect` as the admin user works without root, but its archives are 194 to 495 MB even for a minute, most of it the shared cache.

## Running tools from the sandbox

- A child started with `Process` inherits the sandbox. `/usr/bin/log` refuses with "Cannot run while sandboxed" (exit 64), and `/usr/bin/fileproviderctl` with "Trying to invoke fileproviderctl from a sandboxed process" (exit 1).
- A script in `~/Library/Application Scripts/<bundle-id>/` runs unsandboxed when the app starts it with `NSUserUnixTask`. It ran `log show` and `fileproviderctl dump`. The sandboxed app can't write that folder itself.

## fileproviderctl

Run as the normal user, without root, read-only.

- `help` lists `dump [<domain|provider>] [-l]`, `diagnose [-l] [-o path]`, `evaluate <item>`, `evaluate <action> [<item>] <target>`, `check | repair` and `obfuscate`.
- `dump` took 0.5 s and 450 KB for three providers. `dump <provider>` limits it (382 KB for Air Live Drive), `dump <provider>/<domain>` limits it to one domain, and an unknown filter prints 1 KB with exit 0. `diagnose -o <dir>` writes one dump per domain.
- `dump` obfuscates item names and paths as first letter, length and last letter, keeping the extension (`S{15}b.png`, `~/L{5}y/M{14}s`), as `fileproviderctl obfuscate` does. It includes provider item identifiers, the reconciliation and snapshot tables, throttled operations with their errors, and the indexer state. CloudStorage folder names stay in clear, emails included (`AirLiveDrive-Mega-<email>`).
- `evaluate <path>` takes 0.08 s and prints the item in clear: name, capabilities, flags, Finder actions with their predicates, decorations and policies.

## File Provider APIs

In `FileProvider.framework/Headers/` of the macOS SDK:

- `NSFileProviderDomain` (`NSFileProviderDomain.h`): `isDisconnected` (`:181`), `userEnabled` (`:183-186`), `isHidden` (`:192`), `isReplicated` (`:207`), `testingModes` (`:218`), `backingStoreIdentity` (`:238`), `supportsSyncingTrash` (`:255`), `volumeUUID` and `userInfo` (macOS 15, `:257`, `:262`), `supportsStringSearchRequest` (macOS 26, `:279`).
- `NSFileProviderManager` (`NSFileProviderManager.h`): `getDomainsWithCompletionHandler` (`:244`), `globalProgress(for:)` (`:291`), `enumeratorForMaterializedItems` (`:322`), `enumeratorForPendingItems` with `domainVersion`, `refreshInterval` and `maximumSizeReached` (`:344-369`), `waitForStabilization` (`:532`), `stateDirectoryURL` (macOS 15, `:597`). `getDomains` only returns the calling app's own provider's domains.
- `requestDiagnosticCollection(for:errorReason:completionHandler:)` (macOS 15.4, `:636-661`) asks the user's permission to collect diagnostics about a sync issue and send them to Apple. It is throttled globally, and its callback reports whether the call was allowed, not whether anything was collected.

## Crash reports

- A plain sandbox can't list `~/Library/Logs/DiagnosticReports`. With `com.apple.security.temporary-exception.files.home-relative-path.read-only` set to `/Library/Logs/DiagnosticReports/`, the tool launched without a profile and read its own and other processes' reports. Reports are mode 600, and line 1 is a JSON header with `bundleID` and `app_version`.
- MetricKit delivered a sandboxed Personal Team app's crash on its next launch, through both `MXMetricManagerSubscriber` (macOS 12, now marked to be deprecated) and the Swift `MetricManager.diagnosticReports` (macOS 27 only). No MetricKit header mentions app extensions. A 10 s main-thread block produced no hang diagnostic.

## Open questions

- Whether the temporary exceptions behave the same in a full app bundle.
- Why `Persist = debug` does not raise an `.appex`'s persisted level while `Enable-Private-Data` does (measured 2026-10-30).
- Where a File Provider extension's crash reports land, and whether MetricKit reports them to the app.
- Whether 2FA, uploads, public links, thumbnails and Shared folders log anything not listed above. None of them were exercised.
- How SDK log volume grows with account size and over hours of running.
