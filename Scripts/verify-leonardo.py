#!/usr/bin/env python3
"""Verify the inverse designer and Leonardo against a disposable native MCP host."""
import argparse
import json
import math
from pathlib import Path
import shutil
from time import perf_counter

from maccad_mcp import DEFAULT_APP, DocSession, EXAMPLES, temp_client

APP = DEFAULT_APP / "Contents/MacOS/MacCad"
SOURCE = EXAMPLES / "276 Leonardo Ornithopter.maccad"


def synthesize(client, folder):
    with DocSession.new(client) as s:
        spec = dict(strokeDegrees=65, groundMM=150, maxCrankMM=100, minTransmissionDegrees=28, resistingNM=4)
        found = s.edit("synthesize_linkage", **spec)["candidates"]
        assert len(found) == 3 and found[0]["peakTorqueNM"] <= found[1]["peakTorqueNM"]
        s.edit("synthesize_linkage", **spec, buildRank=1, preview=True)
        s.edit("synthesize_linkage", **spec, buildRank=1)
        motion = s.edit("linkage")
        assert motion["complete"]
        angles = [math.degrees(math.atan2(y, x - spec["groundMM"])) for x, y, _ in (f["trace"] for f in motion["frames"])]
        assert math.isclose(max(angles) - min(angles), 65, abs_tol=.12)
        s.save(folder / "Rocker.maccad")
        print("Inverse search, preview, build and solved swing", round(max(angles) - min(angles), 3), "degrees")

    with DocSession.open_copy(client, EXAMPLES / "277 Vinci Rocker.maccad", folder) as s:
        assert s.opened["activeBodyCount"] == 8 and not s.opened["rebuildIssues"]
        baseline = s.edit("linkage")
        assert baseline["study"]["rpm"] == 30
        slower = s.edit("linkage", study=dict(baseline["study"], rpm=15), previewStep=21)
        assert slower["complete"] and slower["frames"][21]["degrees"] == 105
        assert all(math.dist(a["trace"], b["trace"]) < 1e-5
                   for a, b in zip(slower["frames"], motion["frames"], strict=True))
        s.edit("linkage", previewStep=-1)
        assert s.edit("linkage")["study"]["rpm"] == 30
        print("Vinci at half speed follows the same path and keeps its saved 30 rpm")


