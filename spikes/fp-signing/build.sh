#!/bin/zsh
# usage: build.sh <variant: adhoc|team>
set -euo pipefail
V=$1; ROOT=${0:A:h}; OUT=$ROOT/out-$V; TEAM=2W2K6387KJ
BID=dev.ranokay.fpspike.$V; GROUP=$TEAM.group.dev.ranokay.fpspike.$V
ID=$([[ $V == team ]] && echo E82CC46CB70543AAEFC13F8486AEC65CCD38D8B3 || printf %s -)
APP=$OUT/FPSpike-$V.app; EXT=$APP/Contents/PlugIns/FPSpikeExt.appex
rm -rf $OUT; mkdir -p $APP/Contents/MacOS $EXT/Contents/MacOS
xcrun -sdk macosx swiftc -module-name FPSpikeExt -parse-as-library -application-extension -target arm64-apple-macos15.0 \
  $ROOT/src/Ext.swift -framework FileProvider -Xlinker -e -Xlinker _NSExtensionMain -o $EXT/Contents/MacOS/FPSpikeExt
xcrun -sdk macosx swiftc -module-name FPSpike -target arm64-apple-macos15.0 $ROOT/src/main.swift -framework FileProvider \
  -o $APP/Contents/MacOS/FPSpike
plutil -create xml1 $APP/Contents/Info.plist
for kv in "CFBundleIdentifier=$BID" CFBundleExecutable=FPSpike CFBundleName=FPSpike CFBundlePackageType=APPL \
          CFBundleVersion=1 CFBundleShortVersionString=1.0 LSMinimumSystemVersion=15.0; do
  plutil -insert ${kv%%=*} -string ${kv#*=} $APP/Contents/Info.plist; done
plutil -insert LSUIElement -bool YES $APP/Contents/Info.plist
P=$EXT/Contents/Info.plist; plutil -create xml1 $P
for kv in "CFBundleIdentifier=$BID.ext" CFBundleExecutable=FPSpikeExt CFBundleName=FPSpikeExt "CFBundlePackageType=XPC!" \
          CFBundleVersion=1 CFBundleShortVersionString=1.0 LSMinimumSystemVersion=15.0; do
  plutil -insert ${kv%%=*} -string ${kv#*=} $P; done
plutil -insert NSExtension -dictionary $P
plutil -insert NSExtension.NSExtensionPointIdentifier -string com.apple.fileprovider-nonui $P
plutil -insert NSExtension.NSExtensionPrincipalClass -string FPSpikeExt.Ext $P
plutil -insert NSExtension.NSExtensionFileProviderDocumentGroup -string $GROUP $P
plutil -insert NSExtension.NSExtensionFileProviderSupportsEnumeration -bool YES $P
plutil -insert NSExtension.NSExtensionFileProviderReplicatedExtension -bool YES $P
for t in ext app; do
  cat > $OUT/$t.entitlements <<ENT
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>com.apple.security.app-sandbox</key><true/>
<key>com.apple.security.application-groups</key><array><string>$GROUP</string></array>
</dict></plist>
ENT
done
codesign -f -s $ID -o runtime --timestamp=none --entitlements $OUT/ext.entitlements $EXT
codesign -f -s $ID -o runtime --timestamp=none --entitlements $OUT/app.entitlements $APP
codesign -dv $APP 2>&1 | grep -E 'Identifier|TeamIdentifier|Signature'
