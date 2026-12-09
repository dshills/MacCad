#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -z "${MACCAD_TEST_SCRATCH:-}" ]]; then
    exec python3 Scripts/with-maccad-scratch.py "$PWD/Scripts/test-maccad.sh" "$@"
fi

python3 Scripts/prune-build-cache.py || printf 'MacCad cache cleanup could not run.\n' >&2
Scripts/build-occt.sh --ensure
(
    occt="$PWD/.build/occt/install"
    probe="$MACCAD_TEST_SCRATCH/occt-surface-adaptor"
    xcrun clang++ -std=c++17 -arch arm64 -mmacosx-version-min=15.0 \
        -isystem "$occt/include" -L"$occt/lib" \
        -Xlinker -rpath -Xlinker "$occt/lib" \
        Tests/MacCadHarness/OCCTSurfaceAdaptor.cpp -lTKG3d -lTKMath -lTKernel -o "$probe"
    "$probe"
)
exec xcodebuild test -project MacCad.xcodeproj -scheme MacCad -configuration Debug \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$PWD/.build/DerivedData" \
    "$@"
