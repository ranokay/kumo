#!/bin/zsh
# PROTOTYPE build: compiles the host app, the File Provider extension and the build tool
# with swiftc, writes the Info.plists and badge icons, and signs with the Personal Team.
set -euo pipefail
ROOT=${0:A:h}; SRC=$ROOT/src; OUT=$ROOT/out
ID=E82CC46CB70543AAEFC13F8486AEC65CCD38D8B3   # Apple Development: apple@ranokay.com
GROUP=2W2K6387KJ.group.dev.ranokay.kumoproto.badges
APP=$OUT/KumoBadgesProto.app; EXT=$APP/Contents/PlugIns/KumoBadgesExt.appex
SWIFTC=(xcrun -sdk macosx swiftc -target arm64-apple-macos26.0)

rm -rf $OUT; mkdir -p $OUT/gen $APP/Contents/MacOS $APP/Contents/Resources $EXT/Contents/MacOS
$SWIFTC -module-name Tool $SRC/Model.swift $SRC/Spec.swift $SRC/tool/main.swift -o $OUT/tool
$OUT/tool $OUT/gen
$SWIFTC -module-name KumoBadgesExt -parse-as-library -application-extension $SRC/Model.swift $SRC/Spec.swift $SRC/Ext.swift \
  -framework FileProvider -Xlinker -e -Xlinker _NSExtensionMain -o $EXT/Contents/MacOS/KumoBadgesExt
$SWIFTC -module-name KumoBadgesProto $SRC/Model.swift $SRC/app/main.swift -framework FileProvider -o $APP/Contents/MacOS/KumoBadgesProto
cp $OUT/gen/AppInfo.plist $APP/Contents/Info.plist
cp $OUT/gen/ExtInfo.plist $EXT/Contents/Info.plist
cp $OUT/gen/badges/*.icns $APP/Contents/Resources/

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
