#!/usr/bin/env python3
"""Rebuild Portofino, pose the helm and drivetrain, fair the crown, and widen a copy."""
import argparse
import json
import math
from pathlib import Path
import shutil
import sys
import tempfile
import time

from maccad_mcp import Client

ROOT = Path(__file__).resolve().parents[1]
MODEL = ROOT / "Examples/278 Portofino Runabout.maccad"


def widen(client, doc, revision):
    plan = client.call("edit_parameter", document=doc, revision=revision, action="set", name="beam",
                       formula=dict(text="580 mm", lengthUnit="mm"))
    until = time.monotonic() + 120
    while time.monotonic() < until:
        state = client.call("plan_status", document=doc)
        assert state["planId"] == plan["planId"]
        if state["status"] != "preparing":
            assert state["status"] == "ready", str(state)[:350]
            return client.call("apply_plan", document=doc, planId=plan["planId"])["revision"]
        time.sleep(.05)
    raise TimeoutError("Beam change timed out")


def exercise(client, model, output):
    design = json.loads((model / "manifest.json").read_text())
    ids = {f["name"]: f["id"] for f in design["features"]}
    names = {b["id"].lower(): b["name"] for b in design["bodies"]}
    catalog = {t["name"] for t in client.request("tools/list")["result"]["tools"]}
    assert {"maccad_" + t for t in ("shape_study", "surface", "sculpt", "reverse_engineer")} <= catalog
    loaded = client.call("open_document", path=str(model), compact=True)
    print(len(catalog), "tools,", loaded["activeBodyCount"], "bodies,", loaded["featureCount"], "features")
    assert not loaded["rebuildIssues"] and loaded["activeBodyCount"] == len(names)
    doc = loaded["id"]
    assert all(t in catalog for t in ["maccad_compound_motion","maccad_edit_parameter","maccad_export_image"])
    edit = dict(document=doc, revision=loaded["revision"])

    if output:
        output.mkdir(parents=True, exist_ok=True)
        for view in design["savedCameraViews"]:
            client.call("saved_view", document=doc, action="recall", viewID=view["id"])
            path = model.parent / (view["name"] + ".png")
            client.call("export_image", document=doc, subject="studio", resolution="hd", path=str(path))
            shutil.copy2(path, output)
        client.call("saved_view", document=doc, action="recall", viewID=design["savedCameraViews"][0]["id"])

    motion = client.call("compound_motion", **edit, action="show", angleDegrees=30, steeringDegrees=25, detail=True)
    turns = {names[t["body"].lower()]: math.degrees(math.hypot(*t["transform"]["rotation"]))
             for t in motion["transforms"]}
    for name, degrees in [("Crank", 60), ("Tailshaft", 30), ("Wheel rim", 25), ("Rudder foil", 6)]:
        assert math.isclose(turns[name], degrees, abs_tol=1e-6), turns
    assert not client.call("compound_motion", **edit, action="close")["active"]
    print(motion["movingBodies"], "moving bodies, crank 60°, shaft 30°, wheel 25°, rudder 6°")

    def poles():
        return client.call("surface", **edit, featureID=ids["Foredeck crown"])["design"]["cage"]["poles"]

    original = poles()
    settings = dict(featureID=ids["Foredeck crown"], count=5, travelMM=4, goal="fairness")
    start = time.monotonic()
    report = client.call("shape_study", **edit, **settings)["report"]
    print("Five alternatives in %.2f seconds" % (time.monotonic()-start))
    metrics = {t["index"]: t.get("metrics", {}) for t in report["trials"]}
    ranking = report["rankedIndices"]
    print("Baseline", report["baseline"], "ranking", ranking)
    assert len(ranking) >= 2, report
    assert sorted(ranking, key=lambda k: metrics[k]["curvatureVariationPerMM"]) == ranking
    best = ranking[0]
    print("Recommended", metrics[best])
    assert metrics[best]["curvatureVariationPerMM"] < report["baseline"]["curvatureVariationPerMM"]
    locked = client.call("shape_study", **edit, **settings, minVolumeMM3=1e9)["report"]
    assert not locked["rankedIndices"] and all(t["rejection"] for t in locked["trials"])
    preview = client.call("shape_study", **edit, **settings, trialIndex=best)
    assert preview["preview"] and poles() == original
    applied = client.call("shape_study", **edit, **settings, trialIndex=best, preview=False)
    assert applied["revision"] > edit["revision"]
    try:
        client.call("shape_study", **edit, **settings, trialIndex=best, preview=False)
    except RuntimeError as exc:
        assert "revision" in str(exc).lower(), exc
    else:
        raise AssertionError("Applied the same trial using a stale revision")
    edit["revision"] = applied["revision"]
    changed = poles()
    assert preview["design"] == applied["design"] and changed != original
    assert all(p[:2] == q[:2] and abs(p[2]-q[2]) <= 4.00001 for p,q in zip(original,changed))
    link = dict(featureID=ids["Foredeck crown"], axis="y")
    for action in [dict(detach=True), dict(driveParameter="beam")]:
        res = client.call("shape_study", **edit, **link, **action, preview=False)
        edit["revision"] = res["revision"]
        assert res["bindingCount"] == (0 if "detach" in action else len(changed))

    edit["revision"] = widen(client, doc, edit["revision"])
    widened = poles()
    for p,q in zip(changed,widened):
        assert math.isclose(q[1], p[1]*580/540, abs_tol=1e-7) and p[::2] == q[::2], (p,q)
    client.call("save_document", document=doc)
    client.call("close_document", document=doc)
    restored = client.call("open_document", path=str(model), compact=True)
    assert not restored["rebuildIssues"] and restored["activeBodyCount"] == len(names)
    edit.update(document=restored["id"], revision=restored["revision"])
    assert poles() == widened
    client.call("close_document", document=restored["id"])
    print("Beam 540 → 580 mm, fairing, bindings and reopen verified")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    parser.add_argument("--focused", action="store_true", help="Use only the spatial and studio MCP catalogs")
    parser.add_argument("--model", type=Path, default=MODEL)
    parser.add_argument("--images", type=Path)
    args = parser.parse_args()
    options = ["--mcp-tools", "spatial,studio"] if args.focused else []
    with tempfile.TemporaryDirectory() as td, Client(str(args.executable), sys.stderr, *options, timeout=240) as client:
        client.initialize("Portofino")
        exercise(client, shutil.copytree(args.model, Path(td) / args.model.name), args.images)
