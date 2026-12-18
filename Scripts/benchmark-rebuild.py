#!/usr/bin/env python3
"""Time fresh copies and compare manifests, feature states, body summaries and suspension reports.

Run via python3 Scripts/with-maccad-scratch.py python3 Scripts/benchmark-rebuild.py Before.app After.app
"""

import argparse
from pathlib import Path
import shutil
from statistics import median
from time import perf_counter

from maccad_mcp import DocSession, EXAMPLES, canonical_sha256, temp_client


def trial(build, number):
    source, = EXAMPLES.glob(f"{number} *.maccad")
    with temp_client(build, name="MacCad rebuild benchmark", timeout=300, isolate_home=True) as (client, directory):
        path = shutil.copytree(source, directory / source.name)
        start = perf_counter()
        with DocSession.open(client, path, compact=True) as s:
            timings = {"open": perf_counter() - start}
            if s.opened["rebuildIssues"]:
                issues = [st for st in s.model()["featureStates"] if st["state"] not in ("Valid", "Suppressed")]
                raise RuntimeError(f"{source.name} in {build}: {s.opened['rebuildIssues']} rebuild issues, {issues[:5]}")
            results = {}

            def measure(name, tool, requests):
                times = []
                for i, fields in enumerate(requests):
                    t0 = perf_counter()
                    result = s.call(tool, **fields)
                    times.append(perf_counter() - t0)
                    if tool == "get_model":
                        result = {key: result[key] for key in ("manifest", "featureStates", "groupMoveRestrictedIDs")} | {
                            "bodies": result["document"]["bodies"]}
                        if len(result["bodies"]) != s.opened["activeBodyCount"]:
                            raise RuntimeError(f"{source.name} body count changed")
                    results[name, i] = canonical_sha256(result)
                timings[name] = median(times)

            measure("model", "get_model", [{}] * 3)
            if number == 270:
                def request(action, rack):
                    return dict(action=action, revision=s.revision, rack=rack, travel=25, count=21)
                measure("search", "suspension", [request("optimize", rack) for rack in range(-2, 3)])
                measure("sweep", "suspension", [request("sweep", rack) for rack in range(-2, 3)])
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
