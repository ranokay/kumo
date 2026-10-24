# What thumbnails Finder shows for a Drive's Placeholders

Tested on 2026-10-23 and 2026-10-24 on macOS 27.2 (26B5091g) with the throwaway prototype in `prototypes/fp-thumbnails/` on the branch `prototype/fp-thumbnails`. The prototype is a Personal Team signed Drive over a fake cloud with no MEGA. It implements `NSFileProviderThumbnailing` and `NSFileProviderPartialContentFetching` and logs every call. Each file's MEGA images carry a band naming them, so a screenshot shows which image Finder drew. Finder was driven through its accessibility tree in one background window, and the user pressed Space for the Quick Look check. Each result comes from one run on one Mac. The branch's README has the steps, logs and screenshots. What Kumo does is decided in [What thumbnails does Finder show for Placeholders?](https://github.com/ranokay/kumo/issues/41). What MEGA keeps for a file is in [What thumbnails does MEGA keep for a file, and how does the SDK make and fetch them?](https://github.com/ranokay/kumo/issues/39).

## When Finder asks, and at what size

- Every `fetchThumbnails` call named 2048 x 2048, in list, icon and gallery views and at 64 and 512 px icons. The system asks once per item and content version, and Finder draws that image at every size. Larger icons asked nothing new.
- Only Finder drawing an item asks. Listing a folder with `requestDownloadForItem` fetched no thumbnails.
- Opening a folder asks for the visible items plus about two screens more: 72 of 400 for 27 visible rows. Calls hold 10 items each, at most 4 at once. Scrolling away cancels calls for rows no longer needed.
- List view doesn't ask for plain text files, and icon view does. Folders are never asked for.

## What Finder draws

- JPEG, PNG with transparency and WebP all draw, with zero padding after them as the SDK's `getThumbnail` leaves it.
- MEGA's 200 px thumbnail is a square crop and blurry at large icon sizes. Its 1000 px preview keeps the picture's shape and stays sharp at 512 px icons.
- No thumbnail, an error for one item, an error for the whole call and an unanswered call all show the file type's generic icon, with no alert.
- A downloaded file gets an image the system makes from its content, without asking the extension.

## When the system asks again

- A `nil` image with a `nil` error is final for that content version. The system never asked again: not in another view, not after the file was downloaded and its download removed, not four hours later.
- The system doesn't cache errors, but Finder does. A view that hadn't drawn the item asked again, such as switching to icon view. Reopening the folder asked nothing, even four hours later, and list view went on showing the generic icon for files icon view had since drawn. An error passed to the final completion handler behaves the same.
- A new content version asks again within a second if the item is on screen. A metadata-only change asks nothing.
- After Remove Download, the next view that draws the Placeholder asks the extension again. The system keeps no image of its own from the download.

## Slow answers

- The system waited 42.7 s for one answer and 290 s for another without cancelling, so the headers' "a few tens seconds" isn't enforced. It cancels when Finder stops needing the image: leaving the folder, switching view, scrolling the rows away.
- When a call is cancelled, the errors it had already returned are asked for again in the next call. Its `nil` answers aren't.

## Previews download the whole file

- Finder's preview pane, gallery view and Quick Look's Space-bar panel download the selected Placeholder whole with `fetchContents`, as a file viewer request from Finder, though the extension implements `fetchPartialContents`. They fetched a 372 KB photo, a 57 MB photo in 11.7 s and a 203 MB video in 41.6 s at 5 MB/s.
- While the video downloaded, gallery view showed a spinner, not the thumbnail.
- A file can't have its download removed while gallery view shows it: `evictItem` fails with `EBUSY`.

## Not observed

- Column view's preview column, and what a photo's preview shows while it downloads.
- Whether thumbnails and cached `nil` answers survive a Finder relaunch, a logout or a restart.
- Clients other than Finder, such as open panels.
- Whether MEGA counts image fetches against the Download limit.
- macOS 26.
