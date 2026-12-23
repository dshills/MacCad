#!/usr/bin/env python3
"""Exercise the five-axis program and machine inverse on a disposable document."""
import argparse
import json
from pathlib import Path
from math import dist, radians

from maccad_mcp import DocSession, EXAMPLES, decode_png, formula, temp_client, near
from galvani import MODEL, pos


def verify_interfaces(s, data):
    """MOD-96. Check actual bearing, clamp and tool contact, then break two fits."""
    names = {}
    for b in data["bodies"]:
        names.setdefault(b["name"],[]).append(b["id"])
    def fit(a,b,expected=0):
        result = s.call("measure",kind="clearance",body=a,otherBody=b)
        near(result["distanceMM"],expected,1e-5)
        near(result["overlapMM3"],0,1e-6)

    for letter in "XYZ":
        def ids(label):
            return names[letter+" "+label]
        assert len(ids("shoe")) == 4 and len(ids("rail")) == 2
        for i,shoe in enumerate(ids("shoe")):
            guide = i%2 if letter=="X" else i//2
            fit(ids("rail")[guide],shoe,.04)
            for face in (0,1):
                fit(ids("flange")[2*guide+face],ids("keeper")[2*i+face],.04)
        fit(ids("magnetic track")[0],ids("forcer")[0],.8)
    head = "T00 face mill · "
    for a,b in [("Quill carriage","Quill clamp"),("Quill clamp","Electrospindle 8"),
                ("Taper receiver",head+"7 in 24 taper"),("Rotor 1","Taper receiver"),
                ("Fixture 2","Forging 1"),("Ogive","Impeller washer"),("Impeller washer","Hex head")]:
        fit(names[a][0],names[b][0])
    for shoe in names["Soft insert"]:
        fit(shoe,names["Forging 1"][0])
    for vane in range(1,16):
        fit(names[f"Impeller vane {vane}"][0],names["Forging 3"][0])
    fit(names["Locating sleeve"][0],names["Forging 1"][0],.02)
    fit(names["C journal"][0],names["Direct drive 1"][0],.04)
    fit(names["A left stub"][0],names["Trunnion journal"][0],.04)
    for i in range(1,5):
        fit(names[f"Stud hook {i}"][0],names[head+"retention 2"][0])
        fit(names[f"Draw finger {i}"][0],names["Drawbar 1"][0])
    for a,b,offset in [("X shoe","X rail",[0,.05,0]),("Locating sleeve","Forging 1",[.03,0,0])]:
        reject = s.edit("inspect_clearance",bodyIDs=[names[a][0],names[b][0]],translationMM=offset)
        assert reject["status"] == "overlap" and reject["overlapMM3"] > 0, reject
    for phase,expected in [(0,[0,0,0]),(6,[4,0,-3]),(60,[0,0,0]),(90,[4,0,-3]),
                           (120,[0,0,0]),(221,[476,-34,-14])]:
        state = s.edit("compound_motion",action="show",angleDegrees=phase,detail=True)
        transforms = {body["body"]:body["transform"] for body in state["transforms"]}
        assert dist(transforms[names["Stud hook 1"][0]]["translation"],expected)<1e-6
    s.edit("compound_motion",action="close")
    print("12 shoes, 24 keepers, three linear drives, taper, stud capture, pilot and jaw contacts passed")


def gallery_frames(s,data,output):
    """Reframe the disposable model at documented stops with the sliding doors hidden."""
    shots = [
        ("galvani",[300,65,377],780,-103,13,154),
        ("work",[736,65,235],163,-98,23,221),
        ("fixture",[735,65,182],144,-102,20,0),
        ("drive",[311,83,667],195,-75,-16,0),
    ]
    doors=next(g["bodyIds"] for g in data["explodedView"]["groups"] if g["name"]=="Sliding doors")
    for b in data["bodies"]:
        if b["id"] in doors:
            b["visible"]=False
    views=data["savedCameraViews"]
    for view,(_,p,h,yaw,pitch,_) in zip(views,shots):
        view["pose"].update(center=p,scale=h/(1500*1.14),yaw=radians(yaw),pitch=radians(pitch))
    s.close()
    (s.path/"manifest.json").write_text(json.dumps(data))
    s.reopen(save=False,compact=True)
    assert not s.opened["rebuildIssues"]
    for view,(name,*_,angle) in zip(views,shots):
        s.call("saved_view",action="recall",viewID=view["id"])
        if angle:
            s.edit("compound_motion",action="show",angleDegrees=angle)
        s.call("export_image",subject="studio",resolution="hd",overwrite=True,path=str(output/f"294-{name}.png"))
        if angle:
            s.edit("compound_motion",action="close")


