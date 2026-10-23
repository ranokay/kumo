# Finder thumbnails prototype

Throwaway prototype for [What thumbnails does Finder show for Placeholders?](https://github.com/ranokay/kumo/issues/41). It is a File Provider over one fake cloud per Drive, with no MEGA, that implements `NSFileProviderThumbnailing` and `NSFileProviderPartialContentFetching` and logs every call. Each file's content is a real photo, PDF or video that says CONTENT, and the images MEGA would hold for it carry a band naming them: THUMB 200 for MEGA's square 200 px thumbnail, PREVIEW 1000 for its preview, WEBP THUMB 240 and WEBP PREVIEW 1024 for the webclient's, PNG THUMB and PNG PREVIEW for FreeImage's PNGs. A screenshot of Finder therefore shows which image it drew, and whether it drew one the system made from the downloaded file.

The prototype reuses the bundle ID of the switched-off prototype (`dev.ranokay.kumoproto.switchoff`), which the user had already turned on, so its Drives arrive on.

## Run

```sh
./build.sh            # makes the assets once (ffmpeg, cwebp), then KumoThumbProto.app into out/ (gitignored)
./proto.sh install    # registers the extension; run again after every build
./proto.sh add a thumbs@example.com
./proto.sh stream     # every extension call
```

| Command | What it does |
|---|---|
| `add <id> <display name>`, `remove <id>`, `domains`, `show <id>` | adds a Drive over a fresh fake cloud, removes one, lists them, prints a cloud's tree |
| `policy <id> thumb\|preview\|bysize:<px>` | which of MEGA's images the extension returns; the other is the fallback when MEGA holds one only |
| `mode <id> <path> ok\|nil\|error:<name>\|delay:<s>\|hang\|global:<name>` | how fetchThumbnails answers for a file: the image, no thumbnail, an error, after a delay, never, or an error for the whole batch |
| `pad <id> on\|off`, `rate <id> <MB/s>` | zero padding after each image as `getThumbnail` leaves it (on by default), and a download speed for contents |
| `version <id> <path> [asset]`, `touch <id> <path>`, `rename <id> <path> <name>` | a new version on the fake MEGA (new content version), or a metadata-only change, followed by a working-set signal |
| `download <id> <path>`, `evict <id> <path>` | `requestDownloadForItem` and `evictItem` |
| `logs`, `stream`, `ext-pid`, `evaluate`, `dump`, `storage` | logs and system state |

`finder.py <window id> shot|view|open|select|back|rows|find` drives one background Finder window through cua-driver's accessibility tree.

The fake cloud holds `Photos/` (24 landscape photos and a portrait), `Formats/` (a PNG with transparency, a file with the webclient's WebP images, files with only a thumbnail, only a preview or neither, HEIC, PDF, MOV, text and Word files), `Answers/` (one file per way of answering), `Global error/`, `Big/` (a 57 MB photo and a 203 MB video) and `Many/` (400 photos).

## The run

- macOS 27.2 (26B5091g), MacOSX27.0 SDK. One run on 2026-10-23 from 21:51 to 22:06, and on 2026-10-24 from 02:10 to 02:28 local time.
- Finder was driven through cua-driver in one background window, and the user pressed Space for the Quick Look check. The run's own mistakes: five early attempts to open Finder at a folder ran late, opened five extra Finder windows and brought Finder to the front. One of them downloaded `Photos/photo-01.jpg` and listed `Answers/`. The windows were closed by 22:06.
- The shell running the run couldn't read any Drive's folder, this one or Google Drive's: every `ls` failed with `EINTR` ("Interrupted system call"). So `qlmanage` couldn't be used, and Finder made every request.
- Evidence in `evidence/`: screenshots and `ext-stream.log`, every extension call with times. Batch numbers restart when the extension restarts.

## What the prototype showed (macOS 27.2)

### When Finder asks, and at what size

- Every request named 2048 x 2048, in list, icon (64 and 512 px icons) and gallery views alike ([log](evidence/ext-stream.log)). The system asked once per item and content version and drew that image at every size. Switching a folder to 512 px icons asked nothing new.
- Only Finder showing an item asks. Listing `Formats/` with `requestDownloadForItem` fetched no thumbnail in 20 s, so listing every folder (ADR-0016) costs none.
- Opening `Photos/` asked for all 25 items in batches of 10 within a second ([screenshot](evidence/01-photos-list.png)). Opening `Many/` asked for 72 of 400, the 27 visible rows plus about two screens below ([screenshot](evidence/10-many-list.png)).
- Paging down quickly through `Many/` with 2 s answers kept at most 4 batches of 10 in flight and cancelled 8 of them, each about 2 s after it started, as the next pages scrolled in ([log](evidence/ext-stream.log), 02:19:22 to 02:19:30).
- List view didn't ask for `notes.txt`; icon view did ([screenshot](evidence/03-formats-icon.png)). Folders were never asked for.

### What Finder draws

- JPEG, PNG with transparency and WebP were all drawn, each padded with zeros to a multiple of 16 bytes as `getThumbnail` leaves it ([screenshot](evidence/02-formats-list.png), [icon view](evidence/03-formats-icon.png)).
- MEGA's 200 px thumbnail is a square crop and turns blurry at large icon sizes. The preview keeps the picture's shape and stays sharp at 512 px icons ([thumbnail](evidence/12-b-photos-icon-512-thumb.png), [preview](evidence/13-a-photos-icon-512-preview.png)).
- No thumbnail, any error, a whole-batch error and an unanswered request all showed the file type's generic icon, with no alert ([screenshot](evidence/05-answers-list-8s.png), [whole-batch error](evidence/08-global-error.png)).
- A downloaded file gets the system's own image of its content, with no call to the extension (`cannot-sync.jpg` in [this screenshot](evidence/07-answers-icon.png)).

### When the system asks again

- **No thumbnail is final.** After `nil` data with a `nil` error, the system never asked again for that content version: not on reopening the folder, in another view, after the file was downloaded and its download removed, or four hours later ([screenshot](evidence/22-formats-neither-evicted-icon.png)).
- **Errors aren't cached by the system, but stick in Finder.** `serverUnreachable`, `notAuthenticated`, `insufficientQuota` and a Cocoa error were asked again when a view Finder hadn't drawn them in needed them, such as switching to icon view ([log](evidence/ext-stream.log), 02:12:34). Reopening the folder, even four hours later, asked nothing, and list view and the gallery strip went on showing the generic icon for files icon view had since drawn ([screenshot](evidence/19-answers-list-later.png)). A whole-batch error behaved the same ([screenshot](evidence/09-global-error-retried.png)).
- **A new content version asks again** within a second while the file is on screen. A metadata-only change, such as a new metadata version, asked nothing ([log](evidence/ext-stream.log), 02:12:05 to 02:12:14).
- **After Remove Download**, the system asked the extension again in the next view that drew the file. Finder's open view kept the image it had made from the downloaded content ([icon view](evidence/20-photos-after-evict.png); the list view's request is in the log at 02:26:45).

### Slow answers

- The system waited for an answer 42.7 s and 290 s without cancelling. It cancelled when Finder stopped needing the images: on leaving the folder, on switching view, on scrolling the rows away. The headers' "a few tens seconds" wasn't enforced ([log](evidence/ext-stream.log), 22:05:32 to 22:06:15 and 02:12:34 to 02:17:24).
- When a batch was cancelled, the errors it had already returned were asked again in the next batch, and its no-thumbnail answer wasn't (batch 7 at 22:05:32).

### Previews download the whole file

- The preview pane and gallery view downloaded the selected Placeholder with `fetchContents`, whole, as a file viewer request from Finder, though the extension implements `fetchPartialContents`: a 372 KB photo in 13 ms, the 203 MB video in 41.6 s at 5 MB/s ([log](evidence/ext-stream.log), 22:05:27 and 02:22:26).
- Quick Look's Space-bar panel did the same. With the preview pane hidden, the user selected `Big/big-photo.jpg` and pressed Space, and Finder fetched all 57 MB with `fetchContents` in 11.7 s at 5 MB/s ([log](evidence/ext-stream.log), 02:36:05).
- While the video downloaded, gallery view showed a spinner, not MEGA's preview ([screenshot](evidence/15-big-gallery-downloading.png)). Its strip went on showing MEGA's preview after the download ([screenshot](evidence/16-big-gallery-done.png)).
- A downloaded file can't have its download removed while gallery view shows it: `evictItem` failed with `EBUSY`.

## Not observed

- Column view's preview column, and what a photo's preview shows while it downloads.
- Whether thumbnails, and the cached "no thumbnail", survive a Finder relaunch, a logout or a restart.
- Any client other than Finder, such as open panels or Spotlight's results.
- macOS 26 behaviour. This Mac runs macOS 27.2.
