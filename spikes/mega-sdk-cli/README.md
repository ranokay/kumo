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

`./run.sh thumbs ...` lists, fetches, uploads and attaches thumbnails and previews, for `docs/research/mega-thumbnails.md`. `Sources/MegaSpike/Thumbs.swift` lists its subcommands. `MEGASPIKE_DIR` picks the folder in the app group, so the two test accounts can be signed in side by side, and `MEGASPIKE_KEYCHAIN=kumo-test-mega-2` makes `login` use the second account. Put test uploads under a scratch folder and `thumbs rm` it afterwards. Don't download sample files with the Swift package build: its graphics processor attaches images to files that lack them, such as `IMG_0005.heic`.

```sh
MEGA_SDK=cmake MEGASPIKE_DIR=a1 ./run.sh login
MEGA_SDK=cmake MEGASPIKE_DIR=a1 ./run.sh thumbs list
MEGA_SDK=cmake MEGASPIKE_DIR=a1 ./run.sh thumbs fetch --preview --rounds 2 --count
MEGA_SDK=cmake MEGASPIKE_DIR=a2 MEGASPIKE_KEYCHAIN=kumo-test-mega-2 ./run.sh login
```

Clean up afterwards:

```sh
./run.sh logout     # invalidates the session; the SDK deletes most of its cache
rm -rf out-cli out-cli-cmake vendor .build .build-cmake ~/Library/Group\ Containers/2W2K6387KJ.group.dev.ranokay.kumo.megaspike
```
