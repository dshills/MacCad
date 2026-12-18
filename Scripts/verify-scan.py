#!/usr/bin/env python3
"""Rebuild Brezza from the supplied STL, check the scan residuals and change the depth."""
import argparse
import math
from pathlib import Path
import shutil

from maccad_mcp import DocSession, EXAMPLES, REPO, temp_client

SOURCE = REPO / "docs/assets/brezza.stl"
MODEL = EXAMPLES / "281 Brezza Fairing.maccad"


def verify(client, directory, model, image):
    def studio(s):
        s.call("studio", action="show", preset="showcase", cameraAngles=dict(azimuth=-62, elevation=28), frameFill=0.86)

    with DocSession.new(client) as s:
        def recover(action, **args):
            return s.edit("reverse_engineer", action=action, path=str(SOURCE), mmPerUnit=1, **args)

        assert any(f["kind"] == "plane" for f in recover("recognize")["fits"])
        local = recover("recognize", translationMM=[100, 0, 0], regionMinMM=[40, -30, -100], regionMaxMM=[160, 30, 100])
        assert local["fittedFacets"] == 288 and local["fittedVertices"] == 169 and local["revision"] == s.opened["revision"]
        print("Selected region", local["fittedFacets"], "facets,", local["fittedVertices"], "vertices")
        preview = recover("patch", axis="z", depthMM=3)
        assert preview["preview"] and s.revision == s.opened["revision"]
        assert len(preview["gridMM"]) == 625 and preview["deviation"]["maxAbsMM"] < 0.25 and preview["deviation"]["samples"] == 625
        built = recover("patch", axis="z", depthMM=3, preview=False)
        assert math.isclose(preview["volumeMM3"], built["volumeMM3"])
        body = s.edit("surface", featureID=built["featureID"])["bodyID"]
        s.edit("set_body", body=body, name="Brezza · upper fairing", appearance="cobaltMetallic")
        for k, y in enumerate([-54, -47, 47, 54]):
            section = dict(axis="y", offsetMM=y, smooth=True, stations=10)
            probe = recover("section", **section)
            assert probe["contours"] == 1 and probe["lengthMM"] > 240 and len(probe["sketch"]["stations"]) == 10 and not probe["sketch"]["closed"]
            path = recover("section", preview=False, **section)
            outer = abs(y) > 50
            trim = s.edit("spatial_loft", sources=[path["featureID"]], profile="circle", width=3.2 if outer else 1.3)
            s.edit("set_body", body=trim["bodyID"], name=f"Rail {k+1}", appearance="polishedChrome" if outer else "polishedGold")
        studio(s)
        s.edit("saved_view", action="save", name="Brezza")
        rebuilt = directory / MODEL.name
        s.save(rebuilt)
    if model:
        shutil.copytree(rebuilt, model)
    else:
        rebuilt = shutil.copytree(MODEL, directory / "Editable.maccad")
    with DocSession.open(client, rebuilt, compact=True) as s:
        assert s.opened["activeBodyCount"] == 5 and not s.opened["rebuildIssues"]
        feature = s.manifest()["features"][0]["id"]
        if image:
            studio(s)
            s.call("export_image", subject="studio", resolution="hd", path=str(image))
        before = s.edit("surface", featureID=feature)
        assert before["design"]["depth"] == 3
        deviation = s.edit("reverse_engineer", action="compare", path=str(SOURCE), mmPerUnit=1, featureID=feature, axis="z")["deviation"]
        assert math.isclose(deviation["rmsMM"], built["deviation"]["rmsMM"], abs_tol=1e-7)
        deep = s.edit("surface", featureID=feature, design=dict(before["design"], depth=5))
        assert math.isclose(deep["volumeMM3"], before["volumeMM3"] * 5 / 3, rel_tol=1e-6)
        unchanged = s.edit("reverse_engineer", action="compare", path=str(SOURCE), mmPerUnit=1, featureID=feature, axis="z")["deviation"]
        assert math.isclose(unchanged["rmsMM"], deviation["rmsMM"], abs_tol=1e-7)
        s.edit("surface", featureID=feature, pole=dict(patch=1, column=2, row=3, deltaMM=[0, 0, 6]))
        shifted = s.edit("reverse_engineer", action="compare", path=str(SOURCE), mmPerUnit=1, featureID=feature)["deviation"]
        assert shifted["rmsMM"] > deviation["rmsMM"]
        print("Brezza, 625 cells, RMS, peak, after edit", deviation["rmsMM"], deviation["maxAbsMM"], shifted["rmsMM"])
        print("Five solids. Depth 3 → 5 mm, volume", before["volumeMM3"], deep["volumeMM3"])
        s.save()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    parser.add_argument("--build", type=Path, help="Save a new .maccad package at an unused location")
    parser.add_argument("--image", type=Path, help="Export the unedited Studio view to PNG")
    args = parser.parse_args()
    with temp_client(args.executable, name="Brezza scan recovery", timeout=60) as (host, folder):
        verify(host, folder, args.build, args.image.resolve() if args.image else None)
