#!/usr/bin/env python3
"""Build or check Seabird's linked G2 sheets and exercise closed-shell sewing."""
import argparse
import json
import math
from pathlib import Path
import shutil

from maccad_mcp import DocSession, EXAMPLES, temp_client
from nautilus import Nautilus, uid, gold, chrome, dark

SOURCE = EXAMPLES / "279 Seabird Canopy.maccad"


def construct():
    model = Nautilus()
    corners = [(-135, 43, 36, 19), (-100, 65, 59, 28), (-50, 70, 79, 38), (0, 70, 79, 38),
               (50, 70, 79, 38), (100, 65, 59, 28), (135, 43, 36, 19)]

    def section(row):
        x, w, h, z = row
        return [[x, -w, z], [x, -w * .6, h], [x, w * .6, h], [x, w, z]]

    def skin(name, rows, color, source=None):
        params = dict(depth=0, cage=dict(degreeU=3, degreeV=3, columns=4, poles=sum([section(r) for r in rows], [])))
        if source:
            params["match"] = dict(featureID=source, edge="uStart", sourceEdge="uEnd", continuity="G2")
        return model.feature(name, "spatial", dict(surface={"_0": params}), color, source)

    leader = skin("West sail", corners[:4], dict(hex="#0B8392", metallic=.44, roughness=.25))
    skin("East sail", corners[3:], dict(hex="#144F7C", metallic=.55, roughness=.24), leader)

    # Edge tubes follow the boundary of the as-drawn sail. Leave the shared
    # rim exposed to inspect the tangent plane and curvature across the seam.
    def tube(name, points, width):
        def pt(t):
            q = 1 - t
            return [sum(a * b for a, b in zip(axis, (q**3, 3 * t * q * q, 3 * t * t * q, t**3))) for axis in zip(*points)]
        model.loft(name, [pt(j / 12) for j in range(13)], width, gold)

    for end in [0, -1]:
        tube("End bow", section(corners[end]), 3.8)
        for rows in (corners[:4], corners[3:]):
            tube("Cantrail", [section(row)[end] for row in rows], 3.2)
        for sign in [-1, 1]:
            x, y, z = section(corners[end])[0]
            base = [x, abs(y) * sign, 0]
            for row in [("Foot", 0, 2, 8, chrome), ("Turned plinth", 2, 4, 5.5, gold),
                        ("Post", 4, z, 2.4, chrome), ("Ferrule", z - 3, z + 1, 3.5, gold),
                        ("Cap", z + 1, z + 2, 2.6, dark)]:
                model.ring(*row, base=base)
            model.bolts("Stud", 2, 6.7, 6, .65, base=base, washers=False, color=gold)
    view = model.views()[0]
    view.update(name="Seabird", id=uid("Seabird view"))
    view["pose"].update(center=[0, 0, 29], radius=190, scale=.52, yaw=math.radians(-63), pitch=math.radians(30))
    model.explode = {}
    package = model.package()
    package.pop("compoundMotion")
    package.pop("explodedView")
    package.update(documentId=uid("Seabird"), savedCameraViews=[view])
    return package


