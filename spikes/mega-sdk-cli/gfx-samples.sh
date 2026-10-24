#!/bin/zsh
# Makes the graphics processor samples in the sandboxed tool's group container, where it can read them.
# usage: gfx-samples.sh [directory]   (defaults to the spike's samples directory)
# The JPEG, HEIC, video and PDF are synthetic. The RAW file is a freely licensed Canon EOS M200 sample
# from raw.pixls.us, which the sandboxed tool can't fetch itself. Its per-file license wasn't checked.
set -euo pipefail
G="$HOME/Library/Group Containers/2W2K6387KJ.group.dev.ranokay.kumo.megaspike/megaspike"
SPIKE=${0:A:h}
OUT=${1:-$G/samples}
TOOLS=$(mktemp -d)
mkdir -p "$OUT"
cd "$OUT"

# 24 MP grey noise, which compresses like a photo; 4032x3024 for the phone photo.
ffmpeg -hide_banner -loglevel error -f lavfi -i "color=c=gray:s=6000x4000,noise=alls=40:allf=t+u" -frames:v 1 -q:v 2 -y big-photo.jpg
ffmpeg -hide_banner -loglevel error -f lavfi -i "color=c=gray:s=4032x3024,noise=alls=40:allf=t+u" -frames:v 1 -q:v 2 -y phone-photo.jpg
sips -s format heic phone-photo.jpg --out phone-photo.heic >/dev/null
ffmpeg -hide_banner -loglevel error -f lavfi -i "color=c=gray:s=120x90" -frames:v 1 -y small-120x90.jpg

# 10 s of a 4K test pattern at 20 Mbit/s.
ffmpeg -hide_banner -loglevel error -f lavfi -i "testsrc2=size=3840x2160:rate=30" -t 10 -c:v libx264 -b:v 20M -pix_fmt yuv420p -preset veryfast -y clip-4k.mp4

# Five A4 pages, with phone-photo.jpg on the first.
xcrun swiftc -O "$SPIKE/make-pdf.swift" -o "$TOOLS/make-pdf" 2>/dev/null
"$TOOLS/make-pdf" "$OUT/five-page.pdf" "$OUT/phone-photo.jpg"

# Camera RAW: a real 6000x4000 Canon CR3. The URL redirects, so curl follows it.
curl -sSL --max-time 300 -o sample.CR3 "https://raw.pixls.us/data/Canon/Canon%20EOS%20M200/_MG_2231.CR3"

printf 'Kumo research baseline, not an image.\n' > baseline.txt
rm -rf "$TOOLS"
ls -l "$OUT"
