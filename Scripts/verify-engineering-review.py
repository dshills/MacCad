#!/usr/bin/env python3
"""MOD-123–128. Verify the full review/adjust/confirm loop on a disposable native Falco."""
import statistics
import sys
import time
from pathlib import Path

from maccad_mcp import DocSession, check, decode_png, expect_error, find_example, formula, near, temp_client


def exercise(doc):
    def review(width=None, **args):
        if width is not None:
            args["variation"] = [{"name": "pack_width", "value": width}]
        return doc.edit("engineering_review", **args)

    revision = doc.revision
    base = review(includeStacks=True)
    check(base["physicalClear"] and base["reviewed"] and base["scope"] == "all", "Initial assembly")
    check("pack_width" in base["adjustableParameters"], "Missing editable driver")
    durations, elapsed = [], []
    for i in range(5):
        start = time.perf_counter()
        partial = review(40, affectedOnly=True)
        elapsed.append(1000 * (time.perf_counter() - start))
        durations.append(partial["collisionMilliseconds"])
    print(f"Changed {len(partial['affectedBodyIDs'])} solids, incremental collision median {statistics.median(durations):.2f} ms,"
          f" round trip {statistics.median(elapsed):.2f} ms, {partial['solidProbes']} after probes. Full baseline {base['collisionMilliseconds']:.2f} ms.", flush=True)
    full = review(40, limit=1)
    check(full["scope"] == "all" and full["comparisonComplete"] and full["openCount"] == 2, full["openCount"])
    check(full["nextOffset"] == 1 and not full["physicalClear"], "Expected one more page")
    check(partial["scope"] == "affected" and partial["added"] == full["added"], "Different affected and full pairs")
    one = full["findings"][0]
    two = review(40, offset=1)["findings"][0]
    check(one["bodyIDs"] != two["bodyIDs"], "Repeated page")
    for finding in (one, two):
        near(finding["volumeMM3"], 345.6)
        check("pack_width" in finding["drivers"], "The battery width must be linked to both pairs")
        check(finding["suggestion"] and finding["disposition"] == "open", "Missing advice")
    details = one["inspectClearance"]
    details.pop("document", None)
    content = doc.call_with_content("inspect_clearance", **details)
    near(content["structuredContent"]["overlapMM3"], 345.6)
    if len(sys.argv) > 2:
        Path(sys.argv[2]).write_bytes(decode_png(content, strict=True))
    moved = doc.call("inspect_clearance", **details, translationMM=one["trialSeparation"]["translationMM"])
    check(moved["distanceMM"] > 0, "Trial failed to separate the pair")
    check(doc.revision == revision, "Read-only review mutated the original")
    ids = one["bodyIDs"]
    approve = dict(bodyIDs=ids, action="approve", intent="other", reason="Temporary review test")
    expect_error(lambda: doc.edit("set_interference", **approve))
    plan = doc.preview("edit_parameter", action="set", name="pack_width", formula=formula("40 mm"))
    pending = review(planId=plan["planId"], affectedOnly=True)
    check(pending["added"] == full["added"], "Pending dimensional edit disagrees")
    doc.apply(plan)
    expect_error(lambda: doc.edit("set_interference", revision=revision, **approve))
    doc.edit("set_interference", **approve)
    doc.reopen(compact=True)
    current = review()
    check(current["openCount"] == 1 and not current["physicalClear"] and len(current["approvals"]) == 1,
          "Approval lost or hid a second pair")
    check(doc.edit("check_assembly")["overlapCount"] == 2, "Physical check changed")
    changed = review(40.1, affectedOnly=True)
    check({f["disposition"] for f in changed["findings"]} == {"open", "recheck"}, "Approval leaked to a new width")
    doc.edit("set_interference", bodyIDs=ids[::-1], action="revoke")
    check(review()["openCount"] == 2, "Revocation failed")
    doc.undo()
    check(review()["openCount"] == 1, "Approval undo failed")
    repair = doc.edit("repair_design", requirements=[{"name": "No interference", "assembly": {}}],
                      drivers=[dict(name="pack_width", step=2, decrease=1, increase=0)], maxTrials=2)
    fixed = doc.client.wait_study(doc.id, repair)
    check(fixed.get("termination") == "verifiedEdit", fixed.get("termination", fixed.get("state")))
    near(fixed["edits"][0]["to"], 38)
    corrected = review(studyID=fixed["studyID"], index=fixed["rankedIndices"][0], includeStacks=True)
    check(corrected["physicalClear"] and len(corrected["resolved"]) == 2, "Correction failed")
    doc.run("preview_study", studyID=fixed["studyID"], index=fixed["rankedIndices"][0])
    check(review()["physicalClear"], "Restored assembly differs from its preview")
    doc.save()
    print("Falco Pro II · two 345.6 mm³ overlaps · inspection, approval, undo, expiry and correction passed")


if __name__ == "__main__":
    with temp_client(sys.argv[1], name="Engineering review", isolate_home=True) as (client, folder):
        with DocSession.open_copy(client, find_example("357"), folder) as copy:
            exercise(copy)
