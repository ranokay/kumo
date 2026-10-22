#!/bin/zsh
# usage: build.sh <variant: a|b|a-kag|a-appid> [build tag]
# Builds KCSpike.app into out/<variant>/ and signs it sandboxed with the Personal Team identity,
# without a provisioning profile. The build tag lands in BuildTag.swift, so a new tag is a code
# change that gives the binary a new cdhash.
set -euo pipefail
V=$1; TAG=${2:-1}; ROOT=${0:A:h}; OUT=$ROOT/out/$V
ID=E82CC46CB70543AAEFC13F8486AEC65CCD38D8B3
case $V in
  a|a-kag|a-appid) BID=dev.ranokay.kcspike ;;
  b) BID=dev.ranokay.kcspike.dev ;;
  *) echo "unknown variant $V" >&2; exit 2 ;;
esac
APP=$OUT/KCSpike.app
rm -rf $OUT; mkdir -p $APP/Contents/MacOS
print -r -- "let buildTag = \"$TAG\"" > $OUT/BuildTag.swift
# -suppress-warnings hides the deprecations of kSecUseAuthenticationUI and SecKeychainSetUserInteractionAllowed.
xcrun -sdk macosx swiftc -module-name KCSpike -target arm64-apple-macos15.0 -suppress-warnings -framework LocalAuthentication \
  $ROOT/src/main.swift $OUT/BuildTag.swift -o $APP/Contents/MacOS/KCSpike
plutil -create xml1 $APP/Contents/Info.plist
for kv in "CFBundleIdentifier=$BID" CFBundleExecutable=KCSpike CFBundleName=KCSpike CFBundlePackageType=APPL \
          CFBundleVersion=$TAG CFBundleShortVersionString=1.0 LSMinimumSystemVersion=15.0; do
  plutil -insert ${kv%%=*} -string ${kv#*=} $APP/Contents/Info.plist; done
plutil -insert LSUIElement -bool YES $APP/Contents/Info.plist
codesign -f -s $ID -o runtime --timestamp=none --entitlements $ROOT/entitlements/$V.entitlements $APP
codesign -dvvv $APP 2>&1 | grep -E '^(Identifier|TeamIdentifier|CDHash)='
