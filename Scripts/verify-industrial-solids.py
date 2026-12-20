#!/usr/bin/env python3
"""Exercise the solid tools on disposable examples through the native MCP host."""
import argparse
from math import pi
from pathlib import Path

from maccad_mcp import DocSession, EXAMPLES, expect_error, near, temp_client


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


def corner(session, image):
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
    if image:
        session.call("select", feature=session.manifest()["features"][-1]["id"])
        session.call("set_view", cameraAngles=dict(azimuth=-135, elevation=25), blueprintSplit=.7, fit="all")
        session.call("export_image", subject="viewport", resolution="hd", path=str(image.resolve()), overwrite=True)
    print("First Plate, three-way corner, formula, disconnected pick rejection and reopen passed.")


def pointed_bore(session):
    plate = session.manifest()["bodies"][0]["id"]
    session.run("hole", placement=dict(type="face", face=dict(body=plate, cap="end"), origin="faceCentroid",
                                       center=[0, 0]), diameter=4,
                depth=dict(type="blind", distance=5, drillPointAngleDegrees=90),
                entrance=dict(type="countersink", diameter=8, angleDegrees=90))
    shaft = session.call("get_topology", body=plate, kind="face", space="authored", expectedCount=1,
                         filter=dict(surface="cylinder"))["items"][0]["selector"]
    missing = 19200 - session.model()["document"]["bodies"][0]["volumeMM3"]
    rev = session.revision
    healed = session.edit("edit_face", operation="remove", support=shaft, connectedBore=True, preview=True)
    near(healed["volumeChangeMM3"], missing, .001)
    assert rev == session.revision
    changed = session.edit("edit_face", operation="boreLayout", support=shaft, copies=2, pitchMM=[12, 0, 0])
    near(changed["volumeChangeMM3"], -missing, .001)
    assert not session.reopen(compact=True)["rebuildIssues"]
    session.call("get_topology", body=plate, kind="face", expectedCount=4, filter=dict(surface="cone"))
    print("Countersink, drill point, connected heal, bore array and replay passed.")


def cell_cut(session):
    plate = session.manifest()["bodies"][0]["id"]

    def tool(x):
        plan, _ = session.run("create_sketch_geometry", name="Rectangle", plane="XY", entities=[],
                              profiles=[dict(id="outline", shape="rectangle", anchor="center", x=x, y=20,
                                             width=10, height=12)])
        solid = session.edit("extrude", sketch=plan["results"][0]["featureID"], distance=4)
        return solid["bodies"][-1]["id"]

    tools = [tool(30), tool(36)]
    session.run("boolean", target=plate, tools=tools, operation="cut", partition=True, keepTools=True)
    assert not session.reopen(compact=True)["rebuildIssues"]
    bodies = session.model()["document"]["bodies"]
    assert len(bodies) == 3
    near(next(b["volumeMM3"] for b in bodies if b["id"] == plate), 19200 - 16 * 12 * 4, .001)
    assert session.manifest()["features"][-1]["parameters"]["partition"]
    miss = tool(68.5)
    session.save()
    before = session.revision
    failed = session.preview("boolean", "failed", target=plate, tools=[miss], operation="cut")
    assert session.revision == before and "3.5 mm" in str(failed), failed
    print("Cell cut with overlapping tools, kept stock, replay, measured gap and rejected edit passed.")


def radial_fit(session):
    ids = {body["name"]: body["id"] for body in session.manifest()["bodies"]}
    base = ids["Fixture Base"]

    def cylinder(body, at):
        return session.call("get_topology", body=body, kind="face", expectedCount=1, space="authored",
                            filter=dict(surface="cylinder", nearPointMM=at, withinMM=.01))["items"][0]["selector"]

    def volume():
        return next(b["volumeMM3"] for b in session.model()["document"]["bodies"] if b["id"] == base)

    stock = volume()
    pin = cylinder(ids["Seed Pin"], [20, 20, 11])
    expect_error(lambda: session.edit("edit_face", operation="replace", support=cylinder(base, [43, 20, 5]),
                                      replacement=pin, distance=.1, preview=True), "share an axis")
    matched = session.edit("edit_face", operation="replace", support=cylinder(base, [20, 20, 5]),
                           replacement=pin, distance=.1)
    near(volume() - stock, 10 * pi * (5.2**2 - 5.1**2), .001)
    session.edit("edit_face", featureID=matched["featureID"], distance=.05)
    assert not session.reopen(compact=True)["rebuildIssues"]
    near(volume() - stock, 10 * pi * (5.2**2 - 5.05**2), .001)
    print("Fixture bore to pin fit, misaligned guide rejection, clearance edit and reopen passed.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable")
    parser.add_argument("--corner-image", type=Path)
    args = parser.parse_args()
    with temp_client(args.executable, name="IndustrialSolids", isolate_home=True) as (client, root):
        with DocSession.open_copy(client, EXAMPLES / "06 Modular Pin Fixture.maccad", root) as session:
            hollow_pin(session)
        with DocSession.open_copy(client, EXAMPLES / "01 First Plate.maccad", root) as session:
            corner(session, args.corner_image)
        with DocSession.open_copy(client, EXAMPLES / "01 First Plate.maccad", root, "Drilled.maccad") as session:
            pointed_bore(session)
        with DocSession.open_copy(client, EXAMPLES / "01 First Plate.maccad", root, "Pockets.maccad") as session:
            cell_cut(session)
        with DocSession.open_copy(client, EXAMPLES / "06 Modular Pin Fixture.maccad", root, "Fit.maccad") as session:
            radial_fit(session)
