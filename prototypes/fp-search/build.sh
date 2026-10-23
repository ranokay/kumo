#!/bin/zsh
# PROTOTYPE build: compiles the host app and the File Provider extension with swiftc, writes their
# Info.plists, and signs both with the Personal Team. The bundle ID is the switched-off prototype's, which the
# user has already turned on, so new Drives arrive on without a trip to Finder's Enable button.
set -euo pipefail
ROOT=${0:A:h}; SRC=$ROOT/src
ID=E82CC46CB70543AAEFC13F8486AEC65CCD38D8B3   # Apple Development: apple@ranokay.com
BUNDLE=dev.ranokay.kumoproto.switchoff; NAME=KumoSearchProto; OUT=$ROOT/out
GROUP=2W2K6387KJ.group.$BUNDLE
APP=$OUT/$NAME.app; EXT=$APP/Contents/PlugIns/KumoSearchExt.appex
SWIFTC=(xcrun -sdk macosx swiftc -target arm64-apple-macos26.0)

rm -rf $OUT; mkdir -p $OUT/gen $APP/Contents/MacOS $EXT/Contents/MacOS
$SWIFTC -module-name KumoSearchExt -parse-as-library -application-extension $SRC/Model.swift $SRC/Ext.swift \
  -framework FileProvider -Xlinker -e -Xlinker _NSExtensionMain -o $EXT/Contents/MacOS/KumoSearchExt
$SWIFTC -module-name KumoSearchProto $SRC/Model.swift $SRC/app/main.swift -framework FileProvider -o $APP/Contents/MacOS/KumoSearchProto

cat > $APP/Contents/Info.plist <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$BUNDLE</string>
<key>CFBundleExecutable</key><string>KumoSearchProto</string>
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
<key>CFBundleExecutable</key><string>KumoSearchExt</string>
<key>CFBundleName</key><string>KumoSearchExt</string>
<key>CFBundlePackageType</key><string>XPC!</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>NSExtension</key><dict>
  <key>NSExtensionPointIdentifier</key><string>com.apple.fileprovider-nonui</string>
  <key>NSExtensionPrincipalClass</key><string>KumoSearchExt.Ext</string>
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
# The app also gets read access to ~/Library/CloudStorage/, so it can list its own Drives' folders (`walk`).
cat > $OUT/gen/app.entitlements <<ENT
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>com.apple.security.app-sandbox</key><true/>
<key>com.apple.security.application-groups</key><array><string>$GROUP</string></array>
<key>com.apple.security.temporary-exception.files.home-relative-path.read-only</key><array><string>/Library/CloudStorage/</string></array>
</dict></plist>
ENT
codesign -f -s $ID -o runtime --timestamp=none --entitlements $OUT/gen/sandbox.entitlements $EXT
codesign -f -s $ID -o runtime --timestamp=none --entitlements $OUT/gen/app.entitlements $APP
codesign -dv $APP 2>&1 | grep -E 'Identifier|TeamIdentifier'
