#!/usr/bin/env python3
"""Check spindle dynamics, belt slack and support forces on a disposable Regent copy."""
import argparse
import json
from pathlib import Path
import shutil

from maccad_mcp import DocSession, EXAMPLES, temp_client

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("executable")
parser.add_argument("--image", type=Path)
args = parser.parse_args()
source = EXAMPLES / "247 Regent Automatic.maccad"
model = json.loads((source / "manifest.json").read_bytes())
body = next(b["id"] for b in model["bodies"] if b["name"] == "Quill · ground spindle")


def spindle(drive):
    return next(stage for stage in drive["stages"] if stage["body"] == body)


with temp_client(args.executable, name="regent-rotor", isolate_home=True) as (client, root):
    with DocSession.open_copy(client, source, root) as s:
        assert not s.opened["rebuildIssues"]
        drive = s.call("motor", action="status")["drive"]
        spindle(drive)["rotor"] = dict(
            inertiaKgM2=0.01, massKg=1, offsetMM=10, clockingDegrees=0,
            gravityMPerS2=9.81, driveNm=0, stiffnessNmPerRad=2,
            dampingNms=0.08, frictionNm=0, backlashDegrees=2,
            pitchRadiusMM=25, pretensionN=10, bearingSpanMM=100, loadStationMM=40,
        )
        loose = s.call("motor", action="analyze", drive=drive, bodyID=body, samples=301)["graph"]
        assert "firstBeltLimit" in loose
        assert any(row["rotor"]["limited"] for row in loose["samples"])
        print("First torque limit (s)", loose["firstBeltLimit"] * loose["duration"], flush=True)
        s.edit("motor", action="save", drive=drive)
        s.reopen(compact=True)
        assert not s.opened["rebuildIssues"]
        current = s.call("motor", action="status")["drive"]
        assert spindle(current)["rotor"] == spindle(drive)["rotor"]
        shown = s.call("motor", action="show", fraction=0.5)
        stage = spindle(shown)
        assert stage["rotor"]["limited"]
        assert abs(stage["value"] - loose["samples"][150]["position"]) < 1e-6
        if args.image:
            path = root / "response.png"
            s.call("motor", action="analyze", bodyID=body, samples=301, path=str(path))
            shutil.copy2(path, args.image)
        s.call("motor", action="close")

        spindle(current)["rotor"]["pretensionN"] = 25
        taut = s.call("motor", action="analyze", drive=current, bodyID=body, samples=301)["graph"]
        assert "firstBeltLimit" not in taut
        assert min(row["rotor"]["beltSlackN"] for row in taut["samples"]) > 0
        assert taut["samples"][150]["position"] > stage["value"] + 30
        for graph in (loose, taut):
            assert abs(graph["peakA"]["loadN"] / graph["peakB"]["loadN"] - 1.5) < 1e-6
            print("Midpoint degrees, RPM, peak A, peak B", graph["samples"][150]["position"],
                  graph["samples"][150]["rotor"]["rpm"], graph["peakA"]["loadN"], graph["peakB"]["loadN"])
        assert taut["peakA"]["loadN"] > loose["peakA"]["loadN"]
        assert spindle(s.call("motor", action="status")["drive"])["rotor"]["pretensionN"] == 10
