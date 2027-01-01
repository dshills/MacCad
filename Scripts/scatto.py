#!/usr/bin/env python3
"""MOD-173. Regenerate and verify Scatto in an isolated MacCad host."""
import argparse
import json
from pathlib import Path
import shutil

import maccad
from printable_plates import check_plate, GEARS
from maccad_mcp import DocSession, EXAMPLES, check_joint_rotation, check_poses, check_solids, near, temp_client

NS = "a05b378b-877f-494d-ab00-9bd22caaac73"
MODEL = "392 Scatto Planetary Gearbox.maccad"


def build():
    src = (EXAMPLES / "scripts/392-scatto.py").read_text()
    result = maccad.run(src, namespace=NS)
    if "error" in result:
        raise ValueError(f"Line {result['line']}: {result['error']}")
    model = result["manifest"]
    def ids(key):
        return [row["id"] for row in model[key]]
    defaults = {control["name"]:control["value"] for control in result["controls"]}
    model["scriptRecipe"] = dict(namespace=NS,source=src,values=defaults,featureIDs=ids("features"),
                                 bodyIDs=ids("bodies"),componentIDs=ids("components"),
                                 viewIDs=ids("savedCameraViews"),managesMotion=True,managesLayout=True)
    return model


def plates(doc, ids, folder, out):
    jobs = [
        ("Cassette", "upright", GEARS),
        ("Keeper", "inverted", ("Keeper", "Hub button")),
        ("Frame", "upright", ("Rear frame",)),
        ("Handle", "inverted", ("Crank arm", *("Latch "+str(i+1) for i in range(6)))),
        ("Drive", "upright", ("Carrier", "Output barrel", "Free grip", "Tension dial", "Grip post")),
        ("Output", "upright", ("Output shaft",)),
        ("Key", "left", ("Index key",)),
    ]
    known = set(ids)
    for stem,orientation,labels in sorted(jobs,key=lambda row:row[0]=="Cassette"):
        bodies = {key:ids[key] for key in labels}
        together = labels == GEARS
        plan = doc.edit("print_studio",action="plan",profile=dict(width=180,depth=180,height=180,margin=5,gap=3),
                        orientation=orientation,bodies=list(bodies.values()),assembled=together)
        report = plan["report"]
        print(stem,report["plateCount"],"beds",[(f["kind"],round(f.get("value",0),3)) for f in report["findings"]])
        assert not plan["blocked"] and report["plateCount"]==1,report["findings"][:4]
        path = folder/(stem+".3mf")
        doc.edit("print_studio",action="write",reviewID=plan["reviewID"],plate=1,
                 path=str(path),acknowledgeWarnings=plan["needsAcknowledgment"])
        faces = check_plate(path,bodies,together)
        assert faces == sum(r["triangleCount"] for r in report["placements"])
        print(stem,faces,"triangles")
        for key in labels:
            known.remove(key)
    assert not known, known
    out.mkdir()
    for stem,_,_ in jobs:
        shutil.copyfile(folder/(stem+".3mf"),out/(stem+".3mf"))


def verify(doc, ids, folder):
    def clearance(expected):
        result = doc.call("measure",kind="clearance",body=ids["Planet 1"],otherBody=ids["Carrier"])
        print("Journal",result["distanceMM"],"mm")
        near(result["distanceMM"],expected,1e-6)
    def drive(reduction):
        angle = 140
        frame = doc.edit("compound_motion",action="show",angleDegrees=angle,detail=True)
        transforms = {r["body"]:r["transform"] for r in frame["transforms"]}
        for key,turn in [("Sun",angle),("Crank arm",angle),("Carrier",angle/reduction),("Output shaft",angle/reduction)]:
            check_joint_rotation(transforms[ids[key]]["rotation"],(0,0,1),turn)
        doc.edit("compound_motion",action="close")
        print("Crank",angle,"degrees · shaft",angle/reduction)
        trial = folder/str(reduction)
        trial.mkdir()
        check_poses(doc.client,trial,doc.manifest(),{angle:transforms})
    assert check_solids(doc,"Touring")
    clearance(.5)
    drive(4)
    editor = maccad.Document(doc)
    defaults = doc.manifest()["scriptRecipe"]["values"]
    assert defaults["pin"] == 9 and defaults["fit"] == .3 and defaults["thread"] == .27 and defaults["flank"] == 24
    editor.apply(editor.preview(**dict(defaults,pin=9.02)))
    clearance(.49)
    editor.apply(editor.preview(pin=9.2,cassette=1,extension=1,drive=1,finish=1))
    assert check_solids(doc,"Sprint")
    clearance(.4)
    drive(3.5)
    doc.undo()
    doc.undo()
    doc.reopen(compact=True)
    clearance(.5)


def run(args):
    model = build()
    with temp_client(args.app,"--mcp-mode","headless",name="Scatto",isolate_home=True,timeout=300) as (client,folder):
        path = folder / MODEL
        path.mkdir()
        manifest = path / "manifest.json"
        manifest.write_text(json.dumps(model,sort_keys=True,separators=(",",":"))+"\n")
        with DocSession.open(client,path,compact=True) as doc:
            print(doc.opened["activeBodyCount"],"active bodies")
            for err in doc.opened["rebuildIssues"][:8]:
                print(err)
            assert not doc.opened["rebuildIssues"]
            for view in doc.call("saved_view",action="list")["views"]:
                if args.images and (not args.view or view["name"] in args.view):
                    doc.call("saved_view",action="recall",viewID=view["id"])
                    doc.call("export_image",subject="studio",resolution="hd",path=str(folder/"studio.png"),overwrite=True)
                    shutil.copyfile(folder/"studio.png", args.images / (view["name"]+".png"))
                    print("Rendered",view["name"])
            original = manifest.read_bytes()
            active = {b["id"] for b in doc.model()["document"]["bodies"]}
            ids = {b["name"]:b["id"] for b in model["bodies"] if b["id"] in active}
            assert len(active)==len(ids)==22
            if args.plates:
                plates(doc,ids,folder,args.plates)
            if args.verify:
                verify(doc,ids,folder)
            if args.output:
                args.output.mkdir()
                (args.output/"manifest.json").write_bytes(original)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app",type=Path)
    parser.add_argument("--output",type=Path)
    parser.add_argument("--images",type=Path)
    parser.add_argument("--view",nargs="+")
    parser.add_argument("--plates",type=Path)
    parser.add_argument("--verify",action="store_true")
    run(parser.parse_args())
