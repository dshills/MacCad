#!/usr/bin/env python3
"""MOD-172 / SCOPE-03. Exercise production studies on an isolated Veloce copy via stdio."""
import argparse
from pathlib import Path

import maccad
from maccad_mcp import DocSession, check, decode_png, expect_error, find_example, near, temp_client


def verify_options(doc, revision, name, run):
    criteria = dict(optimize=True, processes=[dict(weight=3), dict(weight=1, locked=True)],
                    targetMM=[-.006, .014], targetYield=99, shiftLimitMM=.005)
    report = run(**criteria)
    options = report["options"]
    check(1 <= len(options) <= 3 and options[0]["meetsTarget"], "No validated 99% option")
    for option in options:
        outer, inner = option["change"]["scale"]
        shift, fixed = option["change"]["shiftMM"]
        check(inner == 1 and fixed == 0 and abs(shift) <= .005, "Lock or adjustment budget violated")
        near(option["relativeCost"], (3/outer + 1)/4, 1e-10)
        near(option["proposedTerms"][0]["deviationsMM"][1], .015*outer, 1e-10)
        check(option["validationSeed"] != 29, "Optimizer reused baseline draws")
        accepted = option["validation"]["confidence95Percent"][0] >= 99
        check(option["meetsTarget"] == accepted, "Validation must use the lower yield bound")
    check(options[0]["validation"]["passed"] > report["baseline"]["passed"], "No yield improvement")
    def render(**extra):
        result = doc.call_with_content("production_run", revision=revision, name=name,
                                       image=True, **criteria, **extra)
        check(result["structuredContent"]["report"] == report, "Rendering changed validation results")
        return decode_png(result, strict=True)
    check(render(option=1) != render(), "The candidate image repeated the baseline")
    expect_error(lambda: run(**criteria, option=1, replay=1))


