#!/usr/bin/env python3
"""MOD-173. Rebuild and inspect five print-bench studies with local headless MacCad.

By default all native checks run on temporary packages. --publish copies verified
projects, plate files and native gallery shots into an empty destination tree.
"""
import argparse
from collections import Counter
import json
from pathlib import Path
from shutil import copyfile
from uuid import NAMESPACE_URL, uuid5
from zipfile import ZipFile
from xml.etree import ElementTree

import maccad
from maccad_mcp import DocSession, EXAMPLES, check_solids, check_poses, temp_client
from printable_plates import check_plate

PARTS = {
    387: ("Intelligent Calibration Plate", "calibration", dict(holeAllowance=.5)),
    388: ("Miniature Bench Vise", "vise", dict(slideGap=.5)),
    389: ("Print-in-Place Ratchet", "ratchet", dict(runningGap=.65)),
    390: ("Iris Lens Cap", "iris", dict(hoodGap=.60)),
    391: ("Quick-Release Tool Organizer", "organizer", dict(slideGap=.50)),
}


def build(number):
    title, stem, _ = PARTS[number]
    source = (EXAMPLES / f"scripts/{number}-{stem}.py").read_text()
    ns = str(uuid5(NAMESPACE_URL, f"org.maccad.app/print-bench/{number}"))
    result = maccad.run(source, values={}, namespace=ns)
    if "error" in result:
        raise ValueError(f"Line {result['line']}: {result['error']}")
    model = result["manifest"]
    def ids(key):
        return [v["id"] for v in model[key]]
    model["scriptRecipe"] = dict(namespace=ns, source=source,
                                 values={c['name']: c['value'] for c in result['controls']}, featureIDs=ids("features"),
                                 bodyIDs=ids("bodies"), componentIDs=ids("components"), viewIDs=ids("savedCameraViews"),
                                 managesMotion=True, managesLayout=True)
    return model


def run(doc, model, number, folder, stage):
    title, stem, edit = PARTS[number]
    assert not doc.opened["rebuildIssues"], [st for st in doc.model()["featureStates"] if st["state"] not in ("Valid", "Suppressed")][:2]
    def active():
        data = doc.model()
        names = {b["id"]:b["name"] for b in data["manifest"]["bodies"]}
        return {names[b["id"]]: b for b in data["document"]["bodies"]}
    parts = active()
    print(number, len(model["features"]), "features,", len(model["bodies"]), "records,", list(parts))
    assert check_solids(doc, "As drawn")
    if args.publish or args.render:
        view = model["savedCameraViews"][0]
        doc.call("saved_view",action="recall",viewID=view["id"])
        path=folder/"Studio.png"
        doc.call("export_image",subject="studio",resolution="hd",path=str(path))
        copyfile(path,stage/f"{number}-{stem}.png")
    if args.render:
        return
    if "compoundMotion" in model:
        poses = {}
        for angle in (45, 90, 150):
            pose = doc.edit("compound_motion", action="show", angleDegrees=angle, detail=True)
            poses[angle] = {r["body"]: dict(translation=r["transform"]["translation"],rotation=r["transform"]["rotation"])
                            for r in pose["transforms"]}
        doc.edit("compound_motion",action="close")
        check_poses(doc.client, folder, model, poses)
    printable = {k:b for k,b in parts.items() if k not in ("M8 nut","M8 x 55 bolt")}
    together = number in (387,389)
    orientations = {"Handwheel":"right"} if number == 388 else {}
    per_part = {parts[name]["id"]:face for name,face in orientations.items()}
    plan = doc.edit("print_studio", action="plan",bodies=[b["id"] for b in printable.values()],orientation="upright",assembled=together,
                    profile=dict(width=180,depth=180,height=180,margin=5,gap=3),
                    **({"orientations":per_part} if per_part else {}))
    report = plan["report"]
    print("Print Studio",report["plateCount"],"beds",Counter(f["kind"] for f in report["findings"]))
    assert not plan["blocked"],report["findings"][:3]
    assert len(report["placements"]) == len(printable)
    for index in range(1,report["plateCount"]+1):
        path = folder/f"{stem}-{index}.3mf"
        doc.edit("print_studio",action="write",reviewID=plan["reviewID"],plate=index,
                 path=str(path),acknowledgeWarnings=plan["needsAcknowledgment"])
        rows = [p for p in report["placements"] if p["plate"] == index]
        names = {p["name"]: parts[p["name"]]["id"] for p in rows}
        if together:
            with ZipFile(path) as z:
                assert z.testzip() is None
                xml=ElementTree.fromstring(z.read("3D/3dmodel.model"))
            assert len(set(item.get("transform") for item in xml.findall("./{*}build/{*}item"))) == 1
            assert {obj.get("name") for obj in xml.findall("./{*}resources/{*}object")} == names.keys()
        else:
            assert check_plate(path,names,False) == sum(p["triangleCount"] for p in rows)
        if args.publish:
            copyfile(path,stage/path.name)
    editor = maccad.Document(doc)
    editor.apply(editor.preview(**edit))
    assert check_solids(doc, str(edit))
    assert active() != parts
    assert not doc.reopen(compact=True)["rebuildIssues"]
    assert set(active()) == set(parts)


if __name__=="__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app")
    parser.add_argument("numbers",nargs="*",type=int)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--publish",type=Path,help="Write to an empty destination after all checks pass")
    modes.add_argument("--render",type=Path,help="Write native Studio shots only")
    args = parser.parse_args()
    if args.publish:
        args.publish.mkdir(parents=True)
    if args.render:
        args.render.mkdir(parents=True,exist_ok=True)
    with temp_client(args.app, "--mcp-mode", "headless", name="Print bench",isolate_home=True) as (client, root):
        for n in args.numbers or PARTS:
            title, stem, edit = PARTS[n]
            folder = root / str(n)
            path = folder / f"{n} {title}.maccad"
            path.mkdir(parents=True)
            model = build(n)
            contents = json.dumps(model,sort_keys=True,separators=(",",":"))+"\n"
            (path/"manifest.json").write_text(contents)
            stage = args.render or folder / "copy"
            stage.mkdir(exist_ok=True)
            with DocSession.open(client,path,compact=True) as doc:
                run(doc,model,n,folder,stage)
            if args.publish:
                dest = args.publish/path.name
                dest.mkdir()
                (dest/"manifest.json").write_text(contents)
                for asset in stage.iterdir():
                    dest = args.publish / ("screenshots" if asset.suffix==".png" else f"prints/{n}") / asset.name
                    dest.parent.mkdir(exist_ok=True,parents=True)
                    copyfile(asset,dest)
