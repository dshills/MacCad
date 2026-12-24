#!/usr/bin/env python3
"""Time fresh copies and compare manifests, feature states, body summaries and engineering reports.

Run via python3 Scripts/with-maccad-scratch.py python3 Scripts/benchmark-rebuild.py Before.app After.app
Use --models 356 for Banco inventory, catalog and configuration checks.
Use --assembly-only --models 355 356 for cold collision checks and every reported overlap.
Add --body-names Keel Waist Seam Canopy Intake 'Intake · 2' with --models 355 for Falco Pro's curved skins.
"""

import argparse
import json
import math
from pathlib import Path
import shutil
from statistics import median
from time import perf_counter

from maccad_mcp import DocSession, EXAMPLES, canonical_sha256, temp_client


def check_all_pairs(session, report, selected=None):
    """Collect even the pairs outside the MCP display limit after the timed call."""
    if not report["complete"]:
        raise RuntimeError("Incomplete assembly check")
    hits = {}

    def collect(result, ids):
        if not result["complete"]:
            raise RuntimeError("Incomplete assembly subset")
        if result["truncated"]:
            if len(ids) < 2:
                raise RuntimeError("More overlaps on one body than MCP can return")
            middle = len(ids) // 2
            for subset in (ids[:middle], ids[middle:]):
                collect(session.edit("check_assembly", bodyIDs=subset, limit=100), subset)
            return
        for hit in result["overlaps"]:
            pair = tuple(hit["inspection"]["bodyIDs"])
            if hits.setdefault(pair, hit) != hit:
                raise RuntimeError(f"Conflicting reports for {pair}")

    if selected is None and report["truncated"]:
        selected = [body["id"] for body in session.model()["document"]["bodies"]]
    collect(report, selected)
    if len(hits) != report["overlapCount"] or any(hit != hits[tuple(hit["inspection"]["bodyIDs"])]
                                                   for hit in report["overlaps"]):
        raise RuntimeError("Assembly and subset reports disagree")
    return [hits[key] for key in sorted(hits)]


