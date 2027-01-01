#!/usr/bin/env python3
"""MOD-172, SCOPE-03. Build Veloce in a disposable MCP session, resolve real end planes and save two studies."""
import argparse
import hashlib
import json
from math import cos, pi, sin, tau
from pathlib import Path
import shutil
from uuid import UUID, uuid5

import maccad
from maccad_mcp import DocSession, EXAMPLES, check_solids, near, temp_client

NS = UUID("12cc6613-eab2-47ca-afb3-541831b3353c")
MODEL = "386 Veloce High-Speed CNC Spindle Cartridge.maccad"


def bearing_balls(model):
    # Native revolutions around diameters. Keep these two fixed ball complements
    # separate from the recipe so their sixty-four sketch and revolve features
    # remain directly editable. Only the shaft rotates in the drive demonstration.
    group = next(c["id"] for c in model["components"] if c["name"] == "Duplex housing")
    for row in range(2):
        x = 67.5 + 45*row
        for i in range(16):
            angle = i*tau/16
            y, z = 38.75*cos(angle), 38.75*sin(angle)
            name = f"Ceramic ball {row+1}.{i+1}"
            axis, arc, chord, profile, turn, body = [
                str(uuid5(NS, f"{name} {key}")) for key in ("axis","arc","chord","profile","turn","body")]
            p, q = [x, z-6.24], [x, z+6.24]
            entities = [dict(id=axis, construction=True, kind="line", start=p, end=q),
                        dict(id=arc, construction=False, kind="arc", center=[x,z], radius=6.24, startAngle=1.5*pi, sweep=pi),
                        dict(id=chord, construction=False, kind="line", start=q, end=p)]
            frame = dict(origin=[0,0,0], xDirection=[1,0,0], yDirection=[0,0,1])
            features = model["features"]
            features.append(dict(id=profile, type="sketch", componentId=group, name=name+" section", enabled=True,
                inputs=[dict(kind="datum", plane="XZ", role="support")], outputs=[],
                parameters=dict(frame=frame,planeOffset=-y,entities=entities,constraints=[])))
            model["sketchVisibility"][profile] = False
            provenance = "profile/"+hashlib.sha256(",".join(sorted([arc,chord])).encode()).hexdigest()
            features.append(dict(id=turn, type="revolve", componentId=group, name=name, enabled=True,
                inputs=[dict(kind="feature",featureId=profile,role="profile")],
                outputs=[dict(bodyId=body,disposition="create",provenanceKey=provenance)],
                parameters=dict(angle=tau,axisEntityId=axis,mode="newBody")))
            model["bodies"].append(dict(id=body, name=name, visible=True, appearance=dict(hex="#697E98",metallic=.49,roughness=.20)))


def build():
    source = (EXAMPLES / "scripts/386-veloce.py").read_text()
    result = maccad.run(source, values={}, namespace=str(NS))
    if "error" in result:
        raise ValueError(f"Line {result['line']}: {result['error']}")
    model = result["manifest"]
    def ids(key):
        return [v["id"] for v in model[key]]
    model["scriptRecipe"] = dict(namespace=str(NS),source=source,values={},featureIDs=ids("features"),
                                 bodyIDs=ids("bodies"), componentIDs=ids("components"),viewIDs=ids("savedCameraViews"),
                                 managesMotion=True,managesLayout=True)
    shaft, *moving = model["compoundMotion"]["joints"][0]["bodies"]
    model["motorDrive"] = dict(rpm=12,turns=1,stages=[dict(body=shaft,axis="x",kind="motor",pivot=[0,0,0],followers=moving)])
    ids = {b["name"]: b["id"] for b in model["bodies"]}
    drive = dict(bodyIDs=[ids["Nose deflector"],ids["Labyrinth gland"]],minimumClearanceMM=.020,
                 samples=9,adaptive=True)
    model["designRequirements"] = dict(version=1,bindings={},checks=[dict(name="Deflector gap",drive=drive)])
    bearing_balls(model)
    return model


