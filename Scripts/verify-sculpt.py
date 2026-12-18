#!/usr/bin/env python3
"""Build or verify Levante, exercising the native Sculpt commands on a copy."""
import argparse
import json
import math
from pathlib import Path
import shutil

from maccad_mcp import DocSession, EXAMPLES, temp_client
from nautilus import Nautilus, angles, black, bronze, chrome, gold, navy, steel, uid, vector

SOURCE = EXAMPLES / "280 Levante Propeller.maccad"


def levante():
    part = Nautilus()
    for side, title in [(1, "Starboard"), (-1, "Port")]:
        # Cross sections run from the keyed root to a swept tip.
        sections = [(19, 8, 6, 0), (34, 15, 7, 0), (61, 24, 6, 4), (97, 27, 5, 12), (131, 21, 4, 21), (148, 9, 3, 27)]
        points, faces = [], [[0, 3, 2, 1]]
        for i, (x, width, height, sweep) in enumerate(sections):
            for y, z in [(-1, -1), (1, -1), (1, 1), (-1, 1)]:
                points.append([side * x, side * (sweep + y * width), z * height])
            if i:
                for j in range(4):
                    a, b = (i - 1) * 4 + j, (i - 1) * 4 + (j + 1) % 4
                    faces.append([a, b, b + 4, a + 4])
        faces.append([20, 21, 22, 23])
        twist = dict(kind="twist", axis="x", amount=34)
        if side < 0:
            # Mirror progress so both tips receive the same pitch around their outward axes.
            c, sn = math.cos(math.radians(34)), math.sin(math.radians(34))
            points = [[x, y * c + z * sn, -y * sn + z * c] for x, y, z in points]
        design = dict(seed="custom", cage=dict(vertices=points, faces=faces), divisions=1,
                      sharpness=0.16, operations=[twist])
        part.feature(title + " blade", "spatial", dict(sculpt=dict(_0=design)), bronze)
    for row in [("Bore sleeve", -19, 16, 12, chrome, 8), ("Hub", -14, 13, 26, navy, 12),
                ("Nose flange", 13, 16, 26, steel, 12), ("Cap", 16, 22, 16, gold, 8),
                ("Retaining rim", 22, 24, 14, black, 8), ("Bore liner", 22, 25, 9, chrome, 8),
                ("Thrust bearing", -19, -14, 24, gold, 12)]:
        part.ring(*row)
    part.bolts("Keeper", 16, 20, 8, 2.1, color=gold)
    for i, a in enumerate(angles(8, math.pi / 8)):
        part.ring(f"Index {i+1}", 16, 16.2, 0.85, black, base=[v * 20 for v in vector(a)])
    views = part.views()[:2]
    for view, name, yaw, pitch, half in zip(views, ["Levante", "Pitch"], [-62, -85], [54, 9], [102, 96]):
        view["name"] = name
        view["pose"].update(radius=175, scale=half / (175 * 1.14), center=[0, 0, 0],
                            yaw=math.radians(yaw), pitch=math.radians(pitch))
    return dict(schemaVersion=1, writtenWithOCCT="8.0.2", documentId=uid("Levante"), displayLengthUnit="mm",
                revision=1, bodies=part.bodies, features=part.features, payloads=[], sketchVisibility={}, savedCameraViews=views)


def check(client, root, model, image):
    data = json.loads((model / "manifest.json").read_bytes())
    fid = data["features"][0]["id"]
    with DocSession.open(client, model, compact=True) as s:
        assert s.opened["activeBodyCount"] == len(data["bodies"]) and not s.opened["rebuildIssues"], str(s.opened)[:1200]
        base = s.edit("sculpt", featureID=fid)
        print("Levante", len(data["bodies"]), "bodies", base["volumeMM3"], "mm³")
        if image:
            s.call("saved_view", action="recall", viewID=data["savedCameraViews"][0]["id"])
            s.call("export_image", subject="studio", resolution="hd", path=str(image.resolve()))
        design = base["design"]
        design["operations"][0]["amount"] = 12
        staging = s.edit("sculpt", featureID=fid, design=design, preview=True)
        assert s.edit("sculpt", featureID=fid)["design"]["operations"][0]["amount"] == 34
        applied = s.edit("sculpt", featureID=fid, design=design)
        assert applied["bodyID"] == base["bodyID"] and math.isclose(applied["volumeMM3"], staging["volumeMM3"])
        s.reopen(compact=True)
        assert s.edit("sculpt", featureID=fid)["design"]["operations"][0]["amount"] == 12
        print("Pitch preview, apply, stable body, save and reopen verified.")
    with DocSession.new(client) as s:
        cube = s.edit("sculpt", design=dict(seed="cube", sharpness=1, divisions=0))
        assert math.isclose(cube["volumeMM3"], 180000, rel_tol=1e-5)
        study = s.edit("sculpt", design=dict(seed="body", divisions=1,
                       operations=[dict(kind="stretch", axis="x", amount=0.2)]), sourceBodyID=cube["bodyID"])
        assert study["bodyID"] != cube["bodyID"] and math.isclose(study["volumeMM3"], 216000, rel_tol=1e-5)
        s.edit("sculpt", featureID=cube["featureID"], design=dict(seed="cube", sharpness=1, size=[150, 60, 30], divisions=0))
        assert math.isclose(s.edit("sculpt", featureID=study["featureID"])["volumeMM3"], 324000, rel_tol=1e-5)
        s.save(root / "Driven.maccad")
        print("Faceted solid follows a changed source.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    parser.add_argument("--create", type=Path, help="Write a fresh Levante package at an unused path.")
    parser.add_argument("--image", type=Path)
    args = parser.parse_args()
    source = SOURCE
    if args.create:
        source = args.create
        source.mkdir()
        (source / "manifest.json").write_text(json.dumps(levante(), separators=(",", ":")) + "\n")
    with temp_client(args.executable, name="Sculpt verification", timeout=180) as (client, work):
        check(client, work, shutil.copytree(source, work / "Levante.maccad"), args.image)
