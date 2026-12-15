#!/usr/bin/env python3
"""Exercise the saved Tourbillon drive on a disposable copy through native MCP."""
import argparse
import json
import math
from pathlib import Path
import shutil
import sys
import tempfile

from maccad_mcp import Client


def verify(client, source, folder):
    working = shutil.copytree(source, folder / source.name)
    doc = client.call("open_document", path=str(working), compact=True)
    arguments = dict(document=doc["id"], revision=doc["revision"])
    try:
        manifest = client.call("get_model", document=doc["id"])["manifest"]
        names = {b["name"]: b["id"] for b in manifest["bodies"]}
        assembly = client.call("check_assembly", **arguments)
        if not assembly["complete"] or not assembly["passed"]:
            raise RuntimeError(f"Initial assembly needs review: {assembly}")
        initial = client.call("motor", action="status", **arguments)
        drive = initial["drive"]
        if len(drive["stages"]) != 10 or drive["turns"] != 1 or drive["rpm"] != 6:
            raise RuntimeError("Expected a ten-stage, ten-second carriage revolution")
        # At half a turn the orbiting pivot crosses the dial and the escape
        # wheel has spun a full turn in the stationary reference frame.
        half = client.call("motor", action="show", fraction=0.5, **arguments)
        orbit = next(s for s in half["stages"] if s["body"] == names["Escapement pinion"])
        if math.dist(orbit["currentPivot"][:2], [-12, 0]) > 1e-6 or not math.isclose(orbit["spinRadians"], math.tau):
            raise RuntimeError(f"Check escape pinion ratio and pivot: {orbit}")
        client.call("motor", action="close", **arguments)
        # 59 intervals avoid phase locking with the 20 balance cycles.
        result = client.call("motor", action="check", samples=60, **arguments)
        checks = result["checks"]
        if len(checks) != 60 or checks[0]["fraction"] != 0 or checks[-1]["fraction"] != 1:
            raise RuntimeError("Incomplete sample range")
        for row in checks:
            if not row["complete"] or row["overlaps"] or row["issueCount"]:
                raise RuntimeError(f"Inspect the moving assembly at {row}")
        gaps = []
        for minimum in (0.03, 0.15):
            sweep = client.call("motor", action="sweep", bodyID=names["Minutes · lancet"],
                                minimumMM=minimum, probeBudget=512, **arguments)["sweep"]
            gaps.append(sweep)
        print(json.dumps(dict(bodies=len(names), pairs=assembly["scopePairCount"], poses=len(checks),
                              minuteHandSweeps=gaps), indent=2))
        if [g["status"] for g in gaps] != ["clear", "blocked"]:
            raise RuntimeError("Unexpected minute hand gap")
    finally:
        client.call("close_document", document=doc["id"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    args = parser.parse_args()
    source = Path(__file__).resolve().parents[1] / "Examples/244 Tourbillon.maccad"
    with tempfile.TemporaryDirectory() as work, Client(str(args.executable.resolve()), sys.stderr, timeout=900) as host:
        host.initialize("Tourbillon verification")
        verify(host, source, Path(work))