def trial(build, number, assembly_only=False, body_names=None, volume_roundoff=False):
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
            if assembly_only:
                scope = {}
                if body_names:
                    bodies = json.loads((path / "manifest.json").read_bytes())["bodies"]
                    selected = []
                    for name in body_names:
                        matches = [body["id"] for body in bodies if body.get("name") == name]
                        if len(matches) != 1:
                            raise ValueError(f"Expected one body named {name!r}, found {len(matches)}")
                        selected.append(matches[0])
                    scope["bodyIDs"] = selected
                start = perf_counter()
                report = s.edit("check_assembly", limit=100, **scope)
                timings["cold_check"] = perf_counter() - start
                hits = check_all_pairs(s, report, scope.get("bodyIDs"))
                fingerprint = canonical_sha256(hits)
                if volume_roundoff:
                    # Keep all pair IDs and metadata exact. Compare volumes separately
                    # when a closed-form calculation changes only rounding.
                    results["report"] = canonical_sha256({k: v for k, v in report.items() if k != "overlaps"})
                    results["displayed"] = [hit["inspection"] for hit in report["overlaps"]]
                    results["volumes"] = [hit.pop("volumeMM3") for hit in hits]
                    results["all_overlaps"] = canonical_sha256(hits)
                else:
                    results["report"] = canonical_sha256(report)
                    results["all_overlaps"] = fingerprint
                print(number, report["scopePairCount"], "pairs,", report["solidProbes"], "probes,",
                      report["overlapCount"], "overlaps", fingerprint, flush=True)
                return timings, results

            def measure(name, tool, requests, *, caller=s, count=None):
                times = []
                for i, fields in enumerate(requests):
                    t0 = perf_counter()
                    result = caller.call(tool, **fields)
                    times.append(perf_counter() - t0)
                    if tool == "get_model":
                        result = {key: result[key] for key in ("manifest", "featureStates", "groupMoveRestrictedIDs")} | {
                            "bodies": result["document"]["bodies"]}
                        if len(result["bodies"]) != (count if count is not None else s.opened["activeBodyCount"]):
                            raise RuntimeError(f"{source.name} body count changed")
                    results[name, i] = canonical_sha256(result)
                timings[name] = median(times)

            measure("model", "get_model", [{}] * 3)
            if number in (355, 356):
                request = {"revision": s.revision, "limit": 10}
                measure("check_assembly", "check_assembly", [request])
                measure("check_repeat", "check_assembly", [request] * 10)
                if any(results["check_repeat", i] != results["check_assembly", 0] for i in range(10)):
                    raise RuntimeError(f"Inconsistent assembly check for {source.name}")
            if number == 356:
                measure("catalog", "standard_parts", [{"query": "M6 socket"}] * 25, caller=client)
                for tool in ("procurement", "parts_list"):
                    measure(tool, tool, [{}])
                    measure(tool + "_repeat", tool, [{}] * 8)
                    if any(results[tool + "_repeat", i] != results[tool, 0] for i in range(8)):
                        raise RuntimeError(f"Inconsistent {tool} for the same document")
                configs = {row["name"]: row["id"] for row in s.call("list_configurations")["configurations"]}
                for name, count in (("Garage", 943), ("Long bench", 913), ("Workshop", 913)):
                    start = perf_counter()
                    plan = s.edit("preview_configuration", configurationID=configs[name])
                    s.apply(s.wait_plan(plan, compact=True, interval=0.005))
                    timings[name] = perf_counter() - start
                    measure(name + "_model", "get_model", [{}], count=count)
                    measure(name + "_order", "procurement", [{}])
                start = perf_counter()
                s.reopen(compact=True)
                timings["save_reopen"] = perf_counter() - start
                measure("reopened_model", "get_model", [{}])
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
    parser.add_argument("--assembly-only", action="store_true")
    parser.add_argument("--volume-roundoff", action="store_true",
                        help="Compare assembly volumes within 8 ULPs and 1e-10 mm³. Default is exact.")
    parser.add_argument("--body-names", nargs="+", help="Check pairs involving these exact body names")
    parser.add_argument("--models", nargs="+", type=int, default=[270, 204, 218])
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("Choose at least one run")
    if args.volume_roundoff and not args.assembly_only:
        parser.error("Use --volume-roundoff with --assembly-only")
    if args.body_names and (not args.assembly_only or len(set(args.body_names)) != len(args.body_names)):
        parser.error("Use --body-names with --assembly-only and distinct names")
    for number in args.models:
        values = {"before": [], "after": []}
        expected = None
        for iteration in range(args.runs):
            for side in (("before", "after") if iteration % 2 == 0 else ("after", "before")):
                times, actual = trial(getattr(args, side), number, args.assembly_only, args.body_names, args.volume_roundoff)
                if args.volume_roundoff:
                    volumes = actual.pop("volumes")
                    if expected is None:
                        reference = volumes
                    if len(volumes) != len(reference):
                        raise RuntimeError("Different overlap count")
                    errors = []
                    for a, b in zip(reference, volumes):
                        delta = abs(a - b)
                        if not (a > 0 and b > 0 and delta <= min(1e-10, 8 * min(math.ulp(a), math.ulp(b)))):
                            raise RuntimeError(f"Different overlap volume: {a} vs {b}")
                        if delta:
                            errors.append(delta)
                    print(f"{len(errors)} rounded volumes, maximum difference {max(errors, default=0):.3g} mm³")
                if expected is None:
                    expected = actual
                if actual != expected:
                    changed = [str(key) for key in expected if actual.get(key) != expected[key]]
                    raise RuntimeError(f"Model {number}, {side}, different results for {changed}")
                values[side].append(times)
                print(number, iteration + 1, side, {k: round(v * 1000, 2) for k, v in times.items()}, flush=True)
        for key in values["before"][0]:
            old, new = [median(row[key] for row in rows) for rows in values.values()]
            change = f"{(new-old)/old:+.1%}" if old else "no baseline"
            print(f"{number} {key}: {old*1000:.2f} → {new*1000:.2f} ms ({change})", flush=True)


if __name__ == "__main__":
    main()
