#!/usr/bin/env python3
"""Verify the inverse designer and Leonardo against a disposable native MCP host."""
import argparse
import json
import math
from pathlib import Path
import shutil
import sys
from tempfile import TemporaryDirectory
from time import perf_counter

from maccad_mcp import Client

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / ".build/DerivedData/Build/Products/Debug/MacCad.app/Contents/MacOS/MacCad"
SOURCE = ROOT / "Examples/276 Leonardo Ornithopter.maccad"


def synthesize(client, folder):
    doc = client.call("new_document")
    ref = dict(document=doc["id"], revision=doc["revision"])
    spec = dict(strokeDegrees=65, groundMM=150, maxCrankMM=100, minTransmissionDegrees=28, resistingNM=4)
    def search(**options):
        return client.call("synthesize_linkage", **ref, **spec, **options)
    found = search()["candidates"]
    assert len(found) == 3 and found[0]["peakTorqueNM"] <= found[1]["peakTorqueNM"]
    assert search(buildRank=1, preview=True)["revision"] == ref["revision"]
    ref["revision"] = search(buildRank=1)["revision"]
    motion = client.call("linkage", **ref)
    assert motion["complete"]
    angles = [math.degrees(math.atan2(y, x-spec["groundMM"])) for x, y, _ in (f["trace"] for f in motion["frames"])]
    assert math.isclose(max(angles)-min(angles), 65, abs_tol=.12)
    client.call("save_document", document=doc["id"], path=str(folder/"Rocker.maccad"))
    client.call("close_document", document=doc["id"])
    print("Inverse search, preview, build and solved swing", round(max(angles)-min(angles), 3), "degrees")

    source = ROOT / "Examples/277 Vinci Rocker.maccad"
    model = shutil.copytree(source, folder/source.name)
    opened = client.call("open_document", path=str(model), compact=True)
    assert opened["activeBodyCount"] == 8 and not opened["rebuildIssues"]
    ref = dict(document=opened["id"], revision=opened["revision"])
    baseline = client.call("linkage", **ref)
    assert baseline["study"]["rpm"] == 30
    slower = client.call("linkage", **ref, study=dict(baseline["study"], rpm=15), previewStep=21)
    assert slower["complete"] and slower["frames"][21]["degrees"] == 105
    assert all(math.dist(a["trace"], b["trace"]) < 1e-5
               for a, b in zip(slower["frames"], motion["frames"], strict=True))
    client.call("linkage", **ref, previewStep=-1)
    assert client.call("linkage", **ref)["study"]["rpm"] == 30
    client.call("close_document", document=opened["id"])
    print("Vinci at half speed follows the same path and keeps its saved 30 rpm")


