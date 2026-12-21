#!/usr/bin/env python3
"""Seat the lift wheel and open flumes deliberately. Reopen and audit each exported plate."""
from collections import Counter
import argparse
import json
from pathlib import Path
import zipfile
import shutil
from maccad_mcp import DocSession, decode_png, find_example, temp_client
from printable_plates import check_plate


def direction(name):
    if name.startswith(("Summit","Return","Grand","Sprint","Cascata","Tower","Gallery","Beacon",
                        "Dome","Lantern","Cornice","Flute","Belfry","Finial","Plinth")) or "deck" in name.lower():
        return "upright"
    if name.startswith(("Pocket wheel","Fore arcade","Aft arcade","Planet ","Sun","Fixed annulus","Pocket count")):
        return "back"
    return "automatic"


def export(session, folder, output):
    assert not session.opened["rebuildIssues"]
    model=session.model()
    active={b["id"] for b in model["document"]["bodies"]}
    names={b["name"]:b["id"] for b in model["manifest"]["bodies"] if b["id"] in active}
    assert len(names)==len(active)
    orientations={body:direction(name) for name,body in names.items() if direction(name)!="automatic"}
    plan=session.edit("print_studio",action="plan",orientations=orientations)
    report=plan["report"]
    items=report["placements"]
    print("Selection",len(active),"solids",report["plateCount"],"plates")
    print("Flags",Counter(f["kind"] for f in report["findings"]))
    assert not plan["blocked"] and len(items)==len(active),report["findings"][:3]
    assert all(row["pose"]["orientation"]==orientations.get(row["body"],row["pose"]["orientation"]) for row in items)
    path=folder/"Cascata.zip"
    session.edit("print_studio",action="write",reviewID=plan["reviewID"],path=str(path),acknowledgeWarnings=True)
    total=0
    with zipfile.ZipFile(path) as kit:
        assert not kit.testzip()
        assert len(kit.namelist())==report["plateCount"]+2
        assert len(json.loads(kit.read("Print-plan.json"))["placements"])==len(active)
        for page in range(1,report["plateCount"]+1):
            rows=[p for p in items if p["plate"]==page]
            expected={r["name"]:names[r["name"]] for r in rows}
            file=folder/f"Plate-{page:02}.3mf"
            file.write_bytes(kit.read(file.name))
            count=check_plate(file,expected,False)
            assert count==sum(r["triangleCount"] for r in rows)
            total+=count
            print(file.name,len(rows),"parts",count,"triangles")
    print(total,"triangles checked")
    best=max(range(1,report["plateCount"]+1),key=lambda n:sum(i["triangleCount"] for i in items if i["plate"]==n))
    image=session.call_with_content("print_studio",action="render",plate=best,inspect=False,
                                    revision=session.revision,reviewID=plan["reviewID"])
    output.mkdir(parents=True,exist_ok=True)
    (output/"plate.png").write_bytes(decode_png(image,strict=True))
    shutil.copyfile(path,output/path.name)


if __name__=="__main__":
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument("app")
    cli.add_argument("--model",type=Path)
    cli.add_argument("--out",type=Path,required=True)
    args=cli.parse_args()
    if any((args.out/name).exists() for name in ("Cascata.zip","plate.png")):
        cli.error("Choose a fresh output directory.")
    with temp_client(args.app,"--mcp-tools","printing",name="Cascata",isolate_home=True) as (client,folder):
        with DocSession.open_copy(client,args.model or find_example("298"),folder) as doc:
            export(doc,folder,args.out)
