#!/usr/bin/env python3
"""Build and time an editable contact pin field in a disposable MacCad session."""
import argparse
import json
from importlib import import_module
from pathlib import Path
import shutil
from time import perf_counter
from uuid import UUID
import nautilus
from nautilus import uid
from maccad_mcp import DocSession, temp_client

MODEL = "293 Murano Contact Array.maccad"
g = import_module("precision-grinder")


def seed(folder, size):
    nautilus.NAMESPACE = UUID("7a6f5562-25da-4ac4-bd0e-171e19daa893")
    m = g.Machine()
    m.ring("Gold contact", 0, 13, 1.65, g.BRASS,
           controls=[dict(fraction=.86, scale=1, twistDegrees=0, offset=[0,0])], endScale=.6, ruled=True)
    v = m.views()[:2]
    for view, name, half, center, angle in [(v[0], "Matrix", 2.6*size, 2*(size-1), .82),
                                            (v[1], "Individual contacts", 20, 11, .38)]:
        view["name"] = name
        view["pose"].update(center=[center,center,6],radius=half*1.5,scale=1/1.71,yaw=-1.2,pitch=angle)
    record = dict(schemaVersion=1, writtenWithOCCT="8.0.2", documentId=uid("Murano"), displayLengthUnit="mm",
                  revision=1, bodies=m.bodies, features=m.features, payloads=[], sketchVisibility={}, savedCameraViews=v)
    return g.write(folder, MODEL, record), m.bodies[0]["id"]


def run(app, directory, size, saved, render):
    directory.mkdir(exist_ok=True)
    with temp_client(app, name="murano", isolate_home=True, timeout=420) as (client, folder):
        if not saved:
            source, body = seed(folder, size)
            with DocSession.open(client, source, compact=True) as s:
                start = perf_counter()
                print("Seed", s.opened["activeBodyCount"])
                plan = s.edit("project", action="array", grid=dict(bodies=[body], name="Pin",
                              columns=size, rows=size, columnMM=4, rowMM=4))
                assert plan["ready"], plan["issues"]
                print("Preview", round(perf_counter()-start, 3))
                s.edit("project", action="apply", proposalID=plan["proposalID"])
                print("Applied", round(perf_counter()-start, 3))
                s.save()
                print("Saved", round(perf_counter()-start, 3))
            saved = shutil.copytree(source, directory / MODEL)
        for i in range(3):
            copy = shutil.copytree(saved, folder / f"open{i}.maccad")
            t = perf_counter()
            with DocSession.open(client, copy, compact=True) as s:
                print("Open to compact MCP response", round(perf_counter()-t,3), s.opened["activeBodyCount"])
                assert s.opened["activeBodyCount"] == size**2
                if i == 2:
                    display = s.edit("project",action="performance",minimumSizeMM=0)["display"]
                    print({k:v for k,v in display.items() if isinstance(v, (int,float))})
                    assert display["definitions"] == 1 and display["sharedOccurrences"] == size**2-1
                    assert display["components"] == size**2
                    isolated = s.edit("project", action="simplify", minimumSizeMM=0, every=10)
                    assert isolated["isolated"] and len(isolated["display"]["retained"]) == 1+(size**2+8)//10
                    restored = s.edit("project", action="fullDetail")
                    assert not restored["isolated"] and restored["display"]["bodies"] == size**2
                    print("Isolated",len(isolated["display"]["retained"]), "and restored",size**2)
                    if render:
                        for view in json.loads((copy / "manifest.json").read_text())["savedCameraViews"]:
                            s.call("saved_view", action="recall", viewID=view["id"])
                            s.call("export_image",subject="studio",resolution="hd",overwrite=True,
                                   path=str(directory / (view["name"] + ".png")))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app")
    parser.add_argument("output", type=Path)
    parser.add_argument("--size", type=int, default=100)
    parser.add_argument("--saved", type=Path)
    parser.add_argument("--render", action="store_true")
    args = parser.parse_args()
    run(args.app, args.output.resolve(), args.size, args.saved, args.render)
