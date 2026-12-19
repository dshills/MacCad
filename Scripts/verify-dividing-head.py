#!/usr/bin/env python3
"""Inspect the 40:1 dividing head, step the crank and lengthen the spindle in an isolated copy."""
import argparse
from pathlib import Path
import json
import shutil
from maccad_mcp import DocSession, EXAMPLES, temp_client

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("executable")
parser.add_argument("--model", type=Path, default=EXAMPLES / "283 Universal Dividing Head.maccad")
parser.add_argument("--renders", type=Path)
parser.add_argument("--views", nargs="+")
parser.add_argument("--images-only", action="store_true")
args = parser.parse_args()
model = json.loads((args.model / "manifest.json").read_bytes())
with temp_client(args.executable, name="dividing", isolate_home=True) as (client, root):
    print(len(client.tool_names()), "MCP tools", flush=True)
    with DocSession.open_copy(client, args.model, root) as s:
        print("Opened", len(model["bodies"]), "bodies", flush=True)
        assert not s.opened["rebuildIssues"], str(s.opened["rebuildIssues"])[:700]
        if args.renders:
            args.renders.mkdir(exist_ok=True)
            for view in model["savedCameraViews"]:
                if args.views and view["name"] not in args.views:
                    continue
                s.call("saved_view", action="recall", viewID=view["id"])
                image = root / (view["name"]+".png")
                s.call("export_image", subject="studio", resolution="hd", path=str(image))
                shutil.copy2(image, args.renders / image.name)
                print("Rendered", image.name, flush=True)
        if not args.images_only:
            def body(name):
                return next(b["id"] for b in model["bodies"] if b["name"]==name)

            def pose(angle, tilt=0, feed=0):
                state=s.edit("compound_motion", action="show", angleDegrees=angle, steeringDegrees=tilt,
                             pitchDegrees=feed, detail=True)
                return {t["body"]:t["transform"] for t in state["transforms"]}

            def drawbar():
                return next(b["minimumMM"][0] for b in s.model()["document"]["bodies"] if b["id"]==body("Hollow spindle"))

            circles=[f["parameters"]["pattern"]["count"] for f in model["features"] if f["type"]=="hole" and f["name"].startswith("Circle")]
            assert circles==[27,33,37,39]
            settings=[client.call("drive_engineering",action="index",divisions=37,circles=circles,step=i) for i in range(37)]
            first=settings[0]
            assert [first[k] for k in ["turns","holes","circle","sectorPins"]]==[1,3,37,4]
            assert {item["startHole"] for item in settings}==set(range(1,38))
            assert settings[-1]["endHole"]==1 and settings[-1]["nextAngleDegrees"]==360
            zero=pose(0)
            indexed=s.edit("compound_motion", action="index", divisions=37, station=1, detail=True)
            assert indexed["angleDegrees"]==first["stepDegrees"] and not indexed["playing"]
            one={t["body"]:t["transform"] for t in indexed["transforms"]}
            assert one==pose(first["stepDegrees"])
            for name in ("Single start worm","Forty tooth wheel","Hollow spindle","Crank boss","Sample cut · 37 teeth"):
                assert zero[body(name)] != one[body(name)],name
            assert zero[body("Index plate")]==one[body("Index plate")]
            assert zero[body("Index plate")]!=pose(0,90)[body("Index plate")]
            assert zero[body("Live center")]!=pose(0,0,-12)[body("Live center")]
            s.edit("compound_motion",action="close")
            print("37 unique positions and wrap, worm drive, tilt and quill verified",flush=True)
            old=drawbar()
            assert abs(old+124)<1e-4,old
            config=next(c["id"] for c in model["configurations"] if c["name"]=="Long drawbar")
            proposal=s.edit("project",action="preview",changes=[dict(designID=model["documentId"],configurationID=config)])
            assert proposal["ready"] and drawbar()==old,proposal.get("issues")
            s.edit("project",action="apply",proposalID=proposal["proposalID"])
            assert abs(drawbar()+144)<1e-4
            s.reopen(compact=True)
            assert not s.opened["rebuildIssues"] and abs(drawbar()+144)<1e-4
            print("Spindle extension 24 to 44 mm verified through project preview, apply, save and reopen.")
