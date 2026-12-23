#!/usr/bin/env python3
"""MOD-103, MOD-105. Verify the two revolved parts and the accessory's fitted motion."""
import argparse
import json
from math import hypot
from pathlib import Path

from argento_shade import MODEL, BARREL, CAMERA, construct
from maccad_mcp import DEFAULT_APP, DocSession, EXAMPLES, near, param, temp_client


def verify(s, model, renders):
    assert not s.opened["rebuildIssues"], s.opened["rebuildIssues"]
    names = {b["name"]:b["id"] for b in model["bodies"]}
    shade = ["Shade barrel", "Shade pilot", "Shade band"]
    assert s.opened["activeBodyCount"] == len(model["bodies"])
    views = {v["name"]:v["id"] for v in model["savedCameraViews"]}

    def recall(name):
        s.call("saved_view",action="recall",viewID=views[name])

    def render(name):
        if renders:
            target = renders/f"354-{name}.png"
            s.call("export_image",subject="studio",resolution="hd",path=str(target.resolve()),overwrite=True)

    def adjust(lift, pilot=47.9, hood=4.5):
        s.edit("set_parameters",parameters=[param("hood_depth",hood),param("pilot_diameter",pilot),
                                            param("shade_lift",lift)])

    def fit(distance=0, first="Shade barrel", second="Shade pilot"):
        r = s.call("measure",kind="clearance",body=names[first],otherBody=names[second])
        near(r["overlapMM3"],0,1e-6)
        near(r["distanceMM"],distance,1e-6)

    def geometry():
        return {b["id"]:b for b in s.model()["document"]["bodies"]}

    def motion():
        for angle, travel in [(0,0),(70,-6),(145,-6),(240,-6),(335,0),(360,0)]:
            report = s.edit("compound_motion",action="show",angleDegrees=angle,detail=True)
            poses = {r["body"]:r["transform"] for r in report["transforms"]}
            for part in shade + ["Hood","Element 1"]:
                moved = poses[names[part]]
                near(moved["translation"][1],travel)
                assert moved == poses[names["Hood"]]
        s.edit("compound_motion",action="close")

    recall("Close focus")
    render("argento-close-focus-shade")
    bodies = geometry()
    barrel = bodies[names["Shade barrel"]]
    assert barrel["solidCount"] == 1
    near(barrel["volumeMM3"],24890.0335612744,1e-6)
    for axis,(a,b) in enumerate([(-25.4,29.4),(-110.5,-62.5),(4.6,59.4)]):
        near(barrel["minimumMM"][axis],a)
        near(barrel["maximumMM"][axis],b)
    fit()
    fit(0,"Shade pilot","Hood")
    fit(0,"Shade barrel","Shade band")
    report = s.edit("check_assembly",bodyIDs=[names[n] for n in shade],limit=8)
    assert report["complete"] and report["passed"], report["overlaps"]
    print("Nominal sleeve",barrel["volumeMM3"],"mm³,",report["scopePairCount"],"pairs clear of overlap.")
    motion()

    # Unseat by 1 mm to remove the shoulder from the minimum-distance test.
    # Five millimeters of the pilot remain inside the sleeve.
    recall("Axial fit")
    adjust(9)
    fit(hypot(3,.05))
    render("axial-fit")
    adjust(1)
    fit(.05)
    adjust(1,47.8)
    fit(.10)
    assert not s.reopen(compact=True)["rebuildIssues"]
    fit(.10)
    adjust(1,48.1)
    conflict = s.call("measure",kind="clearance",body=names["Shade barrel"],otherBody=names["Shade pilot"])
    assert conflict["overlapMM3"] > 30, conflict
    adjust(0,hood=6.5)
    fit()
    fit(0,"Shade pilot","Hood")
    changed = geometry()
    for name in shade+["Element 1"]:
        bid = names[name]
        near(changed[bid]["minimumMM"][1]-bodies[bid]["minimumMM"][1],-2 if name in shade else 0)
    adjust(0)
    motion()
    s.save()
    print("6 mm travel. 0.05 → 0.10 mm radial gap, oversize interference, hood edit and restore passed.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable",nargs="?",default=DEFAULT_APP)
    parser.add_argument("--renders",type=Path)
    args = parser.parse_args()
    if args.renders:
        args.renders.mkdir(parents=True,exist_ok=True)
    sources = [EXAMPLES/n/"manifest.json" for n in (MODEL,CAMERA,BARREL)]
    saved = [p.read_bytes() for p in sources]
    model = json.loads(saved[0])
    assert model == json.loads(json.dumps(construct())), "Regenerate the shade from Argento and the saved barrel setup"
    with temp_client(args.executable,name="Argento shade",isolate_home=True) as (client,tmp):
        with DocSession.open_copy(client,EXAMPLES/BARREL,tmp) as machine:
            live = machine.edit("factory",action="inspect",detail=True)["setup"]
            assert json.loads(json.dumps(construct(live))) == model, "MCP profile differs from the installed shade"
        with DocSession.open_copy(client,EXAMPLES/MODEL,tmp) as doc:
            verify(doc,model,args.renders)
    assert saved == [p.read_bytes() for p in sources]