def verify(client, folder, images, animate):
    original = (SOURCE / "manifest.json").read_bytes()
    m = json.loads(original)
    started = perf_counter()
    with DocSession.open_copy(client, SOURCE, folder) as s:
        assert s.opened["activeBodyCount"] == len(m["bodies"]) and not s.opened["rebuildIssues"], str(s.opened)[:500]
        print("Opened", s.opened["activeBodyCount"], "bodies in", round(perf_counter() - started, 3), "s")

        def frame(name):
            file = folder / (name + ".png")
            s.call("export_image", subject="studio", resolution="hd", path=str(file))
            shutil.copy2(file, images)

        def recall(view):
            s.call("saved_view", action="recall", viewID=view["id"])

        assert len(s.edit("frame")["members"]) == 164
        if images:
            for view in m["savedCameraViews"]:
                recall(view)
                frame(view["name"].lower())
        recall(m["savedCameraViews"][0])
        start = perf_counter()
        study = s.edit("linkage", previewStep=0, includePoses=True)
        frames = study["frames"]
        assert study["complete"] and len(frames) == 121
        assert math.dist(frames[0]["trace"], frames[-1]["trace"]) < 1e-5
        assert math.isclose(frames[60]["trace"][2], -137.552, abs_tol=.01)
        print(len(frames), "poses in", round(perf_counter() - start, 3), "s. Peak",
              round(max(abs(f["dynamics"]["torqueNM"]) for f in frames), 4), "Nm")
        groups = [g["name"] for g in m["mechanism"]["groups"]]
        for f in frames:
            theta = f["degrees"]
            lift = 25 * math.sin(math.radians(theta - 180))**4 if theta > 180 else 0
            steer = 8 * math.sin(math.radians(theta / 2))**4
            pedal = 3 * theta
            assert math.dist(f["driverDegrees"], [theta, -pedal, -lift, lift, pedal, -pedal, -pedal, steer]) < 1e-6
            # Read the solved transforms, independent of the requested drive angles.
            for sign, name in ((1, "Starboard treadle"), (-1, "Port treadle")):
                treadle = f["poses"][groups.index(name)]
                assert math.dist(treadle["rotation"][:3], [0, 0, 0]) < 1e-6
                a = math.radians(pedal)
                assert math.dist(treadle["translation"], [0, -sign * 20 * math.sin(a), sign * 20 * (math.cos(a) - 1)]) < 1e-4
            for name in ("Tiller", "Rudder"):
                _, _, z, w = f["poses"][groups.index(name)]["rotation"]
                assert abs(math.degrees(2 * math.atan2(z, w)) - steer) < 1e-5
        print("Three pedal turns with level treadles, matching tiller and rudder through 8 degrees")
        travel = math.dist(frames[90]["trace"], frames[30]["trace"])
        assert math.isclose(travel, 2 * math.hypot(153, 21) * math.sin(math.radians(12.5)), abs_tol=.001)
        print("Feathering moves tracer", round(travel, 3), "mm at matching crank height")

        def supports():
            flex = s.edit("flexible_components", displayed=True)
            assert "problem" not in flex, flex.get("problem")
            assert len(flex["reports"]) == len(m["flexibleComponents"])
            return {r["name"]: r for r in flex["reports"]}

        raised = supports()
        s.edit("linkage", previewStep=60)
        lowered = supports()
        assert math.isclose(lowered["Port return"]["lengthMM"] - raised["Port return"]["lengthMM"], 52, abs_tol=1e-4)
        for side in ("1", "-1"):
            for report in (raised, lowered):
                assert math.isclose(report["Steering line " + side]["lengthMM"], math.hypot(304, 80), abs_tol=1e-4)
        if images:
            frame("down")
            for step, name in ((30, "drive"), (90, "return")):
                s.edit("linkage", previewStep=step)
                frame(name)
                supports()
            if animate:
                for i in range(60):
                    s.edit("linkage", previewStep=2 * i)
                    frame(f"pose-{i:02}")
                    if i % 10 == 0:
                        supports()
                        print("Frame", i)
        s.edit("linkage", previewStep=-1)
        # Hold both wrists at neutral pitch. Only the return stroke should change.
        held = json.loads(json.dumps(study["study"]))
        for drive in held["drivers"]:
            if drive["constraint"] in (18, 19):
                drive["cam"]["liftDegrees"] = 0
        fixed = s.edit("linkage", study=held)
        assert fixed["complete"] and math.dist(fixed["frames"][90]["trace"], frames[30]["trace"]) < 1e-4
        assert all(math.dist(a["trace"], b["trace"]) < 1e-4 for a, b in zip(fixed["frames"][:61], frames[:61], strict=True))
        # Save at full lift, reopen and check that the lobe finishes in phase.
        prev_rev = s.revision
        applied = s.edit("linkage", applyStep=90)
        assert applied["revision"] > prev_rev
        s.reopen(compact=True)
        resumed = s.edit("linkage")
        assert resumed["complete"]
        assert all(math.dist(a["trace"], b["trace"]) < 1e-4 for a, b in zip(resumed["frames"][:31], frames[90:], strict=True))
        print("Neutral pitch, cam phase and 31 saved return poses verified after reopening")
    assert original == (SOURCE / "manifest.json").read_bytes()
    synthesize(client, folder)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=APP)
    parser.add_argument("--images", type=Path)
    parser.add_argument("--animate", action="store_true")
    args = parser.parse_args()
    if args.images:
        args.images.mkdir(parents=True, exist_ok=True)
    with temp_client(args.app, name="Leonardo study", timeout=600) as (client, folder):
        verify(client, folder, args.images, args.animate)
