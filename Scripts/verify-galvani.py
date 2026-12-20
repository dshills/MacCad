#!/usr/bin/env python3
"""Exercise the five-axis program and machine inverse on a disposable document."""
import argparse
import json
from pathlib import Path
from math import dist

from maccad_mcp import DocSession, EXAMPLES, decode_png, formula, temp_client
from galvani import MODEL, pos


def verify(app, source, output, views, drawings=False, whole=False):
    output.mkdir(exist_ok=True)
    data = json.loads((source / "manifest.json").read_text())
    with temp_client(app, name="galvani", isolate_home=True) as (client, folder), \
            DocSession.open_copy(client,source,folder) as s:
        print("Opened",s.opened["activeBodyCount"],str(s.opened.get("rebuildIssues"))[:310])
        assert s.opened["activeBodyCount"] == len(data["bodies"]) and not s.opened["rebuildIssues"]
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


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app",type=Path)
    parser.add_argument("output",type=Path)
    parser.add_argument("--source",type=Path,default=EXAMPLES/MODEL)
    parser.add_argument("--views",type=int,default=0)
    parser.add_argument("--drawings",action="store_true")
    parser.add_argument("--whole",action="store_true")
    args = parser.parse_args()
    verify(args.app,args.source,args.output,args.views,args.drawings,args.whole)
