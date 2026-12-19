#!/usr/bin/env python3
"""Run the calendar, inspect the escapement and rebuild a variant in an isolated copy."""
import argparse
from pathlib import Path
import json
import shutil
from maccad_mcp import DocSession, EXAMPLES, temp_client

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("executable")
parser.add_argument("--model", type=Path, default=EXAMPLES / "282 Astronomical Regulator.maccad")
parser.add_argument("--renders", type=Path)
parser.add_argument("--views", nargs="+")
parser.add_argument("--images-only", action="store_true")
args = parser.parse_args()
model = json.loads((args.model / "manifest.json").read_bytes())
with temp_client(args.executable, name="regulator", isolate_home=True) as (client, root):
    print(len(client.tool_names()), "MCP tools", flush=True)
    with DocSession.open_copy(client, args.model, root) as s:
        print("Opened", len(model["bodies"]), "bodies", flush=True)
        assert not s.opened["rebuildIssues"], str(s.opened["rebuildIssues"])[:700]
        def bob_position():
            body=next(b["id"] for b in model["bodies"] if b["name"]=="Bob 1")
            bob=next(b for b in s.model()["document"]["bodies"] if b["id"]==body)
            return (bob["minimumMM"][2]+bob["maximumMM"][2])/2
        assert abs(bob_position()+1140)<1e-4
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
            def pose(angle,days):
                return s.edit("compound_motion",action="show",angleDegrees=angle,
                              steeringDegrees=days,pitchDegrees=0,detail=True)
            start=pose(0,59)
            assert start["almanac"]["day"]==29 and start["almanac"]["month"]==2
            hold=pose(17,59)
            end=pose(19,60)
            assert end["almanac"]["day"]==1 and end["almanac"]["month"]==3
            def transform(state, name):
                body=next(b["id"] for b in model["bodies"] if b["name"]==name)
                return next(t["transform"] for t in state["transforms"] if t["body"]==body)
            assert transform(start,"Sweep stem")==transform(hold,"Sweep stem")
            assert transform(start,"Bob 1")!=transform(hold,"Bob 1")
            for name in ["Bob 1","Luna","Month stem","Perpetual date stem","Sweep stem","Gravity arm 1"]:
                assert transform(start,name)!=transform(end,name), name
            s.edit("compound_motion", action="close")
            print("Leap day to March 1 and motion verified",end["movingBodies"],flush=True)
            configs=s.call("list_configurations")["configurations"]
            s.run("preview_configuration",configurationID=configs[1]["id"],timeout=240)
            s.reopen(compact=True)
            assert not s.opened["rebuildIssues"]
            assert abs(bob_position()+1060)<1e-4
            updated=json.loads((s.path/"manifest.json").read_bytes())
            assert updated["parameters"][0]["formula"]["text"]=="900 mm"
            assert next(b["appearance"] for b in updated["bodies"] if b["name"]=="Bob 3")=="turnedAluminum"
            print("Marine variant saved, reopened and verified")
