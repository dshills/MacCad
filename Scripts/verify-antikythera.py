#!/usr/bin/env python3
"""Check assembled interference over one output revolution in all four clutch states."""
import argparse
from hashlib import sha256
import json
import math
from pathlib import Path
import shutil
import sys
import tempfile

from maccad_mcp import Client


def verify(client, source, folder):
    copied = Path(shutil.copytree(source, folder / source.name))
    doc = client.call("open_document", path=str(copied), compact=True)
    motor = dict(document=doc["id"], revision=doc["revision"])
    drive = client.call("motor", action="status", **motor)["drive"]
    output = dict(manifestSHA256=sha256((source / "manifest.json").read_bytes()).hexdigest(),
                  sampledOnly=True, states=[])
    for first, second, reduction in ((False, False, 12), (False, True, 11 / 3),
                                     (True, False, 36 / 11), (True, True, 1)):
        for index, locked in ((1, first), (5, second)):
            drive["stages"][index]["kind"] = "lockedCarrier" if locked else "carrier"
        drive["turns"] = reduction
        # 59 equal intervals keeps the 12-turn input from repeating its starting
        # tooth phase at every sample. This does not certify the intervals.
        result = client.call("motor", action="check", samples=60, drive=drive, **motor)
        if not math.isclose(result["stages"][5]["ratio"], 1 / reduction):
            raise ValueError("Unexpected drive ratio")
        checks = result["checks"]
        for row in checks:
            if not row["complete"] or row["overlaps"] or row["issueCount"]:
                raise ValueError(f"Review drive {first}, {second}: {row}")
        if len(checks) != 60 or checks[0]["fraction"] != 0 or checks[-1]["fraction"] != 1:
            raise ValueError("Incomplete sweep")
        state = dict(inputLocked=first, outputLocked=second, inputTurns=reduction,
                     outputRPM=drive["rpm"] / reduction, samples=len(checks), overlaps=0, issues=0)
        print(state, file=sys.stderr, flush=True)
        output["states"].append(state)
    client.call("close_document", document=doc["id"])
    return output


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    args = parser.parse_args()
    model = Path(__file__).resolve().parents[1] / "Examples/241 Antikythera Precision Gearbox.maccad"
    with tempfile.TemporaryDirectory() as work, Client(str(args.executable.resolve()), sys.stderr, timeout=3600) as host:
        host.initialize("Antikythera verification")
        print(json.dumps(verify(host, model, Path(work)), indent=2))
