#!/usr/bin/env python3
"""Exercise Argento through a disposable MacCad MCP session and render its saved compositions."""
import argparse
import json
import math
from pathlib import Path
import shutil

from argento import MODEL
from maccad_mcp import DEFAULT_APP, DocSession, EXAMPLES, check_joint_rotation, near, param, temp_client


def check_cycle(s,model,ids,pose):
    """Freeze MacCad's actual joint transforms into small, disposable OCCT assemblies."""
    from uuid import uuid4
    optics=("Iris blade","Shutter blade","Release stem","Shutter release")
    drive=("Sprocket gear","Winding idler","Take-up gear","Transport spindle","Winding arm",
           "Thumb pad","Take-up ratchet","Return pawl","Spool","Drive tooth","Pawl spring pin",
           "Transport bridge","Bearing","Cap ","Gate rail","Gate ledge","Film guide","Film plane")
    scope=tuple(n for n in ids if n.startswith(optics+drive))
    report=s.edit("check_assembly",bodyIDs=[ids[n] for n in scope],limit=8)
    assert report["passed"] and report["complete"],report["overlaps"]
    print("Home pose:",report["scopePairCount"],"pairs involving",len(scope),"selected bodies passed.")

    def gap(doc,a,b):
        fit=doc.call("measure",kind="clearance",body=ids[a],otherBody=ids[b])
        near(fit["overlapMM3"],0)
        return fit["distanceMM"]

    for a,b,distance in [("Iris blade 1","Iris blade 2",.04),("Shutter blade 1","Shutter blade 2",.04),
                          ("Iris blade 12","Shutter blade 1",4.24),("Release stem","Release liner",.2),
                          ("Winding arm","Counter step 0",.23272),("Transport spindle 2","Spool 3 · 3",.5),
                          ("Film plane","Film guide 0",.13),("Film plane","Pressure shoe",.23),
                          ("Film plane","Spool 1 · 2",0),("Transport spindle 1","Sprocket gear",0)]:
        near(gap(s,a,b),distance,.0001)

    # Only the listed neighbors enter the moving checks. Each retained solid in
    # this example has one source feature and one producer (loft or gear mount).
    neighbors=("Iris pivot","Shutter pivot","Iris race","Shutter race","Optical cell 0",
               "Release liner","Release guard","Counter step 0","Counter step 1","Counter bezel",
               "Upper black seam","Pressure shoe","Thumb flute","Shoe keeper","Shoe rail")
    selected={ids[n] for n in scope}
    keep=selected|{id_ for n,id_ in ids.items() if n.startswith(neighbors)}
    base={k:model[k] for k in ("schemaVersion","writtenWithOCCT","displayLengthUnit","revision","payloads","sketchVisibility")}
    base["bodies"]=[b for b in model["bodies"] if b["id"] in keep]
    features={f["id"]:f for f in model["features"]}
    owners={}
    for f in features.values():
        if f["outputs"] and f["outputs"][0]["bodyId"] in keep:
            owners[f["id"]]=f["name"].removesuffix(" · mount")
            for link in f["inputs"]:
                owners[link["featureId"]]=owners[f["id"]]
    assert set(owners.values())=={b["name"] for b in base["bodies"]}
    checks=[0,35,70,110,145,157.5,170,177.5,185,192.5,200,222,233.5,245,
            250,255,257.5,260,267.5,275,285,295,306,320,335,345,360]
    mesh=[]
    for a in checks:
        transforms=pose(a)
        root=str(uuid4())
        groups={None:root}
        sample=dict(base,documentId=str(uuid4()),components=[dict(id=root,name="Root")],features=[])
        for fid,feature in features.items():
            if fid not in owners: continue
            name=owners[fid]
            t=transforms.get(name)
            placement=json.dumps(t,sort_keys=True) if t else None
            if placement not in groups:
                groups[placement]=str(uuid4())
                assert (t.get("pivot") or {}).get("point",[0,0,0])==[0,0,0]
                sample["components"].append(dict(id=groups[placement],name=name,
                    placement={k:t[k] for k in ("translation","rotation")}))
            sample["features"].append(dict(feature,componentId=groups[placement]))
        path=s.path.parent/f"Argento {a}.maccad"
        path.mkdir()
        (path/"manifest.json").write_text(json.dumps(sample))
        with DocSession.open(s.client,path,compact=True) as frame:
            assert not frame.opened["rebuildIssues"],frame.opened["rebuildIssues"][:1]
            result=frame.edit("check_assembly",bodyIDs=sorted(selected),limit=5)
            assert result["complete"] and result["passed"],(a,result["overlaps"],result["issues"])
            for gear in ("Sprocket gear","Take-up gear"):
                mesh.append(gap(frame,gear,"Winding idler"))
    s.edit("compound_motion",action="close")
    assert min(mesh)>.035
    print(len(checks),"sampled drive positions,",len(keep),"bodies. Minimum observed gear gap",min(mesh),"mm.")


def verify(s,model,out,cycle):
    ids={b["name"]:b["id"] for b in model["bodies"]}
    assert len(ids)==s.opened["activeBodyCount"]==len(model["bodies"]) and not s.opened["rebuildIssues"]
    print(len(ids),"bodies,",s.opened["featureCount"],"features")
    views={v["name"]:v["id"] for v in s.call("saved_view",action="list")["views"]}
    def recall(name):
        s.call("saved_view",action="recall",viewID=views[name])
    def render(name):
        if out:
            f=s.path.parent/(name+".png")
            s.call("export_image",subject="studio",resolution="uhd" if name=="Argento" else "hd",path=str(f))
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
    for i in range(1,4):
        fit=s.call("measure",kind="clearance",body=ids[f"Element {i}"],otherBody=ids[f"Cell seat {i}"])
        print(f"Element {i}: {fit['distanceMM']:.4f} mm seat gap, {fit['overlapMM3']:.6f} mm³ overlap")
        near(fit["overlapMM3"],0)
        assert .02 < fit["distanceMM"] < .05, fit
    if cycle: check_cycle(s,model,ids,pose)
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
    for name in ("Hood lip","Hood","Hood pinstripe 0","Hood pinstripe 1","Hood pinstripe 2","Element 1","Name ring 0"):
        bid=ids[name]
        near(after[bid][0]-before[bid][0],-5 if name.startswith("Hood") else 0)
        near(after[bid][1]-before[bid][1],-5 if name.startswith("Hood ") else 0)
    s.undo()
    assert extents()==before
    s.save()
    print("Hood extended 5 mm without shifting the glass or name ring. Undo restored the model.")


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable",nargs="?",default=DEFAULT_APP)
    parser.add_argument("--model",type=Path,default=EXAMPLES/MODEL)
    parser.add_argument("--cycle",action="store_true",help="Measure selected critical clearances through the motion cycle")
    parser.add_argument("--renders",type=Path)
    args=parser.parse_args()
    source=args.model/"manifest.json"
    manifest=source.read_bytes()
    with temp_client(args.executable,name="Argento",isolate_home=True) as (client,folder):
        with DocSession.open_copy(client,args.model,folder) as doc:
            verify(doc,json.loads(manifest),args.renders,args.cycle)
    assert source.read_bytes()==manifest
