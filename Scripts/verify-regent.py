#!/usr/bin/env python3
"""Exercise the saved Regent automatic and its linked Imperial turret through local MCP."""
import argparse
import math
from pathlib import Path
import shutil
import sys
import tempfile

from maccad_mcp import Client


def check(condition, message):
    if not condition:
        raise RuntimeError(message)


def near(actual, expected):
    check(math.isclose(actual, expected, abs_tol=1e-6), f"Expected {expected}, got {actual}")


def verify(client, examples, temp):
    def open_copy(name):
        package = shutil.copytree(examples / name, temp / name)
        return client.call("open_document", path=str(package), compact=True)

    regent = open_copy("247 Regent Automatic.maccad")
    doc = regent["id"]

    def motor(action, **options):
        return client.call("motor", document=doc, revision=regent["revision"], action=action, **options)

    def link():
        row, = client.call("list_assembly_links", document=doc)["items"]
        return row

    closed = link()
    check(closed["status"] == "closed", "Regent should open with one offline source")
    imperial = open_copy("245 Imperial Turret.maccad")
    current = link()
    check(current["status"] == "current" and current["source"]["document"] == imperial["id"], "Stale Imperial link")
    model = client.call("get_model", document=doc)["manifest"]
    names = {row["id"]: row["name"] for row in model["bodies"]}
    check(len(names) == 659 and len(set(current["bodies"])) == 399 and set(current["bodies"]) <= names.keys(),
          "Expected 399 Imperial bodies in the 659-body Regent")
    drive = model["motorDrive"]
    stages = drive["stages"]
    check(len(stages) == 17 and stages[2]["contact"]["wheel"] in current["bodies"], "Missing linked Geneva drive")
    state = motor("status")
    checks = {item["name"]: item["actual"] for item in state["findings"]}
    check(state["passed"] and not state["stalled"] and len(checks) == 5, state["findings"])
    near(checks["Stations"], 6)
    near(checks["Slot side play (mm)"], 0.4)
    near(checks["Rest span (mm)"], 707)
    near(checks["Index window (s)"], 10/3)
    duration = state["durationSeconds"]
    # The loaded crank accelerates before running at 6 rpm. Track keys refer
    # to shaft progress, so all post-launch events include the launch delay.
    nominal = 60 * drive["turns"] / drive["rpm"]
    delay = duration - nominal
    near(delay, math.pi * 6 / 60 * 0.16 / (1.5 - 0.42))
    for segment, key, name, lift in [(0.23, 15, "Form", -20), (0.84, 13, "Parting", 20)]:
        check(names[stages[key]["eccentric"]] == name + " · eccentric" and "track" not in stages[key], name)
        seconds = nominal * segment + delay
        pose = motor("show", fraction=seconds / duration)
        near(pose["progress"], segment)
        near(pose["stages"][key]["value"], lift)
        near(pose["stages"][key - 1]["value"], 180)
        near(pose["stages"][9]["translationMM"][0], 22)
        near(pose["stages"][9]["translationMM"][2], 0)
        print(f"{name} tappet {lift:+} mm at {seconds:.4f} s ({segment:.0%} shaft progress)")
    end = motor("show", fraction=1)["stages"]
    near(end[2]["value"], -60)
    near(end[16]["value"], 36)
    check(end[9]["translationMM"] == [22, 0, -62], end[9])
    for i in (13, 15):
        near(end[i]["value"], 0)

    wheel = stages[2]["body"]
    half = motor("show", fraction=0.5, trailBody=wheel, ghosts=True)
    check(half["stages"][2]["phase"] == "driving", half["stages"][2])
    step = motor("step", frames=12, fps=24)
    near(step["fraction"], 0.5 + 0.5/duration)
    near(motor("step", frames=-12, fps=24)["fraction"], 0.5)
    clear = motor("show", fraction=0.5, trailBody="", ghosts=False)
    if "ghosts" in half:
        check(half["trailBody"] == wheel and half["ghosts"], "Failed to enable the ghost trail")
        check(step["trailBody"] == wheel and step["ghosts"], "Lost trail or ghost poses while stepping")
        check(not clear.get("trailBody") and not clear["ghosts"], "Overlay still active")
        print("Verified trail and ghost poses through frame stepping and reset")
    moving = {body for stage in stages for body in [stage["body"], *stage.get("followers", [])]}
    fixed = next(body for body in names if body not in moving)
    try:
        motor("show", fraction=0.5, trailBody=fixed)
    except RuntimeError as error:
        if "moving body" not in str(error):
            raise
    else:
        raise RuntimeError("Accepted a motion trail for a stationary body")
    motor("close")

    graph = motor("analyze", bodyID=wheel, samples=121)["graph"]
    rows = graph["samples"]
    check(len(rows) == 121 and graph["findings"] == state["findings"], "Incomplete analysis")
    mid = rows[60]
    near(mid["position"], half["stages"][2]["value"])
    near(mid["gapMM"], 0)
    near(mid["shaftRPM"], 6)
    near(mid["forceN"], 420 / 40.5)
    near(rows[-1]["position"], -60)
    check(mid["velocity"] < 0 and mid["phase"] == "driving", mid)
    # Counterfactuals stay in memory. Never save a trial drive or edit a source.
    strict = dict(drive, intent=dict(drive["intent"], indexSeconds=3))
    rejected = motor("resolve", drive=strict)
    failed = [f["name"] for f in rejected["findings"] if not f["passed"] and f["recommendation"]]
    check(not rejected["passed"] and failed == ["Index window (s)"], rejected["findings"])
    weak = dict(drive, load=dict(drive["load"], torqueNm=0.4))
    blocked = motor("analyze", drive=weak, bodyID=wheel, samples=5)
    check(blocked["stalled"] and not blocked["passed"] and all(
        row["phase"] == "stalled" and row["shaftRPM"] == 0 and row["position"] == 0
        for row in blocked["graph"]["samples"]), "Undersized motor should stall")
    print(f"Cycle {duration:.4f} s, half-time wheel {mid['position']:.3f}°, {mid['velocity']:.3f}°/s, {mid['forceN']:.3f} N")
    result = motor("check", samples=61)
    poses = result["checks"]
    check(result["sampledOnly"] and len(poses) == 61, "Incomplete Regent sample set")
    for i, row in enumerate(poses):
        near(row["fraction"], i / 60)
        check(row["complete"] and not row["issueCount"] and not row["overlaps"], row)
    check(client.call("get_model", document=doc)["manifest"] == model, "Changed Regent during verification")
    client.call("close_document", document=imperial["id"])
    check(link() == closed, "Lost the saved Imperial link")
    client.call("close_document", document=doc)
    print("659 bodies, 399 linked, 17 stages, 61 sampled poses without overlaps. Work transfer +22 X / −62 Z mm.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    parser.add_argument("--examples", type=Path, default=Path(__file__).resolve().parents[1] / "Examples")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as scratch, Client(str(args.executable.resolve()), sys.stderr, timeout=900) as host:
        host.initialize("Regent verification")
        verify(host, args.examples, Path(scratch))