def verify(host, folder, image, liner_image=None):
    with DocSession.open_copy(host, SOURCE, folder) as s:
        assert not s.opened["rebuildIssues"], str(s.opened["rebuildIssues"])[:300]
        spec = json.loads((s.path / "manifest.json").read_bytes())
        a, b = [f["id"] for f in spec["features"][:2]]
        if image:
            s.call("saved_view", action="recall", viewID=spec["savedCameraViews"][0]["id"])
            target = folder / "Seabird.png"
            s.call("export_image", subject="studio", resolution="hd", path=str(target))
            shutil.copy2(target, image)
        before = s.edit("surface", featureID=b)
        assert before["sheet"] and before["volumeMM3"] == 0
        pole = dict(patch=1, column=4, row=2, deltaMM=[0, 0, 3])
        s.edit("surface", featureID=a, pole=pole, preview=True)
        s.edit("surface", featureID=a, pole=pole)
        assert not s.reopen(compact=True)["rebuildIssues"]
        after = s.edit("surface", featureID=b)
        assert after["design"]["cage"]["poles"][1][2] == 82
        assert after["seamReport"]["gapMM"] < 1e-6 and after["seamReport"]["curvatureJumpPerMM"] < 1e-6
        print("G2 rim followed upstream pole after reopen", after["seamReport"])

        # A liner spanning the outer bows is driven independently by both sails.
        links = [dict(featureID=a, edge="uStart", sourceEdge="uStart", continuity="G0"),
                 dict(featureID=b, edge="uEnd", sourceEdge="uEnd", continuity="G0")]
        grid = [[[x, y, 19] for y in (-43, 43)] for x in (-135, 135)]
        for preview in (True, False):
            liner = s.edit("surface", network=grid, matches=links, preview=preview)
            assert liner["matches"] == links and all(r["gapMM"] < 1e-7 for r in liner["seamReports"])
        for feature, col in ((a, 1), (b, 4)):
            s.edit("surface", featureID=feature, pole=dict(patch=1, column=col, row=2, deltaMM=[0, 0, 2]))
        assert not s.reopen(compact=True)["rebuildIssues"]
        result = s.edit("surface", featureID=liner["featureID"])
        assert len(result["seamReports"]) == 2 and all(r["gapMM"] < 1e-7 for r in result["seamReports"])
        assert all(result["design"]["cage"]["poles"][i][2] == 38 for i in (1, 13))
        if liner_image:
            s.call("studio", action="show", preset="showcase", cameraAngles=dict(azimuth=-60, elevation=-9),
                   settings=dict(showsGroundShadow=False), frameFill=.88)
            target = folder / "Liner.png"
            s.call("export_image", subject="studio", resolution="hd", path=str(target))
            shutil.copy2(target, liner_image)
        print("Both linked bows followed 36 → 38 mm and persisted across reopen.")
    with DocSession.new(host) as s:
        sheets = []
        for axis in range(3):
            for k in [0, 10]:
                def point(u, v):
                    p = [k, u, v]
                    return p[-axis:] + p[:-axis]
                p, q, r, t = point(0, 0), point(0, 10), point(10, 0), point(10, 10)
                sheets.append(s.edit("surface", boundary=[[p, q], [r, t], [p, r], [q, t]])["featureID"])
        for preview in [True, False]:
            closed = s.edit("surface", sew=sheets, preview=preview)
            assert math.isclose(closed["volumeMM3"], 1000) and not closed["sheet"]
        print("Six boundary sheets sewed to", closed["volumeMM3"], "mm³")
        plane = s.edit("surface", network=[[[0, 0, 0], [0, 10, 0]], [[10, 0, 0], [10, 10, 0]]])["featureID"]
        face = s.edit("surface", network=[[[5, 0, -5], [5, 0, 5]], [[5, 10, -5], [5, 10, 5]]])
        assert s.edit("surface", featureID=plane, intersect=face["featureID"])["intersectionCurvesMM"]
        for preview in [True, False]:
            both = s.edit("surface", featureID=plane, trimBy=face["featureID"], keepUV=[.25, .3], otherKeepUV=[.5, .3], preview=preview)
            assert both["alsoTrimmed"] == face["featureID"]
        for fid in [plane, face["featureID"]]:
            assert "region" in s.edit("surface", featureID=fid)["design"]
            s.edit("surface", featureID=fid, clearRegion=True)
        linked = s.edit("surface", featureID=face["featureID"], trimBy=plane, keepUV=[.5, .3], linkTrim=True)
        assert linked["design"]["trimSource"] == plane
        assert not s.reopen(folder / "Sheets.maccad", compact=True)["rebuildIssues"]
        assert math.isclose(s.edit("surface", featureID=closed["featureID"])["volumeMM3"], 1000)
        print("Interpolated surfaces, intersection, mutual trim, untrim and linked cutter verified")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable")
    parser.add_argument("--create", action="store_true")
    parser.add_argument("--image", type=Path)
    parser.add_argument("--liner-image", type=Path)
    args = parser.parse_args()
    if args.create:
        SOURCE.mkdir()
        (SOURCE / "manifest.json").write_text(json.dumps(construct(), separators=(",", ":"), sort_keys=True) + "\n")
    with temp_client(args.executable, name="Seabird surface verification", timeout=60) as (client, temp):
        verify(client, temp, args.image, args.liner_image)
