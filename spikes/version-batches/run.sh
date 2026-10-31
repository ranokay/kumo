#!/usr/bin/env bash
# Runs MEASURE-1: 20 new Versions with versioning on and 20 with it off against
# one test Account, printing each pair's batch count and gap. Builds the cached
# MEGA SDK first, then a standalone test bundle with its own KumoMega target, so
# it never touches Kumo's own targets or gates.
set -euo pipefail
spike="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$spike/../.." && pwd)"

"$repo/scripts/build-mega-sdk.sh"

cd "$spike"
rm -rf build VersionBatches.xcodeproj
xcodegen generate
mkdir -p out
stamp="$(date -u +%Y-%m-%dT%H-%M-%SZ)"
log="out/version-batches-$stamp.txt"
xcodebuild -project VersionBatches.xcodeproj -scheme version-batches \
  -configuration Debug -derivedDataPath build -destination 'platform=macOS' \
  test 2>&1 | tee "$log"
grep -E '^(versioning=|summary )' "$log" >"out/results-$stamp.txt"
cat "out/results-$stamp.txt"
