#!/usr/bin/env python3
"""Reopen the Toymaker studies in disposable packages through MacCad MCP."""
import argparse
from pathlib import Path
import json
from math import cos, sin, radians
from maccad_mcp import DocSession, temp_client, EXAMPLES, DEFAULT_APP, param, near, check_joint_rotation
from toymaker import NAMES, SLUG, X, Y, Z, build, write, filename


def exercise(doc,model,n,out):
    assert not doc.opened["rebuildIssues"],doc.opened["rebuildIssues"][:3]
    before=doc.model()["document"]["bodies"]
    assert len(before)==len(model["bodies"])-sum(len(f["inputs"])-1 for f in model["features"] if f["type"]=="boolean")
    print(n,len(before),"solids")
    for index,view in enumerate(model["savedCameraViews"]):
        doc.call("saved_view",action="recall",viewID=view["id"])
        if index==0 and out:
            out.mkdir(parents=True,exist_ok=True)
            doc.call("export_image",subject="studio",resolution="hd",
                     path=str((out/f"{n}-{SLUG[n]}.png").resolve()),overwrite=True)
    motion=model["compoundMotion"]["joints"]
    members={b for j in motion for b in j["bodies"]}
    cycle={}
    for phase in (0,45,90,180,270,360):
        result=doc.edit("compound_motion",action="show",angleDegrees=phase,detail=True)
        poses={t["body"]:t["transform"] for t in result["transforms"]}
        assert poses.keys()==members
        moved={b for b,t in poses.items() if any(abs(x)>1e-7 for x in t["translation"]+t["rotation"])}
        cycle[phase]=poses
        if phase in (0,360):
            assert not moved
        if phase==90:
            print(len(moved),"moving at quarter turn")
            assert moved
    def read(label,phase=90,number=0):
        part=[item["id"] for item in model["bodies"] if item["name"].endswith(" · "+label)][number]
        return cycle[phase][part]
    if n==308:
        t=radians(24)
        near(read("Coronet")["translation"][2],2*(16*sin(t)+15*cos(t)-15))
    elif n==309:
        for i in (0,1):
            check_joint_rotation(read("Wing root",90,2*i)["rotation"],Y,22-44*i)
    elif n==310:
        for i in (0,1):
            near(read("Boot",180,2*i)["translation"][2],12-24*i)
    elif n==311:
        near(read("Nose")["translation"][2]-read("Nose",270)["translation"][2],25)
    elif n==312:
        check_joint_rotation(read("Tip")["rotation"],X,-60)
    elif n==313:
        for i in (0,1):
            near(read("Piston rod",90,i)["translation"][0],12*i-6)
            near(read("Piston rod",270,i)["translation"][0],6-12*i)
    elif n==314:
        for i in range(3):
            t=radians(i*120)
            near(read("Fish",90,i)["translation"][2],7*(cos(t)-sin(t)))
    elif n==315:
        check_joint_rotation(read("Drive gear",45)["rotation"],Z,180)
        check_joint_rotation(read("Planet gear",45)["rotation"],Z,-90)
        for i in range(6):
            near(read("Pony",45,i)["translation"][2],9*(-1)**i)
    doc.edit("compound_motion",action="close")
    key=model["parameters"][0]["name"]
    doc.edit("set_parameters",parameters=[param(key,EDITS[n])])
    edited=doc.model()["document"]["bodies"]
    assert len(edited)==len(before) and edited!=before
    targets=[f["outputs"][0]["bodyId"] for f in model["features"] if f.get("expressions")]
    assert targets
    axis={313:1}.get(n,0)
    for body in edited:
        if body["id"] in targets:
            near(body["maximumMM"][axis]-body["minimumMM"][axis],EDITS[n],.01)
    assert not doc.reopen(compact=True)["rebuildIssues"]
    assert doc.model()["document"]["bodies"]==edited
    print(key,EDITS[n],"reopened")


EDITS={308:5.2,309:9,310:7,311:13,312:14,313:18,314:9,315:19}
if __name__=="__main__":
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("app",nargs="?",default=DEFAULT_APP)
    p.add_argument("--renders",type=Path)
    p.add_argument("--generate",action="store_true")
    p.add_argument("--models",type=int,nargs="+",choices=NAMES,default=list(NAMES))
    args=p.parse_args()
    with temp_client(args.app,name="Toymaker",isolate_home=True,timeout=180) as (client,folder):
        for n in args.models:
            src=folder/"Generated" if args.generate else EXAMPLES
            if args.generate:
                write(src,n)
            path=src/filename(n)
            model=json.loads((path/"manifest.json").read_text())
            assert model==json.loads(json.dumps(build(n)))
            with DocSession.open_copy(client,path,folder) as doc:
                exercise(doc,model,n,args.renders)

