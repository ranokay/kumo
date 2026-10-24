# MEGA SDK command-line spike

A sandboxed command-line tool on MEGA SDK v10.21.0 that logs in to the test account, resumes with `fastLogin`, lists the Cloud Drive root and measures memory. It answers whether the SDK builds for macOS arm64, through its Swift package or its CMake and vcpkg build, and runs sandboxed. The results are in `docs/research/mega-sdk-build.md`.

`gfx` subcommands (`Sources/MegaApiShim/KumoGfx.mm`) measure the graphics processor the SDK calls for thumbnails and previews. They build their own `MegaApi` with a processor, through the C++ API, because the Objective-C wrapper can't pass one. The results are in `docs/research/mega-gfx-processor.md`.

```sh
MEGA_SDK=cmake ./run.sh gfx render <file>                       # createThumbnail and createPreview, no login
MEGA_SDK=cmake ./run.sh gfx shares                              # Shared with me folders and their Access levels
MEGA_SDK=cmake ./run.sh gfx upload <file> cloud:scratch <name> [--no-gfx] [--disable-gfx]
MEGA_SDK=cmake ./run.sh gfx upload <file> share:<folder> <name> # parent is also a Cloud Drive path
MEGA_SDK=cmake ./run.sh gfx download <cloudPath> <localDir> [--no-gfx] [--disable-gfx] [--skip-prefix=<dir>]
MEGA_SDK=cmake ./run.sh gfx fallback <file> cloud:scratch <name> # upload without images, then setThumbnail and setPreview
MEGA_SDK=cmake ./run.sh gfx attach <cloudPath> <thumbnail> <preview>   # setThumbnail and setPreview, no processor
MEGA_SDK=cmake ./run.sh gfx list <parent>                       # children with their images and versions
MEGA_SDK=cmake ./run.sh gfx cleanup                             # removes every node the bench uploaded, and the scratch folder
# A read/write Shared folder member can't remove its own uploads. The folder's owner removes them,
# with the owner's email and password on stdin. It logs in with a cache of its own and logs out.
{ security find-generic-password -s kumo-test-mega-2 | sed -n 's/.*"acct"<blob>="\(.*\)"/\1/p'; security find-generic-password -s kumo-test-mega-2 -w; } \
  | MEGA_SDK=cmake ./run.sh gfx owner-remove <handle>...
```

`--decoder=always|ifabsent|quicklook` selects how RAW files decode (`quicklook` by default). The sandboxed tool can't read or write `/tmp`, so the samples and the outputs live in `~/Library/Group Containers/2W2K6387KJ.group.dev.ranokay.kumo.megaspike/megaspike/`. `gfx-samples.sh` makes the synthetic samples there. `make-pdf.swift` writes the multi-page PDF.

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

Clean up afterwards:

```sh
./run.sh logout     # invalidates the session; the SDK deletes most of its cache
rm -rf out-cli out-cli-cmake vendor .build .build-cmake ~/Library/Group\ Containers/2W2K6387KJ.group.dev.ranokay.kumo.megaspike
```
