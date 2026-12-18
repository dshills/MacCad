#!/usr/bin/env python3
"""Preview the Atlas servo change. Only --output saves a new copy and PDF."""

import argparse
import json
from pathlib import Path
import shutil

from maccad_mcp import DocSession, EXAMPLES, step, temp_client

SOURCE = EXAMPLES / "238 Atlas Rotary Indexer.maccad"
CHANGE = {"servo_diameter": 16, "servo_flange": 60, "servo_pitch": 48}


def preview(client, copy, output):
    with DocSession.open(client, copy, compact=True) as s:
        manifest = s.manifest()
        parameters = manifest["parameters"]
        old = {}
        for item in parameters:
            if item["name"] in CHANGE:
                old[item["name"]] = item["formula"]["text"]
                item["formula"]["text"] = f'{CHANGE[item["name"]]} mm'
        if old.keys() != CHANGE.keys():
            raise ValueError("Atlas servo dimensions are missing.")
        groups = s.call("exploded_view", action="status")["groups"]
        servo = next(group for group in groups if group["name"] == "Servo")
        shaft = next(b for b in manifest["bodies"] if b["name"] == "Motor journal")
        plan = s.preview("preview_plan", timeout=180, interval=0.1, steps=[step("set_parameters", parameters=parameters)])
        context = dict(revision=s.revision, planId=plan["planId"])
        checks = s.call("verify_design", requirements="saved", **context)
        contacts = s.call("check_assembly", **context)
        pull = s.call("plan_removal", bodyIDs=servo["bodyIDs"] + [shaft["id"]], directions=["-x"], **context)
        print(json.dumps(dict(original=old, proposedMM=CHANGE, gapsMM=[r["metrics"].get("gapMM") for r in checks["results"]],
                              requirementsPassed=checks["passed"], bodyCount=contacts["bodyCount"],
                              pairs=contacts["scopePairCount"], overlaps=contacts["overlapCount"],
                              assemblyPassed=contacts["passed"], withdrawal=pull["status"], travelMM=pull["travelMM"]), indent=2))
        if not (checks["passed"] and contacts["passed"] and pull["passed"]):
            raise ValueError("The preview failed a check.")
        if output:
            s.apply(plan, requirements="saved")
            pdf = copy.parent / "Atlas servo change.pdf"
            drawing = s.edit("assembly_drawing", action="export", path=str(pdf))
            if drawing["issues"] or [sec["cutPositionMM"] for sec in drawing["sections"]] != [0, -68.65]:
                raise ValueError("Inspect the drawing layout and both section centers.")
            s.save()
            s.close()
            output.mkdir()
            shutil.copytree(copy, output / copy.name)
            shutil.copy2(pdf, output / pdf.name)
            print(f'Saved the revised model and {drawing["sheets"]} sheets in {output}')
        else:
            s.cancel(plan)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path, help="Path to the MacCad executable inside the app bundle")
    parser.add_argument("--output", type=Path, help="Apply to a copy and write to a new directory")
    args = parser.parse_args()
    if args.output and (args.output.exists() or not args.output.parent.is_dir()):
        parser.error("Choose an unused output directory name in an existing folder.")
    with temp_client(args.executable, name="Atlas servo change", timeout=240, prefix="atlas-servo-") as (client, work):
        model = shutil.copytree(SOURCE, work / "Atlas servo change.maccad")
        preview(client, model, args.output)


if __name__ == "__main__":
    main()