def studies(doc, ids):
    def term(name, start, end, direction, delta):
        body = ids[name]
        planes = doc.edit("precision", body=body)["planes"]
        ends = [next(p["id"] for p in planes if abs(p["direction"][0]) > .9999 and
                     abs(p["centerMM"][0] - x) < 1e-5) for x in (start,end)]
        return dict(body=body,firstFace=ends[0],secondFace=ends[1],direction=direction,deviationsMM=[-delta,delta])
    outer = term("Outer spacer",78,102,"add",.015)
    inner = term("Inner spacer",78,102,"subtract",.005)
    sleeve = term("Bearing sleeve",57,123,"add",.010)
    inboard = term("Inboard outer race",57,78,"subtract",.003)
    outboard = term("Outboard outer race",102,123,"subtract",.003)
    for name, terms in [("Matched spacers",[outer,inner]),
                        ("Bearing seat",[sleeve,inboard,dict(outer,direction="subtract"),outboard])]:
        report = doc.edit("tolerance_studies",action="save",name=name,terms=terms,targetMM=[-.01,.01],
                          stiffnessNPerMM=2000,seed=29,samples=10000)["report"]
        print(name,report["worstCaseMM"],report["simulatedYieldPercent"])


def verify(doc, ids):
    def clearance():
        fit = doc.call("measure",kind="clearance",body=ids["Nose deflector"],otherBody=ids["Labyrinth gland"])
        return fit["distanceMM"]
    def check_studies():
        for name, value in [("Matched spacers",.020),("Bearing seat",.031)]:
            result = doc.edit("stack_analysis",name=name)["report"]
            near(result["worstCaseMM"][1],value,1e-7)
    assert check_solids(doc,"Cutaway")
    check_studies()
    near(clearance(),.025,1e-6)
    assert doc.call("motor",action="status")["drive"]["stages"][0]["body"] == ids["Hollow spindle"]
    motion = doc.call("motor",action="show",fraction=0.25)
    near(motion["progress"],.25)
    near(motion["stages"][0]["ratio"],1)
    doc.call("motor",action="close")
    for overrides in [dict(gap=.050),dict(shell=1,finish=1)]:
        editor = maccad.Document(doc)
        editor.apply(editor.preview(**overrides))
        print("Applied",overrides)
        near(clearance(),overrides.get("gap",.025),1e-6)
        check_studies()
        if overrides.get("shell"):
            assert check_solids(doc,"Closed")
        doc.undo()
        near(clearance(),.025,1e-6)
        check_studies()


def run(args):
    model = build()
    ids = {body["name"]: body["id"] for body in model["bodies"]}
    with temp_client(args.app,"--mcp-mode","headless",name="Veloce",isolate_home=True) as (client, folder):
        path = folder / MODEL
        path.mkdir()
        manifest = path / "manifest.json"
        manifest.write_text(json.dumps(model,sort_keys=True,separators=(",",":"))+"\n")
        with DocSession.open(client,path,compact=True) as doc:
            assert not doc.opened["rebuildIssues"],doc.opened["rebuildIssues"][:3]
            print(doc.opened["activeBodyCount"],"active bodies")
            studies(doc,ids)
            doc.reopen(compact=True)
            original = manifest.read_bytes()
            for view in doc.call("saved_view",action="list")["views"]:
                if args.images and (not args.view or view["name"] in args.view):
                    doc.call("saved_view",action="recall",viewID=view["id"])
                    doc.call("export_image",subject="studio",resolution="hd",path=str(folder/"studio.png"),overwrite=True)
                    shutil.copyfile(folder/"studio.png", args.images / (view["name"]+".png"))
            if args.verify:
                verify(doc,ids)
                doc.save()
            if args.output:
                args.output.mkdir()
                (args.output / "manifest.json").write_bytes(original)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--images", type=Path)
    parser.add_argument("--view", nargs="+")
    parser.add_argument("--verify", action="store_true")
    run(parser.parse_args())
