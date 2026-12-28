"""Regenerate the Bronica fit study from caliper dimensions and the editable script."""
import argparse
import base64
import json
import math
from pathlib import Path
import struct

import maccad


def build(examples):
    source = (examples / "scripts/385-bronica-field-kit.py").read_text()
    ns = "8c8bb312-5e85-4fe7-8995-97c907ab7b13"
    result = maccad.run(source, values={}, namespace=ns)
    if "error" in result:
        raise ValueError(result["error"])
    model = result["manifest"]
    def ids(key):
        return [v["id"] for v in model.get(key, [])]
    model["scriptRecipe"] = dict(namespace=ns,source=source,values={},featureIDs=ids("features"),
                                 bodyIDs=ids("bodies"),componentIDs=ids("components"),viewIDs=ids("savedCameraViews"),
                                 managesMotion=False,managesLayout=False)
    # Synthetic reference band, 5 mm corner radius follows the original study.
    points = bytearray()
    for z in (-10, 0):
        for j in range(4):
            a = (j+.5)*math.pi/2
            x = math.copysign(95.37/2-5, math.cos(a))
            y = math.copysign(81.08/2-5, math.sin(a))
            for i in range(17):
                t = (j+i/16)*math.pi/2
                points.extend(struct.pack("<ddd", x+5*math.cos(t), y+5*math.sin(t), z))
            for i in range(1,19):
                u,v = (x*(1-i/9.5),y+math.copysign(5,y)) if j%2 == 0 else (x+math.copysign(5,x),y*(1-i/9.5))
                points.extend(struct.pack("<ddd", u,v,z))
    model["scanStudy"] = {"links":[],"trials":[], "scan":dict(name="Hood rim · modeled from two readings",
                           xyz64LE=base64.b64encode(points).decode(),triangles32LE="")}
    return json.dumps(model,sort_keys=True,separators=(",",":"))+"\n"


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--write",action="store_true")
    args = parser.parse_args()
    examples = Path(__file__).resolve().parents[1]/"Examples"
    path = examples/"385 Bronica Field Kit.maccad/manifest.json"
    artifact = build(examples)
    if args.write:
        path.parent.mkdir(exist_ok=True)
        path.write_text(artifact)
    elif artifact != path.read_text():
        parser.error("Update the field kit after editing its source.")
    print(len(json.loads(artifact)["features"]),"features",len(json.loads(artifact)["bodies"]),"body records")
