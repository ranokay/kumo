# MEGA SDK graphics processor on macOS

Checked on 2026-10-24 against MEGA SDK v10.21.0 (`d1c0cb7`), built with the CMake and vcpkg build of ADR-0009 without a patch (`vendor/sdk-cmake` is clean at that commit). The machine ran macOS 27.2 on an Apple M3 Pro. The measurements come from the `gfx` commands of `spikes/mega-sdk-cli/` on the branch `research/mega-gfx-processor`, which isn't on `main`. Statements marked "Inference" are drawn from code, not observed. Upload times vary by a factor of two or three between runs on this link, so each upload figure is the median of three runs and shows only large differences.

## Short answer

- The Objective-C bindings can't hand the SDK a processor. Their `MEGASdk` initializers all construct `MegaApi` without one. Kumo must construct `MegaApi` in Objective-C++, with the public constructor that takes a `MegaGfxProvider`. That needs no change to the SDK, so ADR-0009 holds. The spike built such a `MegaApi` against the unpatched build. The upload, download and fallback tests ran through it. The processor-free attach and the owner removal used the same C++ API without a processor.
- MEGA's `GfxProcCG.mm` can't serve as the processor. Compiled on macOS, it fails unless `USE_IOS` is set, and `USE_IOS` is for iOS builds and switches on mobile transfer limits. It also implements the SDK's internal interface, not `MegaGfxProcessor`. Kumo writes its own processor on ImageIO and QuickLook.
- The processor reads each file once and writes two images, a 200 px square thumbnail and a preview that fits in 1000 px. Both are JPEG, except a transparent thumbnail, which is PNG. Its own work took 0.1 to 0.2 s per file on the SDK's thread. Its peak memory was 12 to 33 MiB over a 3.9 MiB baseline.
- ImageIO decoding a full RAW file peaked at 860 to 867 MiB. QuickLook rendered the same CR3 in 13 MiB, so Kumo renders RAW through QuickLook.
- With the processor, the upload's bytes start after 0.6 to 1.8 s, as they do without it. The node waits for both images, but the upload's finish time didn't separate from the network's spread.
- An upload of content MEGA already holds becomes a server-side copy. The copy keeps the existing node's attributes, and the processor never runs. A normal upload can't force a render, so the processor only covers content that's new to MEGA.
- A new file or a new Version in the Account's own Drive, or in a Shared folder at full access, gets both images. A read-only folder refuses the upload. A same-name upload in a read/write folder makes a second node, not a Version.
- Downloads of the Account's own files get the images the processor can make. `disableGfxFeatures(true)` stops that and also stops upload images. Refusing download paths in the processor stops only the download fill-in. Left on, the fill-in attached the thumbnail 0.5 to 0.8 s and the preview 0.8 to 1.3 s after the download ended.
- Without a processor, `setThumbnail` and `setPreview` attach an image file the caller made, at 0.31 s and 0.53 s here. `putThumbnail` and `putPreview`, used with `MEGABackgroundMediaUpload`, take the same kind of file, and no path in the bindings renders one without a processor.
- Two statements in ADR-0017 don't match what the SDK does. One statement in `mega-thumbnails.md` is wrong for thumbnails. Two more need a decision. The last section lists them.

## How the SDK calls a processor

