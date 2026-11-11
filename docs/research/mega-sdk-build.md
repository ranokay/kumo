# Building and running the MEGA SDK on macOS

Tested on 2026-10-16 on macOS 27.2 (Apple M3 Pro, 11 cores), Xcode 27.0 and Swift 6.4, against MEGA SDK v10.21.0 (`d1c0cb76`). The CMake and vcpkg build was tested on 2026-10-22 on the same Mac, with CMake 4.4.4 and vcpkg at `788afd74` (tool version 2026-09-26). The spike is in `spikes/mega-sdk-cli/` at the tag `archive/spikes`.

## Short answer

- The SDK's Swift package does not build for macOS as published. With four changes to its `Package.swift` and the ICU 78.1 headers added, it builds (`sdk-package.patch`, `fetch-sdk.sh`).
- The package's prebuilt dependencies are old. It ships libcurl 8.1.2 (May 2023) built on SecureTransport, libsodium 1.0.16 (2017), libuv 1.45.0, MediaInfoLib 17.10 and Crypto++ 8.9.0. MEGA's own iOS app doesn't use this package. It links prebuilt `libmegasdk` and `libmegathirdparty` xcframeworks from MEGA's Artifactory and compiles only the Objective-C bindings (`meganz/iOS`, `Modules/DataSource/MEGASDK/Package.swift`).
- The patched build runs in a sandboxed process signed with the Personal Team identity, with its cache in the app-group container. It logs in, resumes with `fastLogin` and lists the Cloud Drive root.
- Resuming from the cache takes 0.35 to 0.54 s and about 7 MiB of memory, at 51 nodes and at 50,302 nodes alike.
- Memory grows with the number of nodes the process touches. A full walk costs about 0.8 KiB per node with the default node cache. Capping the cache only brings that down to about 0.53 KiB per node, because the SDK keeps an index entry for every node it has loaded.
- MEGA's documented CMake and vcpkg build compiles v10.21.0 for macOS arm64 without a patch. `build-cmake.sh` packages it as `libmegasdk` and `libmegathirdparty` xcframeworks, the layout MEGA's iOS app links, and compiles the Objective-C bindings on top. The spike links against it with only its package path changed, and its resume and walk figures match the patched package's.
- That build's dependencies are newer but not current. The SDK's `vcpkg.json` pins vcpkg's ports to a June 2025 baseline, and MEGA's overlay ports pin curl, ICU, Crypto++ and MediaInfoLib. They date from April 2023 to November 2025. curl stays at 8.14.1 on SecureTransport, because curl 8.15.0 removed SecureTransport.
- ICU 74.2 links statically, with only English data, so the CMake build doesn't depend on the Mac's `libicucore` or need headers that match it.
- A build from nothing takes 5.5 minutes, 4.7 of them vcpkg building 11 libraries. With vcpkg's binary cache warm, it takes 49 s, against 55 s for the patched package. The binary is 19.1 MB, or 16.0 MB stripped, against 13.3 and 8.9 MB.
- The Swift package compiles the SDK for macOS as if for iOS. It reads `bindings/ios/mega/config.h`, which defines `USE_IOS`, and that switches on MEGA's mobile transfer limits. The CMake build leaves `USE_IOS` off.
- macOS won't start a sandboxed tool stored under `~/Downloads`, from either build. `run.sh` runs a copy from a temporary directory.

## Build recipe

```sh
cd spikes/mega-sdk-cli
./fetch-sdk.sh    # clones v10.21.0 into vendor/sdk, applies sdk-package.patch, adds ICU 78.1 headers
./build.sh        # swift build -c release, then signs with the sandbox entitlements
```

`build.sh` runs `xcrun swift build`, because the `swift` on `PATH` here is mise's toolchain rather than Xcode's. SwiftPM downloads the six prebuilt dependencies from `s3.g.s4.mega.io`. Each is a static-library xcframework with slices for macOS (arm64 and x86_64), iOS, the iOS simulator and Mac Catalyst, 409 MB unpacked in all. NextDNS blocked that host on this Mac until the user allowlisted it.

A clean release build takes 45 s. The binary is 13.3 MB, or 8.9 MB stripped. The SDK and its dependencies link statically. The binary loads only system libraries, among them `libicucore`, `libsqlite3`, `libz` and AppKit.