def verify(client, folder, images, animate):
    original = (SOURCE/"manifest.json").read_bytes()
    m = json.loads(original)
    path = shutil.copytree(SOURCE, folder/SOURCE.name)
    client.initialize("Leonardo study")
    started = perf_counter()
    doc = client.call("open_document", path=str(path), compact=True)
    assert doc["activeBodyCount"] == len(m["bodies"]) and not doc["rebuildIssues"], str(doc)[:500]
    print("Opened", doc["activeBodyCount"], "bodies in", round(perf_counter()-started, 3), "s")
    ref = dict(document=doc["id"], revision=doc["revision"])
    def call(name, **args):
        return client.call(name, **ref, **args)
    def frame(name):
        file = folder/(name+".png")
        client.call("export_image", document=doc["id"], subject="studio", resolution="hd", path=str(file))
        shutil.copy2(file, images)
    def recall(view):
        client.call("saved_view", document=doc["id"], action="recall", viewID=view["id"])
    members = call("frame")["members"]
    assert len(members) == 164
    if images:
        for view in m["savedCameraViews"]:
            recall(view)
            frame(view["name"].lower())
    recall(m["savedCameraViews"][0])
    start = perf_counter()
    study = call("linkage", previewStep=0, includePoses=True)
    frames = study["frames"]
    assert study["complete"] and len(frames) == 121
    assert math.dist(frames[0]["trace"],frames[-1]["trace"]) < 1e-5
    assert math.isclose(frames[60]["trace"][2],-137.552,abs_tol=.01)
    print(len(frames),"poses in",round(perf_counter()-start,3),"s. Peak",round(max(abs(f["dynamics"]["torqueNM"]) for f in frames),4),"Nm")
    groups = [g["name"] for g in m["mechanism"]["groups"]]
    for f in frames:
        theta = f["degrees"]
        lift = 25 * math.sin(math.radians(theta - 180))**4 if theta > 180 else 0
        steer = 8 * math.sin(math.radians(theta/2))**4
        pedal = 3*theta
        angles = [theta,-pedal,-lift,lift,pedal,-pedal,-pedal,steer]
        assert math.dist(f["driverDegrees"], angles) < 1e-6
        # Read the solved transforms, independent of the requested drive angles.
        def pose(name):
            return f["poses"][groups.index(name)]
        for sign,name in ((1,"Starboard treadle"),(-1,"Port treadle")):
            treadle = pose(name)
            assert math.dist(treadle["rotation"][:3],[0,0,0]) < 1e-6
            a = math.radians(pedal)
            delta = [0, -sign*20*math.sin(a), sign*20*(math.cos(a)-1)]
            assert math.dist(treadle["translation"],delta) < 1e-4
        for name in ("Tiller","Rudder"):
            x,y,z,w = pose(name)["rotation"]
            assert abs(math.degrees(2*math.atan2(z,w))-steer) < 1e-5
    print("Three pedal turns with level treadles, matching tiller and rudder through 8 degrees")
    travel = math.dist(frames[90]["trace"],frames[30]["trace"])
    assert math.isclose(travel, 2*math.hypot(153,21)*math.sin(math.radians(12.5)),abs_tol=.001)
    print("Feathering moves tracer", round(travel,3), "mm at matching crank height")
    def supports():
        flex = call("flexible_components", displayed=True)
        assert "problem" not in flex, flex.get("problem")
        assert len(flex["reports"]) == len(m["flexibleComponents"])
        return {r["name"]:r for r in flex["reports"]}
    raised = supports()
    call("linkage",previewStep=60)
    lowered = supports()
    assert math.isclose(lowered["Port return"]["lengthMM"]-raised["Port return"]["lengthMM"],52,abs_tol=1e-4)
    for side in ("1","-1"):
        key = "Steering line " + side
        for report in (raised,lowered):
            assert math.isclose(report[key]["lengthMM"],math.hypot(304,80),abs_tol=1e-4)
    if images:
        frame("down")
        for step, name in ((30,"drive"), (90,"return")):
            call("linkage",previewStep=step)
            frame(name)
            supports()
        if animate:
            for i in range(60):
                call("linkage",previewStep=2*i)
                frame(f"pose-{i:02}")
                if i%10 == 0:
                    supports()
                    print("Frame",i)
    call("linkage",previewStep=-1)
    # Hold both wrists at neutral pitch. Only the return stroke should change.
    held = json.loads(json.dumps(study["study"]))
    for drive in held["drivers"]:
        if drive["constraint"] in (18,19):
            drive["cam"]["liftDegrees"] = 0
    fixed = call("linkage",study=held)
    assert fixed["complete"]
    assert math.dist(fixed["frames"][90]["trace"],frames[30]["trace"]) < 1e-4
    assert all(math.dist(a["trace"],b["trace"]) < 1e-4
               for a,b in zip(fixed["frames"][:61],frames[:61],strict=True))
    # Save at full lift, reopen and check that the lobe finishes in phase.
    applied = call("linkage",applyStep=90)
    assert applied["revision"] > ref["revision"]
    client.call("save_document",document=doc["id"])
    client.call("close_document",document=doc["id"])
    doc = client.call("open_document",path=str(path),compact=True)
    ref.update(document=doc["id"],revision=doc["revision"])
    resumed = call("linkage")
    assert resumed["complete"]
    assert all(math.dist(a["trace"],b["trace"]) < 1e-4
               for a,b in zip(resumed["frames"][:31],frames[90:],strict=True))
    print("Neutral pitch, cam phase and 31 saved return poses verified after reopening")
    client.call("close_document",document=doc["id"])
    assert original == (SOURCE/"manifest.json").read_bytes()
    synthesize(client, folder)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app",type=Path,default=APP)
    parser.add_argument("--images",type=Path)
    parser.add_argument("--animate",action="store_true")
    args = parser.parse_args()
    if args.images:
        args.images.mkdir(parents=True,exist_ok=True)
    with TemporaryDirectory() as folder, Client(str(args.app),sys.stderr,timeout=600) as client:
        verify(client,Path(folder),args.images,args.animate)