def verify(app, source, output, views, drawings=False, whole=False, gallery=False):
    output.mkdir(exist_ok=True)
    data = json.loads((source / "manifest.json").read_text())
    with temp_client(app, name="galvani", isolate_home=True) as (client, folder), \
            DocSession.open_copy(client,source,folder) as s:
        print("Opened",s.opened["activeBodyCount"],str(s.opened.get("rebuildIssues"))[:310])
        assert s.opened["activeBodyCount"] == len(data["bodies"]) and not s.opened["rebuildIssues"]
        verify_interfaces(s,data)
        def axis(action,**kw):
            return s.edit("five_axis",action=action,**kw)
        setup = axis("inspect")["setup"]
        travel = s.call_with_content("five_axis",revision=s.revision,action="envelope",image=True)
        grid = travel["structuredContent"]["envelope"]
        assert len(grid["columns"]) == grid["resolution"] ** 2 == 4096
        assert sum(int(mask,16).bit_count() for mask in grid["columns"]) == grid["occupiedCells"]
        assert 0 < grid["occupiedCells"] < 64**3 and grid["upperVolumeMM3"] > 0
        (output/"294-travel.png").write_bytes(decode_png(travel, strict=True))
        print("Occupied cells",grid["occupiedCells"])
        assert axis("clear",preview=True)["configured"] is False
        assert axis("inspect")["configured"]
        assert axis("save",setup=setup,preview=True)["configured"]
        variants = s.call("list_configurations")["configurations"]
        ids = [v["id"] for v in variants]
        assert [v["family"]["partNumber"] for v in variants] == ["GV-38","GV-38-S","GV-40"]
        compared = s.edit("compare_configurations",configurationIDs=ids)["rows"]
        print("Variants",[(r["name"],r.get("diagnostic"),len(r.get("bodies",[]))) for r in compared])
        assert all("diagnostic" not in row for row in compared)
        assert len(compared[1]["bodies"]) < len(compared[0]["bodies"]) == len(compared[2]["bodies"])
        taper = next(b["id"] for b in data["bodies"] if b["name"].startswith("T00 ") and b["name"].endswith("taper"))
        def gauges(rows):
            return [round(next(b["sizeMM"][0] for b in r["bodies"] if b["id"] == taper),4) for r in rows]
        assert gauges(compared) == [38,38,40]
        for view in data["savedCameraViews"][:views]:
            s.call("saved_view",action="recall",viewID=view["id"])
            if view["name"] == "Work zone":
                s.edit("compound_motion",action="show",angleDegrees=221)
            s.call("export_image",subject="studio",resolution="hd",overwrite=True,path=str(output/(view["name"]+".png")))
            s.edit("compound_motion",action="close")
            print(view["name"])
        if drawings:
            sheets = s.edit("assembly_drawing",action="export",path=str(output/"galvani-assembly.pdf"),overwrite=True)
            print("Assembly",sheets["sheets"],len(sheets["sections"]),str(sheets.get("issues"))[:260])
            assert not sheets["issues"] and len(sheets["sections"]) == 3
            s.edit("export_exploded_pdf",style="presentation",path=str(output/"galvani-exploded.pdf"),overwrite=True)
        if whole:
            scope = {"X saddle","Y carriage","Z quill","Drawbar","Spindle tool","Motor spindle",
                     "Duplex bearings","Low profile vise","C platter","Impeller","A pedestals","Tilt cradle"}
            ids_to_check = [bid for group in data["explodedView"]["groups"] if group["name"] in scope
                            for bid in group["bodyIds"]]
            static = s.edit("check_assembly",bodyIDs=ids_to_check)
            print("Home pose",len(ids_to_check),static["scopePairCount"],static["solidProbes"])
            assert static["complete"] and static["passed"], (static["overlaps"],static["issues"])
            complete = axis("sweep")["clearance"]
            print("Whole axis program",complete)
            assert complete["status"] == "clear"
        p = next(stop["position"] for stop in setup["path"] if stop["phase"] == 221)
        result = axis("forward",position=p)["solution"]
        target = dict(workPoint=result["workPoint"], workDirection=result["workDirection"])
        inv = axis("inverse",seed=p,**target)["solutions"]
        assert dist([p[k] for k in "xyzac"],[inv[0]["position"][k] for k in "xyzac"]) < 1e-6
        assert axis("forward",position=pos(x=1000))["solution"]["overtravel"] == ["X"]
        print("Solutions",[(v["position"]["a"],v["position"]["c"]) for v in inv])
        groups = {g["name"]:g["bodyIds"] for g in data["explodedView"]["groups"]}
        scope = dict(moving=groups["Spindle tool"],against=groups["Impeller"]+groups["Low profile vise"],gapMM=.5)
        trial = axis("search",seed=pos(450,0,35),**target,**scope)
        print("Search",trial.get("found"),trial["trials"][:1])
        assert trial["found"]
        axis("show",position=trial["selected"]["position"])
        up = axis("show",position={**p,"z":p["z"]+10})["solution"]
        near(up["tip"][2]-result["tip"][2],10)
        s.edit("compound_motion",action="close")
        report = axis("sweep",**scope)["clearance"]
        print("Program",report)
        blocked = axis("sweep",positions=[pos(450,0,35),pos(450,0,-100)],**scope)["clearance"]
        print("Negative control",blocked["status"])
        assert blocked["status"] == "blocked"
        assert report["status"] == "clear"
        # Keep all export checks at the original revision. Undo advances the revision too.
        s.run("edit_configuration",configurationID=ids[0],overrides=[
            dict(parameterID=data["parameterIdentities"]["gauge"],formula=formula("39 mm"))])
        changed = s.edit("compare_configurations",configurationIDs=ids)["rows"]
        print("Holder gauges",gauges(compared),gauges(changed))
        assert gauges(changed) == [39,39,40]
        s.undo()
        assert s.call("list_configurations")["configurations"] == variants
        # Exercise both directions of a pre-positioned component swap on a copy.
        components = {c["name"]:c["id"] for c in data["components"]}
        alternatives = ["Control pendant","Safety screen"]
        rows = [dict(name="Swap "+a,values=[],options=[
            dict(kind="substitute",target=components[a],value=components[b])])
            for a,b in (alternatives,alternatives[::-1])]
        s.run("edit_configuration",rows=rows)
        swap_ids = [v["id"] for v in s.call("list_configurations")["configurations"][-2:]]
        swapped = s.edit("compare_configurations",configurationIDs=swap_ids)["rows"]
        all_ids = {b["id"] for b in compared[0]["bodies"]}
        for name,variant in zip(alternatives,swapped):
            assert {b["id"] for b in variant["bodies"]} == all_ids - set(groups[name])
        print("Swapped", [len(row["bodies"]) for row in swapped])
        s.undo()
        assert s.call("list_configurations")["configurations"] == variants
        # Rebind a derived number, verify single-undo behavior and leave no pending plan.
        service = variants[1]
        row = dict(name=service["name"],configurationID=ids[1],values=[],
                   family={**service["family"],"partNumber":"GV-38-T","properties":{"title":"Trial"}})
        s.run("edit_configuration",rows=[row])
        assert s.call("list_configurations")["configurations"][1]["family"] == row["family"]
        s.undo()
        assert s.call("list_configurations")["configurations"] == variants
        axis("clear")
        assert not axis("inspect")["configured"]
        axis("save",setup=setup)
        assert axis("inspect")["setup"] == setup
        s.save()
        if gallery:
            gallery_frames(s,data,output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app",type=Path)
    parser.add_argument("output",type=Path)
    parser.add_argument("--source",type=Path,default=EXAMPLES/MODEL)
    parser.add_argument("--views",type=int,default=0)
    parser.add_argument("--drawings",action="store_true")
    parser.add_argument("--whole",action="store_true")
    parser.add_argument("--gallery",action="store_true",help="Export native Studio stills on a temporary copy")
    args = parser.parse_args()
    verify(args.app,args.source,args.output,args.views,args.drawings,args.whole,args.gallery)