- The public header says the processor is called from an internal worker thread (`include/megaapi.h:155`). In the code, `GfxProc::loop` runs on one thread and takes one job at a time (`src/gfx.cpp:93`). The thread starts when `MegaApi` initializes (`src/megaapi_impl.cpp:7368`). Every upload that carries images and every download fill-in queues its jobs there, so renders for different files wait for each other. Inference: uploads with images can't render in parallel. The spike didn't run concurrent uploads. Kumo measured two Accounts rendering at once on 2026-11-04: each `MegaApi` has its own thread and their render windows overlap.
- `createThumbnail` and `createPreview` run the processor on the caller's thread, under the SDK's mutex (`src/megaapi_impl.cpp:11475` and `11489`). `generateImages` and `generateOneImage` hold the same processor mutex (`src/gfx.cpp:329` and `338`), so those calls and the gfx thread never overlap.
- For one file the SDK calls `readBitmap(name, path)` once. Then it calls `getBitmapDataSize` and `getBitmapData` for the thumbnail and again for the preview, then `freeBitmap` (`src/gfx.cpp:201` to `240`, `src/gfx/external.cpp:32` to `90`). The SDK computes the scaled size and the crop rectangle for each call (`src/gfx.cpp:246` to `285`). The processor returns encoded bytes, and the SDK stores them unchanged. The byte count must be known before the copy, so the processor encodes in `getBitmapDataSize` and copies in `getBitmapData`.
- The thumbnail asks for a 200 px square. The crop is centred across the image and sits a third of the way down the spare height (`src/gfx.cpp:246` to `285`). The preview asks for a box of 1000 by 1000 and is never enlarged (`src/gfx.cpp:218` to `224`).
- The thumbnail is never skipped for being small. The check at `src/gfx.cpp:218` tests the height against a target height of 0, so it never fires. In the spike, a 120 by 90 JPEG got a 200 by 200 thumbnail, scaled up from 266 by 200, and its preview stayed 120 by 90.
- The thumbnail carries the hint `FORMAT_PNG`, so a processor may return PNG for it. The preview gets the `NONE` hint (`src/gfx.cpp:227` to `230`).
- The SDK sets no timeout on the processor (`src/gfx.cpp:93` to `120`). Inference: a call that never returns blocks every later image, and the node waits for its images, so the upload never finishes. ADR-0012's 30 second rule ends the call when the bytes stop, and the processor must return inside that window. Kumo's processor returns after 10 s and cancels the render (measured 2026-11-04).
- A processor that returns false, or a size of 0, drops that one image, and the upload goes on without it (`src/gfx.cpp:136` to `200`, `src/megaclient.cpp:5040`).
- `MegaGfxProcessor::supportedImageFormats` defaults to `"all"` (`src/megaapi.cpp:6805`). Then every upload reaches `readBitmap`. Kumo's processor returns an explicit list instead.
- The processor object belongs to the caller, and it must outlive the `MegaApi`. The SDK keeps only a raw pointer to it (`include/mega/gfx/external.h:35`). The SDK takes the provider's implementation (`src/megaapi_impl.cpp:7306` to `7310`), and the caller frees the wrapper (`include/megaapi.h:12459`).

## Building the MegaApi (question 1)

- All three `MEGASdk` initializers construct `MegaApi` without a provider (`bindings/ios/MEGASdk.mm:225` to `246`). The `megaApi` property sits in the implementation's class extension (`bindings/ios/MEGASdk.mm:87`), so Swift code can't reach it. The bindings' header doesn't mention it.
- The public constructor takes a provider: `MegaApi(appKey, provider, basePath, userAgent, workerThreadCount, clientType)` (`include/megaapi.h:12476`, `src/megaapi.cpp:2085` to `2093`). The provider comes from `MegaGfxProvider::createExternalInstance(processor)` (`include/megaapi.h:358`, `src/megaapi.cpp:8927`). Both compile into every build, because `src/gfx/external.cpp` is in the source list without a condition (`cmake/modules/sdklib_target.cmake:130`).
- In the spike, `Sources/MegaApiShim/KumoGfx.mm` constructs that `MegaApi` against the unpatched build. Its uploads, downloads, renders and attaches all ran through the C++ API, and login used the saved session.

The options:

| Route | SDK change | Consequence |
|---|---|---|
| Patch `bindings/ios/MEGASdk.mm` to add an initializer that takes a provider | One patch, checked on every pin bump | Breaks ADR-0009's rule of building unpatched |
| Construct `MegaApi` in Objective-C++ and call the C++ API for every call Kumo makes | None | This is what the spike does. Kumo's Swift code would call a facade in place of `MEGASdk`. |
| Construct `MEGASdk` with a throwaway `MegaApi`, then replace its private `megaApi` | None | Writes a private property. Not tested. Inference: the bindings' listeners and `deleteMegaApi` use the same property. |

