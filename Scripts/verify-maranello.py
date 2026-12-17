#!/usr/bin/env python3
"""Solve the Maranello spar, compare the grid and replay the best feasible edit on a copy."""
import argparse
import base64
import math
import os
from pathlib import Path
import shutil
import sys
import tempfile
import time

from maccad_mcp import Client

SOURCE = Path(__file__).resolve().parents[1] / "Examples/273 Maranello Grand Prix.maccad"


def verify_drawings(client, path, folder):
    """Exercise the dense-mesh retry with the entire car, including all exploded groups."""
    client.initialize("Maranello drawings")
    doc = client.call("open_document", path=str(path), compact=True)
    assert not doc["rebuildIssues"] and doc["activeBodyCount"] == 895
    ref = dict(document=doc["id"], revision=doc["revision"])
    status = client.call("assembly_drawing", **ref, action="status")
    preview = client.call("assembly_drawing", **ref, action="preview", layout=status["layout"])
    assert not preview["issues"] and preview["sheets"] == 47, preview
    assert len(set(preview["cutBodyIDs"])) == 16
    assert math.isclose(preview["cutPositionMM"], 1328.9, abs_tol=0.001)
    print("Preview", preview["sheets"], "sheets,", len(preview["cutBodyIDs"]), "components cut", flush=True)
    folder = folder.resolve()
    for style in ("assembly", "engineering", "presentation", "partsList", "figure"):
        start = time.monotonic()
        pdf = folder / f"maranello-{style}.pdf"
        if style == "assembly":
            report = client.call("assembly_drawing", **ref, action="export", path=str(pdf))
            assert not report["issues"] and report["sheets"] == preview["sheets"]
            assert report["sections"] == preview["sections"]
        else:
            report = client.call("export_exploded_pdf", **ref, style=style, path=str(pdf))
            assert report["style"] == style
        assert report["revision"] == doc["revision"]
        with pdf.open("rb") as stream:
            assert stream.read(5) == b"%PDF-"
        print(style, pdf.stat().st_size, "bytes", round(time.monotonic() - start, 2), "s", flush=True)
    client.call("close_document", document=doc["id"])


