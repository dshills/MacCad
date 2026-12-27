"""SCR-01..06. Run against a local MacCad.app. Only disposable copies are modified."""
from pathlib import Path
import json
import math
import sys
import tempfile
import time

import maccad as cad
from maccad_mcp import DocSession, check, expect_error, temp_client

example = Path(__file__).resolve().parents[1] / "Examples/384 Fabrica.maccad"
tool = "script_studio"
script_source = """from maccad import *
@feature("Bush")
def bush(bore=10):
    Cylinder(24, 20, bore=bore, name="Bush")
bush()"""


def positions(package):
    history = json.loads((package / "manifest.json").read_text())["features"]
    return {f["name"]: (f["id"], [station["point"][0] for station in
            f["parameters"]["path"]["_0"]["stations"]]) for f in history if f["name"].endswith(" · axis")}


def inspect(doc):
    survey = doc.edit("check_assembly", limit=20)
    check(survey["complete"] and not survey["overlapCount"], str(survey)[:400])
    print("Complete static assembly check, zero overlaps", flush=True)


def measure_machine(doc):
    # SCR-06. Measure before any other study can warm the per-body cache.
    # The uniform density is a repeatable test input, not a material schedule.
    start = time.perf_counter()
    result = doc.edit("measure", kind="mass", visible=True, densityKgM3=2700)
    elapsed = time.perf_counter() - start
    check(result["bodyCount"] == len(set(result["bodyIDs"])) == 996, "Incomplete mass selection")
    expected = {
        "volumeMM3": 242810825.940162,
        "surfaceAreaMM2": 23722621.701953,
        "massKg": 655.5892300384,
        "centroidMM": [182.712668024, 9.740404170, -306.563229045],
        "inertiaDiagonalKgM2": [58.435524172, 166.396030792, 130.088409830],
        "inertiaOffDiagonalKgM2": [-1.193168938, 16.250625895, -3.491144114],
    }
    for key, target in expected.items():
        actual = result[key]
        if isinstance(target, list):
            check(len(actual) == len(target), f"Unexpected {key} length")
            pairs = zip(actual, target)
        else:
            pairs = [(actual, target)]
        check(all(math.isclose(x, y, rel_tol=1e-9, abs_tol=1e-9) for x, y in pairs),
              f"Unexpected {key} for Fabrica: {actual}")
    print(f"Verified all 996 bodies, uniform-density mass and inertia in {elapsed:.3f} s", flush=True)