I recommend the second route. It keeps ADR-0009 as written, and the facade can stay small, covering only the calls the app makes. [How does Kumo wire the graphics processor into uploads and downloads?](https://github.com/ranokay/kumo/issues/47) chose it, in ADR-0019. Kumo's Objective-C++ layer constructs it, and the app, the SDK suite and Kumo Dev run it (2026-11-04).

## Whether GfxProcCG can serve (question 2)

Not as shipped. I checked by compiling the file with `clang++ -fsyntax-only` against the pinned headers and the CMake build's generated config and vcpkg headers. Without `USE_IOS`, the compile fails with 20 errors. The first is "use of undeclared identifier 'GfxProviderCG'" at `src/gfx/GfxProcCG.mm:39`. With `-DUSE_IOS`, it compiles with no errors.

The causes:

- The class is declared only under `USE_IOS` (`include/mega/gfx/GfxProcCG.h:22`), and CMake defines `USE_IOS` for iOS only (`cmake/modules/sdklib_target.cmake:428`). CMake compiles the file for iOS alone (`cmake/modules/sdklib_target.cmake:305` to `307`).
- `USE_IOS` also switches on MEGA's mobile transfer limits (`mega-sdk-build.md`, citing `src/megaclient.cpp:2128` and `src/transferslot.cpp:93`).
- Even compiled, `GfxProviderCG` implements `IGfxLocalProvider` (`include/mega/gfx.h:125`). The public API takes a `MegaGfxProcessor`, which is a different interface. The internal factory returns `GfxProviderCG` only under `USE_IOS` (`src/gfx.cpp:44` to `52`).

Defects I read in the file, but didn't run:

- `readbitmap` assigns `sourceURL` without releasing the previous value (`src/gfx/GfxProcCG.mm:78`). The destructor releases only the last one, so each file leaks one URL.
- `resizebitmap` waits 60 s on a semaphore (`src/gfx/GfxProcCG.mm:239`). Inference: a completion that arrives after the timeout writes `data` after the call has returned, and it signals the same semaphore the next call waits on.

So Kumo writes its own processor on ImageIO and QuickLook. `GfxProcCG.mm` was a reference for the QuickLook calls only.

## Kumo's processor

The processor in `KumoGfx.mm` does the following:

- For images, ImageIO decodes at most 1000 px on the long side, and it applies the EXIF orientation (`kCGImageSourceCreateThumbnailWithTransform`).
- For PDF, video and RAW, QuickLook renders a representation that fits in 1000 by 1000. The call waits on a semaphore with a 60 s deadline. The spike chose 60 s to mirror `GfxProcCG.mm`, but the 30 s progress rule in ADR-0012 ends an upload before that, so a shipping processor needs a shorter deadline (Inference).
- Scaling and cropping use the SDK's own sizes and crop rectangle. The bitmap is scaled into an RGBA context with high interpolation.
- JPEG is written at quality 0.85, the same as the SDK's FreeImage processor (`src/gfx/freeimage.cpp:143`). PNG is written only when the SDK's hint allows it and some pixel isn't fully opaque. The first version chose PNG from the alpha channel alone, which made every HEIC, PDF and video thumbnail a PNG of 16 to 76 KB. Checking pixels fixed it. A transparent PNG gave a PNG thumbnail of 859 B, and the same picture on white gave a JPEG of 2,893 B, both observed.
- The output carries no metadata. A thumbnail and preview made from a file with EXIF orientation had no EXIF tags at all.
- The EXIF orientation tag is honoured. A 4032 by 3024 JPEG tagged Rotate 90 CW decoded as 750 by 1000, and its thumbnail was cropped from a 200 by 266 scaled image, as observed.

## Samples

Every sample was copied into the sandboxed tool's group container before use, because the sandbox can't read `/tmp`. `spikes/mega-sdk-cli/gfx-samples.sh` regenerates them.

| File | Content | Size (bytes) | Source |
|---|---|---|---|
| `big-photo.jpg` | 6000 by 4000, 24 MP | 14,057,747 | Synthetic: ffmpeg grey noise, one frame |
| `phone-photo.jpg` | 4032 by 3024 | 7,150,852 | Synthetic, as above |
| `phone-photo.heic` | 4032 by 3024 | 6,973,957 | `sips -s format heic` of `phone-photo.jpg` |
| `five-page.pdf` | Five A4 pages, page 1 with a photo | 7,170,814 | `make-pdf.swift` (CoreGraphics), with `phone-photo.jpg` |
| `clip-4k.mp4` | 3840 by 2160, 10 s, 30 fps, H.264 at 20 Mbit/s | 25,622,892 | Synthetic: ffmpeg test pattern |
| `sample.CR3` | 6000 by 4000, Canon EOS M200 | 28,778,121 | `_MG_2231.CR3` from raw.pixls.us. Its per-file license wasn't checked. |

Each upload also carried 16 random bytes appended to the end, so MEGA's fingerprint differs from earlier uploads. Decoders ignore the trailing bytes. The renders of the padded copies gave the same output sizes as the originals.

## Processor cost (question 3)

Standalone, with `gfx render` on the calling thread. Medians of three runs. "Thumbnail" and "preview" are `createThumbnail` and `createPreview`, which each include a decode.

| File | Decoder | Thumbnail (ms) | Preview (ms) | Peak footprint (MiB) | Thumbnail out | Preview out |
|---|---|---|---|---|---|---|
| `big-photo.jpg` | ImageIO | 90.4 | 53.3 | 32.8 | 200 by 200 JPEG, 3,749 B | 1000 by 667 JPEG, 129,309 B |
| `phone-photo.jpg` | ImageIO | 46.6 | 47.3 | 15.7 | 200 by 200 JPEG, 4,519 B | 1000 by 750 JPEG, 227,543 B |
| `phone-photo.heic` | ImageIO | 161.8 | 53.9 | 20.8 | 200 by 200 JPEG, 4,559 B | 1000 by 750 JPEG, 184,910 B |
| `five-page.pdf` | QuickLook | 86.3 | 84.7 | 13.4 | 200 by 200 JPEG, 3,222 B | 707 by 1000 JPEG, 57,742 B |
| `clip-4k.mp4` | QuickLook | 62.9 | 36.7 | 12.1 | 200 by 200 JPEG, 7,406 B | 1000 by 562 JPEG, 50,653 B |
| `sample.CR3` | QuickLook | 56.6 | 54.0 | 13.0 | 200 by 200 JPEG, 19,156 B | 1000 by 667 JPEG, 244,470 B |
| Text file, no image | None | 0.1 | 0.0 | 3.9 | None | None |

On the SDK's thread, during the uploads with the processor on (medians of three):

| File | Decode (ms) | Thumbnail scale and encode (ms) | Preview scale and encode (ms) |
|---|---|---|---|
| `big-photo.jpg` | 147.8 | 4.9 | 1.4 |
| `phone-photo.heic` | 213.2 | 5.4 | 1.5 |
| `five-page.pdf` | 123.0 | 4.3 | 1.2 |
| `clip-4k.mp4` | 122.7 | 6.0 | 2.6 |
| `sample.CR3` | 87.6 | 7.2 | 1.4 |

The upload logs show the processor on `sdk#` threads, and the standalone renders on `main#`. The thread the SDK uses is the one in `GfxProc::loop`.

RAW decoding depends heavily on the mode (three runs each, `--decoder`):

| Mode | Decode per call (ms) | Peak footprint (MiB) |
|---|---|---|
| `always`: ImageIO decodes the whole image | 540 to 1,374 | 860 to 867 |
| `ifabsent`: ImageIO takes the embedded preview | 32 to 215 | 34.2 |
| `quicklook`: QuickLook (Kumo's default) | 53 to 98 | 13.0 to 13.2 |

All three give a 1000 by 667 preview, and the thumbnail files differ in size by about 2%. The spike didn't compare pixels, so whether QuickLook's result equals the embedded preview is open.

Uploads with and without the processor, three pairs per file. Each run used a different copy of the file, so none was a server-side copy:

| File | Processor | Finish, median (range), ms | First byte, median, ms | Peak footprint, median (MiB) | Images attached |
|---|---|---|---|---|---|
| `big-photo.jpg` | No | 3,940 (3,793 to 6,998) | 1,167 | 41.6 | No |
| `big-photo.jpg` | Yes | 5,365 (4,124 to 6,710) | 878 | 46.0 | Thumbnail and preview |
| `phone-photo.heic` | No | 3,483 (3,087 to 6,665) | 1,075 | 27.1 | No |
| `phone-photo.heic` | Yes | 3,100 (3,052 to 3,219) | 606 | 41.2 | Thumbnail and preview |
| `five-page.pdf` | No | 6,280 (3,550 to 12,718) | 1,234 | 26.1 | No |
| `five-page.pdf` | Yes | 3,590 (3,588 to 15,197) | 757 | 27.6 | Thumbnail and preview |
| `clip-4k.mp4` | No | 6,431 (5,507 to 8,476) | 1,252 | 43.6 | No |
| `clip-4k.mp4` | Yes | 8,030 (4,817 to 10,829) | 1,637 | 47.8 | Thumbnail and preview |
| `sample.CR3` | No | 9,345 (4,506 to 9,848) | 1,333 | 43.7 | No |
| `sample.CR3` | Yes | 9,266 (8,997 to 9,525) | 1,620 | 46.2 | Thumbnail and preview |

Every run with the processor attached both images. The thumbnails read back as 200 by 200, and the previews' long sides were 1000 px or less, as the SDK asks. The bytes start moving within 2 s in every run. The finish times overlap, and the spread within one file is wider than the gap between the two modes. Inference: the processor adds 0.1 to 0.2 s of SDK-thread work, plus one `ufa` and one POST per image, before the node is created (`src/megaclient.cpp:5040`). The bytes go out in parallel, so that work shows only when it outlasts the transfer. For these files it didn't.

For question 3, the processor's memory and time are small for JPEG, HEIC, PDF and video, and bounded by the 1000 px bitmap. For the one CR3 measured on this Mac, a full ImageIO decode peaked at 860 to 867 MiB, against 13 MiB through QuickLook and 34 MiB from the embedded preview, so Kumo renders RAW through QuickLook.

## Attaching images for a new Version and in Shared folders (question 4)

One run each, with the processor on:

| Folder | Access level | First upload | Same-name upload | Result |
|---|---|---|---|---|
| Shared Read-only | 0 (read) | Refused, error -11 (access denied), 8 ms, no bytes | Refused, error -11 | Nothing to attach |
| Shared Read-write | 1 (read/write) | Accepted, 6.1 s, both images | Accepted, 5.9 s, both images, a second node with the same name, one Version each | No Version chain |
| Shared Full access | 2 (full) | Accepted, 4.1 s, both images | Accepted, 3.6 s, a new Version of the same node, both images | `versions=2` |
| Own Drive (scratch folder) | Owner | Accepted, 3.7 s, both images | Accepted, 3.4 s, a new Version, both images | `versions=2` |

The access constants are `ACCESS_READ = 0`, `ACCESS_READWRITE`, `ACCESS_FULL` and `ACCESS_OWNER` (`include/megaapi.h:3174` to `3177`). The same-name check is at `src/megaapi_impl.cpp:20766`. The SDK's comment at `src/megaapi_impl.cpp:20760` says that with versioning on, a name conflict makes a new Version, and with it off, the SDK overwrites. That comment covers folders, so applying it to files is Inference. The read/write result fits the glossary's "add items but change none", because the account can't change the existing node, so the SDK adds a sibling.

Attach cost after the fact, for comparison (`gfx fallback`, three runs): rendering took 74 to 282 ms for the thumbnail and 47 to 81 ms for the preview. `setThumbnail` took 303 to 338 ms and `setPreview` 430 to 594 ms, each with one `ufa`, one POST and one `pfa` (`mega-thumbnails.md`). With the processor, those attaches happen inside the upload, so the processor's cost sits before node creation instead of after it. ADR-0017 rejected post-upload attaches for that reason.

Duplicate content. Thirty uploads, half with `--no-gfx` and half with the processor on, reused one copy of each file's bytes. The first upload of each file took 3 to 7 s. Every later one finished in 0.10 to 0.34 s, with no images, and the processor logged nothing for it. The SDK matched the fingerprint to the existing node and copied it (`src/megaapi_impl.cpp:20822` to `20833`). The force flag that would send these uploads through the processor is set only by `startUploadForChat` (`src/megaapi.cpp:3863`), so a normal upload has no way to set it. Inference: the copy also covers identical content in other folders, because the search runs over every node with that fingerprint.

## Images on downloads (question 5)

With `disableGfxFeatures(true)`, the SDK skips the download fill-in (`src/transfer.cpp:1271`). The same flag stops the upload images (`src/transfer.cpp:977`), which the fallback run confirmed: the upload with the flag set got no images, and the fallback attach added them.

The fill-in runs once a download finishes, for a file in the Account's own tree that the processor can read, when the Account holds owner access (`src/transfer.cpp:1271` to `1292`). It renders and attaches each missing image with `gendimensionsputfa`. It doesn't change the download's own completion.

Observed, with nodes uploaded with images off:

| Variant | Downloads | Download time (range) | Thumbnail attached after download | Preview attached after download |
|---|---|---|---|---|
| Default (fill-in on) | 2 JPEG, 2 HEIC | 0.64 to 1.66 s | 0.51 to 0.76 s | 0.76 to 1.27 s |
| `--disable-gfx` | 1 JPEG, 1 HEIC | 0.75 to 1.62 s | None within 120 s | None within 120 s |
| `--skip-prefix` set to the download folder | 1 JPEG, 1 HEIC | 0.73 to 1.58 s | None within 120 s | None within 120 s |

In the skip-prefix runs the processor refused `readBitmap` for the download path, logging `gfx refuse` on the SDK's thread. A separate upload from outside that folder, with the same prefix set, still got both images. So the path refusal stops only the fill-in. Inference: this depends on Kumo keeping the download folder distinct from the upload sources, and the spike's test didn't try a file that moves between them.

Cost of leaving the fill-in on: one `ufa` and one POST per missing image and one `pfa`, plus the render on the gfx thread. Download times overlap across the variants, so the fill-in doesn't measurably slow the download. The attach arrives roughly 0.5 to 1.3 s after the download.

## Paths that don't need a processor (question 6)

- `setThumbnail` and `setPreview` take an image file and upload it (`src/megaapi_impl.cpp:9678` to `9694`). They don't render. Observed without a processor: the `attach` command set both images on a node uploaded without them, in 315 ms and 533 ms.
- `putThumbnail` and `putPreview` take the same kind of file for a `MEGABackgroundMediaUpload` (`src/megaapi_impl.cpp:9696` to `9712`, `8812` and `8837`). The bindings' `MEGABackgroundMediaUpload` only wraps them. No function in the bindings calls a processor, and `analyseMediaInfo` on the base class returns false (`src/megaapi.cpp:7468`). Not tested: a background upload end to end.
- `createThumbnail` and `createPreview` return false without a processor (`src/megaapi_impl.cpp:11477`, `11491`). So the render-after-upload fallback in ADR-0017 needs a processor, or Kumo's own code, to make the images.

## QuickLook against ImageIO on seven images

Added on 2026-10-28, on macOS 27.2 and an Apple M3 Pro, for [How does Kumo wire the graphics processor into uploads and downloads?](https://github.com/ranokay/kumo/issues/47). A standalone Swift tool, not kept, rendered each file once at 1000 px in a fresh process. The ImageIO run called `CGImageSourceCreateThumbnailAtIndex` with `kCGImageSourceThumbnailMaxPixelSize` 1000, `kCGImageSourceCreateThumbnailWithTransform` and `kCGImageSourceShouldCacheImmediately`. The QuickLook run asked `QLThumbnailGenerator` for the `.thumbnail` representation at 1000 by 1000 and scale 1. The peak is the process's `ledger_phys_footprint_peak` from `TASK_VM_INFO`, over a baseline of 1.7 to 1.8 MiB. CoreGraphics and `sips` made the samples, which are gradients, not photographs. One run per file, and a second QuickLook run where shown in brackets.

| File | Pixels | Size (bytes) | ImageIO (ms) | ImageIO peak (MiB) | QuickLook (ms) | QuickLook peak (MiB) |
|---|---|---|---|---|---|---|
| `phone.jpg` | 4032 by 3024 | 259,414 | 26 | 11.7 | 45 (23) | 3.2 |
| `phone.heic` | 4032 by 3024 | 92,892 | 165 | 13.1 | 157 | 3.2 |
| `phone.png` | 4032 by 3024 | 10,735,661 | 85 | 17.2 | 98 | 3.2 |
| `huge.png` | 16000 by 12000 | 157,051,342 | 1,213 | 38.6 | 1,250 (1,241) | 3.2 |
| `huge.tiff` | 16000 by 12000 | 768,051,366 | 268 | 23.5 | 340 (315) | 3.3 |
| `alpha.png`, transparent | 1200 by 800 | 33,120 | 20 | 12.3 | 25 | 3.3 |
| `rotated.jpg`, EXIF orientation 6 | 4032 by 3024 | 192,801 | 15 | 14.1 | 26 | 3.3 |

- QuickLook renders in the system's QuickLook process, so the caller's footprint stayed flat for every file. Its times matched ImageIO's.
- ImageIO's thumbnail call didn't decode the whole PNG or TIFF. The 192-megapixel PNG peaked at 38.6 MiB, not the 732 MiB its pixels take. The 860 MiB in the RAW table comes from RAW's `always` mode alone.
- Both applied the EXIF orientation. The rotated JPEG came back 750 by 1000.
- QuickLook's image always has an alpha channel, opaque or not, so a processor that writes PNG only for transparent thumbnails has to check pixels, as `KumoGfx.mm` does. The transparent PNG's corner pixel came back fully transparent.
- Cancelling at a deadline and concurrent requests are measured below (2026-11-04). QuickLook on more PDF, video and RAW files than the tables above is GFX-1 and GFX-6.

## Kumo's processor, measured 2026-11-04

Added on 2026-11-04, on macOS 27.2 (26B123) and an Apple M3 Pro, for [#73](https://github.com/ranokay/kumo/issues/73). These are Kumo's shipping renderer (`Logic/Sources/KumoGfx`) and its processor in `MegaSDK/KumoMegaSDK.mm`, built at the pin. The logic runs are `mise run test` (GFX-1 to GFX-3), the SDK runs `mise run sdk-tests` (GFX-3 to GFX-9), and the live runs `mise run live-tests -- --only GFX` (GFX-5, GFX-7).

### The staged file has no extension

`createItem` and `modifyItem` clone into `Uploads/<domain>/<16 hex>` (`Extension/ContentsUploading.swift:185`, `:221`), and the app uploads that clone (`Logic/Sources/KumoLogic/Accounts/AccountUploads.swift:242-248`). The SDK decides by the cloud name (`Transfer::thumbnailName`, `src/transfer.cpp:977-1000`) and passes it as `readBitmap`'s first argument (`src/gfx/external.cpp:32`). QuickLook derives a missing content type from the file's extension, so on an extensionless clone it rendered nothing for every kind: with no `contentType`, an extensionless copy of each sample failed with `QLThumbnailErrorDomain` Code 102. Setting `QLThumbnailGenerationRequest.contentType` from the cloud name's extension (`QLThumbnailGenerationRequest.h:45-49`) rendered all thirteen samples at 1000 px: JPEG, PNG, HEIC, HEIF, TIFF, GIF, WebP, AVIF, BMP, a Nikon NEF, a PDF, an MP4 and a transparent PNG.

The SDK's matcher lowercases the extension with `character | ' '` (`src/utils.cpp:4066-4091`) and requires a `.` right after the first `strstr` hit (`src/gfx.cpp:433-462`), so the list string ends in a dot, and `.avi` must come before `.avif` and `.tif` before `.tiff`, or the first hit fails the boundary check.

### Cancelling a QuickLook request at the deadline

Method: a 16000 by 12000 uncompressed gray TIFF with noise, made at run time (183 MB, not committed), renders in 246 to 438 ms. Three cold copies ran through `GfxRenderer` with a 100 ms deadline and a real `QuickLookGfxRendering`. The test is GFX-3's "a real QuickLook request is cancelled at its deadline"; the numbers it printed on 2026-11-04:

| Run | In flight at cancel | Cancel returned | Completion arrived | Error |
|---|---|---|---|---|
| 1 | yes | 107 ms | 226 ms | QLThumbnailErrorDomain 5, "Thumbnail request cancelled" |
| 2 | yes | 108 ms | 291 ms | the same |
| 3 | yes | 110 ms | 319 ms | the same |

After each cancel the next render of a normal photo succeeded. So `cancelRequest:` stops the request, and a completion still arrives 120 to 210 ms after the call returned. Kumo's renderer gives each request its own semaphore and result box, marks the box abandoned at the deadline, and drops that late image; the defect in `GfxProcCG.mm` (a late completion writing `data` and signalling the next call's semaphore) has no counterpart. The shipped deadline is 10 s; no real file reached it, and the cancellation path is the same code with a shorter deadline.

### Concurrent renders across Accounts

Method: two test Accounts, each with its own `MegaApi` and processor, uploading at the same time.

- With a barrier: a `GfxRendering` wrapper holds each Account's render until the other Account's render has started (5 s timeout). Both uploads got both images and the barrier never timed out, so the two processors render at once; a serialised pair would have waited out the timeout. Each Account's preview matched its own file: 1000 by 665 for the NEF and 1000 by 1000 for a 12000 by 12000 TIFF. This is GFX-8.
- Without a barrier: five pairs of uploads of two large TIFFs (16000 by 12000 and 16000 by 10000, about 120 to 235 ms a render). The wrapper recorded each render's start and completion. All five pairs overlapped:

| Pair | First Account | Second Account | Overlap |
|---|---|---|---|
| 0 | 0 to 148 ms | 51 to 238 ms | yes |
| 1 | 25 to 235 ms | 0 to 127 ms | yes |
| 2 | 30 to 230 ms | 0 to 124 ms | yes |
| 3 | 12 to 227 ms | 0 to 121 ms | yes |
| 4 | 11 to 228 ms | 0 to 120 ms | yes |

The measurement runs only while `$TMPDIR/kumo-gfx-measure` exists, so the suites skip it.

### What the real runs showed

- GFX-6: `photo.jpg`, `raw.nef`, `clip.mp4` and `page.pdf` uploaded from extensionless clones with both images, read back at 200 by 200 and a preview inside 1000 px. `notes.txt` got neither, and so did a `.jpg` whose bytes QuickLook can't read. `IMG_0001.JPG` and `_MG_1.NEF` got both, so the SDK's lowercase match and the content type lookup agree.
- GFX-4: a new file and a new Version each got both images.
- GFX-5: a file uploaded outside the staging folder got neither image, and downloading it (with a `.jpg` local name, so the SDK's fill-in really asked) added none 5 s and 10 s later.
- GFX-7: Kumo Dev, signed and sandboxed, uploaded a photo placed in its Drive; the test CLI read a 200 by 200 thumbnail and a 1000 by 665 preview back from MEGA.
- Kumo's downloads land at `Downloads/<identifier>`, with no extension, so the SDK's fill-in check `isgfx(localname)` never passes in the app (`src/transfer.cpp:1269-1290`). The path refusal is the second guard, and the live GFX-5 run confirms no images arrive.
- GFX-9: releasing a `KumoMegaClient` while a 16000 by 12000 TIFF render ran finished that render before the renderer died, with no crash.

### The upload that lost its images

On 2026-11-04 one upload in the live runs finished with neither image, and its cause is unknown. `photo-CE5C2F0D.jpg` in `build/live/2026-11-03T23-12-24Z-live` was uploaded by the fourth Kumo Dev instance the run started (pid 74363), 13 s after that instance started, the same gap as a passing run's instance (15 s). The build had no processor logging, and the SDK logged no "Error reading bitmap", so whether `readBitmap` ran is unknown. The transfer was fresh: the app logged `debug placed an item` at 01:12:56.98, `app received socket request answer=upload` at 57.064 and `Transfer (UPLOAD) starting` at 57.092. Five runs that reproduced the state (four app starts, `lsregister -f` on the installed bundle and two extra copies) got both images every time, and so did three runs where the app was killed during OPEN-1. The failure sits among four earlier OPEN-then-GFX runs with two starts and five later ones at four starts. The run's app exit at 01:12:35.957 followed `lsd` re-registering the bundle at 35.19 and `pkd` asking launchd to remove the extension instances at 35.194; nothing in the log ties it to AppKit automatic termination, and the missing images are in a different instance started 8 s later.

A resumed upload is a separate gap, inferred from code and not run. `Transfer::unserialize` restores no `files` (`src/transfer.cpp:331-430`), so `thumbnailName` falls back to the staged clone's extensionless name (`src/transfer.cpp:977-1000`) and the processor is not asked. Imagery made before the restart may still survive: `src/megaclient.cpp:4793` recreates it only when `uploadhandle.isUndef()`. ADR-0019 already says Kumo adds nothing after an upload and a file without images stays without them, so this needs no decision.

## Findings that contradict ADR-0017 and another note

1. ADR-0017's consequences say "Kumo makes no images for files without them, neither from a download nor from a streamed range". The same consequences say that with a processor the SDK attaches missing images on download. It does, as the download runs show. The first sentence holds only if the processor refuses the download folder, as in the skip-prefix runs. Otherwise the ADR should say that the fill-in runs.
2. ADR-0017 says "files Kumo uploads carry both images". That holds for content MEGA doesn't already hold. Identical content is copied from the existing node, with no processor call and no new images (observed, thirty runs). ADR-0017 should say so, and the consequence is that a copy keeps the earlier node's images, which the download fill-in can fill in later.
3. `mega-thumbnails.md` says "The SDK never scales a small image up (`src/gfx.cpp:218-223`)". That holds for previews. A thumbnail is scaled up to 200 px, which I observed with a 120 by 90 JPEG (see the thumbnail check above).
4. The SDK sets no processor timeout, and ADR-0012's 30 second progress rule can end an upload while the node still waits for its images. Inference: a processor that stalls after the bytes finish fails the call at 30 s, before the spike's 60 second deadline fires. Kumo's processor needs a deadline under 30 seconds, and the spike's 60 seconds is too long for that. This needs a decision, not a fix in the note.
5. Not a contradiction, but relevant to ADR-0005. A same-name upload in a read/write Shared folder makes a sibling node and no Version (observed). Kumo's conflict handling shouldn't rely on the SDK's Version logic in read/write folders.

ADR-0019 settles findings 1, 2 and 4. ADR-0005 and ADR-0006 record finding 5, and `mega-thumbnails.md` now states finding 3.

## Open questions and what wasn't observed

- The Swift bindings with a provider-backed `MegaApi`. Only the C++ route was built and run.
- `MEGABackgroundMediaUpload` end to end, with `putThumbnail` and `backgroundMediaUploadComplete`. The code was read, not run.
- A processor that hangs or returns late. Measured on 2026-11-04: the deadline cancels the request and the upload finishes without images (GFX-3).
- Concurrent uploads. Measured on 2026-11-04: two Accounts' render windows overlapped in 5 of 5 runs (GFX-8).
- File types beyond the samples: DNG, transparent HEIC, and PDFs beyond their first page. Kumo's committed samples cover GIF, WebP, TIFF, AVIF, BMP, HEIF and one Nikon NEF (GFX-1, GFX-6).
- Real video. The 4K sample is a 10 s test pattern, so QuickLook's frame choice on real footage is unobserved.
- Real photographs. The JPEG and HEIC samples are noise, which decodes at about the same speed as a photo of the same size, but that's inference.
- Dedupe across folders and names. Observed within one folder and one name. The fingerprint search reaches further, but that's from code.
- Whether `disableGfxFeatures` affects `hasToForceUpload`. That check reads only the processor pointer (`src/megaapi_impl.cpp:10035`), so Inference: the flag doesn't stop forced uploads.
- Upload timings have three runs per file, and the link's spread is wider than the processor's cost. A larger sample could separate them, but the spike didn't try.

## Data used

Uploaded to the test account `kumo-test-mega`, then removed:

- 78 nodes in the scratch folder `Kumo research gfx` and in the Shared folders. 74 were in the scratch folder: 30 unique-content uploads, 30 copies, 2 Drive Versions, 8 fill-in test files, 3 fallback files and 1 skip-prefix check. 4 were in the read/write and full-access folders, 2 each, and the second full-access node is a Version of the first. The read-only folder refused its uploads, so it holds none.
- Removal used `gfx cleanup`, which calls `remove`, a permanent delete with the node's Versions (`include/megaapi.h:15010`). It removed 76 of 78. The other two were the read/write nodes, which the account couldn't delete (error -11). The folder's owner, `kumo-test-mega-2`, removed them with `gfx owner-remove`, in a temporary cache that it removed when the session logged out.
- The scratch folder `Kumo research gfx` is gone. After cleanup, the three Shared with me folders contain only `Nested` and `budget.csv`, the sample tree that `mega-thumbnails.md` describes. The root holds no folder from these tests.

The samples, the padded copies and the render outputs sat in the sandboxed tool's group container. I removed them after writing the note. The result logs stay there, under `megaspike/results/`. They hold handles and file names and no credentials. The owner's login kept its cache in a temporary folder, which logout removed. Its session was never saved to the container's session file. The bench only reads that file, so the test account's saved session is unchanged.
