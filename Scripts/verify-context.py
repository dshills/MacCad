#!/usr/bin/env python3
"""Drive a fixture and cover from assembled gear geometry, using disposable copies."""
import argparse
from pathlib import Path

from maccad_mcp import DocSession, EXAMPLES, expect_error, formula, near, temp_client


def source(s):
    return dict(document=s.id, revision=s.revision)


def links(s):
    return {row["target"]: row for row in s.call("list_dimension_links")["items"]}


def size(s, axis):
    body, = s.model()["document"]["bodies"]
    return body["maximumMM"][axis] - body["minimumMM"][axis]


def verify(client, root):
    with (DocSession.open_copy(client, EXAMPLES / "205 Monarch Change Gear Train.maccad", root) as gears,
          DocSession.open_copy(client, EXAMPLES / "233 Chertan Fixture Plate.maccad", root) as fixture,
          DocSession.open_copy(client, EXAMPLES / "04 Rounded Aluminum Enclosure.maccad", root) as cover,
          DocSession.new(client) as pilot):
        ids = {body["name"]: body["id"] for body in gears.manifest()["bodies"]}
        centers = dict(body=ids["Input shaft"], other=ids["Output shaft"], axis="z", measure="radialPitch")
        face = dict(body=ids["Input gear"], axis="z", measure="size")
        width = dict(target="blank_width", geometry=centers, offset=60)
        thickness = dict(target="blank_thickness", geometry=face, offset=6)
        tool = "edit_dimension_links"
        for bad in (dict(width, source="gear_module"), dict(width, geometry=dict(centers, other=centers["body"]))):
            expect_error(lambda: fixture.edit(tool, action="link", source=source(gears), bindings=[bad]))
        assert not links(fixture)
        fixture.run(tool, action="link", source=source(gears), bindings=[width, thickness])
        cover.run(tool, action="link", source=source(gears),
                  bindings=[dict(target="enclosure_height", geometry=face, offset=15)])
        near(size(cover, 2), 25)
        near(size(fixture, 0), 180)
        expect_error(lambda: gears.edit(tool, action="link", source=source(fixture),
                     bindings=[dict(target="face_width", source="blank_width")]), "circular")
        shaft = dict(body=ids["Output shaft"], plane="XY", profile="circle", prefix="pilot", clearanceMM=0.5, offsetMM=-1)
        expect_error(lambda: pilot.edit(tool, action="project", projection=dict(shaft, plane="XZ"), source=source(gears)))
        preview = pilot.edit(tool, action="project", projection=shaft, source=source(gears))
        circle = preview["projection"]
        near(circle["sizeMM"][0], 12)
        near(circle["centerMM"][0], 60)
        pilot.apply(pilot.wait_plan(preview))
        expect_error(lambda: pilot.edit(tool, action="project", projection=shaft, source=source(gears)), "already exists")
        pilot.undo()
        assert not links(pilot) and not pilot.manifest()["features"]
        pilot.redo()
        assert set(links(pilot)) == {"pilot_u", "pilot_v", "pilot_diameter"}
        pilot.edit("extrude", sketch=circle["featureID"], distance=4)
        near(size(pilot, 0), 12)
        near(pilot.model()["document"]["bodies"][0]["minimumMM"][2], -1)
        edges = gears.call("get_topology", body=ids["Output gear"], kind="edge",
                           filter=dict(curve="circle", radiusMM=5.6))["items"]
        rim = max(edges, key=lambda item: item["centerMM"][2])
        bore = dict(shaft, body=ids["Output gear"], prefix="rim", edge=rim["reference"], clearanceMM=0)
        expect_error(lambda: pilot.edit(tool, action="project", projection=dict(bore, edge="absent"), source=source(gears)))
        expect_error(lambda: pilot.edit(tool, action="project", projection=dict(bore, plane="XZ"), source=source(gears)))
        pilot.run(tool, action="project", projection=bore, source=source(gears))
        near(links(pilot)["rim_diameter"]["value"], 11.2)
        gears.run("edit_parameter", action="set", name="gear_module", formula=formula("2.5 mm"))
        pilot.run(tool, action="refresh", source=source(gears))
        near(size(pilot, 0), 14.75)
        near(links(pilot)["rim_u"]["value"], 75)
        near(links(pilot)["rim_diameter"]["value"], 14)
        near(pilot.model()["document"]["bodies"][0]["minimumMM"][0], 75 - 14.75 / 2)
        pilot.run("edit_parameter", action="set", name="pilot_clearance", formula=formula("0.25 mm"))
        near(size(pilot, 0), 14.25)
        pilot.reopen(root / "Pilot.maccad")
        near(size(pilot, 0), 14.25)
        assert all(i["status"] == "current" for i in links(pilot).values())
        print("Projected output shaft pilot moved 60 → 75 mm and grew Ø12 → Ø14.75 mm, then Ø14.25 at local clearance 0.25 mm.")
        row = links(fixture)["blank_width"]
        assert row["status"] == "changed" and row["geometry"] == centers
        near(row["proposedValue"], 210)
        pending = fixture.preview(tool, action="refresh", source=source(gears))
        gears.run("edit_parameter", action="set", name="face_width", formula=formula("12 mm"))
        expect_error(lambda: fixture.apply(pending), "source")
        near(size(fixture, 0), 180)
        fixture.run(tool, action="refresh", source=source(gears))
        near(size(fixture, 0), 210)
        near(size(fixture, 2), 18)
        fixture.undo()
        near(size(fixture, 0), 180)
        near(size(fixture, 2), 16)
        fixture.redo()
        cover.run(tool, action="refresh", source=source(gears))
        near(size(cover, 2), 27)
        cover.run(tool, action="detach", targets=["enclosure_height"])
        assert not links(cover)
        near(size(cover, 2), 27)
        cover.save()
        gears.save()
        gears.close()
        fixture.reopen()
        assert links(fixture)["blank_width"]["status"] == "closed"
        near(size(fixture, 0), 210)
        with DocSession.open(client, gears.path) as reopened:
            assert all(i["status"] == "current" for i in links(fixture).values())
            plan = fixture.edit(tool, action="refresh", source=source(reopened))
            assert plan["status"] == "unchanged"
            # The fixture's saved ancestry predates this new gear-to-cover reference.
            # The open graph must still prevent cover → fixture → gears → cover.
            reopened.run(tool, action="link", source=source(cover),
                         bindings=[dict(target="face_width", source="enclosure_height", offset=-15)])
            expect_error(lambda: cover.edit(tool, action="link", source=source(fixture),
                         bindings=[dict(target="enclosure_height", source="blank_thickness")]), "circular")
            reopened.save()
        print("Gear spacing 120 → 150 mm, fixture 180 × 16 → 210 × 18 mm, cover 25 → 27 mm.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    args = parser.parse_args()
    with temp_client(args.executable, name="Assembly references", isolate_home=True) as (host, directory):
        verify(host, directory)
