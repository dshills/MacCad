#!/usr/bin/env python3
"""Rebuild the Tempesta workshop on isolated copies and check the actual MCP exports."""
import argparse
import json
from math import pi
from pathlib import Path

from maccad_mcp import (DEFAULT_APP, EXAMPLES, DocSession, check_solids, near, param, temp_client)
from printable_plates import check_plate
from printable_verify import physical
from tempesta_workshop import TITLES, filename, build

BEDS = {
    363: [("Plinth","upright",["Plinth"]), ("Frame","front",["Tower","Swingarm"]),
          ("Wheel","front",["Wheel"]), ("Anchors","front",["Lower anchor","Upper anchor"])],
    365: [("Deck","inverted",["Deck"]), ("Jaws","inverted",["Left jaw","Right jaw"])]
}


def plates(doc, n, ids, folder):
    for name, face, parts in BEDS.get(n,[]):
        path = folder / "prints" / str(n) / (name+".3mf")
        path.parent.mkdir(parents=True,exist_ok=True)
        chosen = {part:ids[part] for part in parts}
        plan = doc.edit("print_studio",action="plan",profile=dict(width=180,depth=180,height=180,
                        margin=5,gap=3),orientation=face,assembled=False,bodies=list(chosen.values()))
        report = plan["report"]
        assert not plan["needsAcknowledgment"] and not plan["blocked"] and report["plateCount"]==1, report["findings"]
        findings = [f["kind"] for f in report["findings"]]
        assert not findings, findings
        doc.edit("print_studio",action="write",reviewID=plan["reviewID"],plate=1,
                 path=str(path),acknowledgeWarnings=plan["needsAcknowledgment"])
        faces = check_plate(path,chosen,False)
        assert faces==sum(r["triangleCount"] for r in report["placements"])
        if (EXAMPLES/"prints"/str(n)/path.name).exists():
            assert faces==check_plate(EXAMPLES/"prints"/str(n)/path.name,chosen,False)
        print(path.name, faces, "triangles",findings)


def export(doc,n,model,ids,folder):
    def file(subdir, ext):
        path = folder/subdir/(str(n)+ext)
        path.parent.mkdir(parents=True,exist_ok=True)
        return path

    doc.call("saved_view",action="recall",viewID=model["savedCameraViews"][0]["id"])
    doc.call("export_image",subject="studio",resolution="hd",path=str(file("screenshots","-tempesta.png")))
    plates(doc,n,ids,folder)
    pdf = file("drawings","-tempesta.pdf")
    if n==364:
        path = file("exchange","-tempesta.step")
        doc.edit("export_model",format="step",path=str(path),bodies=[ids["Bench lever"]])
        assert path.read_bytes().startswith(b"ISO-10303")
        table = doc.edit("shop_drawing",action="holeTable",body=ids["Bench lever"])
        assert len(table["rows"])==5 and table["rows"][0]["tag"]=="H05"
        for row,(x,y,d) in zip(table["rows"],[(14,32,6.4),(36,33,10),(53,32,8.5),(68,29,7),(147,9,6)]):
            for field,value in zip(("xMM","yMM","entryMM"),(x,y,d)):
                near(row[field],value)
        doc.edit("shop_drawing",action="export",body=ids["Bench lever"],path=str(pdf))
    else:
        r = doc.edit("assembly_drawing",action="export",path=str(pdf))
        print(n, r["sheets"], "sheets",r["issues"])
        assert not r["issues"]
        doc.edit("export_exploded_pdf",style="presentation",path=str(file("drawings","-parts.pdf")))
    assert pdf.read_bytes().startswith(b"%PDF-")


def exercise(doc, n, model, ids, tmp, exports):
    def current():
        solids = {b["id"]:b for b in doc.model()["document"]["bodies"]}
        assert all(b["solidCount"]==1 and b["volumeMM3"]>0 for b in solids.values())
        return {name:solids[bid] for name,bid in ids.items()}

    before = current()
    if n==363:
        physical(doc,model,n,tmp)
    if n==364:
        with DocSession.new(doc.client) as imported:
            imported.edit("import_step",path=str((exports/"exchange"/"364-tempesta.step").resolve()))
            imported.reopen(tmp/"Lever import.maccad")
            part, = imported.model()["document"]["bodies"]
            near(part["volumeMM3"],before["Bench lever"]["volumeMM3"],.01)
    key,value = {363:("rim_drill",4),364:("pivot_bore",8),365:("jaw_gap",88)}[n]
    doc.edit("set_parameters",parameters=[param(key,value)])
    assert not doc.reopen(compact=True)["rebuildIssues"]
    after = current()
    if n==365:
        for name,body in before.items():
            delta = 0 if name=="Deck" else 4 if name.startswith("Right") else -4
            for ext in ["minimumMM","maximumMM"]:
                near(after[name][ext][0]-body[ext][0],delta)
        assert check_solids(doc,"Wide carrier")
    else:
        name,original,length,count = ("Wheel",3.3,12,8) if n==363 else ("Bench lever",6.4,8,1)
        expected = count*length*pi*(value**2-original**2)/4
        near(before[name]["volumeMM3"]-after[name]["volumeMM3"],expected)
    if n==364:
        row = doc.edit("shop_drawing",action="holeTable",body=ids["Bench lever"])["rows"][0]
        assert row["tag"]=="H05"
        near(row["entryMM"],8)
        near(row["xMM"],14)
        near(row["yMM"],32)
    print(n,key,"→",value,"reopened and checked")


def verify(args):
    if args.out:
        args.out.mkdir(parents=True)
    with temp_client(args.app,"--mcp-mode","headless",name="Tempesta workshop",
                     isolate_home=True,timeout=150) as (client,tmp):
        for n in args.projects:
            package = args.examples/filename(n)
            source = package/"manifest.json"
            original = source.read_bytes()
            model = json.loads(original)
            assert model==json.loads(json.dumps(build(n))), "Study differs from generator"
            with DocSession.open_copy(client,package,tmp) as doc:
                assert not doc.opened["rebuildIssues"]
                live = {b["id"] for b in doc.model()["document"]["bodies"]}
                ids = {b["name"]:b["id"] for b in model["bodies"] if b["id"] in live}
                assert len(ids)==len(live)=={363:23,364:1,365:19}[n]
                if n!=364:
                    assert check_solids(doc,filename(n))
                export(doc,n,model,ids,args.out or tmp)
                exercise(doc,n,model,ids,tmp,args.out or tmp)
            assert original==source.read_bytes()


if __name__=="__main__":
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument("app",nargs="?",type=Path,default=DEFAULT_APP)
    cli.add_argument("--examples",type=Path,default=EXAMPLES)
    cli.add_argument("--out",type=lambda s:Path(s).resolve(),help="New directory for the MCP exports")
    cli.add_argument("--projects",type=int,choices=TITLES,nargs="+",default=list(TITLES))
    verify(cli.parse_args())
