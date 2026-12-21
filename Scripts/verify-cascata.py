#!/usr/bin/env python3
"""Check Cascata in an isolated MacCad MCP session."""
import argparse
from pathlib import Path
import json
from uuid import uuid4
import shutil

from cascata import MODEL, Cascata
from cascata_check import probe
from maccad_mcp import DocSession,temp_client,EXAMPLES,DEFAULT_APP,check_joint_rotation,param,near


def poses(d,model,path):
    """Freeze the real world transforms in temporary OCCT models."""
    names={b["name"]:b["id"] for b in model["bodies"]}
    source={o["bodyId"]:f["id"] for f in model["features"] for o in f["outputs"]}
    for angle in (6,12,60,83,90,150,184,220,281,328,360):
        frame=d.edit("compound_motion",action="show",angleDegrees=angle,detail=True)
        transforms={t["body"]:t["transform"] for t in frame["transforms"]}
        for label,turns in [("Sun",1),("Pocket wheel",.25),("Planet 1",-.5),("Pocket hand",.25)]:
            check_joint_rotation(transforms[names[label]]["rotation"],(0,-1,0),angle*turns)
        sample=dict(model,documentId=str(uuid4()),features=list(model["features"]))
        sample.pop("compoundMotion")
        for b,t in transforms.items():
            sample["features"].append(dict(
                enabled=True,id=str(uuid4()),name="Solved pose",type="transform",
                parameters={field:t[field] for field in ("translation","rotation")},
                inputs=[dict(kind="body",role="target",featureId=source[b],bodyId=b)],
                outputs=[dict(bodyId=b,disposition="update",provenanceKey="target/"+b)]))
        pose=path / f"Step-{angle}.maccad"
        pose.mkdir()
        (pose/"manifest.json").write_text(json.dumps(sample))
        with DocSession.open(d.client,pose,compact=True) as doc:
            assert not doc.opened["rebuildIssues"],doc.opened["rebuildIssues"][:1]
            q=doc.edit("check_assembly",bodyIDs=list(transforms),limit=6)
            assert q["passed"] and q["complete"],(angle,q["overlaps"],q["issues"])
            print(angle,"degrees",q["scopePairCount"],"moving pairs passed")
    d.edit("compound_motion",action="close")


parser=argparse.ArgumentParser(description=__doc__)
parser.add_argument("--movie",type=Path)
parser.add_argument("app",nargs="?",default=DEFAULT_APP)
parser.add_argument("--build",action="store_true")
parser.add_argument("--renders",type=Path)
parser.add_argument("--export",action="store_true")
parser.add_argument("--poses",action="store_true")
args=parser.parse_args()
with temp_client(args.app,name="Cascata",isolate_home=True,timeout=600) as (client,folder):
    if args.build:
        model=Cascata().build()
        path=folder/MODEL
        path.mkdir()
        (path/"manifest.json").write_text(json.dumps(model))
    else:
        path=shutil.copytree(EXAMPLES/MODEL,folder/MODEL)
        model=json.loads((path/"manifest.json").read_text())
    assert model==json.loads(json.dumps(Cascata().build()))
    with DocSession.open(client,path,compact=True) as d:
        assert not d.opened["rebuildIssues"], d.opened["rebuildIssues"][:2]
        bodies=d.model()["document"]["bodies"]
        assert len(bodies)==162
        assert all(max(b-a for a,b in zip(p["minimumMM"],p["maximumMM"]))<=170 for p in bodies)
        print(len(bodies),"bodies fit the 170 mm usable box individually")
        q=d.edit("check_assembly",limit=30)
        assert q["passed"] and q["complete"],(q["overlaps"],q["issues"])
        print("Home",q["scopePairCount"],"pairs passed")
        if args.movie:
            shots={v["name"]:v["id"] for v in model["savedCameraViews"]}
            names=["Race","Cascata","Planetarium","Cascata","Passage","Race"]
            out=d.edit("export_animation",mode="showreel",path=str(args.movie.resolve()),
                       viewIDs=[shots[name] for name in names],driveTurns=4,seconds=16,
                       viewFractions=[0,.18,.36,.58,.79,1],holdPercent=27,fps=24)
            assert out["frames"]==384
            print("384 movie frames")
        if args.renders:
            args.renders.mkdir(parents=True,exist_ok=True)
            for v in model["savedCameraViews"]:
                d.call("saved_view",action="recall",viewID=v["id"])
                png=folder/(v["name"]+".png")
                d.call("export_image",subject="studio",resolution="uhd" if v["name"]=="Cascata" else "hd",path=str(png))
                shutil.copy2(png,args.renders/png.name)
        if args.export:
            receipt=d.edit("export_print",action="write",mode="perBody",path=str(folder/"Proof.zip"))
            print(receipt["fileCount"],receipt["triangleCount"])
            assert receipt["fileCount"]==len(bodies)
            probe(d,model,receipt,folder/"Proof.zip")
        if args.poses:
            poses(d,model,folder)
        def grip_reach():
            data=d.model()
            grip=next(b["id"] for b in data["manifest"]["bodies"] if b["name"]=="Grip")
            solid=next(b for b in data["document"]["bodies"] if b["id"]==grip)
            return solid["maximumMM"][1]-solid["minimumMM"][1]
        near(grip_reach(),21)
        d.edit("set_parameters",parameters=[param("grip_reach",26)])
        assert not d.reopen(compact=True)["rebuildIssues"]
        near(grip_reach(),26)
        print("26 mm grip reopened")