### What the patch changes

| Build failure | Cause | Change |
|---|---|---|
| `openssl/err.h` not found | In February 2026 the SDK moved evt-tls from `src/mega_evt_tls.cpp` to `third_party/evt-tls` and dropped the file's `ENABLE_EVT_TLS` guard (commit `47f2b966`). The SDK uses evt-tls only with `USE_OPENSSL`, which the package never defines, but the package still compiles the file. | Exclude `third_party/evt-tls`. |
| `unicode/coll.h` not found | `src/utils.cpp` has used ICU's C++ `Collator` since November 2024. macOS ships `libicucore`, but its SDK has only 23 ICU headers and no `coll.h`. | Add the ICU 78.1 headers. Define `U_DISABLE_RENAMING=1` so they name the unversioned `icu::` symbols that `libicucore` exports. |
| No matching `curl_ws_recv` | `MEGA_USE_WSUPLOAD`, switched on in May 2026, passes a `const` frame pointer, which curl accepts only from 8.2. | Drop the define. Uploads fall back to HTTP. |
| `NSBitmapImageRep` undefined at link | `src/gfx/GfxProcCG.mm` uses AppKit on macOS. The package links UIKit for iOS and nothing for macOS. | Link AppKit on macOS. |

The ICU headers must match the `libicucore` of the Mac that runs Kumo. The SDK calls ICU's C++ classes through virtual methods, so headers from another ICU major version can break at run time. macOS 27.2 ships ICU 78.1. Apple has not published ICU 78 source yet (the newest `apple-oss-distributions/ICU` tag is ICU 76), so `fetch-sdk.sh` takes the headers from upstream `icu4c-78.1-sources.tgz`, checked against its SHA-256. Which ICU version macOS 26 ships was not checked.

### Running sandboxed

A sandboxed command-line tool needs an `Info.plist` in its `__TEXT,__info_plist` section. Without one, `libsystem_secinit` can't find a bundle identifier for the container and kills the tool at launch with SIGTRAP. The spike embeds one with the linker's `-sectcreate`. With it, macOS creates the container and grants the `2W2K6387KJ.group.dev.ranokay.kumo.megaspike` app group from the signature alone, as `signing.md` found for app bundles. The tool needs `com.apple.security.network.client` to reach MEGA.

macOS also kills a sandboxed tool at launch with SIGTRAP when its executable is under `~/Downloads`, as this checkout is. `secinitd` logs `_secinitd_realpath(...) failed: [1: Operation not permitted]` and `unable to realpath main executable`, so it can't resolve the path to set up the sandbox. The same signed binary, from either build, runs from a temporary directory, so `run.sh` runs a copy from one. Whether an app bundle under `~/Downloads` fails the same way was not tested.

`run.sh` reads the test account's password with `security` outside the sandbox and passes it on stdin. Whether a sandboxed Kumo can read a keychain item it did not create was not tested.

### Swift 6

The Objective-C bindings import into Swift 6 strict concurrency, and the spike compiles without warnings. The wrapper calls per-request delegates on the main queue. An `@MainActor` class whose delegate methods are `nonisolated` and call `MainActor.assumeIsolated` turns them into `async` calls. Reaching `setLRUCacheSize` and `getNumNodesAtCacheLRU` takes an Objective-C++ shim. The shim declares the private `-[MEGASdk getCPtr]` itself, because the package doesn't export `MEGASdk+init.h`.

## CMake and vcpkg build

```sh
cd spikes/mega-sdk-cli
./build-cmake.sh                     # clones the SDK and vcpkg, builds both, writes vendor/megasdk-cmake
MEGA_SDK=cmake ./build.sh            # links the spike against vendor/megasdk-cmake, writes out-cli-cmake/
MEGA_SDK=cmake ./run.sh resume --walk
```

