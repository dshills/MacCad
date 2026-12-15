"""Rank five Achernar journals under cold and operating loads using a disposable copy."""
import argparse
import base64
import json
from pathlib import Path
import shutil
import sys
import tempfile
import time

from maccad_mcp import Client


def study(client, package, output):
    doc = client.call("open_document", path=str(package), compact=True)
    revision = doc["revision"]

    def call(tool, **arguments):
        return client.call(tool, document=doc["id"], **arguments)

    model = call("get_model")["manifest"]
    calc = client.call("engineering", calculation="transmission")["calculations"][0]
    inputs = {field["key"]: field["sample"] for field in calc["fields"]}
    diagram = client.call_with_content("engineering", calculation="transmission", inputs=inputs, diagramFraction=1)
    png = base64.b64decode(next(item["data"] for item in diagram["content"] if item["type"] == "image"))
    if not png.startswith(b"\x89PNG\r\n\x1a\n"):
        raise ValueError("Expected the native shaft diagram.")
    del inputs["shaftMM"], inputs["boreMM"]
    cases = dict(bindings={"shaftMM": "journal", "boreMM": "bore"}, costPerKg=10,
                 cases=[dict(name="Operating", inputs=inputs),
                        dict(name="Cold", inputs=dict(inputs, shaftDeltaC=0, boreDeltaC=0))])
    limits = [dict(metric="runningMarginMM", minimum=0.01), dict(metric="equivalentMPa", maximum=120)]
    request = dict(revision=revision, operatingCases=cases, constraints=limits)
    baseline = call("check_design", **request)
    if not baseline["passed"]:
        raise ValueError(f"Baseline failed {baseline}")
    report = call("design_study", axes=[dict(name="journal", values=[39.98, 39.99, 40, 40.01, 40.02])],
                  objective="materialCost", direction="minimize", requirements="saved",
                  tradeoff=dict(metric="peakDeflectionMM", direction="minimize"), **request)
    deadline = time.monotonic() + 180
    while report["state"] == "running" and time.monotonic() < deadline:
        time.sleep(0.1)
        report = call("study_status", studyID=report["studyID"])
    if report["state"] != "completed" or not report["current"]:
        raise ValueError(report.get("error") or "Study did not finish on the current revision.")
    rows = report["rows"]
    for row in rows:
        m = row.get("metrics", {})
        print(row["values"][0], row["status"], m.get("materialCost"), m.get("runningMarginMM"),
              m.get("problems", row.get("error")))
    if report["rankedIndices"] != [0, 1, 2, 3] or rows[4]["status"] != "rejected":
        raise ValueError("Review the journal ranking before preview.")
    if output:
        call("export_study", revision=revision, studyID=report["studyID"], indices=[0, 1, 3],
             path=str(package.parent / "Journal comparison.html"), title="Achernar · loaded spindle")
    plan = call("preview_study", revision=revision, studyID=report["studyID"], index=report["rankedIndices"][0])
    deadline = time.monotonic() + 90
    while plan["status"] == "preparing" and time.monotonic() < deadline:
        time.sleep(0.1)
        plan = call("plan_status")
    if plan["status"] != "ready":
        raise ValueError(plan.get("message") or "Check preview")
    call("apply_plan", planId=plan["planId"], requirements="saved")
    current = call("get_model")["manifest"]
    request["revision"] = current["revision"]
    if not call("check_design", **request)["passed"]:
        raise ValueError("Applied design failed its independent recheck.")
    if output:
        call("save_document")
        proposed = shutil.copytree(package, package.parent / "Proposed.maccad")
    call("history", action="undo", revision=current["revision"])
    if call("get_model")["manifest"]["parameters"] != model["parameters"]:
        raise ValueError("One undo should restore the starting dimensions.")
    call("save_document")
    call("close_document")
    if output:
        output.mkdir()
        (output / "Operating load.png").write_bytes(png)
        (output / "Study.json").write_text(json.dumps(report, indent=2))
        shutil.copytree(proposed, output / package.name)
        shutil.copy2(package.parent / "Journal comparison.html", output)
    print("Verified both operating conditions, the saved rotation check, preview, application and undo.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    parser.add_argument("--output", type=Path, help="New directory for the modified copy, diagram and study")
    args = parser.parse_args()
    if args.output and (args.output.exists() or not args.output.parent.is_dir()):
        parser.error("Enter a new directory in an existing parent.")
    source = Path(__file__).resolve().parents[1] / "Examples/225 Achernar Spindle.maccad"
    with tempfile.TemporaryDirectory() as temp, Client(str(args.executable.resolve()), sys.stderr) as client:
        client.initialize("Achernar transmission study")
        study(client, shutil.copytree(source, Path(temp) / source.name), args.output)
