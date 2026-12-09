#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -z "${MACCAD_TEST_SCRATCH:-}" ]]; then
    exec python3 Scripts/with-maccad-scratch.py "$PWD/Scripts/check-file-transactions.sh" "$@"
fi

derived="$PWD/.build/DerivedData"
driver_test="MacCadTests/PhaseThreeTests/testFileInterruptionDriver"
fixture="$PWD/Tests/Fixtures/Performance/plate-25-v1.maccad"
scratch="$(mktemp -d "$MACCAD_TEST_SCRATCH/file-transactions.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT

run_driver() {
    local phase="$1" directory="$2" verify="$3"
    TEST_RUNNER_MACCAD_FILE_DRIVER_ROOT="$directory" \
    TEST_RUNNER_MACCAD_FILE_DRIVER_PHASE="$phase" \
    TEST_RUNNER_MACCAD_FILE_DRIVER_VERIFY="$verify" \
        xcodebuild test-without-building -project MacCad.xcodeproj -scheme MacCad -configuration Debug \
        -destination 'platform=macOS,arch=arm64' -derivedDataPath "$derived" -only-testing:"$driver_test"
}

if [[ $# == 0 ]]; then set -- staged beforeReplacement afterReplacement catalog; fi
for phase in "$@"; do
    case "$phase" in staged|beforeReplacement|afterReplacement|catalog) ;; *) exit 2 ;; esac
    directory="$scratch/$phase"
    mkdir -p "$directory"
    ditto "$fixture" "$directory/Test.maccad"
    run_driver "$phase" "$directory" 0 > ".build/file-driver-$phase-writer.log" 2>&1 &
    writer=$!
    for (( attempt=0; attempt<120; attempt++ )); do
        [[ -s "$directory/ready" ]] && break
        kill -0 "$writer" 2>/dev/null || break
        sleep 0.25
    done
    if [[ ! -s "$directory/ready" ]]; then
        wait "$writer" || true
        echo "The $phase checkpoint was not reached. See .build/file-driver-$phase-writer.log." >&2
        exit 1
    fi
    pid="$(cat "$directory/ready")"
    executable="$derived/Build/Products/Debug/MacCad.app/Contents/MacOS/MacCad"
    [[ "$pid" =~ ^[0-9]+$ && "$(ps -p "$pid" -o comm= | xargs)" == "$executable" ]] || {
        echo "Refusing to signal a process other than the hosted test app." >&2
        exit 1
    }
    kill -KILL "$pid"
    wait "$writer" || true
    run_driver "$phase" "$directory" 1 > ".build/file-driver-$phase-reader.log" 2>&1
    echo "Verified interruption at $phase in a separately launched app process."
done
