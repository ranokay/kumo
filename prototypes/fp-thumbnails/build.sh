#!/bin/zsh
# PROTOTYPE build: makes the fake cloud's files and MEGA's images once into out/assets, compiles the host app
# and the File Provider extension with swiftc, writes their Info.plists, and signs both with the Personal Team.
# The bundle ID is the switched-off prototype's, which the user has already turned on, so new Drives arrive on.
set -euo pipefail
ROOT=${0:A:h}; SRC=$ROOT/src
ID=E82CC46CB70543AAEFC13F8486AEC65CCD38D8B3   # Apple Development: apple@ranokay.com
BUNDLE=dev.ranokay.kumoproto.switchoff; NAME=KumoThumbProto; OUT=$ROOT/out; ASSETS=$OUT/assets
GROUP=2W2K6387KJ.group.$BUNDLE
APP=$OUT/$NAME.app; EXT=$APP/Contents/PlugIns/KumoThumbExt.appex
SWIFTC=(xcrun -sdk macosx swiftc -target arm64-apple-macos26.0)

if [[ ! -f $ASSETS/done ]]; then
  rm -rf $ASSETS; mkdir -p $ASSETS
  FF=(ffmpeg -hide_banner -loglevel error -y)
  $FF -f lavfi -i testsrc2=size=1280x720:rate=30 -t 10 -c:v h264_videotoolbox -b:v 4M -tag:v avc1 $ASSETS/clip.mov
  # About 200 MB with the index (moov) at the end, as a camera writes it.
  $FF -f lavfi -i testsrc2=size=1920x1080:rate=30 -vf noise=alls=30:allf=t -t 90 -c:v h264_videotoolbox -b:v 18M $ASSETS/big-movie.mp4
  for v in clip.mov big-movie.mp4; do $FF -ss 1 -i $ASSETS/$v -frames:v 1 $ASSETS/${v%.*}.frame.png; done
  $SWIFTC -O $SRC/mkassets.swift -o $OUT/mkassets && $OUT/mkassets $ASSETS
  for k in thumb preview; do cwebp -quiet -q 80 $ASSETS/webclient.$k.png -o $ASSETS/webclient.$k.webp && rm $ASSETS/webclient.$k.png; done
  rm $ASSETS/*.frame.png; touch $ASSETS/done
fi

rm -rf $APP $OUT/gen; mkdir -p $OUT/gen $APP/Contents/MacOS $EXT/Contents/MacOS $EXT/Contents/Resources
$SWIFTC -module-name KumoThumbExt -parse-as-library -application-extension $SRC/Model.swift $SRC/Ext.swift \
  -framework FileProvider -Xlinker -e -Xlinker _NSExtensionMain -o $EXT/Contents/MacOS/KumoThumbExt
$SWIFTC -module-name KumoThumbProto $SRC/Model.swift $SRC/app/main.swift -framework FileProvider -o $APP/Contents/MacOS/KumoThumbProto
cp -c -R $ASSETS $EXT/Contents/Resources/assets && rm $EXT/Contents/Resources/assets/done

cat > $APP/Contents/Info.plist <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$BUNDLE</string>
<key>CFBundleExecutable</key><string>KumoThumbProto</string>
<key>CFBundleName</key><string>$NAME</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
PL

cat > $EXT/Contents/Info.plist <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$BUNDLE.ext</string>
<key>CFBundleExecutable</key><string>KumoThumbExt</string>
<key>CFBundleName</key><string>KumoThumbExt</string>
<key>CFBundlePackageType</key><string>XPC!</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>NSExtension</key><dict>
  <key>NSExtensionPointIdentifier</key><string>com.apple.fileprovider-nonui</string>
  <key>NSExtensionPrincipalClass</key><string>KumoThumbExt.Ext</string>
  <key>NSExtensionFileProviderDocumentGroup</key><string>$GROUP</string>
  <key>NSExtensionFileProviderSupportsEnumeration</key><true/>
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
codesign -dv $APP 2>&1 | grep -E 'Identifier|TeamIdentifier'
