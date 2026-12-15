#!/usr/bin/env python3
"""Run reusable design requirements on a disposable copy of a MacCad document."""

import argparse
import base64
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from maccad_mcp import Client


def unique_keys(items):
    result = {}
    for key, value in items:
        if key in result:
            raise ValueError(f"Duplicate field {key!r} in the requirements file.")
        result[key] = value
    return result


def verify(executable, model, path, failure_image=None, include_samples=True, all_configurations=False):
    if model.suffix.lower() != ".maccad" or not model.is_dir():
        raise ValueError("Choose a .maccad document package.")
    recipe = {"requirements": "saved"} if path is None else json.loads(
        path.read_text(encoding="utf-8"), object_pairs_hook=unique_keys)
    if not isinstance(recipe, dict) or set(recipe) != {"requirements"} or (path is not None and not isinstance(recipe["requirements"], list)):
        raise ValueError("Expected a JSON object containing only the requirements array.")
    if failure_image is not None:
        if failure_image.suffix.lower() != ".png" or any(
                folder.suffix.lower() == ".maccad" for folder in failure_image.resolve().parents):
            raise ValueError("Choose a new .png file outside the model package.")
        if failure_image.exists() or failure_image.is_symlink():
            raise ValueError("The failure image already exists. Choose a new file.")
    if executable.suffix == ".app":
        executable = executable / "Contents/MacOS/MacCad"
    with tempfile.TemporaryDirectory(prefix="maccad-design-") as folder:
        copy = shutil.copytree(model, Path(folder) / model.name, symlinks=True)
        with Client(executable, sys.stderr, "--mcp-tools", "inspect", timeout=240,
                    env=dict(os.environ, MACCAD_BACKGROUND_TESTS="1")) as client:
            client.initialize("MacCad design checks")
            document = client.call("open_document", path=str(copy.resolve()), compact=True)
            requirements = recipe["requirements"]
            if path is None:
                requirements = client.call("get_requirements", document=document["id"])["requirements"]
                if not requirements:
                    raise ValueError("No design checks are saved in this document. Supply a requirements file.")
            if all_configurations:
                recipe["configurations"] = "all"
            result = client.call_with_content("verify_design", document=document["id"], revision=document["revision"],
                                              includeFailureImage=failure_image is not None, includeSamples=include_samples, **recipe)
            report = result["structuredContent"]
            client.call("close_document", document=document["id"])
            if failure_image is not None and not report["passed"]:
                image = next((item for item in result["content"] if item.get("mimeType") == "image/png"), None)
                if image:
                    png = base64.b64decode(image["data"], validate=True)
                    if not png.startswith(b"\x89PNG\r\n\x1a\n"):
                        raise ValueError("Invalid failure image.")
                    with failure_image.open("xb") as out:
                        out.write(png)
                    print(f"Saved failure image to {failure_image}", file=sys.stderr)
                else:
                    print(report.get("imageUnavailable", "No gap section available."), file=sys.stderr)
            return report, requirements


def explain(problem):
    # Round the display only. Preserve narrow misses if the values would
    # otherwise print as identical. The JSON report has full precision.
    parts = problem.split()
    if len(parts) == 4 and parts[2] in ("below", "above"):
        actual, limit = (format(float(parts[i]), ".10g") for i in (1, 3))
        if actual != limit:
            return f"{parts[0]} {actual} {parts[2]} {limit}"
    return problem


def travel_summary(path):
    status = path["travelStatus"]
    if path["firstSampledViolation"] is not None:
        status += f" at {path['firstSampledViolation']:.9g} {path['unit']}"
    gap = path.get("smallestSampledShortfall")
    if gap:
        status += f", measured {gap['distanceMM']:.9g} mm at {gap['position']:.9g} {path['unit']}"
    intervals = path["intervalCount"] if "intervalCount" in path else len(path["intervals"])
    return f"{intervals} intervals, {status}"


def describe(report, requirements):
    count = len(report["results"])
    if "configurations" in report:
        sizes = len(report["configurations"])
        print(f"Revision {report['revision']}  ·  {count} checks per model  ·  {sizes} saved configurations  ·  {len(report['failed'])} failed")
        print("Current model")
    else:
        print(f"Revision {report['revision']}  ·  {count} {'check' if count == 1 else 'checks'}  ·  {len(report['failed'])} failed")
    describe_rows(report["results"], requirements)
    if "configurations" in report:
        rules = {rule["name"].strip(): rule for rule in requirements}
        for size in report["configurations"]:
            print("PASS" if size["passed"] else "FAIL", "Configuration", size["name"])
            if "error" in size:
                print("    " + size["error"])
            rows = size.get("results", [])
            describe_rows(rows, [rules[row["name"]] for row in rows])