`build-cmake.sh` follows the SDK's README for macOS: `cmake -DVCPKG_ROOT=...` on an unpatched v10.21.0 clone, with vcpkg cloned beside it. CMake runs vcpkg while it configures, and vcpkg builds every dependency from source as a static library for MEGA's overlay triplet `arm64-osx-mega`. The README asks for CMake and Xcode, plus autoconf, autoconf-archive, automake, pkg-config, nasm and libtool. This Mac had pkg-config. I installed the rest with Homebrew before the first build, so which port needs which tool wasn't checked. vcpkg used the CMake on `PATH` and downloaded no tools of its own. The script uses Ninja, which the README doesn't mention.

The script sets the Swift package's feature set, the same as MEGA's `mega-ios` CMake preset: chat, libuv and MediaInfo on, and sync off. It turns off the examples and tests, and FreeImage, FFmpeg, PDFium and readline, which the macOS defaults would otherwise build. The package's thumbnails come from CoreGraphics (`src/gfx/GfxProcCG.mm`), but CMake compiles that file only for iOS, so this build makes no images ([What thumbnails does MEGA keep for a file, and how does the SDK make and fetch them?](https://github.com/ranokay/kumo/issues/39)).

### Dependencies

| Library | CMake build | Released | Swift package |
|---|---|---|---|
| curl | 8.14.1 on SecureTransport, with WebSockets and zstd | 2025-06-04 | 8.1.2 on SecureTransport |
| Crypto++ | 8.9.0 | 2023-10-01 | 8.9.0 |
| ICU | 74.2, static, English data only | 2023-12-11 | the Mac's `libicucore`, 78.1 on macOS 27.2 |
| libsodium | 1.0.20 | 2024-05-25 | 1.0.16 |
| libuv | 1.51.0 | 2025-04-25 | 1.45.0 |
| MediaInfoLib | 25.10 | 2025-11-06 | 17.10 |
| ZenLib | 0.4.41 | 2023-04-05 | not checked |
| tinyxml2 | 11.0.0 | 2025-03-15 | none |
| SQLite | 3.49.2, static | 2025-05-07 | the Mac's `libsqlite3` |
| zlib | 1.3.1 | 2024-01-22 | the Mac's `libz` |
| zstd | 1.5.7 | 2025-02-19 | none |

MEGA pins curl, ICU, Crypto++ and MediaInfoLib with overlay ports in `cmake/vcpkg_overlay_ports/`. The others come from the `builtin-baseline` in `vcpkg.json`, vcpkg's commit of 2025-06-13, so the vcpkg clone itself can be current. Newer versions of the others need a newer baseline. A curl newer than 8.14.1 also needs another TLS backend, because curl 8.15.0 removed SecureTransport (`docs/DEPRECATE.md` in curl). Neither change was tried.

The binary confirms the versions. It holds the strings `libcurl 8.14.1-DEV`, `SecureTransport` and `MediaInfoLib - v25.10`, and it calls `SSLCreateContext` and `SSLHandshake` from Security.framework.

### ICU links statically

vcpkg builds ICU as static libraries, and the binary loads no `libicucore`. MEGA's ICU port keeps only the `en_GB` locale and drops most data categories (`cmake/vcpkg_overlay_ports/icu/filter.json`), so the data library is 1.7 MB. The SDK needs no more. It calls ICU for an English collator that sorts names naturally (`src/utils.cpp:4164`) and for character properties (`include/mega/utils.h`). The static symbols carry ICU's `_74` version suffix, so they can't collide with the unversioned ones `libicucore` exports. The package build's need for headers that match the Mac's ICU doesn't arise.

### Packaging

`libmegasdk` is CMake's `libSDKlib.a`. It already contains the SDK's vendored code (http_parser, utf8proc, ccronexpr, zxcvbn-c), which CMake builds as object libraries. `libmegathirdparty` merges the 14 static libraries vcpkg installs with `libtool -static`. `xcodebuild -create-xcframework` wraps each as a macOS arm64 xcframework of 18 and 27 MB, against 409 MB for MEGA's six multi-platform prebuilt ones. `libmegasdk` carries one header, `megaapi.h`, the only SDK header the bindings include.

