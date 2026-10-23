#!/bin/zsh
# Builds MegaSpike in release mode and signs it sandboxed with the Personal Team identity.
# MEGA_SDK=cmake links the CMake and vcpkg build from build-cmake.sh and writes out-cli-cmake/.
set -euo pipefail
ROOT=${0:A:h}; TEAM=2W2K6387KJ
VARIANT=${MEGA_SDK:+-$MEGA_SDK}; OUT=$ROOT/out-cli$VARIANT; SCRATCH=(--scratch-path $ROOT/.build$VARIANT)
BID=dev.ranokay.kumo.megaspike; GROUP=$TEAM.group.$BID
ID=E82CC46CB70543AAEFC13F8486AEC65CCD38D8B3
cd $ROOT
time xcrun swift build -c release $SCRATCH --product MegaSpike
rm -rf $OUT; mkdir -p $OUT
cp "$(xcrun swift build -c release $SCRATCH --show-bin-path)/MegaSpike" $OUT/MegaSpike
cat > $OUT/MegaSpike.entitlements <<ENT
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>com.apple.security.app-sandbox</key><true/>
<key>com.apple.security.network.client</key><true/>
<key>com.apple.security.network.server</key><true/>
<key>com.apple.security.application-groups</key><array><string>$GROUP</string></array>
</dict></plist>
ENT
echo "unstripped: $(stat -f %z $OUT/MegaSpike) bytes"
strip -x $OUT/MegaSpike
echo "stripped:   $(stat -f %z $OUT/MegaSpike) bytes"
codesign -f -s $ID -i $BID -o runtime --timestamp=none --entitlements $OUT/MegaSpike.entitlements $OUT/MegaSpike
codesign -dv $OUT/MegaSpike 2>&1 | grep -E 'Identifier|TeamIdentifier|Signature'
echo "linked:"; otool -L $OUT/MegaSpike | tail -n +2
