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

focused=false
parallel_setting=
has_worker_count=false
expect_parallel_setting=false
for argument in "$@"; do
    if $expect_parallel_setting; then
        parallel_setting="$argument"
        expect_parallel_setting=false
        continue
    fi
    case "$argument" in
        -only-testing|-only-testing:*) focused=true ;;
        -parallel-testing-enabled) expect_parallel_setting=true ;;
        -parallel-testing-worker-count|-maximum-parallel-testing-workers) has_worker_count=true ;;
    esac
done
if ! $focused; then
    # Hosting multiple app instances should not take over the desktop.
    export TEST_RUNNER_MACCAD_BACKGROUND_TESTS="${MACCAD_BACKGROUND_TESTS:-1}"
    if [[ "$parallel_setting" != NO ]] && ! $has_worker_count; then
        # Each worker hosts a separate app and OCCT kernel. Leave headroom for
        # the interactive app and keep the smaller pool on memory-limited Macs.
        workers=2
        cores=$(sysctl -n hw.perflevel0.physicalcpu 2>/dev/null || echo 0)
        memory=$(sysctl -n hw.memsize 2>/dev/null || echo 0)
        if (( memory >= 48 * 1024 * 1024 * 1024 && cores >= 10 )); then
            workers=10
        elif (( memory >= 32 * 1024 * 1024 * 1024 && cores >= 6 )); then
            workers=$(( cores >= 10 ? 5 : cores / 2 ))
        fi
        set -- -parallel-testing-worker-count "$workers" "$@"
    fi
    if [[ -z "$parallel_setting" ]] && ! $expect_parallel_setting; then
        set -- -parallel-testing-enabled YES "$@"
    fi
fi

derived="$PWD/.build/DerivedData"
if $focused && [[ "${MACCAD_BACKGROUND_TESTS:-}" == 1 ]]; then
    # Xcode temporarily removes the bundle signature while relinking. Keep
    # background test hosts away from the app a developer can open in the Dock.
    derived="$PWD/.build/DerivedData-Background"
fi

exec xcodebuild test -project MacCad.xcodeproj -scheme MacCad -configuration Debug \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$derived" \
    "$@"