def exercise(doc):
    manifest, revision = doc.manifest(), doc.revision
    name = "Matched spacers"
    chain = manifest["toleranceStudies"][name]
    ids = {b["name"]: b["id"] for b in manifest["bodies"]}

    def run(**options):
        result = doc.call("production_run", revision=revision, name=name, **options)
        check(result["revision"] == revision, "Analysis changed the document revision")
        return result["report"]

    base = run()["baseline"]
    check(base["samples"] == sum(base["bins"]) == sum(base["counts"].values()) == 10000, "Incorrect lot count")
    near(base["yieldPercent"], 94.22, 1)
    near(base["sigmaMM"], .00025**.5/3, .00016)
    near(base["envelopeMM"][0], -.020, 1e-8)
    near(base["envelopeMM"][1], .020, 1e-8)
    check(not base["worstCasePass"], "A high estimated yield must not hide out-of-limit stacks")
    check(base == run()["baseline"], "Seeded lot did not repeat")
    draft = doc.edit("production_run", **chain)["report"]["baseline"]
    check(base == draft, "The saved and equivalent draft studies disagree")
    failure = next(u for u in base["examples"] if u["outcome"] == "below")
    content = doc.call_with_content("production_run", revision=revision, name=name, replay=failure["index"],
                                    image=True, exaggeration=100)
    png = decode_png(content, strict=True)
    replay = content["structuredContent"]["report"]["baseline"]
    check(failure in replay["examples"], "The low unit changed during replay")
    near(failure["peakPreloadN"], -failure["coldMM"] * 2000, 1e-7)

    # Paired rows always cancel although neither column has zero variance.
    csv = "Outer,Inner\n0.003,0.003\n-0.002,-0.002\n0.002,0.002\n"
    measured = dict(measurementsCSV=csv, processes=[dict(column="Outer"), dict(column="Inner")])
    export = doc.edit("production_run", name=name, precisionPP=.4, optimize=True, includeRecipe=True, **measured)
    report = export["report"]
    recipe = export["recipeJSON"]
    restored = doc.edit("production_run", recipeJSON=recipe)
    check(restored["report"] == report and "recipeJSON" not in restored, "Native recipe round trip changed the study")
    expect_error(lambda: run(recipeJSON=recipe))
    check(not report["options"], "Measured terms should stay fixed")
    paired = report["baseline"]
    check(report["rowCount"] == 3 and report["measurements"][0]["sampleSigmaMM"] > 0, "Missing shop measurements")
    near(paired["sigmaMM"], 0, 1e-10)
    low, high = paired["confidence95Percent"]
    check(paired["precisionReached"] and paired["passed"] == paired["samples"] < 10000 and
          low < high == 100 and high-low <= .8, "Perfect sample should stop early with a nonzero uncertainty")
    hot = run(measurementsCSV=csv, processes=[dict(column="Outer"), dict(column="Inner", ppmPerC=12)],
              temperatureChangeC=50, precisionPP=.001, replay=317)["baseline"]
    check(hot["counts"] == {"thermal": 10000} and not hot["precisionReached"], "Thermal failure or precision budget lost")
    unit = next(u for u in hot["examples"] if u["index"] == 317)
    actual = [.003, -.002, .002][unit["row"] - 1]
    near(unit["hotMM"], -(24+actual)*12e-6*50, 1e-8)

    # 25 μm nominal gland clearance. Adding a 20 μm limit catches assemblies
    # that meet the ±10 μm spacer specification but close this gap too far.
    motion = dict(bodyIDs=[ids["Nose deflector"], ids["Labyrinth gland"]],
                  start=0, end=1, samples=9, minimumClearanceMM=.020)
    swept = run(motion=motion)
    envelope = swept["motion"]
    check(len(envelope["samples"]) == 9 and envelope["coverage"] == "sampledOnly", "Incorrect motion scope")
    near(envelope["minimumGapMM"], .025, 1e-6)
    check(not envelope["hasOverlap"], "Nominal deflector overlaps the gland")
    pose = doc.edit("inspect_clearance", **envelope["criticalInspection"])
    near(pose["distanceMM"], envelope["minimumGapMM"], 1e-6)
    moving = swept["baseline"]
    check(moving["passed"] + moving["counts"]["clearance"] == base["passed"], "Wrong motion reject count")
    short = next(u for u in moving["examples"] if u["outcome"] == "clearance")
    near(short["minimumGapMM"], .025 + short["coldMM"], 1e-6)
    check(short["minimumGapMM"] < .020, "Replay did not violate the required clearance")

    verify_options(doc, revision, name, run)
    expect_error(lambda: doc.edit("production_run"))
    expect_error(lambda: doc.call("production_run", name=name, revision=revision + 1))
    for invalid in [dict(terms=chain["terms"]), dict(replay=10001), dict(processes=[{}, {}, {}]),
                    dict(processes=[dict(column="Outer"), {}]), dict(measurementsCSV=csv),
                    dict(motion=motion | {"end": 2}), dict(motion=motion | {"bodyIDs": [ids["Outer spacer"]] * 2})]:
        expect_error(lambda: run(**invalid))
    check(doc.manifest() == manifest and doc.revision == revision, "Production analysis modified Veloce")
    editor = maccad.Document(doc)
    editor.apply(editor.preview(gap=.050))
    revised = doc.edit("production_run", name=name, motion=motion, optimize=True,
                       processes=[dict(weight=3), dict(locked=True)], targetYield=99)["report"]
    near(revised["motion"]["minimumGapMM"], .050, 1e-6)
    check(revised["baseline"]["passed"] == base["passed"], "Wider gap should recover all motion rejects")
    plan = revised["options"][0]
    check(plan["meetsTarget"] and plan["change"]["scale"] == [.5, 1], "Unexpected precision budget")
    check(not plan["validation"]["worstCasePass"], "Validated sample must still show the dimensional risk")
    doc.undo()
    doc.reopen(compact=True)
    restored = doc.edit("production_run", name=name, motion=motion)["report"]
    check(restored["baseline"] == moving, "Undo did not restore the original lot")
    print(f"Veloce · {base['yieldPercent']:.2f}% predicted yield · {moving['counts']['clearance']} extra rejects "
          f"at 20 μm · replay #{failure['index']} · analysis read-only · 50 μm gap recovered all extra rejects · "
          f"outer ±7.5 μm validated {plan['validation']['passed']} of {plan['validation']['samples']} · Undo and reopen verified")
    return png


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--model", type=Path, help="Alternative Veloce package")
    parser.add_argument("--png", type=Path, help="Save the representative low unit as a new PNG")
    args = parser.parse_args()
    with temp_client(args.app, "--mcp-mode", "headless", name="Veloce production", isolate_home=True) as (client, folder):
        check("maccad_production_run" in client.tool_names(), "Missing production_run in tools/list")
        with DocSession.open_copy(client, args.model or find_example("386"), folder) as copy:
            image = exercise(copy)
    if args.png:
        with args.png.open("xb") as output:
            output.write(image)
