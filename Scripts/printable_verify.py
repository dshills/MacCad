#!/usr/bin/env python3
"""Verify generated examples in isolation. Add --meshes and --poses for slower OCCT checks."""
import argparse
import json
from pathlib import Path
from uuid import uuid4

from maccad_mcp import DEFAULT_APP, DocSession, EXAMPLES, temp_client, param, near
from printable import NAMES, filename, build

EDITS = {299: 8, 300:55, 301:34, 302:12, 303:7, 304:9, 305:8, 306:14, 307:7}


def physical(s, model, number, folder):
    """Build the positions returned by the real playback solver as disposable solids."""
    ids = {b["name"]: b["id"] for b in model["bodies"]}
    initial = {p["id"] for p in s.model()["document"]["bodies"]}
    producers = {o["bodyId"]:f["id"] for f in model["features"] for o in f["outputs"]}
    phases = {303:(1.5,3,4.5,6), 304:(75,150,165,180), 307:(15,30,60)}.get(number,(75,150))
    for angle in phases:
        frame = s.edit("compound_motion",action="show",angleDegrees=angle,detail=True)
        assert frame["movingBodies"]==len(frame["transforms"])>0
        sample=dict(model,documentId=str(uuid4()),features=list(model["features"]))
        sample.pop("compoundMotion")
        for record in frame["transforms"]:
            b, move = record["body"],record["transform"]
            assert b in initial and (move.get("pivot") or {}).get("point",[0,0,0])==[0,0,0]
            sample["features"].append(dict(
                enabled=True,id=str(uuid4()),name="Pose",type="transform",
                parameters={field:move[field] for field in ("translation","rotation")},
                inputs=[dict(kind="body",role="target",featureId=producers[b],bodyId=b)],
                outputs=[dict(bodyId=b,disposition="update",provenanceKey="target/"+b)]))
        path=folder / f"{number}-pose-{angle}.maccad"
        path.mkdir()
        (path/"manifest.json").write_text(json.dumps(sample))
        with DocSession.open(s.client,path,compact=True) as posed:
            assert not posed.opened["rebuildIssues"],posed.opened["rebuildIssues"][:1]
            if number==303:
                # Three-fold symmetry and identical gears. Check one mesh pair of
                # each type rather than reviewing all high-order tooth faces twice.
                for name in ("Carrier","Sun","Ring"):
                    g=posed.call("measure",kind="clearance",body=ids["Planet 1"],otherBody=ids[name])
                    print(name, "to Planet 1", g["distanceMM"],"mm",flush=True)
                    near(g["overlapMM3"],0)
                    assert g["distanceMM"]>.1
            else:
                report=posed.edit("check_assembly",bodyIDs=sorted(initial),limit=5)
                assert report["passed"] and report["complete"],(angle,report["overlaps"],report["issues"])
                print(number,angle,"degrees",report["scopePairCount"],"pairs passed",flush=True)
    s.edit("compound_motion",action="close")


def verify(s, model, number, folder, args):
    assert not s.opened["rebuildIssues"], s.opened["rebuildIssues"][:1]
    def bodies():
        return s.model()["document"]["bodies"]
    parts=bodies()
    assert all(max(b-a for a,b in zip(p["minimumMM"],p["maximumMM"])) < 170 for p in parts)
    print(number,len(parts),"print bodies",flush=True)
    if args.meshes:
        path=folder/f"{number}.3mf"
        check=s.edit("export_print",action="inspect")
        assert not check["needsAcknowledgment"],check["sample"]
        result=s.edit("export_print",action="write",mode="3mf",path=str(path),reviewID=check["reviewID"])
        print("3MF",result["triangleCount"],flush=True)
    if args.renders:
        args.renders.mkdir(exist_ok=True,parents=True)
        view=model["savedCameraViews"][0]
        s.call("saved_view",action="recall",viewID=view["id"])
        render=(args.renders/f"{number}-{view['name'].lower()}.png").resolve()
        s.call("export_image",subject="studio",resolution="hd",path=str(render),overwrite=True)
    if args.poses:
        physical(s,model,number,folder)
    name=model["parameters"][0]["name"]
    s.edit("set_parameters",parameters=[param(name,EDITS[number]),*model["parameters"][1:]])
    edited=bodies()
    assert len(edited)==len(parts) and edited!=parts
    assert not s.reopen(compact=True)["rebuildIssues"]
    assert len(bodies())==len(parts)
    print(name,EDITS[number],"reopened",flush=True)


if __name__=="__main__":
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument("app",nargs="?",default=DEFAULT_APP)
    cli.add_argument("--renders",type=Path)
    cli.add_argument("--generate",action="store_true")
    cli.add_argument("--meshes",action="store_true")
    cli.add_argument("--poses",action="store_true")
    cli.add_argument("--models",nargs="+",type=int,choices=list(NAMES))
    args=cli.parse_args()
    with temp_client(args.app,name="Maker studies",isolate_home=True,timeout=600) as (client,folder):
        for number in args.models or NAMES:
            path=EXAMPLES/filename(number)
            if args.generate:
                data=build(number)
                path=folder/str(number)/filename(number)
                path.mkdir(parents=True)
                (path/"manifest.json").write_text(json.dumps(data))
            with DocSession.open_copy(client,path,folder) as doc:
                verify(doc,json.loads((path/"manifest.json").read_bytes()),number,folder,args)
