#!/usr/bin/env python3
"""Check edited wall transitions on disposable MacCad examples over MCP."""
import argparse
from math import atan, cos, degrees
from pathlib import Path

from maccad_mcp import DocSession, EXAMPLES, expect_error, formula, near, temp_client


def lucca(s, image):
    manifest = s.manifest()
    case = manifest["bodies"][0]["id"]

    def volume():
        return next(b["volumeMM3"] for b in s.model()["document"]["bodies"] if b["id"] == case)

    def support(point):
        faces = s.call("get_topology", body=case, kind="face", space="authored", expectedCount=1,
                       filter=dict(surface="plane", nearPointMM=point, withinMM=.05))
        return faces["items"][0]["selector"]

    stock = volume()
    corner = dict(operation="curvatureBlend", support=support([3, -4, 6]), tangentFace=support([-56, -4, 24]),
                  setback=3, secondSetback=4, endScale=.5)
    revision = s.revision
    trial = s.edit("edit_face", preview=True, **corner)
    assert revision == s.revision
    # Integrate the G2 wedge area along the taper from full size to half size.
    area = 151 / 720 * (1 + .5 + .5**2) / 3
    near(trial["volumeChangeMM3"], 70 * 3 * 4 * area, .001)
    blend = s.edit("edit_face", **corner)
    assert not s.reopen(compact=True)["rebuildIssues"]
    near(volume(), stock + 70 * 3 * 4 * area, .001)
    changed = s.edit("edit_face", featureID=blend["featureID"], setback=4)
    assert changed["secondSetbackMM"] == 4 and changed["endScale"] == .5
    s.run("edit_parameter", action="set", name="port_wall", formula=formula("16 mm"))
    assert not s.reopen(compact=True)["rebuildIssues"]
    near(volume(), stock + 118 * 4 * 36 + 66 * 4 * 4 * area, .001)
    assert s.edit("check_assembly")["passed"]
    print("Lucca tapered setbacks, preview, edit, wall change, reopen and assembly check passed.")
    if image:
        s.call("saved_view", action="recall", viewID=manifest["savedCameraViews"][2]["id"])
        s.call("export_image", subject="studio", resolution="hd", path=str(image.absolute()), overwrite=True)


def sealed(s):
    def volume():
        return s.model()["document"]["bodies"][0]["volumeMM3"]

    body = s.manifest()["bodies"][0]["id"]
    s.edit("shell", body=body, method="sealedInward", thickness=2,
           walls=[dict(face=dict(body=body, cap="start"), thickness="plate_thickness / 8")])
    feature = s.manifest()["features"][-1]["id"]
    near(volume(), 19200 - 56 * 36 * 5, .001)
    s.run("edit_shell", featureID=feature, method="sealedOutward")
    assert not s.reopen(compact=True)["rebuildIssues"]
    near(volume(), 64 * 44 * 11 - 19200, .001)
    s.run("edit_parameter", action="set", name="plate_thickness", formula=formula("12 mm"))
    near(volume(), 64 * 44 * 15.5 - 2400 * 12, .001)
    s.run("edit_shell", featureID=feature, walls=[])
    assert not s.reopen(compact=True)["rebuildIssues"]
    near(volume(), 64 * 44 * 16 - 2400 * 12, .001)
    print("Sealed cavity, independent wall formula, direction, reopen, resize and reset passed.")


def crossing_guide(s):
    body = s.manifest()["bodies"][0]["id"]
    plan, _ = s.run("create_sketch_geometry", name="Guide", plane="XY", entities=[],
                    profiles=[dict(id="outline", shape="rectangle", anchor="center", x=75, y=20,
                                   width=10, height=40)])
    guide = s.edit("extrude", sketch=plan["results"][0]["featureID"], distance=8)["bodies"][-1]["id"]
    angle = atan(.1)
    s.edit("edit_face", operation="tilt", support=dict(body=guide, cap="end"),
           angleDegrees=degrees(angle), headingDegrees=90)
    plane = s.call("get_topology", body=guide, kind="face", space="authored", expectedCount=1,
                   filter=dict(surface="plane", nearPointMM=[75, 20, 8], withinMM=.05))["items"][0]["selector"]
    result = s.edit("edit_face", operation="replace", support=dict(body=body, cap="end"),
                    replacement=plane, distance=cos(angle))
    near(result["volumeChangeMM3"], 2400, .001)
    assert not s.reopen(compact=True)["rebuildIssues"]
    level = s.edit("edit_face", featureID=result["featureID"], distance=0)
    near(level["volumeChangeMM3"], 0, .001)
    new = next(b for b in s.model()["document"]["bodies"] if b["id"] == body)
    near(new["maximumMM"][2], 10, .001)
    s.save()
    print("Crossing guide, replacement offset, reopen and equal-volume edit passed.")


def opposite_pockets(s):
    body = s.manifest()["bodies"][0]["id"]

    def sketch(center):
        plan, _ = s.run("create_sketch_geometry", name="Pocket", plane="XY", entities=[],
                        profiles=[dict(id="outline", shape="rectangle", anchor="center",
                                       x=center, y=center, width=8, height=8)])
        return dict(sketch=plan["results"][0]["featureID"], mode="cut", target=body)

    s.edit("extrude", **sketch(6), distance=4)
    upper = sketch(14)
    revision = s.revision
    expect_error(lambda: s.edit("extrude", **upper, startOffset=4, distance=4), "zero-thickness point")
    assert s.revision == revision
    s.edit("extrude", **upper, startOffset=4.2, distance=3.8)
    assert not s.reopen(compact=True)["rebuildIssues"]
    near(s.model()["document"]["bodies"][0]["volumeMM3"], 19200 - 64 * 7.8, .001)
    print("Opposite pocket point contact rejected without changes, 0.2 mm separation accepted.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable")
    parser.add_argument("--image", type=Path)
    args = parser.parse_args()
    with temp_client(args.executable, name="Setback", isolate_home=True) as (client, root):
        with DocSession.open_copy(client, EXAMPLES / "290 Lucca Oil Sump.maccad", root) as session:
            lucca(session, args.image)
        with DocSession.open_copy(client, EXAMPLES / "01 First Plate.maccad", root) as session:
            sealed(session)
        with DocSession.open_copy(client, EXAMPLES / "01 First Plate.maccad", root, "Guide.maccad") as session:
            crossing_guide(session)
        with DocSession.open_copy(client, EXAMPLES / "01 First Plate.maccad", root, "Pockets.maccad") as session:
            opposite_pockets(session)