The generated `vendor/megasdk-cmake/Package.swift` copies `bindings/ios` into a source target, as `Modules/DataSource/MEGASDK` in meganz/iOS does. Its `MEGASdk` target must define `ENABLE_CHAT` and `HAVE_LIBUV` exactly when the CMake build does. `ENABLE_CHAT` adds a virtual `onChatsUpdate` to `MegaGlobalListener` and `MegaListener` in `megaapi.h`, so a mismatch gives the bindings different vtables from the library's. The target links the frameworks SDKlib names on Apple (CoreServices, Cocoa, SystemConfiguration, DiskArbitration, CoreFoundation). It adds Security for curl, and CoreGraphics, ImageIO, QuickLookThumbnailing, AVFoundation and UniformTypeIdentifiers for thumbnails. The spike's Swift code needed no change, and it links without warnings.

### Build time and size

| Build | Time |
|---|---|
| From nothing: both clones, vcpkg building 11 libraries, the SDK, the xcframeworks | 5 min 33 s, of which configuring with vcpkg 4 min 44 s and the SDK 33 s |
| Fresh build directory, vcpkg's binary cache warm | 39 s, of which configuring 4.8 s and the SDK 33 s |
| The spike on top of either | 10 s |
| The patched Swift package, clean | 55 s, of which compiling 50 s |

vcpkg spent longest on ICU (99 s for a host build and a target build), libsodium (47 s), MediaInfoLib (35 s) and Crypto++ (30 s). Its clone, sources and build trees take 1.6 GB, and its binary cache 85 MB. The cache is in `vendor/vcpkg-cache` and survives deleting the build directory.

The binary is 19.1 MB, or 16.0 MB stripped. It loads only system libraries and frameworks, and not `libicucore`, `libsqlite3` or `libz`. A linker map attributes the 14.2 MB it links:

| From | MB |
|---|---|
| SDK | 5.00 |
| MediaInfoLib 25.10 | 4.02 |
| ICU (data 1.74, uc 0.46, i18n 0.12) | 2.32 |
| SQLite | 1.14 |
| curl | 0.55 |
| Objective-C bindings and the spike | 0.36 |
| Crypto++ | 0.32 |
| zstd, libsodium, ZenLib, zlib, libuv, tinyxml2 | 0.45 |

The package build links 1.91 MB of MediaInfoLib 17.10 and takes ICU and SQLite from macOS. Without MediaInfo the CMake binary was 14.2 MB, or 11.4 MB stripped.

### Differences from the package build

- The package compiles the SDK with `bindings/ios/mega/config.h`, which defines `USE_IOS` and `USE_MEDIAINFO`. `USE_IOS` gives a macOS app MEGA's mobile limits: 3 upload and 4 download connections instead of 8 each (`src/megaclient.cpp:2128`), 2 MB transfer requests instead of 16 MB (`src/transferslot.cpp:93`), and fewer parallel cloudRAID downloads. It also resolves relative paths against the app's base path. The CMake build defines `USE_IOS` only for iOS.
- WebSocket uploads (`MEGA_USE_WSUPLOAD`) stay compiled in, because curl 8.14.1 accepts the SDK's call. The spike doesn't upload, so they are untested.
- SQLite comes from vcpkg instead of macOS.

## Measurements

Times run from process launch, over this Mac's network to MEGA. Memory is the process's physical footprint, the figure jetsam and Activity Monitor use. "Live" is the bytes malloc has handed out. The test account holds 51 nodes. For the large cases, `run.sh seed 250 200` added 50,250 nodes as server-side copies of a small CSV file. `run.sh unseed` deleted them afterwards.

### Login and resume

"Ready" is the SDK's `EVENT_NODES_CURRENT`, when it has caught up with the server.

| Run | Nodes | Ready | Footprint when ready | Peak footprint |
|---|---|---|---|---|
| First login, nodes fetched from the server | 51 | 0.65 s | 6.7 MiB | 7.0 MiB |
| First login, nodes fetched from the server | 50,302 | 2.1 s | 62.2 MiB | 100.1 MiB |
| Resume from the cache, 5 runs | 51 | 0.35–0.47 s | 6.5–6.8 MiB | 6.6–6.9 MiB |
| Resume from the cache, 9 runs | 50,302 | 0.35–0.54 s | 6.6–6.7 MiB | 6.7–6.8 MiB |
| Resume that replays 50,000 new nodes from the server | 50,302 | 2.35 s | 72.5 MiB | 110.5 MiB |

