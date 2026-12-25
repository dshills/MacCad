#!/usr/bin/env python3
"""Replay the spatial modeling exercises against disposable copies through local MCP."""

import argparse
import math
from pathlib import Path

from maccad_mcp import DocSession, EXAMPLES, expect_error, near, temp_client


def replay(client, number, directory):
    source, = EXAMPLES.glob(f"{number} *.maccad")
    with DocSession.open_copy(client, source, directory) as s:
        model = s.manifest()
        start_rev = s.revision

        def feature(name, index=0):
            return [f["id"] for f in model["features"] if f["name"] == name][index]

        if number == 259:
            route = feature("Primary route")
            before = s.edit("sketch_3d", featureID=route)
            near(before["schedule"]["lengthMM"], 965.673)
            # MOD-142. A tighter allowance on the same stock changes the verdict, not the solid.
            pipe = feature("Form tube")
            original = s.edit("spatial_loft", featureID=pipe)
            assert "linePlan" not in original
            stock = dict(minBendRadiusMM=11, endStraightMM=20, minStraightMM=4,
                         slackMM=10, incrementMM=5, stockMM=975)
            expect_error(lambda: s.edit("spatial_loft", featureID=pipe, lineStock=stock, clearLineStock=True))
            expect_error(lambda: s.edit("spatial_loft", featureID=pipe, lineStock=dict(stock, slackMM=-1)))
            for preview in (True, False):
                saved = s.edit("spatial_loft", featureID=pipe, lineStock=stock, preview=preview)
                assert not saved["linePlan"]["passed"] and "Bend radius" in saved["linePlanCSV"]
                near(saved["linePlan"]["cutMM"], 980)
                near(saved["linePlan"]["remainingMM"], -5)
                near(saved["volumeMM3"], original["volumeMM3"])
                if preview:
                    assert "linePlan" not in s.edit("spatial_loft", featureID=pipe)
            station = dict(before["sketch"]["stations"][1], bendRadius=13)
            for preview in (True, False):
                changed = s.edit("sketch_3d", featureID=route, stationNumber=2, station=station, preview=preview)
                near(changed["schedule"]["lengthMM"], 964.814)
            tube = s.edit("spatial_loft", featureID=feature("Form tube"))
            near(tube["volumeMM3"], math.pi * 1.2 * 10.8 * changed["schedule"]["lengthMM"], 0.01)
            assert tube["linePlan"]["passed"]
            near(tube["linePlan"]["cutMM"], 975)
            near(tube["linePlan"]["remainingMM"], 0)
        elif number == 260:
            panel = feature("Surface")
            for preview in (True, False):
                refined = s.edit("surface", featureID=panel, subdivide="V", preview=preview)
                near(len(refined["design"]["patches"]), 24)
                near(refined["volumeMM3"], 145152)
            tapered = s.edit("surface", featureID=panel, design=dict(refined["design"], endDepths=[5, 7, 13]), atU=0.5, atV=0.5)
            near(tapered["probe"]["depthMM"], 7)
            near(tapered["volumeMM3"], 169344)
        elif number == 261:
            bore = s.edit("edit_face", featureID=feature("Change Diameter", 1), diameter=24)
            s.edit("edit_face", featureID=feature("Tilt Face"), angleDegrees=9)
            s.call("get_topology", body=bore["bodyID"], kind="face", space="authored", expectedCount=1,
                   filter=dict(surface="cylinder", nearPointMM=[-22, 0, 11.5], withinMM=0.01))
        elif number == 262:
            for preview in (True, False):
                near(s.edit("wrap", featureID=feature("Wrap", -1), copies=12, preview=preview)["volumeChangeMM3"], 237.026)
        elif number == 263:
            blade = feature("Blade 01")
            before = s.edit("spatial_loft", featureID=blade)
            near(before["volumeMM3"], 3676.794)
            controls = before["design"]["controls"]
            controls[0]["scale"] = 1.45
            preview = s.edit("spatial_loft", featureID=blade, controls=controls, preview=True)
            applied = s.edit("spatial_loft", featureID=blade, controls=controls)
            near(applied["volumeMM3"], preview["volumeMM3"])
            near(applied["volumeMM3"], 2754.475)
            near(s.edit("spatial_loft", featureID=feature("Blade 02"))["volumeMM3"], before["volumeMM3"])
        elif number == 264:
            corner = s.edit("surface", featureID=feature("Surface"), atU=1, atV=1, preview=True,
                            pole=dict(patch=32, column=4, row=4, deltaMM=[-3, -1, 1.5]))
            near(math.dist(corner["probe"]["positionMM"], [133, 13, 30.5]), 0)
            request = dict(featureID=feature("Surface"), atU=0.24, atV=0.46, map="bend", intervals=8)
            before = s.edit("surface", **request)
            near(before["analysis"]["maximumBendPerMM"]["value"], 0.100415, 0.00001)
            stroke = dict(liftMM=-6, spreadMM=[11, 10], mirrorU=True, border="tangent")
            for preview in (True, False):
                changed = s.edit("surface", **request, sculpt=stroke, preview=preview)
                near(changed["probe"]["positionMM"][2], before["probe"]["positionMM"][2] - 6)
                near(changed["analysis"]["maximumBendPerMM"]["value"], 0.054729, 0.00001)
        elif number == 265:
            layout = feature("Bore Layout")
            before = s.edit("edit_face", featureID=layout)
            near(before["layout"]["copies"], 24)
            near(before["layout"]["facesPerBore"], 3)
            for preview in (True, False):
                changed = s.edit("edit_face", featureID=layout, copies=12, preview=preview)
                near(changed["layout"]["copies"], 12)
                near(changed["volumeMM3"], 78146.332, 0.01)
        elif number == 266:
            barrel = feature("Wrap", -1)
            near(s.edit("wrap", featureID=barrel)["instanceCount"], 70)
            for preview in (True, False):
                restored = s.edit("wrap", featureID=barrel, rowPhase=0, omitted=[], preview=preview)
                near(restored["instanceCount"], 120)
                near(restored["volumeChangeMM3"], 836.677, 0.01)
        elif number == 267:
            route = feature("Winding")
            before = s.edit("sketch_3d", featureID=route)
            near(before["schedule"]["lengthMM"], 1590.047)
            near(before["layout"]["rows"][1]["rollDegrees"], 4.974412)
            for preview in (True, False):
                changed = s.edit("sketch_3d", featureID=route, stationNumber=1,
                                 station=dict(point=[49, -49, 16]), preview=preview)
                near(changed["schedule"]["lengthMM"], 1709.809)
                near(math.dist(changed["stationsMM"][-1], [49, -49, 96]), 0)
                near(len(changed["layoutCSV"].splitlines()), 21)
            near(s.edit("spatial_loft", featureID=feature("Copper tube"))["volumeMM3"], 76544.209, 0.01)
        elif number == 268:
            for name, fields, expected in [("Petal 01", dict(startNormal=0.94), 5302.204),
                                           ("Jacket 01", dict(endHeightScale=1.9), 1388.934)]:
                for preview in (True, False):
                    near(s.edit("spatial_loft", featureID=feature(name), preview=preview, **fields)["volumeMM3"], expected, 0.01)
        elif number == 269:
            stay, rail, surface = feature("Stay 01"), feature("Leading edge · pins"), feature("Surface")
            start = s.edit("sketch_3d", featureID=rail)["stationsMM"]
            original = s.edit("surface", featureID=surface, atU=0, atV=0.033)
            wing = dict(original["design"]["wing"], sweepMM=22)
            for preview in (True, False):
                adjusted = s.edit("surface", featureID=surface, wing=wing, atU=0, atV=0.033, preview=preview)
                near(adjusted["probe"]["positionMM"][1], original["probe"]["positionMM"][1] - 10)
                points = s.edit("sketch_3d", featureID=rail)["stationsMM"]
                near(math.dist(points[6], start[6]), 0)
                if preview:
                    near(math.dist(points[0], start[0]), 0)
            probe = adjusted["probe"]
            pinned = [x + 0.36 * n for x, n in zip(probe["positionMM"], probe["normal"])]
            near(math.dist(points[0], pinned), 0)
            target = s.edit("sketch_3d", featureID=stay)["stationsMM"]
            distance = dict(kind="distance", stations=[1, 2], value=20)
            for preview in (True, False):
                solution = s.edit("sketch_3d", featureID=stay, constraintNumber=1,
                                  constraint=distance, preview=preview)["solution"]
                near(solution["degreesOfFreedom"], 0)
                near(solution["maxResidual"], 0, 1e-6)
                a, b, c = solution["points"]
                near(math.dist(a, target[0]), 0)
                near(math.dist(c, target[2]), 0)
                near(math.dist(a, b), 20)
                near(math.dist(b, c), 20)
            redundant = s.edit("sketch_3d", featureID=stay, constraintAction="append",
                               constraint=distance, preview=True)["solution"]["redundant"]
            if 6 not in redundant:
                raise AssertionError("The redundant distance should be marked")
            prior = s.revision
            expect_error(lambda: s.edit("sketch_3d", featureID=stay, constraintAction="append",
                                        constraint=dict(distance, value=24)),
                         "#", message="A contradictory distance was accepted")
            near(s.edit("sketch_3d", featureID=stay)["revision"], prior)
            for fields in (dict(constraintAction="remove", constraintNumber=1), dict(constraints=[])):
                released = s.edit("sketch_3d", featureID=stay, preview=True, **fields)["solution"]
                if not released["degreesOfFreedom"]:
                    raise AssertionError("The stay should be free to move after releasing its length")
                for actual, expected in zip(released["points"], (a, b, c)):
                    near(math.dist(actual, expected), 0)
            dragged = s.edit("sketch_3d", featureID=stay, constraintAction="remove", constraintNumber=1,
                             drag=dict(station=2, to=[-119, 1, 45]), preview=True)["stationsMM"]
            near(math.dist(dragged[0], a), 0)
            near(math.dist(dragged[2], c), 0)
            near(math.dist(a, dragged[1]), math.dist(dragged[1], c))
            if math.dist(dragged[1], b) < 0.1:
                raise AssertionError("The released station did not move")
        if s.revision <= start_rev:
            raise AssertionError("Expected a committed edit")
        revision = s.revision
        s.reopen(compact=True)
        after = s.manifest()
        if after["revision"] != revision or after["features"] == model["features"]:
            raise AssertionError(f"Edits did not survive reopening {source.stem}")
        if {b["id"] for b in model["bodies"]} != {b["id"] for b in after["bodies"]}:
            raise AssertionError(f"Body identity changed in {source.stem}")
        if number == 259:
            assert s.edit("spatial_loft", featureID=pipe)["linePlan"] == tube["linePlan"]
            assert "linePlan" not in s.edit("spatial_loft", featureID=pipe, clearLineStock=True)
            s.reopen(compact=True)
            assert "linePlan" not in s.edit("spatial_loft", featureID=pipe)
        if number == 269:
            near(math.dist(s.edit("sketch_3d", featureID=stay)["stationsMM"][1], b), 0)
            near(math.dist(s.edit("sketch_3d", featureID=rail)["stationsMM"][0], pinned), 0)
        print(f"{source.stem} passed at revision {revision}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    parser.add_argument("numbers", type=int, nargs="*", help="Example numbers 259 through 269")
    args = parser.parse_args()
    if any(n not in range(259, 270) for n in args.numbers):
        parser.error("Choose example numbers 259 through 269.")
    with temp_client(args.executable, "--mcp-tools", "spatial",
                     name="Spatial examples", timeout=300, isolate_home=True) as (client, temp):
        for number in dict.fromkeys(args.numbers or range(259, 270)):
            replay(client, number, temp)


if __name__ == "__main__":
    main()
