#!/bin/zsh
# Sets up vendor/sdk: MEGA SDK v10.21.0, patched so its Package.swift builds on macOS
# (see sdk-package.patch), plus the ICU 78.1 headers the SDK includes but macOS does not ship.
set -euo pipefail
ROOT=${0:A:h}; SDK=$ROOT/vendor/sdk
COMMIT=d1c0cb76cb98598d93b9fb0bb89612daeb0fb39c  # tag v10.21.0
ICU_URL=https://github.com/unicode-org/icu/releases/download/release-78.1/icu4c-78.1-sources.tgz
ICU_SHA256=6217f58ca39b23127605cfc6c7e0d3475fe4b0d63157011383d716cb41617886
rm -rf $SDK; mkdir -p $ROOT/vendor
git -c advice.detachedHead=false clone --quiet --depth 1 --branch v10.21.0 https://github.com/meganz/sdk.git $SDK
[[ $(git -C $SDK rev-parse HEAD) == $COMMIT ]] || { echo "v10.21.0 moved"; exit 1; }
git -C $SDK apply $ROOT/sdk-package.patch
DL=$(mktemp -d); trap 'rm -rf $DL' EXIT
curl -sSL -o $DL/icu.tgz $ICU_URL
echo "$ICU_SHA256  $DL/icu.tgz" | shasum -a 256 -c --quiet
mkdir -p $SDK/third_party/icu/unicode
tar -xzf $DL/icu.tgz -C $DL icu/source/common/unicode icu/source/i18n/unicode
cp $DL/icu/source/{common,i18n}/unicode/*.h $SDK/third_party/icu/unicode/
echo "vendor/sdk ready: $(git -C $SDK describe --tags), $(ls $SDK/third_party/icu/unicode | wc -l | tr -d ' ') ICU headers"
