#!/usr/bin/env python3
"""Build or verify Sestante through the installed MCP tools on a disposable copy."""
import argparse
import json
import math
from pathlib import Path
import shutil

from maccad_mcp import DocSession, EXAMPLES, expect_error, temp_client
from nautilus import Nautilus, X, Y, Z, angles, black, chrome, gold, uid, vector

SOURCE = EXAMPLES / "297 Sestante Tuning Dial.maccad"
ivory = "ceramicIvory"


def foundation():
    p = Nautilus()
    p.ring("Drive insert",0,11,20,black)
    p.ring("Wing insert",0,11,10,black,base=[-37,0,0])
    p.ring("Filter insert",0,11,10,black,base=[47,0,0])
    for name, start, end, r, color, inside in [
            ("Gasket",15.25,16,17,black,0), ("Keyline",16,16.6,16.8,gold,0),
            ("Foot",16.6,17.2,16.3,black,0), ("Shoulder",17.2,18,15.7,chrome,0),
            ("Knob spacer",24,24.7,14.4,black,0), ("Gold lip",30,30.6,14.35,gold,0),
            ("Crown",30.6,31.2,14.1,black,0), ("Index rim",31.2,31.5,12.9,chrome,12.55),
            ("Face",31.2,31.4,12.55,ivory,0), ("Compass",31.4,31.6,7.2,gold,6.95),
            ("Spindle",31.4,32.2,2.6,black,0), ("Jewel",32.2,32.5,1.8,"garnetMetallic",0)]:
        p.ring(name,start,end,r,color,inside,base=[5,0,0])
    for i,a in enumerate(angles(12)):
        x,y,_=vector(a)
        p.ring(f"Dot {i+1}",31.4,31.54,0.55 if i%3==0 else 0.34,black,base=[5+10*x,10*y,0])
    p.ring("Needle",31.6,31.9,11,"garnetMetallic",profile="polygon",up=[1,0,0],
           polygon=[[0,2.65],[0.65,3.25],[0,11.7],[-0.65,3.25]],base=[5,0,0])
    for x in [-24,34]:
        for title,start,end,r,color,inside in [
                ("Seat",15.25,15.8,9,black,0),("Rim",15.8,16.6,8.65,gold,0),
                ("Dial",16.6,22,7.8,black,0),("Inlay",22,22.35,7.2,chrome,0),
                ("Enamel",22.35,22.6,6.85,"garnetMetallic" if x<0 else "cobaltMetallic",0),
                ("Collar",22.6,22.8,3,gold,2.6)]:
            p.ring(f"{title} {x}",start,end,r,color,inside,base=[x,0,0])
        for j,a in enumerate(angles(24)):
            u,v,_=vector(a)
            p.ring(f"Reed {x} {j+1}",17.1,21.55,0.27,gold,base=[x+7.8*u,7.8*v,0])
        for j in range(-5,6):
            a=math.radians(j*20)
            p.ring(f"Dot {x} {j+1}",15.25,15.55,0.5 if j==0 else 0.32,ivory,
                   base=[x+11*math.sin(a),11*math.cos(a),0])
    for x in [-43,53]:
        for y in [-13,13]:
            p.ring(f"Mount {x} {y}",15.25,15.75,1.8,gold,base=[x,y,0])
            p.ring(f"Socket {x} {y}",15.75,15.9,0.9,black,base=[x,y,0],
                   profile="polygon",polygon=[[.9*math.cos(q),.9*math.sin(q)] for q in angles(6)])
    # Horizontal rails and a stylized four-point surveyor's star on the fascia.
    for side in [-1,1]:
        for i in range(-2,3):
            lo,hi=sorted((5+side*7,5+side*(44-abs(i)*3)))
            p.ring(f"Rail {side} {i}",lo,hi,.32,gold,axis=X,base=[0,-24.55,5.5+1.65*i])
    p.ring("Compass bezel",-24.85,-24.25,5.8,gold,axis=Y,base=[5,0,5.5])
    p.ring("Compass enamel",-25.05,-24.85,5.3,black,axis=Y,base=[5,0,5.5])
    p.ring("North",-25.27,-25.05,4.8,ivory,axis=Y,base=[5,0,5.5],
           profile="polygon",up=Z,polygon=[[r*math.cos(a),r*math.sin(a)] for r,a in zip([4.8,1.5]*4,angles(8))])
    p.ring("Compass jewel",-25.55,-25.27,1,"garnetMetallic",axis=Y,base=[5,0,5.5])
    views = p.views()[:3]
    for v,(title,half,yaw,elev,z) in zip(views,[("Sestante",44,-64,34,4),("Scale",17,-78,16,24),("Pocket",43,-55,-30,8)]):
        v.update(name=title,id=uid(title))
        v["pose"].update(radius=110,scale=half/(110*1.14),center=[5,0,z],yaw=math.radians(yaw),pitch=math.radians(elev))
    return dict(schemaVersion=1,writtenWithOCCT="8.0.2",documentId=uid("Sestante dial project"),displayLengthUnit="mm",
                revision=1,bodies=p.bodies,features=p.features,payloads=[],sketchVisibility={},savedCameraViews=views)


