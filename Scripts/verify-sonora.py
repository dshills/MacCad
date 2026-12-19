#!/usr/bin/env python3
"""Build or verify the Sonora baffle in temporary storage through MacCad MCP."""
import argparse
import csv
import math
from pathlib import Path
import shutil
from maccad_mcp import DocSession, EXAMPLES, formula, near, param, temp_client

MODEL = "284 Sonora Monitor Baffle.maccad"


def build(s):
    def ring(pitch, count, diameter):
        return dict(run=1, along=52 + pitch, across=50, diameter=diameter,
                    ring=dict(count=count, centerAlong=52, centerAcross=50))

    def holes(xs, y, size):
        return [dict(along=x, rise=y, diameter=size) for x in xs]

    s.edit("set_parameters", parameters=[param("fold", 55, "angle"), param("panel_height", 24)])
    flanges = [
        dict(edge="front", degrees="-fold", height="panel_height", relief=7, endRelief=29, insideRadius=3, kFactor=0.40,
             holes=holes([19, 33, 47, 61, 75, 89], 12, 8) + holes([117, 138], 12, 12)),
        dict(edge="right", height="panel_height", relief=5, holes=holes([18, 82], 12, 5)),
        dict(edge="back", degrees=65, height=20, relief=12, insideRadius=4, holes=holes([24, 90, 156], 10, 6)),
        dict(edge="left", degrees=-90, height="panel_height", relief=5, holes=holes([18, 82], 12, 5)),
    ]
    punches = [dict(run=1, along=52, across=50, diameter=32), ring(24, 12, 8), ring(36, 20, 7),
               dict(run=1, along=124, across=58, diameter=29), dict(run=1, along=154, across=58, diameter=14),
               dict(run=1, along=111, across=22, diameter=5, grid=dict(columns=6, rows=1, alongPitch=9)),
               dict(run=1, along=12, across=10, diameter=4, grid=dict(columns=2, rows=2, alongPitch=156, acrossPitch=80))]
    s.edit("sheet_metal", name="Sonora • Folded baffle", width=100, thickness=1.6, insideRadius=2, kFactor=0.42,
           runs=[180], bendDegrees=[], flanges=flanges, punches=punches)
    body, = s.model()["document"]["bodies"]
    s.edit("set_body", body=body["id"], appearance="garnetMetallic", name="Sonora baffle", densityKgM3=2700)
    s.call("studio", action="show", preset="interactive", cameraAngles=dict(azimuth=-61, elevation=34), frameFill=0.87,
           settings=dict(exposure=0.05, lightRotation=13, rimIntensity=210))
    s.edit("saved_view", action="save", name="Front panel")


