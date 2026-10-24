#!/bin/zsh
# PROTOTYPE build: makes the fake cloud's files once into out/assets, compiles the host app, the File Provider
# extension and a probe with swiftc, writes the Info.plists, and signs everything with the Personal Team.
# The bundle ID is the switched-off prototype's, which the user has already turned on, so new Drives arrive on.
set -euo pipefail
ROOT=${0:A:h}; SRC=$ROOT/src
ID=E82CC46CB70543AAEFC13F8486AEC65CCD38D8B3   # Apple Development: apple@ranokay.com
BUNDLE=dev.ranokay.kumoproto.switchoff; NAME=KumoPartialProto; OUT=$ROOT/out; ASSETS=$OUT/assets
GROUP=2W2K6387KJ.group.$BUNDLE
APP=$OUT/$NAME.app; EXT=$APP/Contents/PlugIns/KumoPartialExt.appex
SWIFTC=(xcrun -sdk macosx swiftc -target arm64-apple-macos26.0)

if [[ ! -f $ASSETS/done ]]; then
  rm -rf $ASSETS; mkdir -p $ASSETS
  FF=(ffmpeg -hide_banner -loglevel error -y)
  TONE=(-f lavfi -i sine=frequency=440:sample_rate=48000)
  # About 600 MB, like the test account's video, with the index (moov) at the end, as a camera writes it.
  $FF -f lavfi -i testsrc2=size=1920x1080:rate=30 $TONE -vf noise=all_strength=30:all_flags=t -t 240 \
    -c:v h264_videotoolbox -b:v 20M -tag:v avc1 -c:a aac -b:a 128k $ASSETS/camera.mov
  # About 180 MB with the index at the start, as a file made for the web is written.
  $FF -f lavfi -i testsrc2=size=1920x1080:rate=30 $TONE -vf noise=all_strength=30:all_flags=t -t 120 \
    -c:v h264_videotoolbox -b:v 12M -c:a aac -b:a 128k -movflags +faststart $ASSETS/web.mp4
  $FF -f lavfi -i testsrc2=size=1280x720:rate=30 $TONE -t 10 -c:v h264_videotoolbox -b:v 4M -tag:v avc1 -c:a aac $ASSETS/clip.mov
  # A 200 MB zip whose index is at the end, and 256 MB of noise for cat and dd.
  mkdir -p $OUT/zip && for i in 1 2 3 4; do head -c 52428800 /dev/urandom > $OUT/zip/part-$i.bin; done
  (cd $OUT/zip && zip -q -0 $ASSETS/archive.zip part-*.bin) && rm -rf $OUT/zip
  head -c 268435456 /dev/urandom > $ASSETS/blob.bin
  touch $ASSETS/done
fi

rm -rf $APP $OUT/gen; mkdir -p $OUT/gen $APP/Contents/MacOS $EXT/Contents/MacOS $EXT/Contents/Resources
$SWIFTC -module-name KumoPartialExt -parse-as-library -application-extension $SRC/Model.swift $SRC/Ext.swift \
  -framework FileProvider -Xlinker -e -Xlinker _NSExtensionMain -o $EXT/Contents/MacOS/KumoPartialExt
$SWIFTC -module-name KumoPartialProto $SRC/Model.swift $SRC/app/main.swift -framework FileProvider -o $APP/Contents/MacOS/KumoPartialProto
$SWIFTC -O $SRC/probe/main.swift -o $OUT/probe
cp -c -R $ASSETS $EXT/Contents/Resources/assets && rm $EXT/Contents/Resources/assets/done

cat > $APP/Contents/Info.plist <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$BUNDLE</string>
<key>CFBundleExecutable</key><string>$NAME</string>
<key>CFBundleName</key><string>$NAME</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
PL

# 8 download slots per Drive, as ADR-0013 sets for Kumo.
cat > $EXT/Contents/Info.plist <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$BUNDLE.ext</string>
<key>CFBundleExecutable</key><string>KumoPartialExt</string>
<key>CFBundleName</key><string>KumoPartialExt</string>
<key>CFBundlePackageType</key><string>XPC!</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>NSExtension</key><dict>
  <key>NSExtensionPointIdentifier</key><string>com.apple.fileprovider-nonui</string>
  <key>NSExtensionPrincipalClass</key><string>KumoPartialExt.Ext</string>
  <key>NSExtensionFileProviderDocumentGroup</key><string>$GROUP</string>
  <key>NSExtensionFileProviderSupportsEnumeration</key><true/>
  <key>NSExtensionFileProviderDownloadPipelineDepth</key><integer>8</integer>
</dict>
</dict></plist>
PL

cat > $OUT/gen/sandbox.entitlements <<ENT
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>com.apple.security.app-sandbox</key><true/>
<key>com.apple.security.application-groups</key><array><string>$GROUP</string></array>
</dict></plist>
ENT
codesign -f -s $ID -o runtime --timestamp=none --entitlements $OUT/gen/sandbox.entitlements $EXT
codesign -f -s $ID -o runtime --timestamp=none --entitlements $OUT/gen/sandbox.entitlements $APP
codesign -f -s $ID --timestamp=none $OUT/probe
codesign -dv $APP 2>&1 | grep -E 'Identifier|TeamIdentifier'
