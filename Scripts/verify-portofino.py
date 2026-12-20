#!/usr/bin/env python3
"""Rebuild Portofino, pose the helm and drivetrain, fair the crown, and widen a copy."""
import argparse
import json
import math
from pathlib import Path
import shutil
import time

from maccad_mcp import DocSession, EXAMPLES, check_joint_rotation, expect_error, formula, temp_client

MODEL = EXAMPLES / "278 Portofino Runabout.maccad"


def exercise(client, model, output):
    design = json.loads((model / "manifest.json").read_text())
    ids = {f["name"]: f["id"] for f in design["features"]}
    names = {b["id"].lower(): b["name"] for b in design["bodies"]}
    catalog = client.tool_names()
    assert {"maccad_" + t for t in ("shape_study", "surface", "sculpt", "reverse_engineer")} <= catalog
    assert all(t in catalog for t in ["maccad_compound_motion", "maccad_edit_parameter", "maccad_export_image"])
    with DocSession.open(client, model, compact=True) as s:
        print(len(catalog), "tools,", s.opened["activeBodyCount"], "bodies,", s.opened["featureCount"], "features")
        assert not s.opened["rebuildIssues"] and s.opened["activeBodyCount"] == len(names)
        if output:
            output.mkdir(parents=True, exist_ok=True)
            for view in design["savedCameraViews"]:
                s.call("saved_view", action="recall", viewID=view["id"])
                path = model.parent / (view["name"] + ".png")
                s.call("export_image", subject="studio", resolution="hd", path=str(path))
                shutil.copy2(path, output)
            s.call("saved_view", action="recall", viewID=design["savedCameraViews"][0]["id"])

        motion = s.edit("compound_motion", action="show", angleDegrees=30, steeringDegrees=25, detail=True)
        turns = {names[t["body"].lower()]: t["transform"]["rotation"]
                 for t in motion["transforms"]}
        axes = {j["name"]: j["axis"] for j in design["compoundMotion"]["joints"]}
        for name, joint, degrees in [("Crank", "Crankshaft", 60), ("Tailshaft", "Propeller", 30),
                                     ("Wheel rim", "Steering", 25), ("Rudder foil", "Rudder", -6)]:
            check_joint_rotation(turns[name], axes[joint], degrees)
        assert not s.edit("compound_motion", action="close")["active"]
        print(motion["movingBodies"], "moving bodies, crank 60°, shaft 30°, wheel 25°, rudder 6°")

        def poles():
            return s.edit("surface", featureID=ids["Foredeck crown"])["design"]["cage"]["poles"]

        original = poles()
        settings = dict(featureID=ids["Foredeck crown"], count=5, travelMM=4, goal="fairness")
        start = time.monotonic()
        report = s.edit("shape_study", **settings)["report"]
        print("Five alternatives in %.2f seconds" % (time.monotonic() - start))
        metrics = {t["index"]: t.get("metrics", {}) for t in report["trials"]}
        ranking = report["rankedIndices"]
        print("Baseline", report["baseline"], "ranking", ranking)
        assert len(ranking) >= 2 and sorted(ranking, key=lambda k: metrics[k]["curvatureVariationPerMM"]) == ranking, report
        best = ranking[0]
        print("Recommended", metrics[best])
        assert metrics[best]["curvatureVariationPerMM"] < report["baseline"]["curvatureVariationPerMM"]
        locked = s.edit("shape_study", **settings, minVolumeMM3=1e9)["report"]
        assert not locked["rankedIndices"] and all(t["rejection"] for t in locked["trials"])
        preview = s.edit("shape_study", **settings, trialIndex=best)
        assert preview["preview"] and poles() == original
        stale_rev = s.revision
        applied = s.edit("shape_study", **settings, trialIndex=best, preview=False)
        assert applied["revision"] > stale_rev
        expect_error(lambda: s.call("shape_study", revision=stale_rev, **settings, trialIndex=best, preview=False),
                     "revision", case_sensitive=False, message="Applied the same trial using a stale revision")
        changed = poles()
        assert preview["design"] == applied["design"] and changed != original
        assert all(p[:2] == q[:2] and abs(p[2] - q[2]) <= 4.00001 for p, q in zip(original, changed))
        for action in [dict(detach=True), dict(driveParameter="beam")]:
            res = s.edit("shape_study", featureID=ids["Foredeck crown"], axis="y", **action, preview=False)
            assert res["bindingCount"] == (0 if "detach" in action else len(changed))
        s.run("edit_parameter", timeout=120, interval=0.05, action="set", name="beam", formula=formula("580 mm"))
        widened = poles()
        for p, q in zip(changed, widened):
            assert math.isclose(q[1], p[1] * 580 / 540, abs_tol=1e-7) and p[::2] == q[::2], (p, q)
        restored = s.reopen(compact=True)
        assert not restored["rebuildIssues"] and restored["activeBodyCount"] == len(names)
        assert poles() == widened
        print("Beam 540 → 580 mm, fairing, bindings and reopen verified")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    parser.add_argument("--focused", action="store_true", help="Use only the spatial and studio MCP catalogs")
    parser.add_argument("--model", type=Path, default=MODEL)
    parser.add_argument("--images", type=Path)
    args = parser.parse_args()
    options = ("--mcp-tools", "spatial,studio") if args.focused else ()
    with temp_client(args.executable, *options, name="Portofino", timeout=240) as (client, td):
        exercise(client, shutil.copytree(args.model, td / args.model.name), args.images)
