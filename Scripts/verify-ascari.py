#!/usr/bin/env python3
"""Replay the Ascari setup and surfacing exercises on a temporary copy via MCP."""
import argparse
import math
from pathlib import Path
import shutil

from maccad_mcp import DocSession, EXAMPLES, near, temp_client

SOURCE = EXAMPLES / "270 Ascari Front Suspension.maccad"


def verify(client, path):
    names = client.tool_names()
    assert {"maccad_assembly_mechanism", "maccad_suspension", "maccad_surface", "maccad_set_body"} <= names
    print(f"{len(names)} tools available")

    with DocSession.open(client, path, compact=True) as s:
        assert s.opened["activeBodyCount"] == 472 and not s.opened["rebuildIssues"], s.opened
        manifest = s.manifest()
        assert {v["name"] for v in manifest["savedCameraViews"]} == {"Ascari", "Chicane", "Parabolica", "Paddock"}

        def study(action, **fields):
            return s.edit("suspension", action=action, **fields)

        hinge = s.edit("assembly_mechanism")
        assert hinge["solution"]["degreesOfFreedom"] == 1
        flap = hinge["mechanism"]["groups"][0]["bodies"][0]
        angle = math.radians(8)
        target = [0, -890.9 + 100 * math.cos(angle), 282.75 + 100 * math.sin(angle)]
        drag = dict(body=flap, point=[0, -790.9, 282.75], to=target)
        test = s.edit("assembly_mechanism", drag=drag, preview=True)
        near(math.dist(target, test["solution"]["dragPoint"]), 0, 0.01)
        assert s.edit("assembly_mechanism")["mechanism"] == hinge["mechanism"]
        print("Flap tracks an 8° drag, original pose unchanged")

        assert not study("inspect")["unavailable"]
        neutral = study("pose")
        near(neutral["geometry"]["rollHeightMM"], 74.339)
        near(neutral["positive"]["wheelRateNPerMM"], 23.688)
        near(neutral["positive"]["camberGainDegreesPerMM"], -0.02044, 0.00001)
        pivots = dict(lowerRear=[215, 240, 232], upperRear=[240, 194, 479.2])
        tilted = study("pose", points=pivots, setup=dict(wheelbaseMM=3200, cgHeightMM=320, frontBrakePercent=58))
        near(tilted["geometry"]["positiveAntiDivePercent"], 14.5)
        near(tilted["geometry"]["negativeAntiDivePercent"], 14.5)
        print("Roll height 74.34 mm, wheel rate 23.69 N/mm, tilted pivots 14.5% anti-dive")
        pose = study("pose", positive=25, negative=-15, rack=10)
        near(pose["positive"]["wheelCenter"][2], 385)
        near(pose["negative"]["wheelCenter"][2], 345)
        assert len(pose["poses"]) == 361
        assert study("show", positive=15, negative=-15, rack=5, trails=True)["trails"]
        assert study("play", rack=5)["playing"]
        assert not study("close")["active"]
        tire = next(b["id"] for b in manifest["bodies"] if b["name"] == "R · racing slick")
        profile = next(f["id"] for f in manifest["features"] if f["name"] == "Carbon endplate"
                       and f["parameters"]["planeOffset"] > 0)
        plate, = [f["outputs"][0]["bodyId"] for f in manifest["features"]
                  if f["outputs"] and any(i.get("featureId") == profile for i in f["inputs"])]
        sweep = study("sweep", count=5, travel=25, pair=[tire, plate])
        gaps = sweep["pairClearance"]
        assert not gaps["continuous"] and len(gaps["samples"]) == 5
        assert all(sample["gapMM"] > 0 and sample["overlapMM3"] == 0 for sample in gaps["samples"])
        near(sweep["samples"][-1]["positive"]["compressionMM"], 14.46, 0.01)
        near(sweep["axleGeometry"][-1]["rollHeightMM"], 38.043)
        print("Right slick to wing endplate at five positions", gaps["worst"])
        proof = study("continuous", count=21, travel=25, clearanceMM=25, pair=[tire, plate])["continuous"]
        assert proof["status"] == "clear" and proof["clearThroughMM"] == 25, proof
        assert proof["closestProbe"]["gapMM"] > 25 and proof["bodyIDs"] == [tire, plate]
        print("Continuous slick to wing gap above 25 mm", proof["probes"], "probes")
        stop = study("continuous", travel=25, clearanceMM=300, pair=[tire, plate])["continuous"]
        assert stop["status"] == "contact" and stop["hit"]["travelMM"] == -25, stop
        assert 0 < stop["hit"]["gapMM"] < 300 and stop["hit"]["overlapMM3"] == 0

        search = study("optimize", travel=25, count=21, divisions=7, rangeY=15, rangeZ=15, keep=5)["search"]
        assert search["evaluated"] == 49 and len(search["best"]) == 5
        winner = search["best"][0]
        near(search["baseline"]["peakToeChangeDegrees"], 0.19105, 0.0001)
        near(winner["peakToeChangeDegrees"], 0.06868, 0.0001)
        assert winner["rack"] == [196, 117, 310]
        comparison = dict(racks=[-10, 0, 10], candidates=[
            dict(name="Lower rack", points=dict(rack=winner["rack"])),
            dict(name="Too stiff", springNPerMM=5000),
        ], goals=[dict(metric="toeChangeDegrees", target=0, scale=0.1),
                  dict(metric="wheelForceN", maximum=2500)])
        ranked = study("compare", comparison=comparison, count=21)["ranked"]
        assert ranked[-1]["name"] == "Too stiff" and ranked[-1]["violations"]
        assert ranked[0]["score"] <= ranked[1]["score"]
        print("Three steering positions", [(r["name"], r.get("score")) for r in ranked])
        for preview in (True, False):
            study("save", points={"rack": winner["rack"]}, preview=preview)
            expected = [196, 132, 315] if preview else winner["rack"]
            assert study("inspect")["study"]["points"]["rack"] == expected
        print("Best of 49 rack placements", winner)
        cowl = next(f["id"] for f in manifest["features"] if f["name"] == "Cowl fairing R")
        original = s.edit("surface", featureID=cowl, zebra="3D")
        assert original["zebraValues"]
        near(original["volumeMM3"], 305232.276)
        for preview in (True, False):
            changed = s.edit("surface", featureID=cowl, preview=preview,
                             pole=dict(patch=1, column=2, row=3, deltaMM=[0, 0, 16], weight=1.3))
            near(changed["volumeMM3"], 308965.637)
        chassis = next(b for b in manifest["bodies"] if b["name"] == "Survival cell")
        assert chassis["appearance"]["grainAngleDegrees"] == 30
        custom = dict(chassis["appearance"], grainAngleDegrees=-30)
        s.edit("set_body", body=chassis["id"], customFinish=custom)
        reopened = s.reopen(compact=True)
        assert reopened["activeBodyCount"] == 472 and not reopened["rebuildIssues"], reopened
        assert study("inspect")["study"]["points"]["rack"] == winner["rack"]
        near(s.edit("surface", featureID=cowl)["volumeMM3"], changed["volumeMM3"])
        saved = s.manifest()
        assert next(b["appearance"] for b in saved["bodies"] if b["id"] == chassis["id"]) == custom
        print("Saved setup, carbon weave and weighted cowl pole survived reopen")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    parser.add_argument("--model", type=Path, default=SOURCE)
    args = parser.parse_args()
    with temp_client(args.executable, name="Ascari", timeout=300, isolate_home=True) as (client, tmp):
        verify(client, shutil.copytree(args.model, tmp / args.model.name))


if __name__ == "__main__":
    main()
