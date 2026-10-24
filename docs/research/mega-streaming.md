# Streaming a byte range with the MEGA SDK

Tested on 2026-10-23 on macOS 27.2 (26B5091g), Apple M3 Pro, against MEGA SDK v10.21.0 (`d1c0cb76`) from its CMake and vcpkg build (`mega-sdk-build.md`). The measurements come from the `stream` and `serve` commands of `spikes/mega-sdk-cli/` on the branch `research/mega-streaming` (they aren't on `main`), on the free test account and its 602,422,957-byte `/Videos/large-test-pattern.mp4`, which MEGA stores as CloudRAID. Paths and line numbers refer to that commit of `meganz/sdk`. MEGA's apps were read at `meganz/iOS` `ebd1cc8c` and `meganz/MEGAsync` `22e72f5a`. Times run from the `startStreaming` call to the first and last `onTransferData`, in a process already signed in with its nodes current. Statements marked "Inference" are drawn from the code, not observed.

## Short answer

- `startStreaming` asks the API once per file for download URLs, then fetches the range over HTTPS from MEGA's storage servers, decrypts it and hands it to the listener in file order. It writes nothing to disk and keeps no content, so reading a range again downloads it again.
- A CloudRAID file comes from five storage servers at once, one connection per data part, and the parity part goes unused. The range is widened to whole 80-byte lines, at most 79 bytes at each end. A file with one URL takes one connection and fetches exactly the range. Up to 16 reads run at once per client.
- The SDK holds a read's bytes until about a second's worth has arrived, then delivers them as one buffer. In the morning reads up to 1 MiB arrived in one buffer, and larger ones in buffers of 0.1 to 4.5 MiB.
- In the morning the first read of the video took 415–584 ms for 64 KiB, because it waits for the URLs. Later reads of the same file reuse them for 5 minutes and took 107–110 ms for 64 KiB and 327–426 ms for 1 MiB. Four ranges at once, as a player opening a file asks, all finished within 0.73–0.80 s. In the afternoon most reads took 2 to 9 times as long, with the Mac's link unchanged.
- One large stream ran at 3.6–3.8 MiB/s in the morning and 2.7 MiB/s in the afternoon, and two at once at 5.3 MiB/s in all, on an 810–869 Mbit/s link. The first buffer of a large range arrived after 1.1–1.4 s.
- Memory grows with the range. The process peaked at 13 MiB for a 1 MiB read, 53 MiB for 16 MiB and 138–165 MiB for 64 MiB, and still held 112–133 MiB after the 64 MiB read ended.
- A stream ends early when `onTransferData` returns false or on `cancelTransfer`. The SDK drops the read and every byte not yet delivered. A stream can't be paused, `pauseTransfers` doesn't touch streams, and nothing about a stream survives a restart.
- Streamed bytes come from the storage servers that enforce the Download limit, which refuse a stream as they refuse a download, and the SDK's own estimate of the limit counts them. Once MEGA refuses, `EVENT_STREAM_OVERQUOTA` reports the seconds until the reset, at most every 2 s. A `startStreaming` read then reports `API_EOVERQUOTA` as a temporary error and waits for the reset. Only the file service drops the read, as the header says. None of this was observed.
- `setMaxDownloadSpeed` throttles streams, but only once a few seconds of data have been delivered. An 8 MiB stream capped at 1 MiB/s ran at 4.2 MiB/s, and a 24 MiB stream capped at 2 MiB/s at 1.5 MiB/s.
- Streams read files in Shared folders at all three Access levels, and older Versions through their own handles. A range that runs past the end of the file fails at once with `API_EARGS`.
- The file service caches content on disk under `basePath/file-service/` and reclaims files unread for 3 days. Kumo's build compiles it, but only the SDK's local HTTP server reads through it. Through that server a cached range came back in 2 ms and an uncached 1 MiB in 0.9–1.4 s, and 7 MiB of reads left 30.6 MiB on disk.
- MEGAsync and the iOS app stream media through that HTTP server (`httpServerStart`, `httpServerGetLocalLink`) and a media player. GitHub code search finds no call to `startStreaming` in either.

## What `startStreaming` does

### The call

- `MegaApi::startStreaming(node, startPos, size, listener)` (`include/megaapi.h:18286-18306`) queues a `MegaTransferPrivate` marked as streaming, ending at `startPos + size - 1` (`src/megaapi_impl.cpp:10913-10932`). The transfer thread looks the node up by handle in the client's tree and calls `MegaClient::pread` (`src/megaapi_impl.cpp:21102-21107`, `21291-21326`). It never calls `startxfer`, which file downloads go through (`src/megaapi_impl.cpp:21276`). A stream therefore has no `Transfer`, takes none of the 8 download connections and never enters the transfer cache.
- A range that starts or ends past the file's last byte fails at once with `API_EARGS` (`src/megaapi_impl.cpp:21305-21316`). In the spike, 100 bytes from a 57-byte file and 128 KiB from 64 KiB before the video's end both failed this way.
- The listener gets `onTransferStart`, then `onTransferUpdate` and `onTransferData` for each buffer, then `onTransferFinish`. `onTransferData` returning false cancels the stream (`include/megaapi.h:9860-9879`, `src/megaapi_impl.cpp:14745-14769`).
- The Objective-C wrapper calls `onTransferData` on the SDK's thread and waits for it, copying each buffer into an `NSData`. When the delegate doesn't implement the method, the wrapper returns false, which cancels the stream after its first buffer (`bindings/ios/Private/DelegateMEGATransferListener.mm:113-119`). The wrapper dispatches the other callbacks to the main queue. It doesn't wrap `setMaxDownloadSpeed` or `setStreamingMinimumRate`, so the spike reaches them through its Objective-C++ shim. Inference: a slow `onTransferData` stalls everything else that `MegaApi` instance does, because the call runs on its only client thread.

### URLs and connections

- `pread` queues a `DirectRead` on the file's `DirectReadNode`, one per file handle, so reads of the same file share it (`src/megaclient.cpp:18121-18201`). A new node sends the API command `g` with `v:2` and `ssl:2` (`src/commands.cpp:589-616`). The answer holds one URL, or six for a CloudRAID file (`src/commands.cpp:647-681`). The debug log shows the reads going over HTTPS to `*.userstorage.mega.co.nz`.
- The node keeps its URLs after its reads finish, until 5 minutes pass without data (`TEMPURL_TIMEOUT_DS`, `include/mega/transfer.h:523`, scheduled at `src/transfer.cpp:2629`). A read in that window starts at once (`src/transfer.cpp:2898-2932`). In the spike, four reads in a row and four reads at once each sent one `g`.
- `execdirectreads` gives each queued read its own `DirectReadSlot`, up to `MAXDRSLOTS`, 16 per client (`include/mega/megaclient.h:2217`, `src/megaclient.cpp:18250-18296`). A slot holds one HTTP request for a file with one URL. For a CloudRAID file it holds six and uses five (`src/transfer.cpp:2976-3031`). The spare is the parity part unless the SDK has marked a server faulty (`src/raid.cpp:220`). The debug log showed five requests to five storage hosts for every read of the video, at five different IP addresses.

### Sizes and alignment

- CloudRAID stripes a file in 16-byte sectors across 5 data parts plus a parity part, so one line covers 80 bytes (`include/mega/raid.h:34-48`). A read starts at its offset rounded down to a line, ends at its end rounded up to one, and discards the extra bytes (`src/raid.cpp:196-212`). A 64 KiB read made five requests of 13,120 bytes, 65,600 in all. A 1 MiB read made five of 209,728.
- Each request asks for up to `raidLinesPerChunk × 16 × 5` bytes of one part (`src/raid.cpp:409`). `raidLinesPerChunk` is the larger of 16 MiB and a fifth of the file size, divided by 288 and clamped to between 64Ki and 256Ki lines (`src/raid.cpp:214-218`, `src/transfer.cpp:2831-2837`). For the video it is 256Ki, so one request covers up to 20 MiB of a part, or 100 MiB of the file. A 64 MiB read made one request of 13.4 MB per part. A connection 8 chunks (32 MiB of its part) ahead of the combined position stops requesting until the others catch up (`src/raid.cpp:396-405`, `include/mega/raid.h:172-174`).
- A file with one URL fetches exactly the range, in requests of up to `MAX_DELIVERY_CHUNK`: 33 MiB, or 16 MiB when built with `USE_IOS` as the SDK's Swift package is (`src/transfer.cpp:2723-2729`, `include/mega/transfer.h:534-538`). A 64 KiB read of `short-clip.mov` requested 65,536 bytes.

### Delivery

- While a request is in flight, the slot passes its bytes on only once it holds about a second's worth at that connection's rate, in multiples of 16 KiB. A finished request passes on whatever is left (`src/transfer.cpp:2512-2560`). For a CloudRAID file the SDK then combines the five parts line by line and delivers the result (`src/transfer.cpp:1838-1881`). So a read smaller than about a second's worth arrives as one buffer, and a large read's first buffer comes about a second after its first bytes.
- Each read delivers its bytes in file order, tracked by one position (`src/transfer.cpp:1838-1881`). The spike checked every buffer's offset and found none out of order.
- `DirectReadBufferManager::finalize` decrypts with AES-CTR and passes the bytes straight on, without checking a MAC (`src/raid.cpp:1059-1105`). A download's buffers carry chunk MACs into the transfer (`src/raid.cpp:1040-1046`).
- No content reaches the disk. In memory, each request reserves 1.5 times `MAX_DELIVERY_CHUNK` divided by the number of parts, 9.9 MiB per CloudRAID connection (`src/transfer.cpp:2753`, `3023-3027`). With three 1 MiB reads in flight, malloc reported 152.6 MiB in use while the footprint was 11.1 MiB, because those pages were never touched.
- After 10 s, the slot compares the read's mean speed with 15 KiB/s, or the rate set with `setStreamingMinimumRate` (0 turns the check off). It swaps a slow CloudRAID connection for the spare part, and otherwise restarts the read with `API_EAGAIN` (`include/mega/transfer.h:499-506`, `src/transfer.cpp:1920-1940`, `2353-2452`). The spike never triggered it.

## Measurements

The Mac's link measured 810 Mbit/s down with a 47 ms base round trip in the morning, and 869 Mbit/s with 32 ms in the afternoon (`networkQuality -s -c`). Peak memory is the process's peak physical footprint from `/usr/bin/time -l`. A resumed process with nothing streamed holds about 7 MiB.

### Single reads, morning (08:22–08:31 UTC)

Four processes each read four ranges of the video, one after another. One of them ran with debug logs.

| Read | First buffer | Buffers |
|---|---|---|
| 64 KiB at 0, the file's first read | 415–584 ms | 1 |
| 64 KiB at 300 MiB | 107–110 ms | 1 |
| 1 MiB at 100 MiB | 381–426 ms | 1 |
| 1 MiB at 400 MiB | 327–378 ms | 1 |

Each process peaked at 12.9–13.8 MiB. Files with one URL, read with debug logs on, did a little better on later reads. The first 64 KiB of `short-clip.mov` (3.4 MiB) took 551 ms, and the next two 1 MiB reads 238 and 87 ms. The first 64 KiB of `mandelbrot.png` (1.0 MB) took 557 ms, and a 512 KiB read 201 ms.

### Several ranges at once, morning

| Reads started together | Result |
|---|---|
| 64 KiB at 0, 1 MiB at the end, 1 MiB at 300 MiB and at 450 MiB (3 runs) | 64 KiB in 416–456 ms, the 1 MiB reads in 664–800 ms, all 3.1 MiB within 733–800 ms (3.8–4.2 MiB/s) |
| 8 × 1 MiB across the file (1 run) | six in 968–1,109 ms, two in 2,448 and 2,667 ms; 8 MiB at 3.0 MiB/s in all |

The four reads shared one `g` command. Peak memory was 18.5–18.8 MiB for four reads and 30.7 MiB for eight.

### Large reads, morning

| Read | First buffer | Last buffer | Buffers | Rate overall | Peak memory |
|---|---|---|---|---|---|
| 4 MiB | 1,155 ms | 1,387 ms | 2 | 2.9 MiB/s | 23.6 MiB |
| 16 MiB | 1,236 ms | 4,420 ms | 5 | 3.6 MiB/s | 52.7 MiB |
| 64 MiB | 1,430 ms | 16,708 ms | 19, of 0.4–4.3 MiB | 3.8 MiB/s | 164.8 MiB |
| 64 MiB, debug logs | 1,219 ms | 17,440 ms | 21, of 1.2–4.1 MiB | 3.7 MiB/s | 138.2 MiB |
| 2 × 16 MiB at once | 1,137 ms | 5,993 ms | 6 and 7 | 5.3 MiB/s in all | 85.2 MiB |

After each 64 MiB read the footprint stayed at 112–133 MiB with only 2.5–2.7 MiB live, so the memory wasn't leaked but wasn't returned either. Why a stream holds about twice its range wasn't traced.

### Afternoon (13:13–13:21 UTC)

Three processes repeated the single reads, adding 1 MiB at 140 MiB.

| Read | First buffer |
|---|---|
| 64 KiB at 0, the file's first read | 537–1,138 ms |
| 64 KiB at 300 MiB | 958–1,018 ms |
| 1 MiB reads | 890–1,202 ms, some in 2 buffers |
| 16 MiB | 1,126 ms, then 2.7 MiB/s overall |

Reading the same 1 MiB twice in one process gave first buffers at 1,030 and 968 ms, so the second read was fetched again. The debug log showed nothing new: five requests to five hosts, each answering 200. What slowed MEGA's servers wasn't found.

### Speed limits

| Cap with `setMaxDownloadSpeed` | Read | Result |
|---|---|---|
| 1 MiB/s | 8 MiB | 1.9 s, 4.2 MiB/s |
| 2 MiB/s | 24 MiB | 16.5 s, 1.5 MiB/s |
| 8 KiB/s | 160 KiB | 5.6 s, about 28 KiB/s |

## Cancelling, pausing and restarting

- When `onTransferData` returns false, the stream finishes with `API_EINCOMPLETE` and state cancelled (`src/megaapi_impl.cpp:14745-14769`). In the spike, a 32 MiB read told to stop at 2 MiB delivered 4.8 MiB, because its fifth buffer was 4.3 MiB. It finished with `API_EINCOMPLETE`, state 7 (cancelled), and the SDK deleted the read and its requests in the same pass. Bytes fetched but not delivered are lost.
- `cancelTransfer` on a stream calls `preadabort` with its node, offset and length (`src/megaapi_impl.cpp:25277-25291`). That aborts every read of the node with the same offset and length (`src/megaclient.cpp:18230-18238`), and each finishes with `API_EINCOMPLETE` (`include/mega/transfer.h:1376`, `src/megaapi_impl.cpp:14701-14743`). Inference: two streams of the same range of one file cancel together.
- `pauseTransfer` on a stream fails with `API_ENOENT`, because the stream has no `Transfer` (`src/megaapi_impl.cpp:25009-25031`, `src/transfer.cpp:3345-3350`). `pauseTransfers` sets a flag that `execdirectreads` never reads, so streams keep running while transfers are paused (`src/megaclient.cpp:19842-19880`, `18250-18296`). Not tested.
- Nothing about a stream is stored, since only `startxfer` transfers reach the transfer cache. After a restart the range has to be requested again from its start.
- A failed request is retried while the count stays within the transfer's `maxRetries`, 7 by default, after waits that double from 0.2 s (`src/megaapi_impl.cpp:7322`, `14701-14743`). The count belongs to the file's `DirectReadNode` and only grows while the node lives (`src/transfer.cpp:1573`, `1623-1739`). Inference: a file read for a long time can run out of retries after a handful of failures spread over its reads.

## The Download limit and the download speed

- Streams fetch from the storage servers downloads use. The SDK treats an HTTP 509 from them as the Download limit (`src/transfer.cpp:2803-2809`). The `g` command can also answer `EOVERQUOTA` with the seconds left, and the SDK waits an hour when MEGA gives none (`src/commands.cpp:700-713`, `src/megaclient.cpp:140`). The SDK's own estimate of the Account's standing charges every file being streamed at its full size (`src/transfer_quota_checker.cpp:112-144`). The test account is free, so `getAccountDetails` reported 0 of 0 bytes, and the charge couldn't be measured.
- `EVENT_STREAM_OVERQUOTA` fires when a read is queued while the SDK already knows the limit is reached, and when MEGA refuses a stream. Its number is the seconds until the reset (`src/megaclient.cpp:18167-18176`, `18192-18199`, `src/transfer.cpp:1638-1662`, `src/megaapi_impl.cpp:16500-16505`). Two events are at least 2 s apart (`src/megaclient.cpp:1702-1716`).
- What happens to the read depends on who asked for it. For `startStreaming`, `MegaApiImpl::pread_failure` asks for a retry while retries remain. The listener gets `onTransferTemporaryError` with `API_EOVERQUOTA` and the seconds left, and the read is scheduled for the reset (`src/megaclient.cpp:18087-18115`, `src/transfer.cpp:1638-1739`, `src/megaapi_impl.cpp:14701-14743`). The header's "The blocked read is dropped rather than retried" (`include/megaapi.h:6873-6884`) describes the file service, which aborts the read (`src/file_service/file_context.cpp:2915-2925`). The test account never reached its limit, so neither path was observed.
- `EVENT_TRANSFER_QUOTA_STATE` fires once per file as its first read starts, debounced to one query a second. It carries a traffic light, which on a free Account is MEGA's prediction for everything being downloaded and streamed (`include/megaapi.h:6886-6897`, `src/megaclient.cpp:18178-18187`, `src/transfer_quota_checker.cpp:249-303`). The spike saw 0 (green).
- `setMaxDownloadSpeed` pauses every non-API download request, streams included, once the measured download speed plus the bytes received in the current pass, spread over 5 s, passes the cap (`src/posix/net.cpp:1857-1883`, `include/mega/http.h:183`). A stream adds to the measured speed only when it delivers a buffer (`src/transfer.cpp:1848`), which happens about once a second. The cap therefore misses a stream's first seconds and then holds or undershoots, as the speed limits table shows.

## Shared folders and Versions

- `startStreaming` finds the node by handle in the client's tree, which includes Shared folders, and decrypts with that node's key (`src/megaapi_impl.cpp:21102-21107`, `src/megaclient.cpp:17983-17992`). In the spike, `budget.csv` (76 bytes) streamed from the read-only, read/write and full-access Shared folders in 349–503 ms, all with the same SHA-256. 64 KiB of a JPEG in the read-only folder took 579 ms, and the next 64 KiB 78 ms.
- Each Version is a node with its own handle, listed by `versionsForNode`. Versions 1 and 2 of `versioned.txt` streamed in 382 and 319 ms, with content different from the current version.
- Public links and foreign nodes take a branch that passes their auth tokens (`src/megaapi_impl.cpp:21331-21366`). The Objective-C header says public nodes aren't supported yet (`bindings/ios/include/MEGASdk.h:6950`). Not tested.

## The file service

- It keeps one sparse cache file per MEGA file under `file-service/` in `basePath` (`src/file_service/file_storage.cpp:46`). In the spike's container each cached file sat beside a `metadata` database with SQLite's `-wal` and `-shm` files. Every `MegaClient` constructs one (`include/mega/megaclient.h:3922`, `src/megaclient.cpp:2032`), and the CMake build always compiles it (`cmake/modules/sdklib_target.cmake:452`).
- By default it reclaims files nobody has read for 3 days, 4 at a time, first 30 minutes after login and then every 2 hours, with no size threshold (`include/mega/file_service/file_service_options.h:15-35`). The public API offers only those reclaim options, `fileServiceReclaim` and `fileServiceGetStorageInfo` (`include/megaapi.h:26275-26338`).
- It downloads through the same `pread` as `startStreaming` (`src/common/client_adapter.cpp:1934-1946`). A new download starts at the read and runs toward the end of the file (`src/file_service/file_context.cpp:952`). It is at least 64 KiB, and a backward jump is aligned to 1 MiB (`include/mega/file_service/file_service_options.h:79-97`).
- Only the local HTTP server reads through it (`src/megaapi_impl.cpp:39235-39395`), along with the FUSE layer, which Apple builds take from `src/fuse/unsupported/`. `build-cmake.sh` packages the SDK with no header but `megaapi.h`, so Kumo can reach the cache only through the HTTP server.
- The HTTP server is in Kumo's build, which has libuv. `MEGASdk.h` declares its methods only under `HAVE_LIBUV` (`bindings/ios/include/MEGASdk.h:8773-9115`), so Swift sees them only with `-Xcc -DHAVE_LIBUV`. A sandboxed process also needs `com.apple.security.network.server` to listen. With both, the spike served the video on 127.0.0.1 and curl sent range requests.

| Range through the HTTP server | Total |
|---|---|
| 64 KiB, cached | 0.6–1.3 ms |
| 1 MiB, cached, by this process or the one before | 1.6–1.8 ms |
| 4 MiB, cached | 2.9 ms |
| 64 KiB, not cached | 834 ms |
| 1 MiB, not cached | 877 and 1,387 ms |
| 4 MiB, not cached | 3,743 ms |

Every answer was a 206. After about 7.2 MiB of distinct ranges, the video's cache file was 574.5 MiB long with 30.6 MiB on disk, and `fileServiceGetStorageInfo` reported 30.6 MiB allocated. Inference: each download ran past its range toward the end of the file until it was stopped.

## How MEGA's apps stream

- MEGAsync's Stream from MEGA dialog sets an 8 MB server buffer, starts the HTTP server on 127.0.0.1 at the first free port from 4443 to 4448, and opens `httpServerGetLocalLink`'s URL in the default app or one the user picks (`src/MEGASync/gui/StreamingFromMegaDialog.cpp:22`, `39-45`, `313`, `326-337`).
- The iOS app starts the server on all interfaces at port 4443 and plays `httpServerGetLocalLink`'s URL with AVPlayer (`Modules/Domain/MEGADomain/Sources/MEGADomain/UseCase/VideoPlayer/StreamingUseCase.swift:42-48`). For high-bitrate media it caps the server at 3 times the media's bitrate times the playback rate (`StreamingUseCase.swift:55-73`, `iMEGA/Utils/Shared Views/Shared Controls/MEGAAVViewController+Additions.swift:106-156`). The SDK says that cap exists because cached data reaches the player at memory speed (`include/megaapi.h:23136-23150`).
- GitHub code search for `startStreaming` in `meganz/iOS` and `meganz/MEGAsync` finds only the apps' own methods of that name and the SDK's bindings.

## For partial content fetching

Inference, from the findings above:

- Kumo has to clamp each range to the file's size, because `fetchPartialContents` may ask for an aligned range past the end and the SDK refuses it.
- Ranges of about 1 MiB arrive in one buffer in about 0.3–1.2 s and cost little memory. Ranges of tens of MiB cost about twice their size in memory and deliver their first bytes after about a second.
- Kumo has to write streamed bytes to disk itself, since the SDK keeps none. A second request for the same range downloads it again and counts against the Download limit again.
- Streams bypass the SDK's 8 download connections and its pause, and `setMaxDownloadSpeed` caps them only loosely.

## Data used

About 300 MiB of the test account's Download limit, 31 MiB of it fetched by the file service for the HTTP server's ranges. The sample tree wasn't changed.

## Open questions

- Do streamed bytes count against a free Account's Download limit byte for byte, and does a `startStreaming` read wait out the limit and continue, as the code says? That needs an Account at its limit.
- Why were the afternoon reads 2 to 9 times slower: load on MEGA's servers, the time of day, or MEGA slowing an IP that had streamed about 280 MiB?
- Where does a large stream's memory go, and why isn't it returned? A 64 MiB read left 112–133 MiB of footprint with 2.5 MiB live.
- Does a Pro Account stream faster than about 4 MiB/s per stream?
- Does curl reuse connections between reads? Later 64 KiB reads of a file taking 108 ms suggests so.
- Does the file service's download stop when the HTTP request ends, or when the file is released 3 seconds later (`mFileContextReleaseDelay`)?
- Does `pauseTransfers` leave a running stream untouched, as the code says?
- Do public links and files outside the Account stream through `startStreaming` on macOS?
