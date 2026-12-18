#!/usr/bin/env python3
"""Exercise the mechanism catalog and editable examples in an isolated native MCP session."""
import argparse
import math
from pathlib import Path
import sys
import tempfile
import time

from maccad_mcp import Client, DocSession, EXAMPLES, formula, resolve_executable


# The exercise moves one bound dimension in a disposable copy.
examples = [
    ("248 Solara Actuators", "248-solara", "hyd_extension", 55, "Piston", 0, 20,
     [("HY", "hyd", "x", [-65, 46, 0]), ("PN", "air", "x", [-65, -6, 0]),
      ("SC", "coil", "x", [-54, -47, 0]), ("SE", "eye", "x", [0, -47, 0]),
      ("ST", "leg", "x", [54, -47, 0])]),
    ("249 Argus Transmissions", "249-argus", "takeup_position", 42, "Idler", 0, 10,
     [("TBL", "belt", "z", [-55, 28, 0]), ("TEN", "takeup", "z", [-85, -12, 0]),
      ("BV", "bevel", "z", [-75, -52, 0]), ("SBV", "spiral", "z", [-20, -52, 0]),
      ("RCH", "chain", "z", [68, 28, 0]), ("UJ", "joint", "x", [36, -40, 0]),
      ("FX", "coupling", "x", [99, -40, 0])]),
    ("250 Celeste Indexers", "250-celeste", "cam_lift", 16, "Follower", 0, 3,
     [("RP", "click", "z", [-40, 30, 0]), ("EC", "cam", "z", [28, 30, 0]),
      ("OC", "clutch", "z", [-35, -30, 0]), ("RB", "bearing", "z", [30, -30, 0])])
]


def insert(s, code, axis, center, prefix, dimensions=None):
    start = time.monotonic()
    plan = s.edit("insert_mechanical_part", code=code, part="detailed", centerMM=center,
                  axis=axis, prefix=prefix, dimensions=dimensions or {}, preview=True)
    status = s.wait_plan(plan, timeout=40, interval=0.03)
    print(code, plan["summary"], f'{time.monotonic()-start:.2f}s')
    return status, plan["bodyCount"]


def catalog(client, selection):
    failed = []
    with DocSession.new(client) as s:
        for i, row in enumerate(client.call("mechanical_catalog")["items"]):
            if row["family"] != "mechanism" or (selection and row["code"] not in selection):
                continue
            try:
                ready, count = insert(s, row["code"], "xyz"[i % 3], [3, 4, 5], "test")
                assert len(ready["bodies"]) == count == row["bodyCount"], len(ready["bodies"])
            except Exception as error:
                print(row["code"], "FAILED", error)
                failed.append(row["code"])
            finally:
                current = s.call("plan_status")
                if current["status"] in {"ready", "preparing"}:
                    s.cancel(current)
    if failed:
        raise RuntimeError(f"Component failures {failed}")


def variations(client):
    with DocSession.new(client) as s:
        for code, axis, dimensions in [
            ("EC", "z", dict(liftMM=14, discMM=48, boreMM=14)),
            ("HY", "y", dict(strokeMM=64, extensionMM=64, boreMM=36)),
            ("SBV", "x", dict(teeth=16, mateTeeth=28, spiralDegrees=-25)),
            ("RCH", "x", dict(spanPitches=8, pitchMM=6)),
            ("RCH", "y", dict(spanPitches=20, pitchMM=4)),
            ("TBL", "y", dict(spanPitches=20, pitchMM=3)),
            ("OC", "y", dict(boreMM=10)),
            ("RP", "z", dict(teeth=28)),
        ]:
            ready, count = insert(s, code, axis, [18, 12, -3], "trial", dimensions)
            assert len(ready["bodies"]) == count
            s.cancel(ready)


def drive_cam(s, pivot):
    # The disc rotates around its bore. A dense linear track follows the
    # translating roller. Hold the first and last interval at top dead center
    # and leave 0.004 mm elsewhere for the interpolation error.
    definition = s.edit("insert_mechanical_part", code="EC")
    r = definition["dimensions"]["discMM"] / 2 + 6
    e = definition["dimensions"]["liftMM"] / 2
    keys = []
    for i in range(121):
        a = math.tau * i / 120
        x = e * math.cos(a) + math.sqrt(r * r - (e * math.sin(a))**2)
        keys.append(dict(fraction=i / 120, value=0 if i <= 1 or i >= 119 else x - (r + e) + .004))
    bodies = s.manifest()["bodies"]
    disc = next(b["id"] for b in bodies if b["name"].endswith("Disc"))
    roller = next(b["id"] for b in bodies if b["name"].endswith("Follower"))
    drive = dict(rpm=12, turns=1, stages=[
        dict(kind="motor", body=disc, axis="z", pivot=pivot),
        dict(kind="slideTrack", body=roller, axis="x", track=dict(keys=keys, cycles=1, curve="linear"))])
    s.edit("motor", action="save", drive=drive)


def create(client, directory, row):
    name, stem, *_, parts = row
    total = 0
    with DocSession.new(client) as s:
        for code, prefix, axis, point in parts:
            ready, count = insert(s, code, axis, point, prefix)
            s.apply(ready)
            total += count
        if name.startswith("250"):
            drive_cam(s, next(p for code, _, _, p in parts if code == "EC"))
        check = s.edit("check_assembly")
        assert check["passed"] and check["bodyCount"] == total, check
        s.call("studio", action="show", preset="cinema", cameraAngles=dict(azimuth=-74, elevation=58), frameFill=.88)
        s.edit("saved_view", action="save", name="On the bench")
        s.call("export_image", subject="studio", resolution="hd", path=str(directory / "screenshots" / (stem + ".png")))
        s.call("studio", action="model")
        s.save(directory / (name + ".maccad"))


def exercise(client, directory, row):
    name, _, key, value, suffix, axis, expected, _ = row
    with tempfile.TemporaryDirectory() as path, DocSession.open_copy(client, directory / (name + ".maccad"), path) as s:
        def maximum():
            model = s.model()
            body = next(r["id"] for r in model["manifest"]["bodies"] if r["name"].endswith(suffix))
            return next(b["maximumMM"][axis] for b in model["document"]["bodies"] if b["id"] == body)

        if name.startswith("250"):
            stage = s.call("motor", action="show", fraction=.5)["stages"][-1]
            assert math.isclose(stage["value"], -9.996), stage
            s.call("motor", action="close")
        before = maximum()
        s.run("edit_parameter", timeout=40, interval=0.03, action="set", name=key, formula=formula(f"{value} mm"))
        change = maximum() - before
        assert abs(change - expected) < 1e-3, (name, change)
        assert s.edit("check_assembly")["passed"]
        s.save()
        print(name, key, value, suffix, change)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    parser.add_argument("--create", type=Path, help="Create the examples in a new folder")
    parser.add_argument("--catalog", nargs="*", help="Check all catalog defaults or selected codes only")
    parser.add_argument("--variations", action="store_true", help="Exercise non-default inputs")
    parser.add_argument("--only", type=str, help="Example number")
    args = parser.parse_args()
    with Client(str(resolve_executable(args.executable)), sys.stderr, "--mcp-tools", "studies,studio,motion") as host:
        host.initialize("Mechanism catalog review")
        if args.variations:
            variations(host)
        elif args.catalog is not None:
            catalog(host, args.catalog)
        else:
            target = EXAMPLES
            if args.create:
                target = args.create.resolve()
                (target / "screenshots").mkdir(parents=True)
            for row in examples:
                if not args.only or row[0].startswith(args.only):
                    if args.create:
                        create(host, target, row)
                    exercise(host, target, row)
