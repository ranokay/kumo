# MEGA SDK facts

Checked on 2026-10-15 against `github.com/meganz/sdk` master.

- **License.** BSD 2-Clause (`LICENSE`, "Copyright (c) 2013, Mega Limited").
- **Swift Package.** The repository root has `Package.swift` (swift-tools 5.9) with products `MEGASdkCpp` and `MEGASdk`, supporting iOS 15 and macOS 10.15. `MEGASdkCpp` depends on `libcryptopp`, `libmediainfo`, `libuv`, `libcurl`, `libsodium` and `libzen`, which it downloads as prebuilt static xcframeworks. At v10.21.0 the package needs a patch to build on macOS, and those dependencies date from 2017 to 2023. MEGA's CMake and vcpkg build needs no patch and has dependencies from 2023 to 2025 (`mega-sdk-build.md`).
- **Objective-C bindings.** `bindings/ios/` wraps `MegaApi` as `MEGASdk` (`MEGANode`, `MEGATransfer`, `MEGARequest`, and so on).
- **No app key needed.** `src/megaapi.cpp` declares `MegaApi::MegaApi(const char* /*appKey*/, ...)`, so the argument is ignored. MEGA's Swift examples pass `appKey: ""`.
- **Session reuse.** `fastLogin(session)` logs in from a saved session string.
- **Ranged reads.** `startStreaming(node, startPos, size, listener)` downloads and decrypts a byte range, which can back `NSFileProviderPartialContentFetching`.
- **Server-side thumbnails.** `getThumbnail` and `getPreview` fetch images MEGA already stores, which can back `NSFileProviderThumbnailing` without downloading the file.
- **Change feed.** `MegaGlobalListener::onNodesUpdate` reports node changes, and `catchup` waits until the client has processed all pending server actions.
- **File service.** `src/file_service/` and `MegaApi::fileServiceReclaim` / `fileServiceGetStorageInfo` manage a local cache of file content. Package.swift builds the FUSE layer from `src/fuse/unsupported` on Apple platforms, so the public read path for this cache is unclear.

## Open questions

- Does a new file version get a new node handle? If so, a raw handle is not a stable `NSFileProviderItemIdentifier`.
