#!/usr/bin/env python3
"""Replay the spatial modeling exercises against disposable copies through local MCP."""

import argparse
import math
import os
from pathlib import Path
import shutil
import sys
import tempfile

from maccad_mcp import Client

ROOT = Path(__file__).resolve().parents[1]


def near(actual, expected, tolerance=0.001):
    if not math.isclose(actual, expected, abs_tol=tolerance):
        raise AssertionError(f"Expected {expected}, got {actual}")


def replay(client, number, directory):
    source, = (ROOT / "Examples").glob(f"{number} *.maccad")
    path = shutil.copytree(source, directory / source.name)
    doc = client.call("open_document", path=str(path), compact=True)
    model = client.call("get_model", document=doc["id"])["manifest"]
    revision = doc["revision"]

    def feature(name, index=0):
        return [f["id"] for f in model["features"] if f["name"] == name][index]

    def call(tool, **fields):
        nonlocal revision
        result = client.call(tool, document=doc["id"], revision=revision, **fields)
        if fields.get("preview") and result["revision"] != revision:
            raise AssertionError(f"{tool} mutated the preview")
        revision = result["revision"]
        return result

    if number == 259:
        route = feature("Primary route")
        before = call("sketch_3d", featureID=route)
        near(before["schedule"]["lengthMM"], 965.673)
        station = dict(before["sketch"]["stations"][1], bendRadius=13)
        for preview in (True, False):
            changed = call("sketch_3d", featureID=route, stationNumber=2, station=station, preview=preview)
            near(changed["schedule"]["lengthMM"], 964.814)
        tube = call("spatial_loft", featureID=feature("Form tube"))
        near(tube["volumeMM3"], math.pi * 1.2 * 10.8 * changed["schedule"]["lengthMM"], 0.01)
    elif number == 260:
        panel = feature("Surface")
        for preview in (True, False):
            refined = call("surface", featureID=panel, subdivide="V", preview=preview)
            near(len(refined["design"]["patches"]), 24)
            near(refined["volumeMM3"], 145152)
        design = dict(refined["design"], endDepths=[5, 7, 13])
        tapered = call("surface", featureID=panel, design=design, atU=0.5, atV=0.5)
        near(tapered["probe"]["depthMM"], 7)
        near(tapered["volumeMM3"], 169344)
    elif number == 261:
        bore = call("edit_face", featureID=feature("Change Diameter", 1), diameter=24)
        call("edit_face", featureID=feature("Tilt Face"), angleDegrees=9)
        client.call("get_topology", document=doc["id"], body=bore["bodyID"], kind="face",
                    space="authored", expectedCount=1,
                    filter=dict(surface="cylinder", nearPointMM=[-22, 0, 11.5], withinMM=0.01))
    elif number == 262:
        for preview in (True, False):
            wrapped = call("wrap", featureID=feature("Wrap", -1), copies=12, preview=preview)
            near(wrapped["volumeChangeMM3"], 237.026)
    elif number == 263:
        blade = feature("Blade 01")
        before = call("spatial_loft", featureID=blade)
        near(before["volumeMM3"], 3676.794)
        controls = before["design"]["controls"]
        controls[0]["scale"] = 1.45
        preview = call("spatial_loft", featureID=blade, controls=controls, preview=True)
        applied = call("spatial_loft", featureID=blade, controls=controls)
        near(applied["volumeMM3"], preview["volumeMM3"])
        near(applied["volumeMM3"], 2754.475)
        neighbor = call("spatial_loft", featureID=feature("Blade 02"))
        near(neighbor["volumeMM3"], before["volumeMM3"])
    elif number == 264:
        request = dict(featureID=feature("Surface"), atU=0.24, atV=0.46, map="bend", intervals=8)
        before = call("surface", **request)
        near(before["analysis"]["maximumBendPerMM"]["value"], 0.100415, 0.00001)
        stroke = dict(liftMM=-6, spreadMM=[11, 10], mirrorU=True, border="tangent")
        for preview in (True, False):
            changed = call("surface", **request, sculpt=stroke, preview=preview)
            near(changed["probe"]["positionMM"][2], before["probe"]["positionMM"][2] - 6)
            near(changed["analysis"]["maximumBendPerMM"]["value"], 0.054729, 0.00001)
    elif number == 265:
        layout = feature("Bore Layout")
        before = call("edit_face", featureID=layout)
        near(before["layout"]["copies"], 24)
        near(before["layout"]["facesPerBore"], 3)
        for preview in (True, False):
            changed = call("edit_face", featureID=layout, copies=12, preview=preview)
            near(changed["layout"]["copies"], 12)
            near(changed["volumeMM3"], 78146.332, 0.01)
    elif number == 266:
        barrel = feature("Wrap", -1)
        near(call("wrap", featureID=barrel)["instanceCount"], 70)
        for preview in (True, False):
            restored = call("wrap", featureID=barrel, rowPhase=0, omitted=[], preview=preview)
            near(restored["instanceCount"], 120)
            near(restored["volumeChangeMM3"], 836.677, 0.01)
    elif number == 267:
        route = feature("Winding")
        before = call("sketch_3d", featureID=route)
        near(before["schedule"]["lengthMM"], 1590.047)
        near(before["layout"]["rows"][1]["rollDegrees"], 4.974412)
        for preview in (True, False):
            changed = call("sketch_3d", featureID=route, stationNumber=1,
                           station=dict(point=[49, -49, 16]), preview=preview)
            near(changed["schedule"]["lengthMM"], 1709.809)
            near(math.dist(changed["stationsMM"][-1], [49, -49, 96]), 0)
            near(len(changed["layoutCSV"].splitlines()), 21)
        near(call("spatial_loft", featureID=feature("Copper tube"))["volumeMM3"], 76544.209, 0.01)
    elif number == 268:
        for name, fields, expected in [("Petal 01", dict(startNormal=0.94), 5302.204),
                                       ("Jacket 01", dict(endHeightScale=1.9), 1388.934)]:
            for preview in (True, False):
                changed = call("spatial_loft", featureID=feature(name), preview=preview, **fields)
                near(changed["volumeMM3"], expected, 0.01)
    if revision <= doc["revision"]:
        raise AssertionError("Expected a committed edit")
    client.call("save_document", document=doc["id"])
    client.call("close_document", document=doc["id"])
    reopened = client.call("open_document", path=str(path), compact=True)
    after = client.call("get_model", document=reopened["id"])["manifest"]
    if after["revision"] != revision or after["features"] == model["features"]:
        raise AssertionError(f"Edits did not survive reopening {source.stem}")
    if {b["id"] for b in model["bodies"]} != {b["id"] for b in after["bodies"]}:
        raise AssertionError(f"Body identity changed in {source.stem}")
    client.call("close_document", document=reopened["id"])
    print(f"{source.stem} passed at revision {revision}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    parser.add_argument("numbers", type=int, nargs="*", help="Example numbers 259 through 268")
    args = parser.parse_args()
    if any(n not in range(259, 269) for n in args.numbers):
        parser.error("Choose example numbers 259 through 268.")
    with tempfile.TemporaryDirectory() as temp:
        env = dict(os.environ, HOME=temp, CFFIXED_USER_HOME=temp, MACCAD_BACKGROUND_TESTS="1")
        with Client(str(args.executable.resolve()), sys.stderr, "--mcp-tools", "spatial", env=env, timeout=300) as client:
            client.initialize("Spatial examples")
            for number in dict.fromkeys(args.numbers or range(259, 269)):
                replay(client, number, Path(temp))


if __name__ == "__main__":
    main()
