#!/usr/bin/env python3
"""Exercise the native Argento II model, tilt joint and focus hood in a scratch copy."""
import argparse
import json
from pathlib import Path
import shutil

from argento_ii import MODEL
from maccad_mcp import (DEFAULT_APP, EXAMPLES, DocSession, check_joint_rotation,
                        check_poses, check_solids, near, param, temp_client)


def verify(doc, model, views, out, cycle):
    ids = {b["name"]: b["id"] for b in model["bodies"]}
    assert not doc.opened["rebuildIssues"], doc.opened["rebuildIssues"][:3]
    print(doc.opened["activeBodyCount"], "bodies,", doc.opened["featureCount"], "features")
    if out:
        out.mkdir(exist_ok=True, parents=True)
        for view in doc.call("saved_view",action="list")["views"]:
            label = view["name"].lower().replace(" ", "-")
            if views and label not in views:
                continue
            doc.call("saved_view",action="recall",viewID=view["id"])
            path = doc.path.parent/"scene.png"
            doc.call("export_image",subject="studio",resolution="uhd" if label=="argento-ii" else "hd",path=str(path),overwrite=True)
            shutil.copyfile(path,out/("358-"+label+".png"))
            print("Rendered",label)

    assert check_solids(doc,"Rest")
    poses = {}
    for angle, tilt in [(0,0),(85,45),(145,90),(215,90),(360,0)]:
        state = doc.edit("compound_motion",action="show",angleDegrees=angle,detail=True)
        transforms = {r["body"]:r["transform"] for r in state["transforms"]}
        check_joint_rotation(transforms[ids["Display glass"]]["rotation"],(1,0,0),tilt)
        assert ids["Palm rest"] not in transforms and ids["Monitor axle"] not in transforms
        if tilt:
            poses[tilt] = transforms
    doc.edit("compound_motion",action="close")
    if cycle:
        check_poses(doc.client,doc.path.parent,model,poses)
    def bounds():
        return {b["id"]: (b["minimumMM"][1],b["maximumMM"][1]) for b in doc.model()["document"]["bodies"]}
    before = bounds()
    doc.edit("set_parameters",parameters=[param("shade_depth",8.4)])
    after = bounds()
    for name,bid in ids.items():
        if bid not in before:
            continue
        near(after[bid][0] - before[bid][0],-6 if name.startswith("Shade") else 0)
        near(after[bid][1] - before[bid][1],-6 if name in ("Shade lip","Shade stripe") else 0)
    doc.undo()
    assert bounds()==before
    doc.save()
    print("Display tilted to 90° and returned. Lens shade extended 6 mm without moving the optics.")


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("executable",nargs="?",default=DEFAULT_APP)
    p.add_argument("--model",type=Path,default=EXAMPLES/MODEL)
    p.add_argument("--renders",type=Path)
    p.add_argument("--views",nargs="+")
    p.add_argument("--cycle",action="store_true")
    args = p.parse_args()
    source = args.model/"manifest.json"
    original = source.read_bytes()
    with temp_client(args.executable,name="Argento II",isolate_home=True) as (client,tmp):
        with DocSession.open_copy(client,args.model,tmp) as doc:
            verify(doc,json.loads(original),args.views,args.renders,args.cycle)
    assert source.read_bytes()==original
