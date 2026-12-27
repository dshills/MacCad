"""Regenerate Fabrica or check that its inert script matches the editable history."""
import argparse
import json
from pathlib import Path

import maccad

examples = Path(__file__).resolve().parents[1] / "Examples"
source = (examples / "scripts/384-fabrica.py").read_text()
namespace = "777b90b5-9356-40fc-8ad8-c6f56c0c6f10"


def lathe(values):
    out = maccad.run(source, values=values, namespace=namespace)
    if "error" in out:
        raise ValueError(f"Line {out['line']} — {out['error']}")
    m = out["manifest"]
    def ids(key):
        return [item["id"] for item in m.get(key, [])]
    m["scriptRecipe"] = dict(namespace=namespace, source=source, values=values,
                             featureIDs=ids("features"), bodyIDs=ids("bodies"),
                             componentIDs=ids("components"), viewIDs=ids("savedCameraViews"),
                             managesMotion="compoundMotion" in m, managesLayout="explodedView" in m)
    return m


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, help="New .maccad package, otherwise verify the example")
    parser.add_argument("--values", type=json.loads, default={})
    options = parser.parse_args()
    model = lathe(options.values)
    if options.output:
        if options.output.suffix != ".maccad":
            parser.error("Choose a .maccad package.")
        options.output.mkdir()
        (options.output / "manifest.json").write_text(json.dumps(model, separators=(",", ":"), sort_keys=True) + "\n")
    elif json.loads(json.dumps(model)) != json.loads((examples / "384 Fabrica.maccad/manifest.json").read_text()):
        parser.error("The saved model differs from the generator.")
    print(len(model["features"]), "features,", len(model["bodies"]), "body records")
