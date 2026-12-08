#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ ! -f .build/occt/install/build-inventory.txt ]]; then
    Scripts/build-occt.sh
fi
exec xcodebuild test -project MacCad.xcodeproj -scheme MacCad -configuration Debug \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$PWD/.build/DerivedData" \
    "$@"