def exercise(client, folder):
    check("maccad_script_studio" in client.tool_names(), "Missing script catalog")
    with DocSession.new(client) as doc:
        doc.edit(tool, action="record")
        sketch = doc.edit("create_sketch", plane="XY", shape="rectangle", width=30, height=20)
        doc.edit("extrude", sketch=sketch["feature"]["id"], distance=4)
        macro = doc.edit(tool, action="stop")["source"]
        doc.save(folder / "Stock.maccad")
    with DocSession.new(client) as doc:
        result = doc.edit(tool, action="preview", source=macro, values=[dict(name="distance_2", value=7)])
        check(result["canApply"], result["status"])
        check(abs(result["report"]["current"]["volumeMM3"] - 4200) < 1e-5, "Bad replay")
        doc.edit(tool, action="cancel")
        print("Recorded 4 mm stock and replayed at 7 mm", flush=True)
    with DocSession.open_copy(client, example, folder) as doc:
        check(not doc.opened["rebuildIssues"], "Initial rebuild failed")
        original = doc.edit(tool, action="document")
        check(original["source"] == (example.parent / "scripts/384-fabrica.py").read_text(), "Generator drift")
        print("Opened", doc.opened["activeBodyCount"], "active bodies", flush=True)
        measure_machine(doc)
        inspect(doc)
        args = dict(action="preview", values=[dict(name="centers", value=900), dict(name="finish", value=2)])
        preview = doc.call_with_content(tool, revision=doc.revision, includeImage=True, **args)
        review = preview["structuredContent"]
        print(review["status"], flush=True)
        check(review["canApply"] and len(review["controls"]) == 12, str(review)[:320])
        check(len([i for i in preview["content"] if i["type"] == "image"]) == 2, "Missing comparison")
        revision = doc.revision
        doc.edit(tool, action="apply", reviewID=review["reviewID"])
        check(doc.revision == revision + 1, "Expected one undo step")
        expect_error(lambda: doc.call(tool, action="apply", reviewID=review["reviewID"], revision=revision))
        inspect(doc)
        result = doc.reopen(compact=True)
        check(not result["rebuildIssues"], "Reopen failed")
        prior, current = positions(example), positions(doc.path)
        for name, first, last in [("Headstock plinth", 0, 0), ("Saddle", 58.9, 58.9),
                                  ("Tailstock foot", 190, 190), ("Trapezoidal screw core", 0, 190)]:
            key = name + " · axis"
            old_id, a = prior[key]
            new_id, b = current[key]
            check(old_id == new_id and abs(b[0]-a[0]-first) < 1e-6 and abs(b[-1]-a[-1]-last) < 1e-6,
                  f"Unexpected {name} coordinates {a} to {b}")
        print("Headstock fixed, saddle +58.9, tailstock +190 and screw length +190 mm", flush=True)
        saved = doc.edit(tool, action="document")
        check(saved["values"] == {"centers": 900, "finish": 2}, "Inputs lost")
        print("Reopened", result["activeBodyCount"], "active bodies with", saved["values"], flush=True)
    with DocSession.new(client) as doc:
        paths = doc.edit(tool, action="status")["interpreters"]
        expect_error(lambda: doc.edit(tool, action="interpreter", python="/tmp/not-an-installation"))
        for path in reversed(paths):
            doc.edit(tool, action="interpreter", python=path)
            result = doc.edit(tool, action="preview", source=script_source)
            check(result["canApply"] and result["python"] == path, result["status"])
            print("Verified", path, result["pythonVersion"])
        script = script_source
        doc.edit(tool, action="install", name="Turning bush", source=script)
        loaded = doc.edit(tool, action="load", name="Turning bush")
        check(loaded["source"] == script, "Tool source changed")
        doc.edit(tool, action="remove", name="Turning bush")
        proposal = doc.edit(tool, action="preview")
        check(proposal["canApply"], str(proposal)[:400])
        key = proposal["controls"][0]["name"]
        rows = doc.edit(tool, action="study", driver=key, samples=[8,10,12])["samples"]
        check(all(row["valid"] for row in rows), str(rows))
        best = min(rows, key=lambda row: row["summary"]["volumeMM3"])
        check(best["value"] == 12, "Expected the largest bore to use least stock")
        proposal = doc.edit(tool, action="preview", values=[dict(name=key, value=best["value"])])
        doc.edit(tool, action="apply", reviewID=proposal["reviewID"])
        path = folder / "Bush.maccad"
        doc.save(path)
        job = doc.edit(tool, action="batch", files=[str(path)], destination=str(folder),
                       formats=["step", "stl", "pdf", "png", "report"])["results"][0]
        check(job["success"] and len(job["outputs"]) == 5, str(job))
        for output in job["outputs"]:
            check(Path(output).stat().st_size > 0, output)
        print("Selected 12 mm bore by volume. Verified all five exports.")


if __name__ == "__main__":
    with temp_client(sys.argv[1], "--mcp-mode", "headless", name="Fabrica", isolate_home=True) as session:
        exercise(*session)
    with tempfile.TemporaryDirectory() as work, cad.document(app=sys.argv[1]) as doc:
        root = Path(work)
        doc.preview(script_source)
        rows = doc.study("bore", [8, 10, 12])
        best = min((r for r in rows if r["valid"]), key=lambda row: row["summary"]["volumeMM3"])
        doc.apply(doc.preview(bore=best["value"]))
        doc.export(root / "Bush.step")
        doc.save(root / "Bush.maccad")
        check((root / "Bush.step").stat().st_size and (root / "Bush.maccad/manifest.json").exists(), "Missing output")
        print("Python session exported STEP and editable package")
