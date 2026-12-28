"""MOD-169..171. Headless capture, fit, correction, editable stock and AR export."""
import argparse
import json
import math
import collections
import struct
from pathlib import Path
import re
import shutil
import zipfile

from maccad_mcp import DocSession, EXAMPLES, expect_error, near, temp_client


def check_print(path):
    raw=path.read_bytes()
    count=struct.unpack_from("<I",raw,80)[0]
    assert len(raw)==84+50*count and count>0
    edges=collections.Counter()
    for i in range(count):
        face=[struct.unpack_from("<3f",raw,96+50*i+12*j) for j in range(3)]
        for j in range(3):
            edges[face[j],face[(j+1)%3]]+=1
    assert all(n==1 and edges[(b,a)]==1 for (a,b),n in edges.items()),"Open or non-manifold STL"


def verify(client, temp, out, photos):
    item = client.call("examples",action="read",example=385)
    assert item["example"]["title"]=="Bronica Field Kit"
    copy = Path(client.call("examples",action="copy",example=385,directory=str(temp))["path"])
    assert (copy/"manifest.json").read_bytes()==(EXAMPLES/"385 Bronica Field Kit.maccad/manifest.json").read_bytes()
    doc = DocSession.open(client,copy,compact=True)
    assert not doc.opened["rebuildIssues"],doc.opened["rebuildIssues"][:3]
    assert doc.opened["activeBodyCount"] == 2
    print("Two editable parts opened")
    # UI-40, UI-41. Inspect modeling suggestions before recalling a Studio view.
    guidance = doc.call("help",action="search",query="Field Fit")
    assert guidance["articles"][0]["id"] == "field-fit"
    assert guidance["suggested"][:2] == ["Script Studio", "Field Fit"]
    command = guidance["commands"][0]
    assert command["title"] == "Field Fit" and command["area"] == "Analyze" and command["available"]
    assert command["menu"] == "File → Scan Studio"
    print("Headless Help matches the native command center")
    if out:
        out.mkdir(exist_ok=True,parents=True)
        for view in doc.call("saved_view",action="list")["views"]:
            doc.call("saved_view",action="recall",viewID=view["id"])
            target = temp/"image.png"
            doc.call("export_image",subject="studio",resolution="hd",path=str(target),overwrite=True)
            shutil.copyfile(target,out/(view["name"].lower().replace(" ","-")+".png"))
            # Studio hides modeling suggestions, but Help still finds the command.
            studio_help = doc.call("help",action="search",query="Field Fit")
            assert studio_help["suggested"] == [], view["name"]
            assert studio_help["commands"][0] == command, view["name"]
    studio = "scan_studio"
    read = doc.call(studio,action="status",pointCount=4)
    assert len(read["pointsMM"])==4
    assert len(read["bodies"])==2
    for i,b in enumerate(read["bodies"]):
        doc.edit("export_model",format="stl",stlQuality="fine",path=str(temp/f"part{i}.stl"),bodies=[b["id"]])
        check_print(temp/f"part{i}.stl")
        if out:
            name = "Bronica-gauge" if "gauge" in b["name"].lower() else "Bronica-cap"
            shutil.copyfile(temp/f"part{i}.stl",out/(name+".stl"))
            if name == "Bronica-cap":
                doc.edit("export_model",format="usdz",tabletop=True,path=str(temp/"Cap.usdz"),bodies=[b["id"]])
                shutil.copyfile(temp/"Cap.usdz",out/"Bronica-cap.usdz")
    dst = temp/"Table.usdz"
    receipt = doc.edit("export_model",format="usdz",path=str(dst),tabletop=True)
    assert receipt["tabletop"] and receipt["metersPerUnit"]==1
    with zipfile.ZipFile(dst) as ar:
        text = ar.read(ar.namelist()[0]).decode()
        assert "metersPerUnit = 1" in text
        triples=[]
        for group in re.findall(r"point3f\[\] points\s*=\s*\[([^\]]+)\]",text):
            triples.extend([list(map(float,item.split(","))) for item in re.findall(r"\(([^)]+)\)",group)])
        assert triples, text[:350]
        x,y,z=zip(*triples)
        near(min(y),0,tolerance=1e-6)
        near(max(y),0.0124,tolerance=1e-6)
        for axis in (x,z):
            near(min(axis)+max(axis),0,tolerance=1e-6)
    if out:
        shutil.copyfile(dst,out/"Bronica-kit.usdz")
    print("Fine STL exports and AR grounding passed")
    # UI-42. Pass the reviewed proposal across the same API boundary as the native studio.
    revision = doc.revision
    proposal = doc.edit(studio,action="measureRim",useKitValues=True,clearanceMM=0.50)
    assert len(proposal["scriptValues"]) == 7 and doc.revision == revision
    preview = doc.edit("script_studio",action="preview",values=proposal["scriptValues"])
    assert doc.revision == revision
    assert preview["canApply"],preview.get("status")
    doc.edit("script_studio",action="apply",reviewID=preview["reviewID"])
    assert doc.revision == revision + 1
    applied = doc.edit(studio,action="measureRim",useKitValues=True)
    near(applied["rim"]["openingMM"][0],96.37)
    near(applied["rim"]["openingMM"][1],82.08)
    near(applied["rim"]["clearance"]["minimumMM"],0.50)
    doc.save()
    model=json.loads((doc.path/"manifest.json").read_text())
    for feature in [model["features"][3],model["features"][-2]]:
        ring=feature["parameters"]["loft"]["_0"]
        near(ring["width"],96.37)
        near(ring["height"],82.08)
    print("Verified script change in both openings")
    profile=dict(profile="ETR · PETG · flat",widthMM=95.37,heightMM=81.08,cornerMM=3,depthMM=10,
                 clearanceMM=0.35,wallMM=2.4,floorMM=2.4,couponFraction=0.3,toleranceMM=0.1,uncertaintyMM=0.02)
    rim=doc.edit(studio,action="measureRim",**profile)["rim"]
    near(rim["openingMM"][0],96.07)
    near(rim["openingMM"][1],81.78)
    print("Opening",rim["openingMM"])
    original = doc.revision
    near(rim["clearance"]["minimumMM"],0.35)
    bad=doc.edit(studio,action="measureRim",**dict(profile,cornerMM=8))["rim"]
    assert bad["openingMM"]==rim["openingMM"]
    check=bad["clearance"]
    print("Corner overlap",check)
    assert check["condition"]=="interference" and check["minimumMM"]<0
    near(math.dist(check["pointMM"],check["wallPointMM"]),-check["minimumMM"])
    near(check["maxRadiusForGapMM"],5.35)
    fixed=doc.edit(studio,action="measureRim",**dict(profile,cornerMM=check["maxRadiusForGapMM"]))["rim"]
    assert fixed["clearance"]["condition"]=="clear"
    near(fixed["clearance"]["minimumMM"],0.35)
    assert doc.revision==original
    trial = dict(action="recordRim",designedMM=rim["openingMM"],actualMM=[95.87,81.68],**profile)
    preview = doc.edit(studio,**trial)
    assert not doc.call(studio,action="status")["coupons"] and doc.revision==original
    report = doc.edit(studio,preview=False,**trial)["rim"]
    near(report["measuredGapMM"][0],0.25)
    near(report["measuredGapMM"][1],0.30)
    assert report["verdict"]=="Uncertain · measure again"
    for kind in ["fieldGauge","fieldCap"]:
        proposal = doc.edit(studio,action=kind,useCorrection=True,includeImage=True,**profile)
        assert proposal["volumeMM3"]>0
        near(proposal["rim"]["openingMM"][0],96.27)
        near(proposal["rim"]["openingMM"][1],81.88)
        print(kind,proposal["rim"]["openingMM"],proposal["volumeMM3"])
    # Check persistence before trying the automatic solids in an empty document.
    doc.save()
    path = doc.path
    doc.close()
    doc=DocSession.open(client,path)
    assert len(doc.call(studio,action="status")["coupons"])==1
    doc.edit(studio,action="clearRim",preview=False,profile=profile["profile"])
    assert not doc.call(studio,action="status")["coupons"]
    doc.undo()
    assert len(doc.call(studio,action="status")["coupons"])==1
    doc.save()
    doc.close()
    doc=DocSession.new(client)
    path=temp/"rim.xyz"
    path.write_text("0 0 0\n10 0 0\n10 5 0\n0 5 0\n")
    doc.edit(studio,action="load",path=str(path),preview=False)
    doc.edit(studio,action="calibrate",spanMM=20,picks=[0,1,3],preview=False)
    near(doc.call(studio,action="status")["scan"]["maximumMM"][1],10)
    for kind in ("fieldGauge","fieldCap"):
        added = doc.edit(studio,action=kind,preview=False,cornerMM=1)
        body, = added["bodyIDs"]
        doc.edit("export_model",format="step",path=str(temp/(kind+".step")),bodies=[body])
        doc.undo()
    print("Calibrated 20 × 10, exported both native solids and undid each")
    if photos:
        doc.edit(studio,action="photos",preview=False,masking=False,path=str(photos.resolve()))
        capture = doc.call(studio,action="status")
        assert capture["capture"]["originalCount"]>12
        expect_error(lambda:doc.edit(studio,action="measureRim"))
        doc.edit(studio,action="calibrate",axis="x",spanMM=110,preview=False)
        state = doc.call(studio,action="status")
        near(state["scan"]["maximumMM"][0]-state["scan"]["minimumMM"][0],110)
        print("Calibrated Object Capture",state["capture"])


if __name__ == "__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app")
    parser.add_argument("--renders",type=Path)
    parser.add_argument("--photos",type=Path)
    args=parser.parse_args()
    with temp_client(args.app,"--mcp-mode","headless",name="Field Fit",isolate_home=True,timeout=480) as session:
        verify(*session,args.renders,args.photos)
