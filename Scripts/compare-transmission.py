"""Rank five Achernar journals under cold and operating loads using a disposable copy."""
import argparse
import json
from pathlib import Path
import shutil

from maccad_mcp import DocSession, EXAMPLES, decode_png, temp_client


def study(client, package, output):
    with DocSession.open(client, package, compact=True) as s:
        model = s.manifest()
        calc = client.call("engineering", calculation="transmission")["calculations"][0]
        inputs = {field["key"]: field["sample"] for field in calc["fields"]}
        png = decode_png(client.call_with_content("engineering", calculation="transmission", inputs=inputs, diagramFraction=1),
                         strict=True)
        del inputs["shaftMM"], inputs["boreMM"]
        cases = dict(bindings={"shaftMM": "journal", "boreMM": "bore"}, costPerKg=10,
                     cases=[dict(name="Operating", inputs=inputs),
                            dict(name="Cold", inputs=dict(inputs, shaftDeltaC=0, boreDeltaC=0))])
        limits = [dict(metric="runningMarginMM", minimum=0.01), dict(metric="equivalentMPa", maximum=120)]
        request = dict(operatingCases=cases, constraints=limits)
        baseline = s.edit("check_design", **request)
        if not baseline["passed"]:
            raise ValueError(f"Baseline failed {baseline}")
        started = s.edit("design_study", axes=[dict(name="journal", values=[39.98, 39.99, 40, 40.01, 40.02])],
                         objective="materialCost", direction="minimize", requirements="saved",
                         tradeoff=dict(metric="peakDeflectionMM", direction="minimize"), **request)
        report = client.wait_study(s.id, started, timeout=180, interval=0.1)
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
            s.edit("export_study", studyID=report["studyID"], indices=[0, 1, 3],
                   path=str(package.parent / "Journal comparison.html"), title="Achernar · loaded spindle")
        plan = s.preview("preview_study", timeout=90, interval=0.1, studyID=report["studyID"], index=report["rankedIndices"][0])
        s.apply(plan, requirements="saved")
        if not s.edit("check_design", **request)["passed"]:
            raise ValueError("Applied design failed its independent recheck.")
        if output:
            s.save()
            proposed = shutil.copytree(package, package.parent / "Proposed.maccad")
        s.undo()
        if s.manifest()["parameters"] != model["parameters"]:
            raise ValueError("One undo should restore the starting dimensions.")
        s.save()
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
    source = EXAMPLES / "225 Achernar Spindle.maccad"
    with temp_client(args.executable, name="Achernar transmission study", timeout=60) as (client, temp):
        study(client, shutil.copytree(source, temp / source.name), args.output)
