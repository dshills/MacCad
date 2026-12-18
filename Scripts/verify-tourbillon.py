#!/usr/bin/env python3
"""Exercise the saved Tourbillon drive on a disposable copy through native MCP."""
import argparse
import json
import math
from pathlib import Path

from maccad_mcp import DocSession, EXAMPLES, temp_client


def verify(client, source, folder):
    with DocSession.open_copy(client, source, folder) as s:
        names = {b["name"]: b["id"] for b in s.manifest()["bodies"]}
        assembly = s.edit("check_assembly")
        if not assembly["complete"] or not assembly["passed"]:
            raise RuntimeError(f"Initial assembly needs review: {assembly}")
        drive = s.edit("motor", action="status")["drive"]
        if len(drive["stages"]) != 10 or drive["turns"] != 1 or drive["rpm"] != 6:
            raise RuntimeError("Expected a ten-stage, ten-second carriage revolution")
        # At half a turn the orbiting pivot crosses the dial and the escape
        # wheel has spun a full turn in the stationary reference frame.
        half = s.edit("motor", action="show", fraction=0.5)
        orbit = next(st for st in half["stages"] if st["body"] == names["Escapement pinion"])
        if math.dist(orbit["currentPivot"][:2], [-12, 0]) > 1e-6 or not math.isclose(orbit["spinRadians"], math.tau):
            raise RuntimeError(f"Check escape pinion ratio and pivot: {orbit}")
        s.edit("motor", action="close")
        # 59 intervals avoid phase locking with the 20 balance cycles.
        checks = s.edit("motor", action="check", samples=60)["checks"]
        if len(checks) != 60 or checks[0]["fraction"] != 0 or checks[-1]["fraction"] != 1:
            raise RuntimeError("Incomplete sample range")
        for row in checks:
            if not row["complete"] or row["overlaps"] or row["issueCount"]:
                raise RuntimeError(f"Inspect the moving assembly at {row}")
        gaps = [s.edit("motor", action="sweep", bodyID=names["Minutes · lancet"],
                       minimumMM=minimum, probeBudget=512)["sweep"] for minimum in (0.03, 0.15)]
        print(json.dumps(dict(bodies=len(names), pairs=assembly["scopePairCount"], poses=len(checks),
                              minuteHandSweeps=gaps), indent=2))
        if [g["status"] for g in gaps] != ["clear", "blocked"]:
            raise RuntimeError("Unexpected minute hand gap")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    args = parser.parse_args()
    source = EXAMPLES / "244 Tourbillon.maccad"
    with temp_client(args.executable, name="Tourbillon verification", timeout=900) as (host, work):
        verify(host, source, work)
