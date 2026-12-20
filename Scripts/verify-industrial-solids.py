#!/usr/bin/env python3
"""Exercise the solid tools on disposable examples through the native MCP host."""
import argparse
from math import pi

from maccad_mcp import DocSession, EXAMPLES, near, temp_client


def hollow_pin(session):
    pin = next(b["id"] for b in session.manifest()["bodies"] if b["name"] == "Seed Pin")

    def volume():
        return next(b["volumeMM3"] for b in session.model()["document"]["bodies"] if b["id"] == pin)

    side = session.call("get_topology", body=pin, kind="face", space="authored", expectedCount=1,
                        filter=dict(surface="cylinder"))["items"][0]["selector"]
    near(volume(), pi * 25 * 22, .001)
    session.edit("shell", body=pin, method="sealedInward", thickness=2, walls=[dict(face=side, thickness=1)])
    near(volume(), pi * (25 * 22 - 16 * 18), .001)
    shell = session.manifest()["features"][-1]["id"]
    session.run("edit_shell", featureID=shell, walls=[dict(face=side, thickness="row_pitch / 12")])
    assert not session.reopen(compact=True)["rebuildIssues"]
    near(volume(), pi * (25 * 22 - 3.5**2 * 18), .001)
    print("Fixture pin, independent cylindrical wall, formula and reopen passed.")


def corner(session):
    plate = session.manifest()["bodies"][0]["id"]

    def edge(point):
        return session.call("get_topology", body=plate, kind="edge", space="authored", expectedCount=1,
                            filter=dict(curve="line", nearPointMM=point, withinMM=.001))["items"][0]["reference"]

    edges = [edge(p) for p in ([30, 0, 8], [0, 20, 8], [0, 0, 4])]
    arms = [dict(radius=1.5, setback=12), dict(radius=2, setback=10),
            dict(radius=1.25, setback=6, formulas=dict(setback="plate_thickness * 0.75"))]
    revision = session.revision
    session.preview("fillet", "failed", target=plate, radius=1, edges=[*edges[:2], edge([60, 40, 4])], cornerArms=arms)
    assert session.revision == revision
    session.run("fillet", target=plate, radius=1, edges=edges, cornerArms=arms)
    volume = session.model()["document"]["bodies"][0]["volumeMM3"]
    assert 19000 < volume < 19200
    # Past each setback, a section through the arm removes one rounded square corner.
    for axis, offset, area, row in zip("xyz", [30, 20, 1], [320, 480, 2400], arms):
        section = session.edit("measure_section", section=dict(axis=axis, offset=offset))
        near(section["sumAreaMM2"], area - (1 - pi / 4) * row["radius"]**2, .005)
    assert not session.reopen(compact=True)["rebuildIssues"]
    near(session.model()["document"]["bodies"][0]["volumeMM3"], volume, .001)
    print("First Plate, three-way corner, formula, disconnected pick rejection and reopen passed.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable")
    args = parser.parse_args()
    with temp_client(args.executable, name="IndustrialSolids", isolate_home=True) as (client, root):
        with DocSession.open_copy(client, EXAMPLES / "06 Modular Pin Fixture.maccad", root) as session:
            hollow_pin(session)
        with DocSession.open_copy(client, EXAMPLES / "01 First Plate.maccad", root) as session:
            corner(session)