def exercise(s, root, output):
    feature, = s.manifest()["features"]
    feature_id = feature["id"]

    def sheet():
        return s.call("get_sheet_metal", featureID=feature_id)

    data = sheet()
    front = data["flangeLayout"][0]
    near(front["allowance"], math.radians(55) * 3.64)
    near(front["start"][0] + 144, front["end"][0])
    assert front["direction"] == "down" and data["flanges"][0]["endRelief"] == 29
    for row, expected in zip(data["flangeLayout"], [-55, 90, 65, -90], strict=True):
        near(row["degrees"], expected)
    print("Blank (mm)", data["flatLength"], data["blankWidth"], flush=True)
    s.call("saved_view", action="recall", viewID=s.manifest()["savedCameraViews"][0]["id"])
    if output:
        s.call("export_image", subject="studio", resolution="hd", path=str(output / "284-sonora.png"), overwrite=True)
    for key, ext in [("flat_dxf", "dxf"), ("flat_svg", "svg"), ("punch_csv", "csv"), ("bend_csv", "csv")]:
        file = root / f"284-{key}.{ext}"
        s.call("export_" + key, featureID=feature_id, revision=s.revision, path=str(file),
               **({"includeBends": True} if ext != "csv" else {}))
        if ext == "csv":
            with file.open() as stream:
                rows = list(csv.reader(stream))
            assert len(rows) == (61 if key == "punch_csv" else 5), (key, len(rows))
        else:
            assert all(layer in file.read_text() for layer in ("BEND_UP", "BEND_DOWN"))
        if output:
            shutil.copyfile(file, output / file.name)
    # Opening a leg releases its allowance in the base plane. Other legs and full
    # cutting output stay fixed. Saving and reopening must preserve the selection.
    s.run("edit_sheet_metal", featureID=feature_id, unfoldedEdges=["front"])
    assert not s.reopen(compact=True)["rebuildIssues"]
    assert sheet()["unfoldedEdges"] == ["front"]
    body, = s.model()["document"]["bodies"]
    near(body["minimumMM"][1], -24 - math.radians(55) * 3.64)
    near(body["maximumMM"][2], 27.6)
    staged = root / "staged.dxf"
    s.call("export_flat_dxf", featureID=feature_id, revision=s.revision, path=str(staged), includeBends=True)
    assert staged.read_bytes() == (root / "284-flat_dxf.dxf").read_bytes()
    if output:
        s.call("studio", action="show", preset="interactive", frameFill=0.87,
               cameraAngles=dict(azimuth=-57, elevation=45), settings=dict(exposure=0.05, lightRotation=13, rimIntensity=210))
        s.call("export_image", subject="studio", resolution="hd", path=str(output / "284-staged.png"), overwrite=True)
    s.run("edit_parameter", action="set", name="fold", formula=formula("80 deg"))
    s.run("edit_sheet_metal", featureID=feature_id, flat=True)
    assert not s.reopen(compact=True)["rebuildIssues"]
    changed = sheet()
    near(changed["blankWidth"] - data["blankWidth"], math.radians(25) * 3.64)
    assert changed["unfoldedEdges"] == ["front"]
    near(changed["flangeLayout"][0]["flatCenters"][0][1], 12)
    near(changed["flatLength"], data["flatLength"])
    print("New blank (mm)", changed["flatLength"], changed["blankWidth"], flush=True)
    s.run("edit_sheet_metal", featureID=feature_id, flat=False, unfoldedEdges=[])
    assert not s.reopen(compact=True)["rebuildIssues"]
    near(sheet()["flanges"][0]["degrees"], -80)
    s.run("edit_sheet_metal", featureID=feature_id, flangeEdits=[dict(edge="front", endRelief="panel_height / 2")])
    s.run("edit_parameter", action="set", name="panel_height", formula=formula("26 mm"))
    assert not s.reopen(compact=True)["rebuildIssues"]
    walls = sheet()["flanges"]
    assert [f["height"] for f in walls] == [26, 26, 20, 26]
    near(walls[0]["endRelief"], 13)
    near(walls[0]["degrees"], -80)
    print("Sonora folded edit, developed pattern and exports passed")


def window_exercise(s, root, output):
    feature = s.manifest()["features"][0]["id"]
    opening = dict(along=57, width=18, baseDepth=9, rise=9)
    s.run("edit_sheet_metal", featureID=feature, flangeEdits=[dict(edge="back", windows=[opening])])
    assert not s.reopen(compact=True)["rebuildIssues"]
    result = s.call("get_sheet_metal", featureID=feature)
    assert result["punchCount"] == 61
    back = next(r for r in result["flangeLayout"] if r["id"] == "back")
    window, = back["flatWindows"]
    near(window["size"][0], 18)
    near(window["size"][1], 18 + back["allowance"])
    if output:
        s.call("studio", action="show", preset="interactive", frameFill=0.87,
               cameraAngles=dict(azimuth=-110, elevation=42), settings=dict(exposure=0.12, lightRotation=13, rimIntensity=210))
        s.call("export_image", subject="studio", resolution="hd", path=str(output / "284-window.png"), overwrite=True)
    for stage in (False, True):
        if stage:
            s.run("edit_sheet_metal", featureID=feature, unfoldedEdges=["back"])
        path = root / f"window-{stage}.dxf"
        s.call("export_flat_dxf", featureID=feature, revision=s.revision, path=str(path), includeBends=True)
    assert (root / "window-False.dxf").read_bytes() == (root / "window-True.dxf").read_bytes()
    s.run("edit_sheet_metal", featureID=feature, unfoldedEdges=[], flangeEdits=[dict(edge="back", windows=[])])
    assert s.call("get_sheet_metal", featureID=feature)["punchCount"] == 60
    s.save()
    print("Sonora cross-bend window and refold passed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable")
    parser.add_argument("--build", type=Path, help="Create a fresh example in this directory")
    parser.add_argument("--output", type=Path, help="Directory for the native render and manufacturing exports")
    args = parser.parse_args()
    if args.output:
        args.output.mkdir(exist_ok=True, parents=True)
    with temp_client(args.executable, name="Sonora", isolate_home=True) as (client, root):
        if args.build:
            args.build.mkdir(parents=True, exist_ok=True)
            with DocSession.new(client) as original:
                build(original)
                original.save(args.build / MODEL)
        with DocSession.open_copy(client, (args.build or EXAMPLES) / MODEL, root) as copy:
            assert not copy.opened["rebuildIssues"]
            exercise(copy, root, args.output)
        with DocSession.open_copy(client, (args.build or EXAMPLES) / MODEL, root, "Window.maccad") as copy:
            window_exercise(copy, root, args.output)
