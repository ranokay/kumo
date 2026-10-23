#!/bin/zsh
# PROTOTYPE build: compiles the host app and the File Provider extension with swiftc, writes their
# Info.plists with the chosen variant's names, and signs both with the Personal Team.
#
#   ./build.sh split      Kumo Proto.app; every name source differs, to see which one Finder reads
#   ./build.sh shipping   Kumo.app; every name is "Kumo"
#   ./build.sh dev        Kumo Dev.app; every name is "Kumo Dev"
set -euo pipefail
ROOT=${0:A:h}; SRC=$ROOT/src; OUT=$ROOT/out
ID=E82CC46CB70543AAEFC13F8486AEC65CCD38D8B3   # Apple Development: apple@ranokay.com
BUNDLE=dev.ranokay.kumoproto.labels
GROUP=2W2K6387KJ.group.$BUNDLE
EXEC=KumoLabelsProto   # never shown to the user, so a label with this text came from the executable

case ${1:-} in
split)    FILE="Kumo Proto"; NAME=KumoBundleName; DISPLAY="Kumo Display Name"; EXT_DISPLAY="Kumo Ext Display" ;;
shipping) FILE=Kumo; NAME=Kumo; DISPLAY=Kumo; EXT_DISPLAY=Kumo ;;
dev)      FILE="Kumo Dev"; NAME="Kumo Dev"; DISPLAY="Kumo Dev"; EXT_DISPLAY="Kumo Dev" ;;
*) echo "usage: build.sh split | shipping | dev"; exit 2 ;;
esac

APP="$OUT/$FILE.app"; EXT="$APP/Contents/PlugIns/KumoLabelsExt.appex"
SWIFTC=(xcrun -sdk macosx swiftc -target arm64-apple-macos26.0)

rm -rf $OUT; mkdir -p $OUT/gen "$APP/Contents/MacOS" "$EXT/Contents/MacOS"
$SWIFTC -module-name KumoLabelsExt -parse-as-library -application-extension $SRC/Ext.swift \
  -framework FileProvider -Xlinker -e -Xlinker _NSExtensionMain -o "$EXT/Contents/MacOS/KumoLabelsExt"
$SWIFTC -module-name $EXEC $SRC/app/main.swift -framework FileProvider -o "$APP/Contents/MacOS/$EXEC"

cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$BUNDLE</string>
<key>CFBundleExecutable</key><string>$EXEC</string>
<key>CFBundleName</key><string>$NAME</string>
<key>CFBundleDisplayName</key><string>$DISPLAY</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
PL

cat > "$EXT/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$BUNDLE.ext</string>
<key>CFBundleExecutable</key><string>KumoLabelsExt</string>
<key>CFBundleName</key><string>KumoLabelsExt</string>
<key>CFBundleDisplayName</key><string>$EXT_DISPLAY</string>
<key>CFBundlePackageType</key><string>XPC!</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>NSExtension</key><dict>
  <key>NSExtensionPointIdentifier</key><string>com.apple.fileprovider-nonui</string>
  <key>NSExtensionPrincipalClass</key><string>KumoLabelsExt.Ext</string>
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
codesign -f -s $ID -o runtime --timestamp=none --entitlements $OUT/gen/sandbox.entitlements "$EXT"
codesign -f -s $ID -o runtime --timestamp=none --entitlements $OUT/gen/sandbox.entitlements "$APP"
codesign -dv "$APP" 2>&1 | grep -E 'Identifier|TeamIdentifier'
echo "built $APP"
