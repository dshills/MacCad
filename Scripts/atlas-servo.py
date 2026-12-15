#!/usr/bin/env python3
"""Preview the Atlas servo change. Only --output saves a new copy and PDF."""

import argparse
import json
from pathlib import Path
import shutil
import sys
import tempfile
import time

from maccad_mcp import Client


SOURCE = Path(__file__).resolve().parents[1] / "Examples" / "238 Atlas Rotary Indexer.maccad"
CHANGE = {"servo_diameter": 16, "servo_flange": 60, "servo_pitch": 48}


def preview(client, copy, output):
    opened = client.call("open_document", path=str(copy), compact=True)
    revision = opened["revision"]

    def call(tool, **options):
        return client.call(tool, document=opened["id"], **options)

    manifest = call("get_model")["manifest"]
    parameters = manifest["parameters"]
    old = {}
    for item in parameters:
        if item["name"] in CHANGE:
            old[item["name"]] = item["formula"]["text"]
            item["formula"]["text"] = f'{CHANGE[item["name"]]} mm'
    if old.keys() != CHANGE.keys():
        raise ValueError("Atlas servo dimensions are missing.")
    groups = call("exploded_view", action="status")["groups"]
    servo = next(group for group in groups if group["name"] == "Servo")
    shaft = next(b for b in manifest["bodies"] if b["name"] == "Motor journal")
    step = dict(command="maccad_set_parameters", arguments=dict(parameters=parameters))
    plan = call("preview_plan", revision=revision, steps=[step])
    context = dict(revision=revision, planId=plan["planId"])
    deadline = time.monotonic() + 180
    while plan["status"] == "preparing" and time.monotonic() < deadline:
        time.sleep(0.1)
        plan = call("plan_status")
    if plan["status"] != "ready":
        raise RuntimeError(plan.get("message") or "Preview did not finish.")
    checks = call("verify_design", requirements="saved", **context)
    contacts = call("check_assembly", **context)
    pull = call("plan_removal", bodyIDs=servo["bodyIDs"] + [shaft["id"]], directions=["-x"], **context)
    print(json.dumps(dict(original=old, proposedMM=CHANGE, gapsMM=[r["metrics"].get("gapMM") for r in checks["results"]],
                          requirementsPassed=checks["passed"], bodyCount=contacts["bodyCount"],
                          pairs=contacts["scopePairCount"], overlaps=contacts["overlapCount"],
                          assemblyPassed=contacts["passed"], withdrawal=pull["status"], travelMM=pull["travelMM"]), indent=2))
    if not (checks["passed"] and contacts["passed"] and pull["passed"]):
        raise ValueError("The preview failed a check.")
    if output:
        changed = call("apply_plan", planId=context["planId"], requirements="saved")
        pdf = copy.parent / "Atlas servo change.pdf"
        drawing = call("assembly_drawing", action="export", revision=changed["revision"], path=str(pdf))
        if drawing["issues"] or [s["cutPositionMM"] for s in drawing["sections"]] != [0, -68.65]:
            raise ValueError("Inspect the drawing layout and both section centers.")
        call("save_document")
        call("close_document")
        output.mkdir()
        shutil.copytree(copy, output / copy.name)
        shutil.copy2(pdf, output / pdf.name)
        print(f'Saved the revised model and {drawing["sheets"]} sheets in {output}')
    else:
        call("cancel_plan", planId=context["planId"])
        call("close_document")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path, help="Path to the MacCad executable inside the app bundle")
    parser.add_argument("--output", type=Path, help="Apply to a copy and write to a new directory")
    args = parser.parse_args()
    if args.output and (args.output.exists() or not args.output.parent.is_dir()):
        parser.error("Choose an unused output directory name in an existing folder.")
    with tempfile.TemporaryDirectory(prefix="atlas-servo-") as work:
        model = Path(work) / "Atlas servo change.maccad"
        shutil.copytree(SOURCE, model)
        client = Client(str(args.executable.resolve()), sys.stderr, timeout=240)
        try:
            client.initialize("Atlas servo change")
            preview(client, model, args.output)
        finally:
            client.close()


if __name__ == "__main__":
    main()
