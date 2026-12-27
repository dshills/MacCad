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
    source_file=Tests/MacCadHarness/OCCTSurfaceAdaptor.cpp
    flags=(-std=c++17 -arch arm64 -mmacosx-version-min=15.0 -isystem "$occt/include")
    # Include transitive SDK and OCCT headers, compiler, checkout and link
    # options in the key. Always run the binary against today's dynamic libraries.
    key="$({
        xcrun clang++ --version &&
        xcrun clang++ "${flags[@]}" -E "$source_file" &&
        cat "$occt/build-inventory.txt" Scripts/test-maccad.sh &&
        printf '%s\n' "$occt"
    } | shasum -a 256 | cut -d ' ' -f 1)"
    directory="$PWD/.build/occt-tests"
    probe="$directory/surface-adaptor-$key"
    if [[ ! -x "$probe" ]]; then
        mkdir -p "$directory"
        temporary="$MACCAD_TEST_SCRATCH/occt-surface-adaptor"
        xcrun clang++ "${flags[@]}" -L"$occt/lib" -Xlinker -rpath -Xlinker "$occt/lib" \
            "$source_file" -lTKG3d -lTKMath -lTKernel -o "$temporary"
        mv -f "$temporary" "$probe"
    fi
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
    python3 -I -S -B Tests/MacCadHarness/test-script-api.py
    python3 -B Scripts/build-fabrica.py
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
    # This isolated command-line host is never indexed by the Xcode editor.
    set -- COMPILER_INDEX_STORE_ENABLE=NO "$@"
fi

exec xcodebuild test -project MacCad.xcodeproj -scheme MacCad -configuration Debug \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$derived" \
    "$@"
