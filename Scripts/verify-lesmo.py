#!/usr/bin/env python3
"""Exercise bounded NURBS trimming and cross-rim blending on a disposable copy of Lesmo."""
import argparse
import math
import os
from pathlib import Path
import shutil
import sys
import tempfile

from maccad_mcp import Client


SOURCE = Path(__file__).resolve().parents[1] / "Examples/274 Lesmo Aero Cascade.maccad"


def verify(client, path):
    client.initialize("Lesmo surface checks")

    def load():
        d = client.call("open_document", path=str(path), compact=True)
        assert not d["rebuildIssues"], d["rebuildIssues"]
        return d["id"], d["revision"]

    document, revision = load()
    model = client.call("get_model", document=document)["manifest"]
    names = {f["name"]: f["id"] for f in model["features"]}

    def surface(name, **args):
        nonlocal revision
        result = client.call("surface", document=document, revision=revision, featureID=names[name], **args)
        if args.get("preview"):
            assert revision == result["revision"]
        revision = result["revision"]
        return result

    def near(actual, expected):
        assert math.isclose(actual, expected, abs_tol=1e-4), (actual, expected)

    blade = surface("Blade 1")
    assert blade["analysisDomain"] == "supportSurface"
    assert blade["design"]["region"]["keepUV"] == [0.5, 0.8]
    full = surface("Blade 1", clearRegion=True, intersect=names["Cutter 1"], preview=True)
    curves = full["intersectionCurvesMM"]
    assert len(curves) == 1 and len(curves[0]) == 33
    rebuilt = surface("Blade 1", trimBy=names["Cutter 1"], keepUV=[0.5, 0.8], preview=True)
    near(rebuilt["volumeMM3"], blade["volumeMM3"])
    other = surface("Blade 1", keepUV=[0.5, 0.05], preview=True)
    assert 0 < other["volumeMM3"] < blade["volumeMM3"] < full["volumeMM3"]
    print("Blade volume in cubic mm, original, opposite, restored", *(round(r["volumeMM3"], 3) for r in (blade, other, full)))

    join = dict(kind="curvature", featureID=names["Splitter deck"], fromEdge="vEnd", toEdge="uStart",
                reach=0.42, endReach=0.35)
    bridge = surface("Splitter lip", join=join, preview=True)
    near(bridge["volumeMM3"], surface("G2 reveal")["volumeMM3"])
    assert len(bridge["design"]["cage"]["poles"]) == 30
    print("Quintic G2 bridge matches the saved reveal", bridge["volumeMM3"])
    changed = surface("Blade 1", keepUV=[0.5, 0.05])
    near(other["volumeMM3"], changed["volumeMM3"])
    client.call("save_document", document=document)
    client.call("close_document", document=document)
    document, revision = load()
    saved = surface("Blade 1")
    near(saved["volumeMM3"], other["volumeMM3"])
    assert saved["design"]["region"]["keepUV"] == [0.5, 0.05]
    print("The new region survived save and reopen")
    client.call("close_document", document=document)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    parser.add_argument("--model", type=Path, default=SOURCE)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        copy = shutil.copytree(args.model, Path(tmp) / args.model.name)
        env = dict(os.environ, HOME=tmp, CFFIXED_USER_HOME=tmp, MACCAD_BACKGROUND_TESTS="1")
        with Client(str(args.executable.resolve()), sys.stderr, "--mcp-tools", "spatial", timeout=300, env=env) as client:
            verify(client, copy)
