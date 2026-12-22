#!/usr/bin/env python3
"""MOD-76, MOD-77. Build, inspect and export a real axle cartridge via local stdio."""
import argparse
import csv
import io
import json
import shutil
import zipfile
from pathlib import Path
from maccad_mcp import DEFAULT_APP, DocSession, EXAMPLES, expect_error, near, temp_client

MODEL = "325 Riccio Axle Cartridge.maccad"
TOOL = "construction_planner"
WHEEL = dict(teeth=36, module=2, faceWidth=12, boreDiameter=22.04,
             hubDiameter=30, hubStart=3, hubEnd=3, spokeCount=7, spokeWidth=4,
             windowInnerDiameter=34, windowOuterDiameter=58, windowCornerRadius=1.8)


def gallery(client, folder, source):
    with DocSession.open_copy(client, source, folder, name="Riccio copy.maccad") as s:
        assert s.opened["activeBodyCount"] == 9 and not s.opened["rebuildIssues"]
        features = s.manifest()["features"]
        plan, _ = s.run("spur_gear", replace=features[0]["id"], **dict(WHEEL,spokeCount=9))
        assert plan["results"][0]["spokeCount"] == 9
        assert not s.reopen(compact=True)["rebuildIssues"]
        assert s.edit("check_assembly")["passed"]
        print("Nine spokes with the same axle survived reopening")


def review(s, folder, body):
    revision = s.revision
    seats = s.edit(TOOL, action="seats", bodyID=body)["seats"]
    seat = next(item for item in seats if abs(item["boreMM"] - 22.04) < 1e-5)
    near(seat["widthMM"], 18)
    q = dict(bodyID=body, face=seat["face"], screw="m4")
    options = s.edit(TOOL, action="compare", **q)["candidates"]
    assert len(options) >= 3 and {len(p["items"]) for p in options} == {6, 8}
    assert all(not p["checked"] for p in options)
    expect_error(lambda: s.edit(TOOL, action="build", maxLengthMM=20, **q))
    bad = s.edit(TOOL, action="preview", boreMM=25, centerMM=[0,0,6])
    assert not bad["passed"] and bad["plan"]["conflicts"], bad
    expect_error(lambda: s.edit(TOOL, action="build", boreMM=25, centerMM=[0,0,6]))
    assert s.revision == revision
    for support in ("bearing", "sleeve"):
        report = s.edit(TOOL, action="preview", support=support, reverse=support=="sleeve", **q)
        assert report["passed"], report
        print(report["plan"]["supportName"], "checked", len(report["plan"]["items"]), "parts")
    archive = folder / "Riccio.zip"
    result = s.edit(TOOL, action="export", path=str(archive), **q)
    assert result["passed"] and s.revision == revision
    with zipfile.ZipFile(archive) as z:
        assert z.testzip() is None
        assert len(z.namelist()) == 12
        assert z.read("Hardware.step").startswith(b"ISO-10303-21")
        assert z.read("Assembly.html").count(b"<article>") == 8
        assert len(json.loads(z.read("Plan.json"))["items"]) == 8
        rows = list(csv.reader(io.StringIO(z.read("Shopping.csv").decode())))
        assert len(rows) == 9 and all(len(row) == 8 for row in rows), rows
        for i in [2, 4, 5, 6]:
            assert len(z.read(f"{i}.stl")) > 84 and b"<svg" in z.read(f"{i}.svg")
    print("Verified eight illustrated steps, STEP, shopping list and four drawing/STL pairs")
    built = s.edit(TOOL, action="build", **q)
    assert built["built"] and len(s.manifest()["bodies"]) == 9
    assert s.edit("check_assembly")["passed"]
    expect_error(lambda:s.call(TOOL, action="preview", revision=revision, **q))
    s.undo()
    assert len(s.manifest()["bodies"]) == 1
    s.redo()
    assert len(s.manifest()["bodies"]) == 9
    return archive, built["plan"]["items"]


def run(client, folder, out):
    # A cap does not touch the hardware in its final pose, but obstructs
    # insertion of the far bearing, retainer and nut.
    with DocSession.new(client) as s:
        cap = dict(id="stop", shape="circle", x=0, y=0, radius=20)
        sketch, _ = s.run("create_sketch_geometry", name="Stop", plane="XY", offset=30,
                          entities=[], profiles=[cap])
        s.edit("extrude", sketch=sketch["results"][0]["featureID"], distance=2, name="Cap")
        blocked = s.edit(TOOL,action="preview")
        assert not blocked["passed"] and blocked["plan"]["checked"], blocked
        assert any("blocked by" in c for c in blocked["plan"]["conflicts"])
        s.save(folder/"Obstruction.maccad")
        print("Insertion obstruction detected despite a clear final pose")
    with DocSession.new(client) as s:
        _, gear = s.run("spur_gear", **WHEEL)
        body = gear["bodies"][0]["id"]
        s.edit("set_body", body=body, name="Riccio wheel",
               customFinish=dict(hex="#187580", metallic=.68, roughness=.28))
        archive, items = review(s, folder, body)
        groups = [dict(name=row["name"], bodyIDs=[row["bodyID"]], direction=[0,0,-1 if z<0 else 1],
                       distanceMM=abs(z)) for row,z in zip(items,[-10,18,25,-26,-36,32,-65,40],strict=True)]
        preview = s.edit("exploded_view",action="preview",groups=groups)
        s.edit("exploded_view",action="apply",previewID=preview["previewID"])
        if s.call("exploded_view",action="status")["shown"]:
            s.call("exploded_view",action="model")
        s.call("studio", action="show", preset="interactive", frameFill=0.85,
               cameraAngles=dict(azimuth=31,elevation=38), settings=dict(exposure=.14,lightRotation=-18,rimIntensity=185))
        s.edit("saved_view", action="save", name="Riccio")
        s.call("studio", action="show", preset="interactive", frameFill=.76,
               cameraAngles=dict(azimuth=-48,elevation=17),
               settings=dict(exposure=.15,lightRotation=24,rimIntensity=185,explodedPercent=100))
        s.edit("saved_view",action="save",name="Axle stack")
        assert not s.reopen(folder/MODEL, compact=True)["rebuildIssues"]
        assert s.edit("check_assembly")["passed"]
        if out:
            out.mkdir(exist_ok=True,parents=True)
            shutil.copytree(s.path,out/MODEL)
            shutil.copy2(archive,out/archive.name)
            for view in s.manifest()["savedCameraViews"]:
                s.call("saved_view",action="recall",viewID=view["id"])
                file = "325-riccio.png" if view["name"]=="Riccio" else "riccio-stack.png"
                s.call("export_image",subject="studio",resolution="hd",path=str((out/file).resolve()))
        print("Hardware survived undo, redo and reopen")
    gallery(client,folder,EXAMPLES / MODEL if (EXAMPLES / MODEL).exists() else folder / MODEL)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app",nargs="?",default=DEFAULT_APP)
    parser.add_argument("--out",type=Path)
    args = parser.parse_args()
    with temp_client(args.app,name="Riccio",isolate_home=True,timeout=240) as (client,folder):
        run(client,folder,args.out)
