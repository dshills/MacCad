#!/usr/bin/env python3
"""MOD-173 / SCOPE-03. Exercise synthetic print evidence on a disposable Orbita via headless MCP."""
import argparse
from pathlib import Path
from uuid import uuid4

from maccad_mcp import DocSession, check, decode_png, expect_error, find_example, near, temp_client


DIRECTIONS = {"upright", "inverted", "right", "left", "front", "back"}


def exercise(doc):
    manifest, revision = doc.manifest(), doc.revision
    ids = {b["name"]: b["id"] for b in manifest["bodies"]}
    pair = [ids["Planet 1"], ids["Carrier"]]
    profile = dict(name=f"Orbita MCP {uuid4()}", material="Test PETG", nozzle=.4, layer=.2)
    other = dict(profile, layer=.16)

    def fingerprint(action="read", printer=profile, direction="upright", **options):
        result = doc.edit("printer_fingerprint", action=action, profile=printer, orientation=direction, **options)
        check(result["revision"] == revision and result["orientation"] == direction, "Wrong fingerprint scope")
        return result["summary"]

    def plan(printer, direction):
        result = doc.edit("print_studio", action="plan", bodies=pair, orientation=direction, profile=printer)
        check(not result["blocked"] and len(result["report"]["placements"]) == 2, "Orbita placement failed")
        return result["reviewID"]

    request = dict(revision=revision, reviewID=plan(profile, "upright"), bodies=pair, spanMM=9,
                   kind="rotating", context="Orbita axle", minimumMM=.32, maximumMM=.58,
                   firstLayerSides=2, samples=2000, seed=41, limitMM=.1, targetPercent=95)

    def study(**options):
        result = doc.call("print_reliability", **(request | options))
        report = result["report"]
        check(result["revision"] == revision, "Print study edited the model")
        check(len(report["candidates"]) == 6 and {c["orientation"] for c in report["candidates"]} == DIRECTIONS,
              "Missing print orientation")
        return report

    def upright(**options):
        return next(c for c in study(**options)["candidates"] if c["orientation"] == "upright")

    original = study()
    near(original["solidGapMM"], .5, 1e-5)
    near(original["nominalGapMM"], original["solidGapMM"])
    check(all(c["risk"] == "unknown" and "lot" not in c for c in original["candidates"]), "Invented print evidence")
    demo = study(demonstration=True)
    check(demo["demonstration"] and all(c.get("lot") and c["plates"] > 0 for c in demo["candidates"]),
          "Missing practice lot or packing data")
    check(fingerprint()["count"] == 0, "Practice data leaked into real observations")
    expect_error(lambda: study(revision=revision+1))
    expect_error(lambda: study(bodies=[pair[0], ids["Sun"]]))
    expect_error(lambda: study(replay=2001))

    # The same print shrinks 1% along each axis. Remove that once from the reference diameters.
    gauge = dict(measuredAxes=[39.6, 39.6, 19.8], measuredOutside=9.96, measuredHole=10.057, footMM=.07)
    sample = fingerprint("append", gauge=gauge)
    for key, expected in [("outsideMM", .06), ("holeMM", -.14), ("xPercent", -1), ("footMM", .07)]:
        near(sample[key]["median"], expected, 1e-8)
    expect_error(lambda: fingerprint("append", gauge=dict(gauge, measuredAxes=[0, 40, 20])))
    csv = ("outsideMM,holeMM,footMM,xPercent,yPercent,zPercent\n"
           "0,0,0,0,0,0\n0.06,-0.14,0.07,-1,-1,-1\n0.02,-0.02,0.05,0,0,0\n")
    expect_error(lambda: fingerprint("append", csv=csv+"0,0,-1,0,0,0"))
    check(fingerprint("append", csv=csv)["count"] == 4 and upright()["risk"] == "unknown",
          "Invalid import partially persisted or insufficient data received a verdict")
    reading = dict(outsideMM=.08, holeMM=-.12, footMM=.06, xPercent=0, yPercent=0, zPercent=0)
    fingerprint("append", readings=[reading])
    check(fingerprint(direction="inverted")["count"] == fingerprint(printer=other)["count"] == 0,
          "Printer evidence crossed a build direction or layer height")
    candidate = upright()
    lot, fix = candidate["lot"], candidate["correction"]
    check(lot["count"] == sum(lot["bins"]) == lot["passed"] + lot["tight"] == 2000, "Inconsistent lot totals")
    failure = lot["selected"]
    check(failure["outcome"] == "tight" and failure["source"] == "coupon", "No failed print to inspect")
    check(0 < fix["deltaMM"] <= .1 and fix["meetsTarget"] and fix["validation"]["passed"] == 2000,
          "Expected a bounded correction to recover tight parts")
    check(upright(firstLayerSides=0)["lot"]["passed"] == 2000, "First-layer penalty applied incorrectly")
    replay = doc.call_with_content("print_reliability", **request, orientation="upright", replay=failure["index"], image=True)
    png = decode_png(replay, strict=True)
    again = next(c for c in replay["structuredContent"]["report"]["candidates"] if c["orientation"] == "upright")
    check(again["lot"] == lot, "Selected sample or distribution changed on replay")

    failed = dict(kind="rotating", context="Orbita axle", nominalGapMM=.5, measuredGapMM=-.02, passed=False)
    ignored = [dict(failed, context="Different axle"), dict(failed, kind="hinge"), dict(failed, nominalGapMM=.4)]
    fingerprint("append", feedback=ignored)
    check(upright()["lot"] == lot, "Unrelated observations changed this fit")
    fingerprint("append", feedback=[failed])
    updated = upright()
    check(updated["trials"] == 1 and updated["successfulTrials"] == 0, "Wrong actual outcomes")
    near(updated["lot"]["lowMM"], -.02, 1e-5)
    expect_error(lambda: fingerprint("clear"))
    expect_error(lambda: fingerprint("clear", confirm=False))
    check(fingerprint()["feedbackCount"] == 4, "An unconfirmed clear deleted history")

    # A second setup has five identical, successful fit trials and no calibration plate.
    passed = dict(failed, passed=True, measuredGapMM=.45)
    fingerprint("append", printer=other, feedback=[passed]*5)
    stale = request["reviewID"]
    request["reviewID"] = plan(other, "upright")
    expect_error(lambda: study(reviewID=stale))
    best = study()["candidates"][0]
    check(best["orientation"] == "upright" and best["risk"] == "favorable" and best["successfulTrials"] == 5,
          "Calibrated orientation did not rank first")
    near(best["lot"]["selected"]["gapMM"], .45, 1e-5)
    check(fingerprint("clear", confirm=True)["count"] == 0 and fingerprint(printer=other)["feedbackCount"] == 5,
          "Confirmed clear crossed printer setups")
    fingerprint("clear", printer=other, confirm=True)
    check(doc.revision == revision and doc.manifest() == manifest, "Print checks changed the original model")
    print(f"Orbita · six directions · replay #{failure['index']} · {lot['passed']}/2000 → 2000/2000 with "
          f"{fix['deltaMM']:+.2f} mm · synthetic readings, feedback isolation, confirmation and stale reviews passed")
    return png


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--png", type=Path, help="Save the synthetic failed print replay to a new PNG")
    args = parser.parse_args()
    with temp_client(args.app, "--mcp-tools", "printing", "--mcp-mode", "headless",
                     name="Orbita print checks", isolate_home=True) as (client, folder):
        check({"maccad_print_reliability", "maccad_printer_fingerprint"} <= client.tool_names(), "Missing printing tools")
        with DocSession.open_copy(client, find_example("303"), folder) as copy:
            image = exercise(copy)
    if args.png:
        with args.png.open("xb") as output:
            output.write(image)
