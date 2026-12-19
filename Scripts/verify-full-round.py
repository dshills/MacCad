#!/usr/bin/env python3
"""Exercise a full-round feature on a disposable First Plate via native MCP."""

import argparse
import math
from pathlib import Path
import shutil

from maccad_mcp import DocSession, EXAMPLES, expect_error, formula, near, temp_client


def verify(session, folder, image):
    body = session.model()["document"]["bodies"][0]["id"]

    def face(point):
        selectors = session.call("get_topology", body=body, kind="face", space="authored", expectedCount=1,
                                 filter=dict(surface="plane", nearPointMM=point, withinMM=.001))
        return selectors["items"][0]["selector"]

    def nose():
        faces = session.call("get_topology", body=body, kind="face", space="authored",
                             expectedCount=1, filter=dict(surface="cylinder"))
        return faces["items"][0]["reference"]

    args = dict(operation="fullRound", support=face([60, 20, 4]), tangentFace=face([30, 20, 8]))
    revision = session.revision
    expect_error(lambda: session.edit("edit_face", **args, radius=4), "radius")
    for preview in (True, False):
        result = session.edit("edit_face", **args, preview=preview)
        near(result["volumeMM3"], 60 * 40 * 8 - (2 - math.pi / 2) * 4**2 * 40, 1e-5)
        if preview:
            assert session.revision == revision
    reference = nose()
    session.run("edit_parameter", action="set", name="plate_thickness", formula=formula("12 mm"))
    assert not session.reopen(compact=True)["rebuildIssues"]
    changed = session.model()["document"]["bodies"][0]
    assert nose() == reference
    assert changed["id"] == body and changed["solidCount"] == 1
    near(changed["volumeMM3"], 60 * 40 * 12 - (2 - math.pi / 2) * 6**2 * 40, 1e-5)
    print("First Plate retained its body and followed 8 → 12 mm thickness with a 4 → 6 mm full round.")
    if image:
        session.call("studio", action="show", preset="showcase", cameraAngles=dict(azimuth=-61, elevation=22), frameFill=.82)
        target = folder / "FullRound.png"
        session.call("export_image", subject="studio", resolution="hd", path=str(target))
        shutil.copy2(target, image)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable")
    parser.add_argument("--image", type=Path)
    args = parser.parse_args()
    with temp_client(args.executable, name="Full round", timeout=90, isolate_home=True) as (client, temp):
        with DocSession.open_copy(client, EXAMPLES / "01 First Plate.maccad", temp) as copy:
            verify(copy, temp, args.image)
