# Test samples for the graphics processor

The files here are real samples of every kind the processor claims (GFX-1,
GFX-6). Tests stage them as extensionless clones, the way the app's upload
staging folder holds them, and pass the file's real name to the processor.

## Source and licence

`raw.nef` is `20170902_0047.NEF`, a Nikon D70 sample from
[raw.pixls.us](https://raw.pixls.us/). The site publishes its samples under
[CC0](https://creativecommons.org/publicdomain/zero/1.0/), and lists the
exceptions under `?noncc0`; this file is not one of them. It is 5,488,179 bytes
and 3040 by 2014 pixels.

Every other image, the PDF and the video are derived from that sample, so they
carry the same CC0 licence:

| File | Content |
|---|---|
| `photo.jpg` | 1000 by 665, quality 0.8 |
| `photo.png` | 1000 by 665 |
| `photo.heic` | 1000 by 665 |
| `photo.heif` | The HEIC file under its other extension, because macOS ImageIO cannot write HEIF. The container is HEIF either way. |
| `photo.tiff` | 1000 by 665, LZW compressed |
| `photo.gif` | 1000 by 665 |
| `photo.webp` | 1000 by 665, quality 80 |
| `photo.avif` | 1000 by 665 |
| `photo.bmp` | 1000 by 665 |
| `transparent.png` | 1000 by 665 with a 200 by 200 fully transparent corner |
| `page.pdf` | One page, 1000 by 665 |
| `clip.mp4` | 3 seconds of H.264, 640 by 426, made from the photo |
| `notes.txt` | A text file the processor must never render |

## How they were made

The photo content is the sample's QuickLook render at 1000 px, saved as PNG.
The other containers were written from that image with ImageIO (JPEG, PNG,
HEIC, GIF, AVIF, BMP, LZW TIFF, and the transparent PNG, which draws the photo
into an RGBA context and clears a corner), `cwebp` (WebP), `sips -s format pdf`
(PDF) and `ffmpeg` (MP4). The commands ran once; the results are committed so
tests need no network and no encoder.

`raw.nef` is the only file taken from outside this repository. Nothing here is
generated at test time; the large files the research note's deadline and
concurrency measurements use are made at run time and are not committed.