def verify(client, path, images):
    client.initialize("Maranello")
    tools = {t["name"] for t in client.request("tools/list")["result"]["tools"]}
    assert {"maccad_structural", "maccad_optimize_loads", "maccad_suspension"} <= tools

    def load():
        doc = client.call("open_document", path=str(path), compact=True)
        print(doc["activeBodyCount"], "bodies,", doc["featureCount"], "features")
        assert not doc["rebuildIssues"], doc["rebuildIssues"]
        return doc["id"], doc["revision"]

    document, revision = load()
    model = client.call("get_model", document=document)["manifest"]
    spar, = [b["id"] for b in model["bodies"] if b["name"] == "DRS spar"]
    assert {v["name"] for v in model["savedCameraViews"]} >= {"Maranello", "Monza", "Officina", "Scuderia", "Rettifilo"}

    def call(tool, **fields):
        return client.call(tool, document=document, revision=revision, **fields)

    def solve(field, fraction=1):
        raw = client.call_with_content("structural", document=document, revision=revision, body=spar, axis="x",
                                       fixed="min", forceN=[0, 0, -500], material="aluminum", divisions=24,
                                       field=field, fraction=fraction, image=True)
        png = base64.b64decode(raw["content"][1]["data"])
        assert png.startswith(b"\x89PNG")
        if images and fraction == 1:
            (images / f"273-{field}.png").write_bytes(png)
        return raw["structuredContent"]

    before = solve("displacement")
    assert math.isclose(before["volumeMM3"], 288000)
    assert math.isclose(before["maxStressMPa"], 15.02, abs_tol=0.02)
    assert math.isclose(before["maxDisplacementMM"], 0.347, abs_tol=0.001)
    assert math.isclose(before["reactionN"][2], 500, abs_tol=0.001)
    doubled = call("structural", body=spar, axis="x", fixed="min", forceN=[0, 0, -1000], divisions=24)
    for key in ("maxDisplacementMM", "maxStressMPa"):
        assert math.isclose(doubled[key], 2 * before[key], rel_tol=1e-6)
    solve("stress", 0.5)
    solve("safety")
    print("Spar", before["maxStressMPa"], before["maxDisplacementMM"], before["minSafetyFactor"])
    pose = call("suspension", action="pose", positive=25, negative=25)
    print("Moving bodies", len(pose["poses"]), "roll height", pose["geometry"]["rollHeightMM"])
    assert math.isclose(pose["geometry"]["rollHeightMM"], 38.043, abs_tol=0.01)
    tire, = [b["id"] for b in model["bodies"] if b["name"] == "R · racing slick"]
    profile, = [f["id"] for f in model["features"] if f["name"] == "Carbon endplate"
                and f["parameters"]["planeOffset"] > 0]
    plate, = [f["outputs"][0]["bodyId"] for f in model["features"]
              if f["outputs"] and any(i.get("featureId") == profile for i in f["inputs"])]
    check = call("suspension", action="continuous", count=21, travel=25, clearanceMM=25, pair=[tire, plate])
    assert check["continuous"]["status"] == "clear", check["continuous"]
    grid = dict(body=spar, drivers=[dict(name="spar_width", low=30, high=50, steps=5),
                                    dict(name="spar_height", low=22.5, high=37.5, steps=5)],
                loadsN=[[0, 0, -500], [0, 250, 0]], divisions=24, minSafetyFactor=2,
                maxDeflectionMM=0.5, massWeight=0.8)
    result = client.call_with_content("optimize_loads", document=document, revision=revision, image=True, **grid)
    chart = base64.b64decode(result["content"][1]["data"])
    assert chart.startswith(b"\x89PNG")
    if images:
        (images / "273-comparison.png").write_bytes(chart)
    report = result["structuredContent"]
    print("Feasible", report["feasible"], "out of", len(report["rows"]), report["rows"][0])
    assert report["feasible"] == 17 and len(report["rows"]) == 25
    first = report["rows"][0]
    assert first["pareto"] and first["id"] == report["bestIndex"]
    assert first["dimensions"] == [30, 33.75]
    assert math.isclose(first["reading"]["massG"], 656.1, abs_tol=0.01)
    assert math.isclose(report["baseline"]["massG"], 777.6, abs_tol=0.01)
    assert all(r["safetyFactor"] >= 2 and r["displacementMM"] <= 0.5 for r in first["reading"]["cases"])
    assert client.call("get_model", document=document)["manifest"] == model
    preview = call("optimize_loads", previewIndex=first["id"], **grid)
    deadline = time.monotonic() + 120
    while time.monotonic() < deadline:
        plan = client.call("plan_status", document=document, compact=True)
        if plan["status"] != "preparing":
            break
        time.sleep(0.1)
    assert plan["status"] == "ready", plan
    assert plan["planId"] == preview["planId"]
    revision = client.call("apply_plan", document=document, planId=plan["planId"], allowedBodyIDs=[spar])["revision"]
    client.call("save_document", document=document)
    client.call("close_document", document=document)
    document, revision = load()
    final = call("structural", body=spar, axis="x", fixed="min", forceN=grid["loadsN"][0], divisions=24)
    assert math.isclose(final["volumeMM3"] * 0.0027, first["reading"]["massG"], rel_tol=1e-6)
    assert math.isclose(final["maxDisplacementMM"], first["reading"]["cases"][0]["displacementMM"], rel_tol=1e-5)
    print("Verified after reopening", final["volumeMM3"], "mm³,", final["maxDisplacementMM"], "mm")
    client.call("close_document", document=document)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    parser.add_argument("--model", type=Path, default=SOURCE)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--drawings", type=Path, help="Check assembly exports instead of loads and write PDFs to an empty folder")
    mode.add_argument("--images", type=Path, help="Existing folder for the load maps and comparison PNG")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as temp:
        copy = shutil.copytree(args.model, Path(temp) / args.model.name)
        env = dict(os.environ, HOME=temp, CFFIXED_USER_HOME=temp, MACCAD_BACKGROUND_TESTS="1")
        catalog = "drawings" if args.drawings else "motion"
        with Client(str(args.executable.resolve()), sys.stderr, "--mcp-tools", catalog, env=env, timeout=420) as client:
            if args.drawings:
                verify_drawings(client, copy, args.drawings)
            else:
                verify(client, copy, args.images)
