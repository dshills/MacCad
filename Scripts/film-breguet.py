#!/usr/bin/env python3
"""Render the example's saved views and moving mechanism into a native 1080p film."""
import argparse
from pathlib import Path

from breguet import MODEL
from maccad_mcp import DEFAULT_APP, EXAMPLES, DocSession, temp_client


def shoot(executable, destination, seconds):
    sequence = ["Breguet", "Chapter", "Tourbillon", "Mainspring", "Chapter", "Orrery", "Breguet"]
    fractions = [0, 0.17, 0.34, 0.48, 0.62, 0.83, 1]
    with temp_client(executable, name="Breguet film", isolate_home=True, timeout=600) as (client, folder):
        with DocSession.open_copy(client, EXAMPLES / MODEL, folder) as doc:
            if doc.opened["rebuildIssues"]:
                raise RuntimeError("Resolve the clock's rebuild issues before filming.")
            shots = doc.call("saved_view", action="list")
            views = {v["name"]: v["id"] for v in shots["views"]}
            result = doc.edit("export_animation", mode="showreel", path=str(destination),
                              viewIDs=[views[name] for name in sequence], viewFractions=fractions,
                              driveTurns=2, holdPercent=26, fps=24, seconds=seconds)
            assert result["frames"] == seconds * 24 and result["viewFractions"] == fractions
            assert doc.call("saved_view", action="list") == shots
            assert not doc.edit("compound_motion", action="inspect")["active"]
            print(result)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path, help="New .mp4 file")
    parser.add_argument("--app", type=Path, default=DEFAULT_APP)
    parser.add_argument("--seconds", type=int, default=18)
    args = parser.parse_args()
    if not 3 <= args.seconds <= 60:
        parser.error("Choose 3 to 60 seconds.")
    shoot(args.app, args.output.resolve(), args.seconds)
