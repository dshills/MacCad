#!/usr/bin/env python3
"""Check edited wall transitions on disposable MacCad examples over MCP."""
import argparse
from pathlib import Path

from maccad_mcp import DocSession, EXAMPLES, formula, near, temp_client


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
