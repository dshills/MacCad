#!/usr/bin/env python3
"""Drive a copy of Rivola with MCP, verify motion and power, and reopen it."""
import argparse
import json
import math
from pathlib import Path
import shutil
import time

from maccad_mcp import DEFAULT_APP, DocSession, EXAMPLES, expect_error, temp_client

APP = DEFAULT_APP / "Contents/MacOS/MacCad"
SOURCE = EXAMPLES / "271 Rivola Four Bar.maccad"


def verify(client, folder, images):
    original = (SOURCE / "manifest.json").read_bytes()
    with DocSession.open_copy(client, SOURCE, folder) as s:
        view = json.loads(original)["savedCameraViews"][0]["id"]
        s.call("saved_view", action="recall", viewID=view)
        s.call("studio", action="show", frameFill=.76)
        crank = s.edit("assembly_mechanism")["mechanism"]["constraints"][0]["b"]["body"]
        pin = [-30, 12, 19]
        study = dict(drivers=[dict(constraint=1, ratio=1)], sweepDegrees=90, steps=18,
                     rpm=10, inputRadiusMM=30, gravity=[0, -10, 0],
                     tracer=dict(body=crank, point=pin),
                     loads=[dict(body=crank, massKG=2, center=pin)])

        def run(**args):
            return s.edit("linkage", **args)

        def capture(name):
            filename = folder / (name + ".png")
            s.call("export_image", subject="studio", resolution="hd", path=str(filename))
            if images:
                shutil.copy2(filename, images)
            return filename.read_bytes()

        start_rev = s.revision
        report = run(study=study, includeReactions=True)
        assert report["complete"] and len(report["frames"]) == 19 and not report["configured"]
        assert report["revision"] == start_rev
        for row in report["frames"]:
            angle = math.radians(row["degrees"])
            x = 36 * math.cos(angle) - 48 * math.sin(angle)
            y = 36 * math.sin(angle) + 48 * math.cos(angle)
            assert math.dist(row["trace"], [x - 66, y - 36, 19]) < 1e-6
            data = row["dynamics"]
            assert abs(data["torqueNM"] - .02 * x) < 1e-6 and abs(data["mechanicalAdvantage"] - .5) < 1e-6
            assert abs(data["equivalentInertiaKGM2"] - .0072) < 1e-6 and len(data["reactions"]) == 4
        print("Rivola 19 poses, 60 mm radius, 0.72 to -0.96 N·m, 0.5× advantage")
        stopped = run(study={**study, "sweepDegrees": 180})
        assert not stopped["complete"] and "Dead center" in stopped["stop"] and stopped["frames"][-1]["degrees"] == 120
        first = run(study=study, previewStep=0)
        assert first["previewStep"] == 0 and not first["playing"]
        a = capture("rivola-start")
        assert run(previewStep=18)["previewStep"] == 18
        b = capture("rivola-end")
        assert a.startswith(b"\x89PNG") and b.startswith(b"\x89PNG") and a != b
        assert run(previewStep=0, play=True)["playing"]
        time.sleep(.25)
        paused = run(play=False)
        assert not paused["playing"] and paused["previewStep"] > 0
        assert run(previewStep=-1)["previewStep"] == -1
        assert run(study=study)["revision"] == start_rev
        saved = run(study=study, saveStudy=True)
        assert saved["configured"] and saved["revision"] > start_rev
        expect_error(lambda: s.call("linkage", revision=start_rev, clearStudy=True),
                     "revision", message="Cleared a study with a stale revision")
        s.reopen(compact=True)
        assert run()["study"] == saved["study"]
        before_apply = s.revision
        applied = run(applyStep=9)
        assert applied["revision"] > before_apply
        assert math.dist(run()["frames"][0]["trace"], report["frames"][9]["trace"]) < 1e-6
        assert not run(clearStudy=True)["configured"]
        s.save()
    assert (SOURCE / "manifest.json").read_bytes() == original
    print("Toggle stop, rendered poses, playback, revision guard, save/reopen, pose application and clear passed.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=APP)
    parser.add_argument("--images", type=Path)
    args = parser.parse_args()
    if args.images:
        args.images.mkdir(parents=True, exist_ok=True)
    with temp_client(args.app, name="Rivola drive study", timeout=180) as (host, temp):
        verify(host, temp, args.images)
