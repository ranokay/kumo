# Kumo builds the MEGA SDK with MEGA's CMake and vcpkg build

Kumo builds the MEGA SDK with the CMake and vcpkg build that MEGA documents for macOS, unpatched and for arm64 only. A script packages the result as `libmegasdk` and `libmegathirdparty` static-library xcframeworks, the layout MEGA's iOS app links, and a generated Swift package compiles Kumo's Objective-C++ layer over the SDK's C++ API on top (ADR-0019). MEGA's own Swift package builds on macOS only with a patch, ships prebuilt dependencies from 2017 to 2023, and compiles the SDK as if for iOS, with MEGA's mobile transfer limits. It also takes ICU from the Mac's `libicucore` through headers that must match the running macOS, so a macOS update could break Kumo at run time. The CMake build links ICU statically with English data only, and nothing in it depends on which macOS runs Kumo (`docs/research/mega-sdk-build.md`).

## Consequences

- Kumo pins one MEGA release tag and its commit SHA, and the build checks the SHA after cloning. It builds with exactly the dependencies that tag pins: vcpkg's baseline and MEGA's overlay ports. That includes curl 8.14.1 on SecureTransport, which curl removed in 8.15.0. MEGA's port builds curl for HTTP only, without HTTP/2. Kumo adds an overlay only when a curl CVE affects how the SDK uses curl, and then only MEGA's curl port with curl's patch for that CVE, until MEGA ships the fix.
- The SDK moves at each release gate to the newest tag, in its own PR that passes the whole SDK suite and every live scenario (ADR-0007). Between gates it moves only for a fix Kumo needs. Each bump PR reads curl's vulnerability list for the pinned curl and compares the SDK's `src/syncfilter.cpp` and its filter tests with the previous pin. vcpkg's own commit moves only when a new baseline isn't in its history or a new Xcode breaks it.
- Kumo ports the SDK's ignore-rule parser and matcher, `FilterChain`, to Swift instead of calling it (ADR-0008). The extension matches new Mac items itself and links no SDK (ADR-0002), and the logic tests run without the SDK. Calling the internal class would also need the SDK's whole `include/` tree plus the Crypto++, libsodium and ICU headers. Regexes go through `std::regex` in POSIX extended mode, the libc++ code the SDK runs, and the tests reuse the filter cases from the SDK's `Sync_test.cpp`.
- Only the app (Kumo Dev included), the test CLI and the SDK test suite link the SDK.
- The SDK keeps MEGA's `mega-ios` feature set: chat, libuv and MediaInfo on, and sync off. The CMake build compiles MEGA's CoreGraphics image processor only for iOS, so the SDK makes thumbnails and previews only through the processor Kumo hands it (`docs/research/mega-gfx-processor.md`, ADR-0017, ADR-0019). Kumo uses neither chat nor libuv, but MEGA's iOS app builds the SDK with no other combination.
- The SDK starts from MEGA's desktop transfer limits: 8 connections each way and 16 MB requests.
- One `RelWithDebInfo` build serves Debug and Release Kumo, so crash reports from either symbolicate the SDK's frames.
- Each pin builds once, into `~/Library/Caches/dev.ranokay.kumo/megasdk/<key>/`, keyed on the SDK commit, the vcpkg commit and Kumo's build script. Every worktree links to it from `vendor/megasdk` and shares the clones and vcpkg's binary cache. An Xcode or macOS update rebuilds nothing. A new pin takes 5.5 minutes, or about 40 s when MEGA's ports didn't change, and the cache holds about 0.6 GB plus 46 MB per key. The build needs CMake and Ninja, pinned in mise, and autoconf, autoconf-archive, automake, GNU libtool, nasm and pkg-config from Homebrew.
- The binary is 16.0 MB stripped, against 8.9 MB from the Swift package. MediaInfoLib 25.10 is 4.0 MB of it.

## Considered options

- **MEGA's Swift package with Kumo's patch and MEGA's prebuilt dependencies.** Rejected: four patch hunks that grow with SDK changes, libsodium from 2017 and curl from 2023, ICU headers that must match the Mac's ICU, and mobile transfer limits. MEGA's iOS app doesn't use the package either.
- **The patched package with dependencies Kumo builds itself.** Rejected: it keeps the patch and the ICU matching, and adds a dependency build Kumo would maintain alone.
- **Calling `FilterChain` from an Objective-C++ shim.** Rejected: it puts SDK code into the extension and the logic tests, and it depends on an internal class MEGA can change in any release.
- **A current curl.** Rejected for now: it needs a TLS backend other than SecureTransport, and CA handling of its own, in a combination none of MEGA's apps ships.
- **Following every MEGA release.** Rejected: MEGA tags one every two to three weeks, and each bump costs a full SDK and live run.
- **Turning chat and libuv off.** Rejected: it saves under 1 MB and builds a combination MEGA doesn't.
