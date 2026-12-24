#!/usr/bin/env python3
"""MOD-125. Check measured lengths, endplay, sensitivity, seeded yield and preload on Leonardo."""
import sys
from pathlib import Path

from maccad_mcp import DocSession, check, decode_png, expect_error, find_example, near, param, temp_client


def exercise(doc):
    terms = []
    for name, sign, delta in [("Front inner race", "add", .015), ("Front outer race", "subtract", .005)]:
        body = next(b["id"] for b in doc.manifest()["bodies"] if b["name"] == name)
        planes = doc.edit("precision", body=body)["planes"]
        ends = [next(p["id"] for p in planes if abs(p["direction"][1]) > .9999 and
                     abs(p["centerMM"][1] - y) < 1e-5) for y in (-18, 0)]
        terms.append(dict(body=body, firstFace=ends[0], secondFace=ends[1], direction=sign, deviationsMM=[-delta, delta]))
    revision = doc.revision
    args = dict(targetMM=[-.01, .01], stiffnessNPerMM=2000, seed=29, samples=10000)
    content = doc.call_with_content("stack_analysis", revision=revision, terms=terms, image=True, **args)
    image = decode_png(content, strict=True)
    report = content["structuredContent"]["report"]
    for span in report["spans"]:
        near(span["lengthMM"], 18)
    near(report["worstCaseMM"][0], -.02)
    near(report["worstCaseMM"][1], .02)
    near(report["endplayMM"][1], .02)
    near(report["preloadN"][1], 40)
    near(report["contributors"][0]["variancePercent"], 90)
    near(report["toleranceScale"], .5)
    check(doc.edit("stack_analysis", terms=terms, **args)["report"] == report, "Seed was not repeatable")
    expect_error(lambda: doc.edit("stack_analysis", terms=terms[:1] * 2, **args))
    expect_error(lambda: doc.edit("stack_analysis", terms=[terms[0], terms[1] | {"firstFace": "missing"}], **args))
    for term, delta in zip(terms, [.0075, .0025]):
        term["deviationsMM"] = [-delta, delta]
    revised = doc.edit("stack_analysis", terms=terms, distribution="uniform", **args)["report"]
    check(revised["worstCasePass"] and revised["simulatedYieldPercent"] == 100, revised)
    check(doc.revision == revision, "The study edited the spindle")
    grouped = [term | {"processGroup": "Fixture"} for term in terms]
    saved = doc.edit("tolerance_studies", action="save", name="Matched races", terms=grouped, **args)
    shared = saved["report"]
    near(shared["sigmaMM"], .005 / 3, 1e-10)
    near(shared["normalCpk"], 2, 1e-8)
    check(shared["processCount"] == 1 and shared["independentSigmaMM"] > shared["sigmaMM"], shared)
    doc.reopen()
    check("Matched races" in doc.edit("stack_analysis")["studies"], "Missing saved study")
    check(doc.edit("stack_analysis", name="Matched races")["report"] == shared, "Saved stack changed")
    revision = doc.revision
    review = doc.edit("engineering_review", includeStacks=True)
    summary, = review["stacks"]
    check(summary["name"] == "Matched races" and "unverified" not in summary, summary)
    for key in ("nominalMM", "worstCaseMM", "worstCasePass", "simulatedYieldPercent", "centerCorrectionMM", "toleranceScale"):
        check(summary[key] == shared[key], f"Engineering review mismatch for {key}")
    check(doc.revision == revision, "Engineering review mutated the saved study")
    doc.edit("set_parameters", parameters=[param("bearing_width", 22)])
    wider = doc.edit("stack_analysis", name="Matched races")["report"]
    for span in wider["spans"]:
        near(span["lengthMM"], 22, 1e-8)
    near(wider["nominalMM"], 0, 1e-8)
    doc.undo()
    check(doc.edit("stack_analysis", name="Matched races")["report"] == shared, "Undo lost the original face pair")
    expect_error(lambda: doc.edit("stack_analysis", name="Matched races", terms=terms))
    expect_error(lambda: doc.edit("tolerance_studies", action="save", name="Invalid",
                                 terms=[grouped[0], grouped[1] | {"distribution": "uniform"}], **args))
    doc.edit("tolerance_studies", action="remove", name="Matched races")
    check(not doc.edit("stack_analysis")["studies"], "Stack was not removed")
    doc.undo()
    check(doc.edit("stack_analysis", name="Matched races")["report"] == shared, "Undo lost the study")
    doc.save()
    if len(sys.argv) > 2:
        Path(sys.argv[2]).write_bytes(image)
    print(f"Leonardo · ±0.020 mm · 0–40 N · {report['simulatedYieldPercent']:.2f}% within limits · revised ±0.010 mm")


if __name__ == "__main__":
    with temp_client(sys.argv[1], name="Axial stack", isolate_home=True) as (client, folder):
        with DocSession.open_copy(client, find_example("291"), folder) as copy:
            exercise(copy)
