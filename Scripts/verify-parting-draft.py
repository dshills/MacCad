#!/usr/bin/env python3
"""Check a formula-driven parting section on a disposable First Plate through MCP."""

import math
import sys

from maccad_mcp import DocSession, EXAMPLES, formula, near, temp_client


def verify(session):
    body = session.model()["document"]["bodies"][0]["id"]
    args = dict(neutral=dict(body=body, cap="start"), allWalls=True, angleDegrees=12)
    session.preview("draft_faces", "failed", partingDepth=8, **args)
    session.run("draft_faces", partingDepth=4, partingDepthFormula="plate_thickness / 2", **args)

    def check(height):
        actual = session.model()["document"]["bodies"][0]
        assert actual["id"] == body and actual["solidCount"] == 1
        slope, half = math.tan(math.radians(12)), height / 2
        volume = 2 * (2400 * half - 100 * slope * half**2 + 4 / 3 * slope**2 * half**3)
        near(actual["volumeMM3"], volume, 1e-5)

    check(8)
    session.run("edit_parameter", action="set", name="plate_thickness", formula=formula("12 mm"))
    assert not session.reopen(compact=True)["rebuildIssues"]
    check(12)
    print("First Plate retained one solid and the 12° parting section followed 4 → 6 mm after save and reopen.")


if __name__ == "__main__":
    with temp_client(sys.argv[1], name="Parting draft", timeout=90, isolate_home=True) as (client, temp):
        with DocSession.open_copy(client, EXAMPLES / "01 First Plate.maccad", temp) as copy:
            verify(copy)