def drum(s,name,z,h,r,finish):
    plan,_=s.run("create_sketch_geometry",name=name+" profile",plane="XY",offset=z,
                 entities=[],profiles=[dict(id="rim",shape="circle",x=5,y=0,radius=r)])
    stock=s.edit("extrude",sketch=plan["results"][0]["featureID"],distance=h,name=name+" stock")
    bid=next(b["id"] for b in stock["bodies"] if b["featureID"]==stock["feature"]["id"])
    s.edit("set_body",body=bid,name=name,appearance=finish)
    return s.call("get_topology",body=bid,kind="face",space="authored",expectedCount=1,
                  filter=dict(surface="cylinder"))["items"][0]["selector"]


def build(client,root):
    model=root/"Stock.maccad"
    model.mkdir()
    data=foundation()
    (model/"manifest.json").write_text(json.dumps(data))
    with DocSession.open(client,model,compact=True) as s:
        assert not s.opened["rebuildIssues"],str(s.opened["rebuildIssues"])[:1200]
        fit=dict(bodies=[b["id"] for b in data["bodies"][:3]],gapMM=0.75,stockMM=3.5)
        case=s.edit("sculpt",fit=fit,inspectBends=True)
        print("Cover",case["volumeMM3"],case["maxBendRadiansPerMM"],flush=True)
        s.edit("set_body",body=case["bodyID"],name="Sestante • chassis",appearance="cobaltMetallic")
        grip=drum(s,"Grip",18,6,15,gold)
        s.edit("wrap",support=grip,detail=dict(kind="diamond",width=2.8,length=2.8),
               copies=30,rows=2,rowStep=1.85,stagger=True,depth=0.26,mode="emboss")
        print("Grip finished",flush=True)
        dial=drum(s,"Calibration",24.7,5.3,14.8,chrome)
        s.edit("wrap",support=dial,detail=dict(kind="scale",width=.35,length=4,majorEvery=5,minorRatio=.52),
               copies=60,depth=.24,mode="deboss",rotation=180)
        s.save()
    return model


def check(client,model,image):
    data=json.loads((model/"manifest.json").read_text())
    with DocSession.open(client,model,compact=True) as s:
        assert not s.opened["rebuildIssues"],str(s.opened["rebuildIssues"])[:1200]
        if image:
            s.call("saved_view",action="recall",viewID=data["savedCameraViews"][0]["id"])
            s.call("export_image",subject="studio",resolution="hd",path=str(image.resolve()))
        fid=data["features"][-1]["id"]
        first=s.edit("wrap",featureID=fid)
        assert first["detail"]["majorEvery"]==5 and first["instanceCount"]==60
        updated=dict(first["detail"],majorEvery=10)
        before=s.edit("wrap",featureID=fid,detail=updated,preview=True)
        assert first["volumeChangeMM3"] < before["volumeChangeMM3"] < 0
        assert s.edit("wrap",featureID=fid)["detail"]["majorEvery"]==5
        after=s.edit("wrap",featureID=fid,detail=updated)
        assert math.isclose(after["volumeChangeMM3"],before["volumeChangeMM3"])
        assert not s.reopen(compact=True)["rebuildIssues"]
        assert s.edit("wrap",featureID=fid)["detail"]==updated
        sculpt=next(f["id"] for f in data["features"] if "sculpt" in f["parameters"])
        base=s.edit("sculpt",featureID=sculpt,inspectBends=True)
        assert len(base["bendRadiansPerMM"])==216
        face=base["controls"]["faces"][49]
        pull=dict(vertices=face,normalMM=1.2,radius=6)
        pulled=s.edit("sculpt",featureID=sculpt,move=pull,preview=True)
        assert pulled["volumeMM3"]>base["volumeMM3"]
        expect_error(lambda:s.edit("sculpt",featureID=sculpt,move=dict(vertices=face,normalMM=1,deltaMM=[1,1,1])))
        applied=s.edit("sculpt",featureID=sculpt,move=pull)
        assert math.isclose(pulled["volumeMM3"],applied["volumeMM3"])
        assert applied["design"]["pocket"]==base["design"]["pocket"]
        assert not s.reopen(compact=True)["rebuildIssues"]
        restored=s.edit("sculpt",featureID=sculpt,design=base["design"])
        assert math.isclose(restored["volumeMM3"],base["volumeMM3"])
        s.save()
        print(len(data["bodies"]),"bodies. Verified fixed pocket, normal pull, graduated scale, preview and save/reopen.")
    with DocSession.new(client,template="Parametric Box") as s:
        body=s.opened["bodies"][0]["id"]
        s.run("chamfer",target=body,automaticEdges="allSharp",distance=.1)
        assert len(s.manifest()["features"][-1]["inputs"])==13
        assert not s.reopen(model.parent/"Breaks.maccad",compact=True)["rebuildIssues"]
        print("Twelve persistent edge breaks verified.")


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable",type=Path)
    parser.add_argument("--create",type=Path)
    parser.add_argument("--image",type=Path)
    options=parser.parse_args()
    with temp_client(options.executable,name="Sestante",timeout=180,isolate_home=True) as (client,root):
        source=build(client,root) if options.create else SOURCE
        check(client,shutil.copytree(source,root/"Check.maccad"),options.image)
        if options.create:
            shutil.copytree(source,options.create)
