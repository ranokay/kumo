# MEGA thumbnails and previews

Checked on 2026-10-23 against MEGA SDK v10.21.0 (`d1c0cb76`), on macOS 27.2 with the test accounts. SDK paths are at that tag. Other clients are cited at these commits: webclient `d4fd3fa1`, MEGAsync `22e72f5a`, MEGAcmd `6505327a` and iOS `ebd1cc8c`, all under `github.com/meganz/`. The measurements come from the `thumbs` commands added to `spikes/mega-sdk-cli/` on the branch `research/mega-thumbnails` (they aren't on `main`), run once each over this Mac's network. "Kumo's build" means the CMake and vcpkg build of ADR-0009. "The package build" means MEGA's patched Swift package, which compiles the SDK as if for iOS (`mega-sdk-build.md`).

## Short answer

- MEGA keeps up to two images per file: a thumbnail, a square of at most 200 px, and a preview that fits in 1000x1000 px. Clients make both and upload them encrypted with the file's key. MEGA's servers added none to files uploaded without them.
- Kumo's build has no image processor. `src/gfx/GfxProcCG.mm` compiles only when CMake targets iOS, so `startUpload` attaches nothing, and `createThumbnail` and `createPreview` return false. The package build and MEGA's iOS app do have it, and with it `startUpload` makes and attaches both images on its own for the file types the provider supports.
- `getThumbnail` and `getPreview` write the decrypted image to a path, with up to 15 padding bytes after it. It is usually JPEG. FreeImage writes PNG for a thumbnail with transparency, and the webclient writes WebP where it can. A file without one fails at once with `API_ENOENT` (-9).
- In the sample tree, 12 of the 27 files the test Account sees have both images, and the other 15 have neither: text, CSV, Markdown, RTF, DOCX and the HEIC photo. MEGAcmd, MEGAsync and the webclient do make thumbnails. They skip types their processors can't read, such as HEIC in MEGAcmd and in browsers that can't decode it, and the webclient skips files bound for S4.
- Fetching works in Shared folders at every Access level. Whether it counts against the Download limit, or works once the limit is reached, was not measured. The SDK and the webclient don't check the limit before fetching.
- In these tests, MEGA accepted an attach only on files whose content the Account had uploaded. It refused one on a file another user uploaded, at every Access level, and refused the folder's owner on a file the Account uploaded there.
- MEGAsync never shows MEGA's images, only type icons, and the iOS app's Cloud Drive shows a type icon for a file without them. The SDK, when it has a processor, makes and attaches the missing images after downloading a supported file in the Account's own Cloud Drive. The webclient does the same after downloading or viewing a file it uploaded. The iOS app also makes a local thumbnail for a downloaded file and keeps it in its own cache.
- Batched fetches share requests. The SDK sends one `ufa` command per storage cluster and reuses its URL for 60 s. Each batch is then one POST to that cluster. Fetched one at a time, each image took about 80 ms. 24 images took 0.6 s together, and 85 ms once the URL was cached. The SDK keeps no copy on disk.

## What MEGA stores

A node's file attributes are a string such as `882:0*-pSZxqw6yB8/882:1*tSdc78tAZ4I`. Each entry is a storage cluster, a type and an 8-byte handle (`MegaClient::getfa`, `src/megaclient.cpp:6516`). Type 0 is the thumbnail and type 1 the preview (`include/megaapi.h:12089`). Types 8 and 9 hold media properties from MediaInfo (`include/mega/mediafileattribute.h:35`). `hasThumbnail` only checks the string for `:0*` (`src/node.cpp:1188`).

The SDK pads each image to 16 bytes and encrypts it with AES-CBC under the file's key before uploading it (`MegaClient::putfa`, `src/megaclient.cpp:6646`). One image may be up to 16 MB, and a node's whole attribute string up to 64 KB (`include/mega/types.h:1625`).

A server-side copy keeps its source's attributes. Asked to upload a file identical to one already on MEGA, the SDK copied that node instead, and the copy carried its thumbnail.

## Which clients make them

### In the SDK

The SDK makes images only through a graphics provider. Its own providers are FreeImage, when built with `USE_FREEIMAGE`, and CoreGraphics, when built with `USE_IOS`. Otherwise it has none (`IGfxProvider::createInternalGfxProvider`, `src/gfx.cpp:44`). An app can also hand `MegaApi` its own `MegaGfxProcessor`, or a worker process, as a `MegaGfxProvider` (`include/megaapi.h:172`, `329`, `12475`). The Objective-C bindings construct `MegaApi` without one (`bindings/ios/MEGASdk.mm:225-252`).

Kumo's build has none:

- CMake adds `src/gfx/GfxProcCG.mm` only for iOS (`cmake/modules/sdklib_target.cmake:304-308`) and defines `USE_IOS` only for iOS (`:428`). The class's header compiles only under `USE_IOS` (`include/mega/gfx/GfxProcCG.h:22`). `build-cmake.sh` turns FreeImage off.
- Kumo's `libmegasdk.a` holds `gfx.cpp.o` and `gfx_pdfium.cpp.o` but no `GfxProcCG.mm.o`. The spike binary built on it has no `GfxProviderCG` symbols and none of that file's log strings. The package build's binary has both.
- An upload from Kumo's build, of a 1600x1200 JPEG and of a HEIC, got no attributes.
- Without a provider, `createThumbnail` and `createPreview` return false (`src/megaapi_impl.cpp:11475`, `11489`), and `areGfxFeaturesDisabled` returns true (`:13251`).

With a provider, an upload makes both images itself. When a transfer starts, the SDK checks the file's extension and queues a job that renders both on the provider's thread (`src/megaclient.cpp:4792-4818`, `src/transfer.cpp:974`). It uploads each result and adds its handle to the new node (`src/gfx.cpp:136-198`, `src/megaclient.cpp:6620`). The node is created only once both images are uploaded or have failed (`MegaClient::checkfacompletion`, `src/megaclient.cpp:5000`). The caller doesn't call `setThumbnail` or `setPreview`.

The same provider fills gaps after a download. When a download finishes, the SDK makes and attaches whichever image is missing, if the extension is supported and the Account has owner access (`src/transfer.cpp:1267-1296`). Only the Account's own trees give owner access. Shared folders give at most full access (`MegaClient::checkaccess`, `src/megaclient.cpp:10272`). With the package build, downloading a scratch HEIC uploaded without images attached both about a second after the download ended. Downloading another user's file from a full-access Shared folder attached nothing in 20 s.

### CoreGraphics, in the package build and on iOS

`GfxProviderCG` accepts these extensions: bmp, cr2, crw, cur, dng, gif, heic, ico, j2c, jp2, jpf, jpeg, jpg, nef, orf, pbm, pdf, pgm, png, pnm, ppm, psd, raf, rw2, rwl, tga, tif, tiff, 3g2, 3gp, avi, m4v, mov, mp4, mqv, qt, webp, jxl and avif (`src/gfx/GfxProcCG.mm:53`). It reads the size of a movie from its video track and of an image from ImageIO. Anything else, PDF included, it treats as 1000x1000 (`:60-135`).

It renders both images with QuickLook's `QLThumbnailGenerator`. The thumbnail is drawn with its shorter side at 200 px and cropped to a centred square. Both are JPEG at quality 0.8, and PNG is never used (`:31-32`, `:156-160`, `:163-242`). The SDK's thread waits up to 60 s for each image (`:238`). On iOS a failed QuickLook request falls back to UIKit, but on macOS the image is just missing (`:186-213`).

What the package build attached at upload:

| Uploaded | Thumbnail | Preview |
|---|---|---|
| JPEG, 1600x1200 | 200x200, 4.9 KB | 1000x750, 39.9 KB |
| JPEG, 600x2000 | 200x200, 3.8 KB | 300x1000, 14.9 KB |
| JPEG, 120x90 | 90x90, 1.8 KB | 120x90, 2.3 KB |
| PNG with transparency, 800x600 | JPEG 200x200, 5.9 KB | JPEG 800x600, 28.5 KB |
| HEIC, 1600x1200 | 200x200, 3.5 KB | 1000x750, 31.6 KB |
| PDF, one A4 page | 142x142, 3.6 KB | 707x1000, 34.0 KB |
| Text | none | none |

The A4 thumbnail is 142 px because QuickLook fitted the page into 200x200 and the crop took its shorter side. The SDK never asks for a preview larger than the image (`src/gfx.cpp:218-223`), but it always asks for a 200 px thumbnail. `GfxProviderCG` gave the 120x90 JPEG a 90x90 thumbnail, as the table shows, while Kumo's spike processor scaled the same size up to 200x200 (`mega-gfx-processor.md`).

### FreeImage, in MEGAcmd and MEGAsync

The SDK's desktop builds turn FreeImage, FFmpeg and PDFium on by default (`cmake/modules/sdklib_options.cmake:16-22`). FreeImage reads common image formats and camera RAW files, but not HEIC or AVIF (`src/gfx/freeimage.cpp:917-921`). FFmpeg adds videos (`:489-493`) and PDFium adds PDF (`:852`). It writes JPEG at quality 85, except a thumbnail with transparency, which is PNG (`:143-149`, `src/gfx.cpp:226-229`). It crops a thumbnail a third of the way down rather than at the centre (`src/gfx.cpp:270-285`).

MEGAcmd builds with FFmpeg and PDFium required (`build/cmake/modules/megacmd_options.cmake:10-24`). Graphics are on unless the user runs `mega-graphics off` (`src/megacmdexecuter.cpp:2666`, `7322-7330`). Its WebDAV and FTP servers upload through `startUpload` too (`src/megaapi_impl.cpp:39026`, `42324`), so their files get images on the same terms. The test account's sample tree was uploaded with MEGAcmd 2.6.0 (issue #10). Its thumbnails are 200x200 JPEGs of 0.5 to 7.5 KB. Its previews are 1000x750 for the photos, 1000x562 for the videos, and 9 to 93 KB.

MEGAsync runs the SDK's provider in a worker process, `mega-desktop-app-gfxworker`, and falls back to running it in process (`src/MEGASync/MegaApplication.cpp:5092-5118`). The worker requires FreeImage (`CMakeLists.txt:133` in the SDK).

### The webclient

The webclient renders images in the browser when it uploads an image or video (`js/transfers/upload2.js:789-805`). It handles JPEG, GIF, BMP, PNG and WebP, camera RAW files, and through its own handlers PSD, TIFF, PDF, SVG, DOCX, XLSX and CSV (`js/utils/media.js:57-61`, `103`, `221-441`). It handles HEIC, AVIF and JPEG XL only in browsers that decode them (`js/utils/media.js:461-478`). It skips files bound for S4, MEGA's object storage, unless the user turned that setting on (`js/fm/megadata/nodes.js:5212-5221`).

Its thumbnails are 240 px and its previews up to 1024 px. Both are WebP where the browser can encode it and JPEG otherwise, and a thumbnail with transparency is PNG or WebP (`js/utils/webgl.js:1306-1313`, `2741-2753`).

## What `getThumbnail` and `getPreview` return

- Each is one request of type `TYPE_GET_ATTR_FILE` (`bindings/ios/include/MEGASdk.h:4187-4351`). It finishes with `API_OK` once the image is written to `destinationFilePath`. A path ending in `/` gets the node's Base64 handle, `0` or `1`, and `.jpg` as its file name, whatever the format (`src/megaapi_impl.cpp:23412-23450`).
- A node without that attribute fails with `API_ENOENT` (-9) before any network traffic (`src/megaclient.cpp:6526-6530`). A write failure gives `API_EWRITE` (`src/megaapi_impl.cpp:16155-16178`).
- The file is the decrypted image with its padding. Every fetched image ended 0 to 14 bytes after its end marker. ImageIO read all of them.
- A failed fetch is retried twice, with a temporary error reported each time. Only the third failure finishes the request (`src/megaapi_impl.cpp:16180-16200`). `cancelGetThumbnail` and `cancelGetPreview` drop a pending fetch (`src/megaclient.cpp:6552-6580`).
- The SDK writes nothing else. After every fetch round, the SDK's `basePath` held no new files.

## Files with neither

Of the 27 files the test Account sees, 12 have both images and 15 have neither. Those with both are the JPEGs, PNGs, the MOV, the MP4 and the PDF, including `Nested/IMG_0002.jpg` in each Shared folder. The rest are `.txt`, `.csv`, `.md`, `.rtf`, `.docx` and `IMG_0005.heic`. No file had only one of the two.

A file ends up with neither when:

- no processor that saw it reads its type, such as text, RTF or Office files in the SDK, or HEIC in FreeImage and in browsers that can't decode it;
- the uploading client had no processor, as with Kumo's build, or had graphics turned off, as `mega-graphics off` does in MEGAcmd;
- it went to S4 through the webclient with that setting off. S4's S3 API wasn't checked;
- rendering failed or timed out. The upload then goes ahead without the image (`src/gfx.cpp:178-189`).

## Shared folders and Access levels

The thumbnail and preview of `Nested/IMG_0002.jpg` fetched in all three Shared folders, read-only, read/write and full access. The SDK needs only the node's attribute string and key to fetch, and checks no access (`src/megaapi_impl.cpp:23480-23510`).

`setThumbnail` uploads the image (an `ufa` command and a POST) and then attaches it with a `pfa` command (`src/commands.cpp:44-135`, `326-342`). The SDK checks no access first (`src/megaapi_impl.cpp:23954-24003`). MEGA answered:

| File | Who uploaded its content | Account's access | `pfa` |
|---|---|---|---|
| The Account's own upload in its Cloud Drive | the Account | owner | accepted |
| Another user's file in a Shared folder | the folder's owner | read-only, read/write or full | Access denied (-11) at each |
| The Account's server-side copy of the owner's file, which reports the Account as its owner | the folder's owner | full | Access denied (-11) |
| The Account's own upload in a read/write Shared folder | the Account | read/write | accepted |
| The Account's server-side copy of its own upload there | the Account | read/write | accepted, replacing the old thumbnail |
| The Account's upload, attached by the folder's owner | the Account | the owner's own folder | Access denied (-11) |

The `ufa` and the POST succeeded in every case. Only `pfa` was refused. In these tests an Account could attach images only to files whose content it had uploaded. Images made while uploading do reach a Shared folder: the package build's upload into a read/write Shared folder arrived with both.

The SDK and the webclient mark a refused attach with a node attribute `f` holding the Account's handle, so they don't try again. The SDK sets it only when `ufa` itself is refused (`src/commands.cpp:137-160`). The webclient sets it when `pfa` is refused (`js/crypto.js:2412-2425`). The webclient stores images only for a node whose `u` is the Account and that carries no such mark (`js/thumbnail.js:69`, `118-141`). The copy above shows `u` alone doesn't decide what MEGA accepts.

## What MEGA's apps do for a file with none

- **iOS.** The Cloud Drive shows the type icon when a node has no thumbnail, and otherwise fetches it into the app's `thumbnailsV3` cache (`iMEGA/Utils/Categories/UIImageView+MNZCategory.m:77-92`). For a downloaded file without a cached thumbnail, the Offline list makes one from the local copy with `createThumbnail` and keeps it in that cache. It doesn't upload it, and falls back to the type icon (`iMEGA/Cloud drive/Cells/NodeCollectionViewCell.m:72-125`). Camera Uploads renders its own images with QuickLook and ImageIO, then attaches them with `setThumbnailNode` and `setPreviewNode` (`Modules/Repository/MEGARepo/Sources/MEGARepo/Repository/Filesystem/FileAttributeGenerator.swift`, `iMEGA/Camera uploads/UploadOperations/AttributeOperations/ThumbnailUploadOperation.m:28`). The SDK the app links has `GfxProviderCG`, so downloads in the Account's own Cloud Drive also fill gaps.
- **MEGAsync.** It never fetches a thumbnail or preview; its source has no `getThumbnail` or `getPreview` call. Its transfer lists show extension icons (`src/MEGASync/transfers/gui/TransferManagerDelegateWidget.cpp:370`, `InfoDialogTransferDelegateWidget.cpp:156`). Its worker process makes images on upload, and fills gaps after downloads in the Account's own Cloud Drive.
- **Webclient.** After downloading a file under 96 MiB that lacks either image, or a video of any size, it renders the missing ones (`js/transfers/download2.js:801-830`). It does the same when the image viewer opens a file without a thumbnail (`js/ui/imagesViewer.js:2252-2270`). It attaches them only under the rule above, and otherwise just displays them.

## What fetching costs

The SDK groups pending fetches by storage cluster. For each cluster it sends one `ufa` API command for a URL, then POSTs every pending handle to that URL in one request. The server streams the images back, and each request finishes as its image arrives (`src/megaclient.cpp:2648-2730`, `src/fileattributefetch.cpp:48-162`). It reuses the URL for 60 s (`src/megaclient.cpp:2725`). Requests for the same handle share one fetch (`src/megaapi_impl.cpp:23507-23540`). The sample tree's 24 images sit in two clusters.

| Fetch | Requests on the wire | Time |
|---|---|---|
| 24 images (12 thumbnails, 12 previews), one at a time | 2 `ufa`, 24 POSTs | 2.58 s; 240–300 ms for the first in each cluster, then 76–148 ms each |
| The same 24, all at once | 2 `ufa`, 2 POSTs | 0.60 s |
| The same 24 again within 60 s | 2 POSTs | 85 ms |
| 12 thumbnails, all at once | 2 `ufa`, 2 POSTs | 0.34 s, then 0.17 s |

Thumbnails were 0.5 to 7.5 KB each and previews 9 to 93 KB. Setting a thumbnail cost an `ufa`, a POST and a `pfa`, about 0.3 to 0.5 s.

The SDK keeps nothing on disk, so each fetch goes back to MEGA. A FIXME on `putfa` asks for a local cache (`src/megaclient.cpp:6643`). MEGA's apps keep their own caches. iOS keeps files in `thumbnailsV3` and `previewsV3`, and the webclient keeps 10,000 thumbnails and 1,000 previews in IndexedDB (`js/crypto.js:1693-1698`).

## The Download limit

Once the SDK knows the Download limit is reached, it fails new downloads and streaming reads without contacting MEGA (`src/megaclient.cpp:18169`, `19573`). Its file-attribute fetches have no such check (`src/megaclient.cpp:2648-2730`). The webclient handles a 509 or `EOVERQUOTA` only on whole-file fetches (`js/ui/imagesViewer.js:1918`, `2023`), not in `api_getfileattr`. Neither tells whether MEGA's servers count image fetches against the limit or refuse them once it is reached. Settling it means running a test Account up to the limit.

## Correction to ADR-0009

ADR-0009 and the comment in `build-cmake.sh` say the CMake build makes thumbnails with CoreGraphics. It makes none, as above. The generated `Package.swift` still links QuickLookThumbnailing and the other frameworks `GfxProcCG.mm` needs.

## Open questions

- Do image fetches count against the Download limit, and do they work once it is reached? The test needs a test Account run up to the limit.
- What rule does MEGA apply to `pfa`? The results fit "only the Account that uploaded the content". Whether a business administrator or a sub-user is treated differently wasn't checked.
- Do objects written through S4's S3 API get images?
- Does a WebP thumbnail made by the webclient decode with ImageIO as fetched, padding included? The sample tree has none.
- What does QuickLook return on macOS for video, RAW and very large images through `GfxProviderCG`? Only generated JPEG, PNG, HEIC and PDF files were tried.
- Does the Objective-C bindings' `MEGABackgroundMediaUpload` path attach images when a node is created without a graphics provider, as Camera Uploads does on iOS?
