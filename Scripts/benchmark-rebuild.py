#!/usr/bin/env python3
"""Time fresh copies and compare manifests, feature states, body summaries and suspension reports.

Run via python3 Scripts/with-maccad-scratch.py python3 Scripts/benchmark-rebuild.py Before.app After.app
"""

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
from statistics import median
import sys
import tempfile
from time import perf_counter

from maccad_mcp import Client


EXAMPLES = Path(__file__).resolve().parents[1] / "Examples"


def fingerprint(value):
    raw = json.dumps(value, sort_keys=True, allow_nan=False, separators=(",", ":")).encode()
    return hashlib.sha256(raw).hexdigest()


def trial(build, number):
    source, = EXAMPLES.glob(f"{number} *.maccad")
    with tempfile.TemporaryDirectory() as directory:
        path = shutil.copytree(source, Path(directory) / source.name)
        env = dict(os.environ, HOME=directory, CFFIXED_USER_HOME=directory, MACCAD_BACKGROUND_TESTS="1")
        executable = build.resolve() / "Contents/MacOS/MacCad"
        with Client(str(executable), sys.stderr, env=env, timeout=300) as client:
            client.initialize("MacCad rebuild benchmark")
            start = perf_counter()
            doc = client.call("open_document", path=str(path), compact=True)
            timings = {"open": perf_counter() - start}
            if doc["rebuildIssues"]:
                states = client.call("get_model", document=doc["id"])["featureStates"]
                issues = [s for s in states if s["state"] not in ("Valid", "Suppressed")]
                raise RuntimeError(f"{source.name} in {build}: {doc['rebuildIssues']} rebuild issues, {issues[:5]}")
            results = {}

            def measure(name, tool, requests):
                times = []
                for i, fields in enumerate(requests):
                    start = perf_counter()
                    result = client.call(tool, document=doc["id"], **fields)
                    times.append(perf_counter() - start)
                    if tool == "get_model":
                        result = {key: result[key] for key in ("manifest", "featureStates", "groupMoveRestrictedIDs")} | {
                            "bodies": result["document"]["bodies"]}
                        if len(result["bodies"]) != doc["activeBodyCount"]:
                            raise RuntimeError(f"{source.name} body count changed")
                    results[name, i] = fingerprint(result)
                timings[name] = median(times)

            measure("model", "get_model", [{}] * 3)
            if number == 270:
                def request(action, rack):
                    return dict(action=action, revision=doc["revision"], rack=rack, travel=25, count=21)
                measure("search", "suspension", [request("optimize", rack) for rack in range(-2, 3)])
                measure("sweep", "suspension", [request("sweep", rack) for rack in range(-2, 3)])
            client.call("close_document", document=doc["id"])
            return timings, results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before", type=Path, help="Original .app bundle")
    parser.add_argument("after", type=Path, help="Updated .app bundle")
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument("--models", nargs="+", type=int, default=[270, 204, 218])
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("Choose at least one run")
    for number in args.models:
        values = {"before": [], "after": []}
        expected = None
        for iteration in range(args.runs):
            for side in (("before", "after") if iteration % 2 == 0 else ("after", "before")):
                times, actual = trial(getattr(args, side), number)
                if expected is None:
                    expected = actual
                if actual != expected:
                    changed = [str(key) for key in expected if actual.get(key) != expected[key]]
                    raise RuntimeError(f"Model {number}, {side}, different results for {changed}")
                values[side].append(times)
                print(number, iteration + 1, side, {k: round(v * 1000, 2) for k, v in times.items()}, flush=True)
        for key in values["before"][0]:
            old, new = [median(row[key] for row in rows) for rows in values.values()]
            print(f"{number} {key}: {old*1000:.2f} → {new*1000:.2f} ms, {100*(1-new/old):.1f}% less time", flush=True)


if __name__ == "__main__":
    main()
