#!/usr/bin/env python3
"""Build or check Seabird's linked G2 sheets and exercise closed-shell sewing."""
import argparse
import json
import math
from pathlib import Path
import shutil
import sys
from tempfile import TemporaryDirectory

from maccad_mcp import Client
from nautilus import Nautilus, uid, gold, chrome, dark

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT/"Examples/279 Seabird Canopy.maccad"


def construct():
    model=Nautilus()
    corners=[(-135,43,36,19),(-100,65,59,28),(-50,70,79,38),(0,70,79,38),
             (50,70,79,38),(100,65,59,28),(135,43,36,19)]

    def section(row):
        x,w,h,z=row
        return [[x,-w,z],[x,-w*.6,h],[x,w*.6,h],[x,w,z]]

    def skin(name,rows,color,source=None):
        params=dict(depth=0,cage=dict(degreeU=3,degreeV=3,columns=4,poles=sum([section(r) for r in rows],[])))
        if source:
            params["match"]=dict(featureID=source,edge="uStart",sourceEdge="uEnd",continuity="G2")
        return model.feature(name,"spatial",dict(surface={"_0":params}),color,source)

    leader=skin("West sail",corners[:4],dict(hex="#0B8392",metallic=.44,roughness=.25))
    skin("East sail",corners[3:],dict(hex="#144F7C",metallic=.55,roughness=.24),leader)

    # Edge tubes follow the boundary of the as-drawn sail. Leave the shared
    # rim exposed to inspect the tangent plane and curvature across the seam.
    def tube(name,points,width):
        def pt(t):
            q=1-t
            return [sum(a*b for a,b in zip(axis,(q**3,3*t*q*q,3*t*t*q,t**3))) for axis in zip(*points)]
        model.loft(name,[pt(j/12) for j in range(13)],width,gold)

    for end in [0,-1]:
        tube("End bow",section(corners[end]),3.8)
        for rows in (corners[:4],corners[3:]):
            tube("Cantrail",[section(row)[end] for row in rows],3.2)
        for sign in [-1,1]:
            x,y,z=section(corners[end])[0]
            y=abs(y)*sign
            base=[x,y,0]
            model.ring("Foot",0,2,8,chrome,base=base)
            model.ring("Turned plinth",2,4,5.5,gold,base=base)
            model.ring("Post",4,z,2.4,chrome,base=base)
            model.ring("Ferrule",z-3,z+1,3.5,gold,base=base)
            model.ring("Cap",z+1,z+2,2.6,dark,base=base)
            model.bolts("Stud",2,6.7,6,.65,base=base,washers=False,color=gold)
    view=model.views()[0]
    view.update(name="Seabird",id=uid("Seabird view"))
    view["pose"].update(center=[0,0,29],radius=190,scale=.52,yaw=math.radians(-63),pitch=math.radians(30))
    model.explode={}
    package=model.package()
    package.pop("compoundMotion")
    package.pop("explodedView")
    package.update(documentId=uid("Seabird"),savedCameraViews=[view])
    return package


def verify(host,folder,image):
    path=shutil.copytree(SOURCE,folder/SOURCE.name)
    opened=host.call("open_document",path=str(path),compact=True)
    assert not opened["rebuildIssues"],str(opened["rebuildIssues"])[:300]
    doc=opened["id"]
    revision=opened["revision"]

    def surface(**args):
        nonlocal revision
        result=host.call("surface",document=doc,revision=revision,**args)
        if args.get("preview"): assert result["revision"]==revision
        revision=result["revision"]
        return result

    spec=json.loads((path/"manifest.json").read_bytes())
    a,b=[f["id"] for f in spec["features"][:2]]
    if image:
        host.call("saved_view",document=doc,action="recall",viewID=spec["savedCameraViews"][0]["id"])
        target=folder/"Seabird.png"
        host.call("export_image",document=doc,subject="studio",resolution="hd",path=str(target))
        shutil.copy2(target,image)
    before=surface(featureID=b)
    assert before["sheet"] and before["volumeMM3"] == 0
    pole=dict(patch=1,column=4,row=2,deltaMM=[0,0,3])
    surface(featureID=a,pole=pole,preview=True)
    surface(featureID=a,pole=pole)
    host.call("save_document",document=doc)
    host.call("close_document",document=doc)
    reopened=host.call("open_document",path=str(path),compact=True)
    doc,revision=reopened["id"],reopened["revision"]
    assert not reopened["rebuildIssues"]
    after=surface(featureID=b)
    assert after["design"]["cage"]["poles"][1][2]==82
    assert after["seamReport"]["gapMM"]<1e-6 and after["seamReport"]["curvatureJumpPerMM"]<1e-6
    print("G2 rim followed upstream pole after reopen",after["seamReport"])
    host.call("close_document",document=doc)
    blank=host.call("new_document")
    doc,revision=blank["id"],blank["revision"]
    sheets=[]
    for axis in range(3):
        for k in [0,10]:
            def point(u,v):
                p=[k,u,v]
                return p[-axis:]+p[:-axis]
            p,q,r,s=point(0,0),point(0,10),point(10,0),point(10,10)
            sheets.append(surface(boundary=[[p,q],[r,s],[p,r],[q,s]])["featureID"])
    for preview in [True,False]:
        closed=surface(sew=sheets,preview=preview)
        assert math.isclose(closed["volumeMM3"],1000) and not closed["sheet"]
    print("Six boundary sheets sewed to",closed["volumeMM3"],"mm³")
    plane=surface(network=[[[0,0,0],[0,10,0]],[[10,0,0],[10,10,0]]])["featureID"]
    face=surface(network=[[[5,0,-5],[5,0,5]],[[5,10,-5],[5,10,5]]])
    crossing=surface(featureID=plane,intersect=face["featureID"])
    assert crossing["intersectionCurvesMM"]
    for preview in [True,False]:
        both=surface(featureID=plane,trimBy=face["featureID"],keepUV=[.25,.3],otherKeepUV=[.5,.3],preview=preview)
        assert both["alsoTrimmed"]==face["featureID"]
    for fid in [plane,face["featureID"]]:
        assert "region" in surface(featureID=fid)["design"]
        surface(featureID=fid,clearRegion=True)
    linked=surface(featureID=face["featureID"],trimBy=plane,keepUV=[.5,.3],linkTrim=True)
    assert linked["design"]["trimSource"]==plane
    cube=folder/"Sheets.maccad"
    host.call("save_document",document=doc,path=str(cube))
    host.call("close_document",document=doc)
    reopened=host.call("open_document",path=str(cube),compact=True)
    doc,revision=reopened["id"],reopened["revision"]
    assert not reopened["rebuildIssues"]
    assert math.isclose(surface(featureID=closed["featureID"])["volumeMM3"],1000)
    print("Interpolated surfaces, intersection, mutual trim, untrim and linked cutter verified")
    host.call("close_document",document=doc)


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable")
    parser.add_argument("--create",action="store_true")
    parser.add_argument("--image",type=Path)
    args=parser.parse_args()
    if args.create:
        SOURCE.mkdir()
        (SOURCE/"manifest.json").write_text(json.dumps(construct(),separators=(",",":"),sort_keys=True)+"\n")
    with TemporaryDirectory() as temp,Client(args.executable,sys.stderr) as client:
        client.initialize("Seabird surface verification")
        verify(client,Path(temp),args.image)