In every resume, `fastLogin` alone took 176–293 ms, one server round trip. Resume time and memory don't depend on the account's size, because the SDK loads only the root nodes and their children at resume.

The replaying resume came straight after seeding. The seeding process had exited before the SDK committed the last changes to its cache, so the next resume fetched them from the server again. Unseeding did the same. Nodes that arrive this way stay in memory. The seeding process itself peaked at 116.6 MiB.

### Walking the tree

These runs resume, then visit every Cloud Drive node with `childrenForParent`, which loads each node into the SDK's node cache. Before the walk the process holds 6.6 MiB, 1.6 MiB of it live.

| Node cache cap | Nodes cached after the walk | Footprint | Live | Walk time |
|---|---|---|---|---|
| None, the default | 50,291 | 47.1 MiB | 41.1 MiB | 0.22 s, then 0.10 s on later walks |
| 10,000 | 10,000 | 36.0 MiB | 30.0 MiB | 0.23 s |
| 1,000 | 1,000 | 33.7 MiB | 27.6 MiB | 0.24 s, then 0.25 s on later walks |

Three walks in one process end at the same memory as one, so the growth is bounded rather than a leak. Each touched node costs about 0.53 KiB that the cap doesn't free, plus about 0.28 KiB while the node sits in the cache. The part the cap doesn't free is the SDK's index. `NodeManager::mNodes` keeps a `NodeManagerNode` for every node the process has loaded, and each folder's entry keeps a map of its children (`include/mega/nodemanager.h:740`, `include/mega/node.h:140-157`). By extrapolation, not measurement, enumerating 500,000 nodes would hold about 260 MiB with the cache capped and about 390 MiB without.

### Package and CMake builds side by side

On 2026-10-22 the two builds ran alternately against the same account and cache, five resumes each per row and two walks per cap. The CMake build has MediaInfo on.

| Run | Patched package | CMake and vcpkg |
|---|---|---|
| Resume, 51 nodes: ready, footprint when ready | 0.35–0.49 s, 6.6–6.8 MiB | 0.37–0.61 s, 6.9–7.1 MiB |
| Resume, 50,302 nodes: ready, footprint when ready | 0.39–0.50 s, 6.5–6.8 MiB | 0.39–0.49 s, 6.9–7.1 MiB |
| Walk, no cap: footprint, live | 47.0 MiB, 41.2 MiB | 49.4–49.6 MiB, 43.2 MiB |
| Walk, cap 10,000: footprint, live | 35.9–36.1 MiB, 30.2 MiB | 38.5–38.6 MiB, 32.2 MiB |
| Walk, cap 1,000: footprint, live | 33.6 MiB, 27.7 MiB | 36.0–36.1 MiB, 29.7 MiB |
| Walk time, first then later walks | 0.24–0.25 s, then 0.10 s | 0.21–0.22 s, then 0.09 s |

Both builds match the figures above. `fastLogin` took 184–325 ms in either. The CMake build holds a flat 2.0 MiB more live memory after a walk, whatever the cap, so its cost per node is the same. The cause of those 2 MiB wasn't investigated. The resume that replayed the seeded nodes took 2.76 s, with 74.4 MiB when ready and 89.6 MiB at peak, and seeding peaked at 118.5 MiB.

Seeding and unseeding left the account slower to log in to. Before any seeding that day, a first login with the CMake build took 0.83 s and peaked at 8.0 MiB. After one cycle it took 1.36 s and peaked at 62.9 MiB. After two, with the account back at 51 nodes, `fetchNodes` alone took 2.3–3.9 s and logins peaked at 68–136 MiB, in both builds. Measure first logins on this account before seeding it.

### Signing out

`logout` invalidates the session and deletes the cache database. It leaves the database's `-shm` and `-wal` files, a `prefs` database and a `file-service/` directory in `basePath`.

## Open questions

- Does the CMake build work with a newer vcpkg baseline, and with curl past 8.14.1 on a TLS backend other than SecureTransport?
- Do WebSocket uploads work in the CMake build?
- For the package build only: which ICU version does macOS 26 ship, and does a binary built against ICU 78.1 headers run there?
- Does an app bundle under `~/Downloads` fail to start sandboxed, as a command-line tool does?
- Can a sandboxed process read a keychain item another process created?
