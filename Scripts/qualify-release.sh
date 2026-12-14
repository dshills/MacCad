#!/bin/bash
set -euo pipefail
mode=reference
if [[ "${1:-}" == "--observational" || "${1:-}" == "--background" ]]; then
    mode="${1#--}"
    shift
fi
if [[ $# != 1 ]]; then
    echo "Usage: $0 [--observational|--background] MacCad.app" >&2
    exit 2
fi
app="$(cd "$(dirname "$1")" && pwd -P)/$(basename "$1")"
cd "$(dirname "$0")/.."
Scripts/verify-release-bundle.sh "$app"
root="$PWD/Tests/Fixtures/Performance"
(cd "$root" && shasum -a 256 -c SHA256SUMS)
directory="$(mktemp -d "$PWD/.build/qualification.XXXXXX")"
printf 'Qualification records: %s\n' "$directory"
python3 - "$app/Contents/MacOS/MacCad" "$root" "$directory" "$mode" <<'PY'
import hashlib
import json
import platform
from pathlib import Path
import subprocess
import sys
import time

binary, fixtures, directory = (Path(path).resolve() for path in sys.argv[1:4])
background = sys.argv[4] == "background"
observational = sys.argv[4] != "reference"
frame_timing = "commandCompletion" if background else "presentation"
print(f"Frame timing: {frame_timing}", flush=True)
digest = hashlib.sha256(binary.read_bytes()).hexdigest()
runs = []
for index in range(6):
    label = "warmup" if index == 0 else f"run-{index}"
    report = directory / f"{label}.json"
    app = binary.parents[2]
    log = directory / f"{label}.log"
    subprocess.run(
        ["/usr/bin/open", *(["-g"] if background else []), "-n", "-W", "-a", app, "--stdout", log, "--stderr", log,
         "--args", "--background-timings" if background else "--qualify-release", fixtures, report, f"{time.time():.6f}"],
        timeout=55, check=True,
    )
    if not report.is_file():
        raise SystemExit(f"{label} did not produce a report. See {log.name}.")
    run = json.loads(report.read_text())
    if run.get("frameTiming", "presentation") != frame_timing:
        raise SystemExit(f"{label} reported an unexpected timing source.")
    if index:
        runs.append(run)
    print(f"{label}: launch {run['launchMilliseconds']:.1f} ms, plate {run['plateMilliseconds']:.1f} ms, "
          f"assembly {run['assemblyMilliseconds']:.1f} ms, cancel {run['cancelMilliseconds']:.1f} ms, "
          f"frame p95 {run['frameP95Milliseconds']:.2f} ms", flush=True)

assert hashlib.sha256(binary.read_bytes()).hexdigest() == digest
worst = {key: max(run[key] for run in runs) for key in (
    "launchMilliseconds", "plateMilliseconds", "assemblyMilliseconds", "cancelMilliseconds", "frameP95Milliseconds",
)}
reference_display = all(run["builtInDisplay"] and run["viewportWidth"] == 1440 and run["viewportHeight"] == 900 for run in runs)
observed_thresholds_met = all(worst[key] <= limit for key, limit in {
    "launchMilliseconds": 3000, "plateMilliseconds": 2000, "assemblyMilliseconds": 15000,
    "cancelMilliseconds": 250, "frameP95Milliseconds": 33.3,
}.items()) and all(run["workerActiveAtCancel"] for run in runs)
def read_command(*arguments):
    return subprocess.run(arguments, capture_output=True, text=True, check=True).stdout.strip()

chip = read_command("/usr/sbin/sysctl", "-n", "machdep.cpu.brand_string")
memory = int(read_command("/usr/sbin/sysctl", "-n", "hw.memsize"))
on_ac_power = "AC Power" in read_command("/usr/bin/pmset", "-g", "batt").splitlines()[0]
macos = platform.mac_ver()[0]
reference = reference_display and chip == "Apple M2" and memory == 16 * 1024**3 and macos.startswith("15.") and on_ac_power
summary = {
    "executableSHA256": digest,
    "fixtureDigests": (fixtures / "SHA256SUMS").read_text().splitlines(),
    "worst": worst,
    "allRunsOnBuiltInViewport": reference_display,
    "referenceSetup": reference and not background,
    "frameTiming": frame_timing,
    "observational": observational,
    "host": {"chip": chip, "memoryBytes": memory, "macOS": macos, "acPower": on_ac_power},
    "observedThresholdsMet": observed_thresholds_met,
}
(directory / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
print(json.dumps(summary, indent=2))
if not observed_thresholds_met:
    raise SystemExit("One or more measured thresholds failed.")
if not observational and not reference:
    raise SystemExit("The reference setup was unavailable. Results are observational.")
PY
