#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -z "${MACCAD_TEST_SCRATCH:-}" ]]; then
    exec python3 Scripts/with-maccad-scratch.py "$PWD/Scripts/test-maccad.sh" "$@"
fi

python3 Scripts/prune-build-cache.py || printf 'MacCad cache cleanup could not run.\n' >&2
if [[ ! -f .build/occt/install/build-inventory.txt ]]; then
    Scripts/build-occt.sh
fi
exec xcodebuild test -project MacCad.xcodeproj -scheme MacCad -configuration Debug \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$PWD/.build/DerivedData" \
    "$@"
