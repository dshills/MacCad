#!/usr/bin/env python3
"""Rebuild Brezza from the supplied STL, check the scan residuals and change the depth."""
import argparse
import math
from pathlib import Path
import shutil
import sys
from tempfile import TemporaryDirectory

from maccad_mcp import Client

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "docs/assets/brezza.stl"
MODEL = ROOT / "Examples/281 Brezza Fairing.maccad"


def verify(client, directory, model, image):
    client.initialize("Brezza scan recovery")
    doc = client.call("new_document")
    revision = doc["revision"]

    def run(tool, **args):
        nonlocal revision
        result = client.call(tool, document=doc["id"], revision=revision, **args)
        revision = result["revision"]
        return result

    def recover(action, **args):
        return run("reverse_engineer", action=action, path=str(SOURCE), mmPerUnit=1, **args)

    def studio():
        client.call("studio", document=doc["id"], action="show", preset="showcase",
                    cameraAngles=dict(azimuth=-62, elevation=28), frameFill=0.86)

    fits = recover("recognize")["fits"]
    assert any(f["kind"] == "plane" for f in fits)
    local = recover("recognize", translationMM=[100,0,0], regionMinMM=[40,-30,-100], regionMaxMM=[160,30,100])
    assert local["fittedFacets"] == 288 and local["fittedVertices"] == 169
    assert local["revision"] == doc["revision"]
    print("Selected region", local["fittedFacets"], "facets,", local["fittedVertices"], "vertices")
    preview = recover("patch", axis="z", depthMM=3)
    assert preview["preview"] and revision == doc["revision"]
    assert len(preview["gridMM"]) == 625 and preview["deviation"]["maxAbsMM"] < 0.25
    assert preview["deviation"]["samples"] == 625
    built = recover("patch", axis="z", depthMM=3, preview=False)
    assert math.isclose(preview["volumeMM3"], built["volumeMM3"])
    feature = built["featureID"]
    body = run("surface", featureID=feature)["bodyID"]
    run("set_body", body=body, name="Brezza · upper fairing", appearance="cobaltMetallic")
    for k, y in enumerate([-54, -47, 47, 54]):
        section = dict(axis="y", offsetMM=y, smooth=True, stations=10)
        probe = recover("section", **section)
        assert probe["contours"] == 1 and probe["lengthMM"] > 240
        assert len(probe["sketch"]["stations"]) == 10 and not probe["sketch"]["closed"]
        path = recover("section", preview=False, **section)
        outer = abs(y) > 50
        trim = run("spatial_loft", sources=[path["featureID"]], profile="circle", width=3.2 if outer else 1.3)
        run("set_body", body=trim["bodyID"], name=f"Rail {k+1}", appearance="polishedChrome" if outer else "polishedGold")
    studio()
    run("saved_view", action="save", name="Brezza")
    rebuilt = directory / MODEL.name
    client.call("save_document", document=doc["id"], path=str(rebuilt))
    client.call("close_document", document=doc["id"])
    if model:
        shutil.copytree(rebuilt, model)
    else:
        rebuilt = shutil.copytree(MODEL, directory / "Editable.maccad")
    doc = client.call("open_document", path=str(rebuilt), compact=True)
    assert doc["activeBodyCount"] == 5 and not doc["rebuildIssues"]
    revision = doc["revision"]
    manifest = client.call("get_model", document=doc["id"])["manifest"]
    feature = manifest["features"][0]["id"]
    if image:
        studio()
        client.call("export_image", document=doc["id"], subject="studio", resolution="hd", path=str(image))
    before = run("surface", featureID=feature)
    assert before["design"]["depth"] == 3
    deviation = recover("compare", featureID=feature, axis="z")["deviation"]
    assert math.isclose(deviation["rmsMM"], built["deviation"]["rmsMM"], abs_tol=1e-7)
    deep = run("surface", featureID=feature, design=dict(before["design"], depth=5))
    assert math.isclose(deep["volumeMM3"], before["volumeMM3"]*5/3, rel_tol=1e-6)
    unchanged = recover("compare", featureID=feature, axis="z")["deviation"]
    assert math.isclose(unchanged["rmsMM"], deviation["rmsMM"], abs_tol=1e-7)
    run("surface", featureID=feature, pole=dict(patch=1, column=2, row=3, deltaMM=[0,0,6]))
    shifted = recover("compare", featureID=feature)["deviation"]
    assert shifted["rmsMM"] > deviation["rmsMM"]
    print("Brezza, 625 cells, RMS, peak, after edit", deviation["rmsMM"], deviation["maxAbsMM"], shifted["rmsMM"])
    print("Five solids. Depth 3 → 5 mm, volume", before["volumeMM3"], deep["volumeMM3"])
    client.call("save_document", document=doc["id"])
    client.call("close_document", document=doc["id"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    parser.add_argument("--build", type=Path, help="Save a new .maccad package at an unused location")
    parser.add_argument("--image", type=Path, help="Export the unedited Studio view to PNG")
    args = parser.parse_args()
    with TemporaryDirectory() as folder, Client(str(args.executable.resolve()), sys.stderr) as host:
        verify(host, Path(folder), args.build, args.image.resolve() if args.image else None)