def describe_rows(rows, requirements):
    for row, rule in zip(rows, requirements):
        print("PASS" if row["passed"] else "FAIL", row["name"])
        if "error" in row:
            print("    " + row["error"])
            continue
        if any(key in row for key in ("fit", "stack", "drive", "assembly", "removal", "fixture")):
            for check in [row] + row.get("corners", []):
                label = ""
                if "index" in check:
                    inputs = ", ".join(f"{name} = {value:.9g}" for name, value in zip(row["axes"], check["values"]))
                    label = f"Corner {check['index']}  {inputs}  "
                if "error" in check:
                    print(f"    {label}{check['error']}")
                    continue
                if "fixture" in check:
                    fixture = check["fixture"]
                    print(f"    {label}{fixture['pinCount']} pins  {fixture['failedCount']} failed  "
                          f"minimum gap {fixture['minimumGapMM']:.9g} mm")
                    for problem in check.get("problems", []):
                        print("    " + problem)
                    continue
                if "removal" in check:
                    plan = check["removal"]
                    steps = " → ".join(f"{' + '.join(s['names'])} {s['direction'].upper()} {s['distanceMM']:g} mm"
                                       for s in plan["steps"])
                    print(f"    {label}{plan['status']}  {steps or ', '.join(check['problems'])}")
                    continue
                if "assembly" in check:
                    scan = check["assembly"]
                    outcome = ", ".join(check["problems"]) or "no overlap"
                    print(f"    {label}{scan['scopePairCount']} pairs in scope  {scan['solidProbes']} solid checks  {outcome}")
                    continue
                if "drive" in check:
                    scan = check["drive"]
                    low, high = scan["tightest"], scan["widest"]
                    print(f"    {label}{scan['sampleCount']} sampled poses  {low['distanceMM']:.9g} to "
                          f"{high['distanceMM']:.9g} mm  tightest at {low['inputDegrees']:.9g}° input")
                    for key in ("problem", "warning"):
                        if key in scan:
                            print(f"    {scan[key]}")
                    continue
                if "stack" in check:
                    stack = check["stack"]
                    if "passage" in stack:
                        gauge = stack["passage"]
                        print(f"    {label}{gauge['status']}  {gauge['name']}  limit {gauge['limitingDiameterMM']:.9g} mm  "
                              f"radial margin {gauge['radialMarginMM']:.9g} mm")
                        continue
                    shift = stack.get("maxShiftMM", 0)
                    result = ", ".join(check["problems"]) or f"max shift {shift if shift > 1e-10 else 0:.9g} mm"
                    print(f"    {label}{stack['layerCount']} material spans  {result}")
                    continue
                fit = check["fit"]
                print(f"    {label}{fit['status']}  {fit['body']}  {fit['limitingFace']} margin {fit['slackMM']:.9g} mm")
            continue
        if "travel" in row:
            path = row["travel"]
            print(f"    {path['start']:.9g} to {path['target']:.9g} {path['unit']}  ({travel_summary(path)})")
            for corner in row.get("corners", []):
                inputs = ", ".join(f"{key} = {val:.9g}" for key, val in zip(row["axes"], corner["values"]))
                outcome = corner.get("error") or travel_summary(corner["travel"])
                print(f"    Corner {corner['index']}  {inputs}  ({outcome})")
            continue
        corners = row.get("corners", [])
        for interval in rule["constraints"]:
            metric = interval["metric"]
            measured = row["metrics"][metric]
            detail = f"    {metric} = {measured:.9g}"
            if corners and all("metrics" in c for c in corners):
                values = [c["metrics"][metric] for c in corners]
                detail += f"  ({len(values)} corners, {min(values):.9g} to {max(values):.9g})"
            print(detail)
        for issue in row["metrics"]["problems"]:
            print("    " + explain(issue))
        for corner in corners:
            if not corner["passed"]:
                reason = corner.get("error") or ", ".join(map(explain, corner["metrics"]["problems"]))
                print(f"    Corner {corner['index']}  {reason}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("model", type=Path)
    parser.add_argument("checks", type=Path, nargs="?", help="JSON requirements file, defaults to checks saved in the model")
    parser.add_argument("--app", type=Path, default=Path(__file__).resolve().parents[1] /
                        ".build/DerivedData/Build/Products/Debug/MacCad.app", help="MacCad.app or executable")
    parser.add_argument("--failure-image", type=Path, help="Write a new PNG section, pin fixture, line probe or motion map for the first illustrated failure")
    parser.add_argument("--all-configurations", action="store_true",
                        help="Also run each check on every saved Product Configuration")
    parser.add_argument("--json", action="store_true", help="Print the complete MCP report")
    args = parser.parse_args()
    try:
        report, requirements = verify(args.app.resolve(), args.model.resolve(), args.checks,
                                      args.failure_image, include_samples=args.json, all_configurations=args.all_configurations)
        if args.json:
            print(json.dumps(report, ensure_ascii=False, allow_nan=False))
        else:
            describe(report, requirements)
        return 0 if report["passed"] else 1
    except (OSError, ValueError, RuntimeError, subprocess.TimeoutExpired) as error:
        print(f"Design verification could not run. {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
