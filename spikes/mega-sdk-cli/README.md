# MEGA SDK command-line spike

A sandboxed command-line tool on MEGA SDK v10.21.0 that logs in to the test account, resumes with `fastLogin`, lists the Cloud Drive root and measures memory. It answers whether the SDK builds for macOS arm64, through its Swift package or its CMake and vcpkg build, and runs sandboxed. The results are in `docs/research/mega-sdk-build.md`.

```sh
./fetch-sdk.sh                 # vendor/sdk: the SDK, sdk-package.patch, ICU 78.1 headers (gitignored)
./build.sh                     # release build, signed sandboxed with the Personal Team; writes out-cli/
./run.sh login                 # reads kumo-test-mega from the keychain, saves the session
./run.sh resume                # fastLogin, fetchNodes, list the root
./run.sh resume --walk --lru 1000   # also visit every node, with the node cache capped
```

To link the SDK's CMake and vcpkg build instead, which needs CMake, autoconf, autoconf-archive, automake, nasm and libtool:

```sh
./build-cmake.sh               # vendor/sdk-cmake, vendor/vcpkg, then the xcframeworks in vendor/megasdk-cmake
MEGA_SDK=cmake ./build.sh      # writes out-cli-cmake/
MEGA_SDK=cmake ./run.sh resume --walk
```

`run.sh` wraps each run in `/usr/bin/time -l`. Each line of output gives the time since launch, the physical footprint and live malloc bytes. It runs a copy of the binary from a temporary directory, because macOS won't start a sandboxed tool stored under `~/Downloads`.

`./run.sh seed 250 200` adds 50,250 nodes to the test account under `/Kumo spike nodes` as server-side copies, and `./run.sh unseed` deletes them. Run `unseed` when done, because other tickets rely on the test account's sample tree.

## Streaming

These commands measure `startStreaming` and the SDK's local HTTP server. The results are in `docs/research/mega-streaming.md`. Every streamed byte counts against the account's Download limit, so keep the ranges small.

```sh
MEGA_SDK=cmake ./run.sh tree      # Cloud Drive and Shared with me, with base64 handles and version counts
MEGA_SDK=cmake ./run.sh quota     # transfer used and maximum; a free account reports 0 of 0
MEGA_SDK=cmake ./run.sh stream /Videos/large-test-pattern.mp4 0:64K 300M:64K 100M:1M   # one after another
MEGA_SDK=cmake ./run.sh stream /Videos/large-test-pattern.mp4 0:64K -1M:1M 300M:1M --parallel
MEGA_SDK=cmake ./run.sh stream /Videos/large-test-pattern.mp4 30M:24M --max-speed 2M     # setMaxDownloadSpeed
MEGA_SDK=cmake ./run.sh stream /Videos/large-test-pattern.mp4 250M:32M --cancel-at 2M    # onTransferData returns false
MEGA_SDK=cmake ./run.sh stream 86pgjDoa 0:16 --version 1     # a handle from tree; an older version
MEGASPIKE_LOG=debug MEGA_SDK=cmake ./run.sh stream ...        # with the SDK's direct read logs
```

A range is `<offset>:<length>` with optional `K`, `M` or `G`, and a negative offset counts from the end of the file. For each range `stream` prints the time from `startStreaming` to the first and last `onTransferData`, the buffers it got, whether they arrived in order, a SHA-256 prefix of the bytes and the peak footprint. `--min-rate` calls `setStreamingMinimumRate`. Debug and max logs print temporary download URLs, and max logs print session fields, so don't keep them.

`serve` starts the SDK's HTTP server on a free port, prints the file's local URL and keeps the server up for the given seconds, so curl can send range requests:

```sh
MEGA_SDK=cmake ./run.sh serve /Videos/large-test-pattern.mp4 60 > serve.log &
until grep -q '^url ' serve.log; do sleep 1; done
curl -s -o /dev/null -r 104857600-105906175 -w '%{http_code} %{time_total} s\n' "$(sed -n 's/^url //p' serve.log)"
```

The server reads through the SDK's file service, which caches content under `cache/file-service/` in the app-group container. `serve` needs `com.apple.security.network.server`, which `build.sh` adds. The Swift target defines `HAVE_LIBUV` for its import of `MEGASdk.h`, which declares the HTTP server methods only under that macro.

Two agents can share the app-group container, so take a lock around each run: `until mkdir /tmp/kumo-megaspike.lock 2>/dev/null; do sleep 5; done`, then `rmdir /tmp/kumo-megaspike.lock`. In a worktree, a `vendor` symlink to the main checkout's `vendor/` reuses its SDK builds.

Clean up afterwards:

```sh
./run.sh logout     # invalidates the session; the SDK deletes most of its cache
rm -rf out-cli out-cli-cmake vendor .build .build-cmake ~/Library/Group\ Containers/2W2K6387KJ.group.dev.ranokay.kumo.megaspike
```
