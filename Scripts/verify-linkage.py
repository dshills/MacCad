#!/usr/bin/env python3
"""Drive a copy of Rivola with MCP, verify motion and power, and reopen it."""
import argparse
import json
import math
from pathlib import Path
import shutil
import sys
from tempfile import TemporaryDirectory
import time

from maccad_mcp import Client

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / ".build/DerivedData/Build/Products/Debug/MacCad.app/Contents/MacOS/MacCad"
SOURCE = ROOT / "Examples/271 Rivola Four Bar.maccad"


def verify(client, folder, images):
    path = folder / SOURCE.name
    original = (SOURCE / "manifest.json").read_bytes()
    shutil.copytree(SOURCE, path)
    client.initialize("Rivola drive study")
    doc = client.call("open_document", path=str(path), compact=True)
    current = dict(document=doc["id"], revision=doc["revision"])
    view = json.loads(original)["savedCameraViews"][0]["id"]
    client.call("saved_view", document=doc["id"], action="recall", viewID=view)
    client.call("studio", document=doc["id"], action="show", frameFill=.76)
    graph = client.call("assembly_mechanism", **current)["mechanism"]
    crank = graph["constraints"][0]["b"]["body"]
    pin = [-30, 12, 19]
    study = dict(drivers=[dict(constraint=1, ratio=1)], sweepDegrees=90, steps=18,
                 rpm=10, inputRadiusMM=30, gravity=[0, -10, 0],
                 tracer=dict(body=crank, point=pin),
                 loads=[dict(body=crank, massKG=2, center=pin)])

    def run(**args):
        return client.call("linkage", **current, **args)

    def capture(name):
        filename = folder / (name + ".png")
        client.call("export_image", document=current["document"], subject="studio",
                    resolution="hd", path=str(filename))
        if images:
            shutil.copy2(filename, images)
        return filename.read_bytes()

    report = run(study=study, includeReactions=True)
    assert report["complete"] and len(report["frames"]) == 19 and not report["configured"]
    assert report["revision"] == current["revision"]
    for row in report["frames"]:
        angle = math.radians(row["degrees"])
        x = 36 * math.cos(angle) - 48 * math.sin(angle)
        y = 36 * math.sin(angle) + 48 * math.cos(angle)
        assert math.dist(row["trace"], [x-66, y-36, 19]) < 1e-6
        data = row["dynamics"]
        assert abs(data["torqueNM"] - .02*x) < 1e-6
        assert abs(data["mechanicalAdvantage"] - .5) < 1e-6
        assert abs(data["equivalentInertiaKGM2"] - .0072) < 1e-6
        assert len(data["reactions"]) == 4
    print("Rivola 19 poses, 60 mm radius, 0.72 to -0.96 N·m, 0.5× advantage")
    stopped = run(study={**study, "sweepDegrees": 180})
    assert not stopped["complete"] and "Dead center" in stopped["stop"]
    assert stopped["frames"][-1]["degrees"] == 120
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
    assert run(study=study)["revision"] == doc["revision"]
    saved = run(study=study, saveStudy=True)
    assert saved["configured"] and saved["revision"] > current["revision"]
    try:
        run(clearStudy=True)
    except RuntimeError as exc:
        assert "revision" in str(exc)
    else:
        raise AssertionError("Cleared a study with a stale revision")
    client.call("save_document", document=doc["id"])
    client.call("close_document", document=doc["id"])
    reopened = client.call("open_document", path=str(path), compact=True)
    current.update(document=reopened["id"], revision=reopened["revision"])
    assert run()["study"] == saved["study"]
    applied = run(applyStep=9)
    assert applied["revision"] > current["revision"]
    current["revision"] = applied["revision"]
    resumed = run()
    assert math.dist(resumed["frames"][0]["trace"], report["frames"][9]["trace"]) < 1e-6
    assert not run(clearStudy=True)["configured"]
    client.call("save_document", document=current["document"])
    client.call("close_document", document=current["document"])
    assert (SOURCE / "manifest.json").read_bytes() == original
    print("Toggle stop, rendered poses, playback, revision guard, save/reopen, pose application and clear passed.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=APP)
    parser.add_argument("--images", type=Path)
    args = parser.parse_args()
    if args.images:
        args.images.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory() as temp, Client(str(args.app), sys.stderr, timeout=180) as host:
        verify(host, Path(temp), args.images)
