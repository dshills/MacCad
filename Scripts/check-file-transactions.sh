#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -z "${MACCAD_TEST_SCRATCH:-}" ]]; then
    exec python3 Scripts/with-maccad-scratch.py "$PWD/Scripts/check-file-transactions.sh" "$@"
fi

derived="$PWD/.build/DerivedData"
driver_test="MacCadTests/PhaseThreeTests/testFileInterruptionDriver"
fixture="$PWD/Tests/Fixtures/Performance/plate-25-v1.maccad"
executable="$derived/Build/Products/Debug/MacCad.app/Contents/MacOS/MacCad"
scratch="$(mktemp -d "$MACCAD_TEST_SCRATCH/file-transactions.XXXXXX")"
first_runner=""
second_runner=""

is_test_host() {
    [[ "$1" =~ ^[0-9]+$ && "$(ps -p "$1" -o comm= | xargs)" == "$executable" ]]
}

is_started_runner() {
    [[ -n "$1" && "$(ps -p "$1" -o ppid= | xargs)" == "$$" ]]
}

cleanup() {
    local status=$? runner marker pid
    trap - EXIT INT TERM
    for runner in "$first_runner" "$second_runner"; do
        if is_started_runner "$runner"; then kill -TERM "$runner" 2>/dev/null || true; fi
    done
    for marker in "$scratch"/*/ready "$scratch"/*/*.pid; do
        [[ -s "$marker" ]] || continue
        pid="$(cat "$marker")"
        if is_test_host "$pid"; then kill -KILL "$pid" 2>/dev/null || true; fi
    done
    for runner in "$first_runner" "$second_runner"; do
        [[ -n "$runner" ]] || continue
        if is_started_runner "$runner"; then kill -KILL "$runner" 2>/dev/null || true; fi
        wait "$runner" 2>/dev/null || true
    done
    rm -rf "$scratch"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

run_driver() (
    local phase="$1" directory="$2" verify="$3" role="${4:-}"
    local result_args=()
    if [[ -n "$role" ]]; then result_args=(-resultBundlePath "$directory/$role.xcresult"); fi
    TEST_RUNNER_MACCAD_FILE_DRIVER_ROOT="$directory" \
    TEST_RUNNER_MACCAD_FILE_DRIVER_PHASE="$phase" \
    TEST_RUNNER_MACCAD_FILE_DRIVER_VERIFY="$verify" \
    TEST_RUNNER_MACCAD_FILE_DRIVER_ROLE="$role" \
        exec xcodebuild test-without-building -project MacCad.xcodeproj -scheme MacCad -configuration Debug \
        -destination 'platform=macOS,arch=arm64' -derivedDataPath "$derived" -parallel-testing-enabled NO \
        -only-testing:"$driver_test" ${result_args[@]+"${result_args[@]}"}
)

start_pair() {
    local phase="$1" directory="$2" first="$3" second="$4"
    run_driver "$phase" "$directory" 0 "$first" > ".build/file-driver-$phase-$first.log" 2>&1 &
    first_runner=$!
    run_driver "$phase" "$directory" 0 "$second" > ".build/file-driver-$phase-$second.log" 2>&1 &
    second_runner=$!
}

wait_for_pair_ready() {
    local first="$1" second="$2" attempt
    for (( attempt=0; attempt<120; attempt++ )); do
        [[ -s "$first" && -s "$second" ]] && return 0
        if ! kill -0 "$first_runner" 2>/dev/null || ! kill -0 "$second_runner" 2>/dev/null; then break; fi
        sleep 0.25
    done
    [[ -s "$first" && -s "$second" ]]
}

finish_pair() {
    local phase="$1" first_pid="$2" second_pid="$3" attempt
    for (( attempt=0; attempt<160; attempt++ )); do
        if ! kill -0 "$first_runner" 2>/dev/null && ! kill -0 "$second_runner" 2>/dev/null; then break; fi
        sleep 0.25
    done
    if kill -0 "$first_runner" 2>/dev/null || kill -0 "$second_runner" 2>/dev/null; then
        echo "The $phase tests did not exit. See .build/file-driver-$phase-*.log." >&2
        return 1
    fi
    if ! wait "$first_runner" || ! wait "$second_runner"; then
        echo "The $phase verification failed. See .build/file-driver-$phase-*.log." >&2
        return 1
    fi
    first_runner=""
    second_runner=""
    if is_test_host "$first_pid" || is_test_host "$second_pid"; then
        echo "A MacCad test host remained open after the $phase test." >&2
        return 1
    fi
}

check_save_conflict() {
    local directory="$1" first_pid second_pid first_result second_result
    start_pair conflict "$directory" first second
    if ! wait_for_pair_ready "$directory/first.ready" "$directory/second.ready"; then
        echo "Both independent app hosts must open the package before Save. See .build/file-driver-conflict-*.log." >&2
        return 1
    fi
    first_pid="$(cat "$directory/first.pid")"
    second_pid="$(cat "$directory/second.pid")"
    if [[ "$first_pid" == "$second_pid" ]] || ! is_test_host "$first_pid" || ! is_test_host "$second_pid" ||
        ! cmp -s "$directory/first.ready" "$directory/second.ready"; then
        echo "Expected two live MacCad processes that opened the same native package generation." >&2
        return 1
    fi
    : > "$directory/save"

    finish_pair conflict "$first_pid" "$second_pid"
    rm "$directory/first.pid" "$directory/second.pid"
    first_result="$(cat "$directory/first.result")"
    second_result="$(cat "$directory/second.result")"
    if [[ "$first_result $second_result" != "won copied" && "$first_result $second_result" != "copied won" ]]; then
        echo "Expected one Save winner and one preserved Save a Copy." >&2
        return 1
    fi
    echo "Verified a concurrent Save conflict and Save a Copy in two independent MacCad processes."
}

check_save_during_preview() {
    local directory="$1" writer_pid reader_pid
    start_pair preview "$directory" writer reader
    if ! wait_for_pair_ready "$directory/writer.ready" "$directory/reader.pid"; then
        echo "The writer or reader did not reach the preview checkpoint. See .build/file-driver-preview-*.log." >&2
        return 1
    fi
    writer_pid="$(cat "$directory/writer.pid")"
    reader_pid="$(cat "$directory/reader.pid")"
    if [[ "$writer_pid" == "$reader_pid" ]] || ! is_test_host "$writer_pid" || ! is_test_host "$reader_pid"; then
        echo "Expected two live MacCad processes for the preview Save check." >&2
        return 1
    fi
    : > "$directory/read"

    finish_pair preview "$writer_pid" "$reader_pid"
    rm "$directory/writer.pid" "$directory/reader.pid"
    if [[ ! -s "$directory/reader.reopened" || ! -s "$directory/writer.preserved" ]] ||
        [[ "$(cat "$directory/reader.reopened")" != "$reader_pid" ||
           "$(cat "$directory/writer.preserved")" != "$writer_pid" ]]; then
        echo "The reader and writer did not acknowledge the same preview checkpoint." >&2
        return 1
    fi
    echo "Verified committed geometry reopened in a separate MacCad process while the writer retained its active preview."
}

if [[ $# == 0 ]]; then set -- staged beforeReplacement afterReplacement catalog conflict preview; fi
for phase in "$@"; do
    case "$phase" in staged|beforeReplacement|afterReplacement|catalog|conflict|preview) ;; *) exit 2 ;; esac
    directory="$scratch/$phase"
    mkdir -p "$directory"
    ditto "$fixture" "$directory/Test.maccad"
    case "$phase" in
        conflict) check_save_conflict "$directory"; continue ;;
        preview) check_save_during_preview "$directory"; continue ;;
    esac
    run_driver "$phase" "$directory" 0 > ".build/file-driver-$phase-writer.log" 2>&1 &
    first_runner=$!
    for (( attempt=0; attempt<120; attempt++ )); do
        [[ -s "$directory/ready" ]] && break
        kill -0 "$first_runner" 2>/dev/null || break
        sleep 0.25
    done
    if [[ ! -s "$directory/ready" ]]; then
        echo "The $phase checkpoint was not reached. See .build/file-driver-$phase-writer.log." >&2
        exit 1
    fi
    pid="$(cat "$directory/ready")"
    is_test_host "$pid" || {
        echo "Refusing to signal a process other than the hosted test app." >&2
        exit 1
    }
    kill -KILL "$pid"
    wait "$first_runner" || true
    first_runner=""
    rm "$directory/ready"
    run_driver "$phase" "$directory" 1 > ".build/file-driver-$phase-reader.log" 2>&1
    echo "Verified interruption at $phase in a separately launched app process."
done
