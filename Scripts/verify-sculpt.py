#!/usr/bin/env python3
"""Build or verify Levante, exercising the native Sculpt commands on a copy."""
import argparse
import json
import math
from pathlib import Path
import shutil
import sys
from tempfile import TemporaryDirectory

from maccad_mcp import Client
from nautilus import Nautilus, angles, black, bronze, chrome, gold, navy, steel, uid, vector

SOURCE = Path(__file__).resolve().parents[1]/"Examples/280 Levante Propeller.maccad"


def levante():
    part = Nautilus()
    for side, title in [(1,"Starboard"),(-1,"Port")]:
        # Cross sections run from the keyed root to a swept tip.
        sections = [(19,8,6,0),(34,15,7,0),(61,24,6,4),(97,27,5,12),(131,21,4,21),(148,9,3,27)]
        points, faces = [], [[0,3,2,1]]
        for i,(x,width,height,sweep) in enumerate(sections):
            for y,z in [(-1,-1),(1,-1),(1,1),(-1,1)]:
                points.append([side*x, side*(sweep+y*width), z*height])
            if i:
                for j in range(4):
                    a, b = (i-1)*4+j, (i-1)*4+(j+1)%4
                    faces.append([a,b,b+4,a+4])
        faces.append([20,21,22,23])
        twist = dict(kind="twist",axis="x",amount=34)
        if side < 0:
            # Mirror progress so both tips receive the same pitch around their outward axes.
            points = [[x, y*math.cos(math.radians(34))+z*math.sin(math.radians(34)),
                       -y*math.sin(math.radians(34))+z*math.cos(math.radians(34))] for x,y,z in points]
        design = dict(seed="custom",cage=dict(vertices=points, faces=faces),divisions=1,
                      sharpness=0.16,operations=[twist])
        part.feature(title+" blade","spatial",dict(sculpt=dict(_0=design)),bronze)
    part.ring("Bore sleeve",-19,16,12,chrome,8)
    part.ring("Hub",-14,13,26,navy,12)
    part.ring("Nose flange",13,16,26,steel,12)
    part.ring("Cap",16,22,16,gold,8)
    part.ring("Retaining rim",22,24,14,black,8)
    part.ring("Bore liner",22,25,9,chrome,8)
    part.ring("Thrust bearing",-19,-14,24,gold,12)
    part.bolts("Keeper",16,20,8,2.1,color=gold)
    for i,a in enumerate(angles(8,math.pi/8)):
        part.ring(f"Index {i+1}",16,16.2,0.85,black,base=[v*20 for v in vector(a)])
    views=part.views()[:2]
    for view, name, yaw, pitch, half in zip(views,["Levante","Pitch"],[-62,-85],[54,9],[102,96]):
        view["name"]=name
        view["pose"].update(radius=175,scale=half/(175*1.14),center=[0,0,0],
                            yaw=math.radians(yaw),pitch=math.radians(pitch))
    return dict(schemaVersion=1,writtenWithOCCT="8.0.2",documentId=uid("Levante"),displayLengthUnit="mm",
                revision=1,bodies=part.bodies,features=part.features,payloads=[],sketchVisibility={},savedCameraViews=views)


def check(client,root,model,image):
    client.initialize("Sculpt verification")
    data=json.loads((model/"manifest.json").read_bytes())
    doc=client.call("open_document",path=str(model),compact=True)
    assert doc["activeBodyCount"]==len(data["bodies"]) and not doc["rebuildIssues"], str(doc)[:1200]
    ref=dict(document=doc["id"],revision=doc["revision"])
    fid=data["features"][0]["id"]
    def sculpt(**args):
        return client.call("sculpt",**ref,featureID=fid,**args)
    base=sculpt()
    print("Levante",len(data["bodies"]),"bodies",base["volumeMM3"],"mm³")
    if image:
        client.call("saved_view",document=doc["id"],action="recall",viewID=data["savedCameraViews"][0]["id"])
        client.call("export_image",document=doc["id"],subject="studio",resolution="hd",path=str(image.resolve()))
    design=base["design"]
    design["operations"][0]["amount"]=12
    staging=sculpt(design=design,preview=True)
    assert staging["revision"]==ref["revision"] and sculpt()["design"]["operations"][0]["amount"]==34
    applied=sculpt(design=design)
    assert applied["bodyID"]==base["bodyID"] and math.isclose(applied["volumeMM3"],staging["volumeMM3"])
    client.call("save_document",document=doc["id"])
    client.call("close_document",document=doc["id"])
    doc=client.call("open_document",path=str(model),compact=True)
    ref.update(document=doc["id"],revision=doc["revision"])
    assert sculpt()["design"]["operations"][0]["amount"]==12
    client.call("close_document",document=doc["id"])
    print("Pitch preview, apply, stable body, save and reopen verified.")
    blank=client.call("new_document")
    ref.update(document=blank["id"],revision=blank["revision"])
    cube=client.call("sculpt",**ref,design=dict(seed="cube",sharpness=1,divisions=0))
    ref["revision"]=cube["revision"]
    assert math.isclose(cube["volumeMM3"],180000,rel_tol=1e-5)
    study=client.call("sculpt",**ref,design=dict(seed="body",divisions=1,
                      operations=[dict(kind="stretch",axis="x",amount=0.2)]),sourceBodyID=cube["bodyID"])
    assert study["bodyID"]!=cube["bodyID"] and math.isclose(study["volumeMM3"],216000,rel_tol=1e-5)
    ref["revision"]=study["revision"]
    edited=client.call("sculpt",**ref,featureID=cube["featureID"],design=dict(seed="cube",sharpness=1,
                       size=[150,60,30],divisions=0))
    ref["revision"]=edited["revision"]
    changed=client.call("sculpt",**ref,featureID=study["featureID"])
    assert math.isclose(changed["volumeMM3"],324000,rel_tol=1e-5)
    client.call("save_document",document=blank["id"],path=str(root/"Driven.maccad"))
    client.call("close_document",document=blank["id"])
    print("Faceted solid follows a changed source.")


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable",type=Path)
    parser.add_argument("--create",type=Path,help="Write a fresh Levante package at an unused path.")
    parser.add_argument("--image",type=Path)
    args=parser.parse_args()
    source=SOURCE
    if args.create:
        source=args.create
        source.mkdir()
        (source/"manifest.json").write_text(json.dumps(levante(),separators=(",",":"))+"\n")
    with TemporaryDirectory() as folder,Client(str(args.executable.resolve()),sys.stderr,timeout=180) as client:
        work=Path(folder)
        check(client,work,shutil.copytree(source,work/"Levante.maccad"),args.image)
