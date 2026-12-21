#!/usr/bin/env python3
"""Exercise Argento through a disposable MacCad MCP session and render its saved compositions."""
import argparse
import json
import math
from pathlib import Path
import shutil

from argento import MODEL
from maccad_mcp import DEFAULT_APP, DocSession, EXAMPLES, check_joint_rotation, near, param, temp_client


def verify(s,model,out):
    ids={b["name"]:b["id"] for b in model["bodies"]}
    assert len(ids)==s.opened["activeBodyCount"]==len(model["bodies"]) and not s.opened["rebuildIssues"]
    print(len(ids),"bodies,",s.opened["featureCount"],"features")
    views={v["name"]:v["id"] for v in s.call("saved_view",action="list")["views"]}
    def recall(name):
        s.call("saved_view",action="recall",viewID=views[name])
    def render(name):
        if out:
            f=s.path.parent/(name+".png")
            s.call("export_image",subject="studio",resolution="hd",path=str(f))
            shutil.copy2(f,out/f.name)
    if out:
        out.mkdir(exist_ok=True,parents=True)
        for name in views:
            recall(name)
            render(name)

    # Evaluate the actual edge and the MCP world transform for each leaf, including
    # the translation caused by the moving parent. Positive distances leave a hole.
    outlines={f["name"]:f["parameters"]["loft"]["_0"]["polygon"] for f in model["features"]
              if " blade " in f["name"] and "loft" in f["parameters"]}
    def throat(pose,part,leaves):
        for i in range(leaves):
            name=f"{part} blade {i+1}"
            t=pose[name]
            x,y,z=t["rotation"]
            # MacCad's serialized transform uses extrinsic X, Y and Z angles.
            def point(v):
                a,b=v
                d=b*math.sin(x)
                e=-b*math.cos(x)
                h=a*math.cos(y)+e*math.sin(y)
                return (h*math.cos(z)-d*math.sin(z)+t["translation"][0]-2,
                        e*math.cos(y)-a*math.sin(y)+t["translation"][2]-32)
            u,v=map(point,outlines[name][:2])
            yield (u[1]*v[0]-u[0]*v[1])/math.dist(u,v)
    def pose(a):
        state=s.edit("compound_motion",action="show",angleDegrees=a,detail=True)
        assert state["movingBodies"]==len(state["transforms"])
        t={r["body"]:r["transform"] for r in state["transforms"]}
        assert ids["Top shell"] not in t
        return {n:t[bid] for n,bid in ids.items() if bid in t}
    recall("Optics")
    for a in [0,70,145,170,185,200,267.5,285,360]:
        p=pose(a)
        for d in throat(p,"Iris",12):
            if a!=267.5: near(d*2,42/(16 if 145<=a<=200 else 2))
        for d in throat(p,"Shutter",6):
            near(d,-.35 if a in (170,200) else 10.5)
        if a not in (267.5,285):
            check_joint_rotation(p["Focus ring"]["rotation"],(0,1,0),72 if 70<=a<=240 else 0)
            for name in ["Hood lip","Element 1","Iris blade 7","Shutter blade 3"]:
                near(p[name]["translation"][1],-6 if 70<=a<=240 else 0)
        near(p["Shutter release"]["translation"][2],-1.9 if a in (170,185,200) else 0)
        if a==185: render("Stopped down")
        if a in (267.5,285):
            for name,direction in [("Sprocket gear",1),("Winding idler",-1),("Take-up gear",1)]:
                check_joint_rotation(p[name]["rotation"],(0,0,1),(180 if a==285 else 56.25)*direction)
    s.edit("compound_motion",action="close")
    print(len(p),"moving bodies. Checked the iris, leaf shutter, focus travel, release and film transport.")
    for first,last in [("Sprocket gear","Winding idler"),("Winding idler","Take-up gear")]:
        fit=s.call("measure",kind="clearance",body=ids[first],otherBody=ids[last])
        near(fit["overlapMM3"],0)
        assert fit["distanceMM"]>0
    recall("Argento")
    configs=s.call("list_configurations")["configurations"]
    assert [v["name"] for v in configs]==["Argento","Notte","Cognac"]
    for i,color in [(1,"anodizedBlack"),(2,"brushedBronze"),(0,"brushedTitanium")]:
        config=configs[i]
        s.run("preview_configuration",configurationID=config["id"],timeout=240)
        assert not s.reopen(compact=True)["rebuildIssues"]
        saved=json.loads((s.path/"manifest.json").read_bytes())
        changed={b["name"]:b["appearance"] for b in saved["bodies"]}
        assert changed["Top shell"]==color and changed["Element 1"]=="glass"
        assert changed["Morocco left"]==("leather" if i==2 else "blackLeather")
        recall("Argento")
        if i:render(config["name"])
    print("Three finish options applied and reopened.")
    def extents():
        bodies=s.model()["document"]["bodies"]
        return {b["id"]:(b["minimumMM"][1],b["maximumMM"][1]) for b in bodies}
    before=extents()
    s.edit("set_parameters",parameters=[param("hood_depth",9.5)])
    after=extents()
    for name in ("Hood lip","Hood","Element 1","Name ring 0"):
        bid=ids[name]
        near(after[bid][0]-before[bid][0],-5 if name.startswith("Hood") else 0)
        near(after[bid][1]-before[bid][1],-5 if name=="Hood lip" else 0)
    s.undo()
    assert extents()==before
    s.save()
    print("Hood extended 5 mm without shifting the glass or name ring. Undo restored the model.")


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable",nargs="?",default=DEFAULT_APP)
    parser.add_argument("--model",type=Path,default=EXAMPLES/MODEL)
    parser.add_argument("--renders",type=Path)
    args=parser.parse_args()
    source=args.model/"manifest.json"
    manifest=source.read_bytes()
    with temp_client(args.executable,name="Argento",isolate_home=True) as (client,folder):
        with DocSession.open_copy(client,args.model,folder) as doc:
            verify(doc,json.loads(manifest),args.renders)
    assert source.read_bytes()==manifest
