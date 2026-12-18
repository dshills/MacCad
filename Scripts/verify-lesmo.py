#!/usr/bin/env python3
"""Exercise bounded NURBS trimming and cross-rim blending on a disposable copy of Lesmo."""
import argparse
from pathlib import Path
import shutil

from maccad_mcp import DocSession, EXAMPLES, near, temp_client

SOURCE = EXAMPLES / "274 Lesmo Aero Cascade.maccad"


def verify(client, path):
    with DocSession.open(client, path, compact=True) as s:
        assert not s.opened["rebuildIssues"], s.opened["rebuildIssues"]
        names = {f["name"]: f["id"] for f in s.manifest()["features"]}

        def surface(name, **args):
            return s.edit("surface", featureID=names[name], **args)

        blade = surface("Blade 1")
        assert blade["analysisDomain"] == "supportSurface" and blade["design"]["region"]["keepUV"] == [0.5, 0.8]
        full = surface("Blade 1", clearRegion=True, intersect=names["Cutter 1"], preview=True)
        curves = full["intersectionCurvesMM"]
        assert len(curves) == 1 and len(curves[0]) == 33
        rebuilt = surface("Blade 1", trimBy=names["Cutter 1"], keepUV=[0.5, 0.8], preview=True)
        near(rebuilt["volumeMM3"], blade["volumeMM3"], 1e-4)
        other = surface("Blade 1", keepUV=[0.5, 0.05], preview=True)
        assert 0 < other["volumeMM3"] < blade["volumeMM3"] < full["volumeMM3"]
        print("Blade volume in cubic mm, original, opposite, restored", *(round(r["volumeMM3"], 3) for r in (blade, other, full)))

        join = dict(kind="curvature", featureID=names["Splitter deck"], fromEdge="vEnd", toEdge="uStart",
                    reach=0.42, endReach=0.35)
        bridge = surface("Splitter lip", join=join, preview=True)
        near(bridge["volumeMM3"], surface("G2 reveal")["volumeMM3"], 1e-4)
        assert len(bridge["design"]["cage"]["poles"]) == 30
        print("Quintic G2 bridge matches the saved reveal", bridge["volumeMM3"])
        changed = surface("Blade 1", keepUV=[0.5, 0.05])
        near(other["volumeMM3"], changed["volumeMM3"], 1e-4)
        assert not s.reopen(compact=True)["rebuildIssues"]
        saved = surface("Blade 1")
        near(saved["volumeMM3"], other["volumeMM3"], 1e-4)
        assert saved["design"]["region"]["keepUV"] == [0.5, 0.05]
        print("The new region survived save and reopen")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    parser.add_argument("--model", type=Path, default=SOURCE)
    args = parser.parse_args()
    with temp_client(args.executable, "--mcp-tools", "spatial",
                     name="Lesmo surface checks", timeout=300, isolate_home=True) as (client, tmp):
        verify(client, shutil.copytree(args.model, tmp / args.model.name))
