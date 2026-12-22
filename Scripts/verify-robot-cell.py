#!/usr/bin/env python3
"""MOD-97…102. Exercise seven native packages in an isolated, offscreen MCP host."""
import argparse
import math
import time
from pathlib import Path

from maccad_mcp import DocSession, decode_png, temp_client


def exercise(doc, n, renders):
    def cell(action, **args):
        return doc.edit("robot_cell", action=action, **args)

    def rejected(action, **args):
        try:
            cell(action, **args)
        except RuntimeError as error:
            assert "schema" not in str(error).lower(), error
            return
        raise AssertionError(f"Expected {action} to fail")

    assert not doc.opened["rebuildIssues"]
    info = cell("inspect", detail=True)
    assert info["configured"] and not info["active"]
    config, duration = info["setup"], info["duration"]
    saved = doc.revision
    study = cell("check", samples=64 if n != 346 else 256)["study"]
    assert "waiting" not in study and "firstViolationSeconds" not in study, study.get("firstViolationSeconds")
    end = cell("seek", seconds=duration)
    if n == 340:
        assert math.dist(end["centers"][0], [300, 300, 80]) < 0.001
    elif n == 341:
        assert math.dist(end["centers"][0], [-210, -125, 80]) < 0.001
        assert cell("jog", values=[220, 120, 0])["pose"]["tip"] == [220, 120, 210]
        cell("close")
        config["steps"][0]["waitFor"] = "door"
        cell("save", setup=config, preview=True)
        assert "waitFor" not in cell("inspect", detail=True)["setup"]["steps"][0]
        cell("save", setup=config)
        assert doc.revision != saved
        rejected("clear", revision=saved)
        doc.reopen(compact=True)
        assert cell("seek", seconds=2)["waiting"] == "door"
        cell("signal", signals=["door"])
        assert cell("seek", seconds=2)["seconds"] == 2
        cell("close")
        cell("clear")
        assert not cell("inspect")["configured"]
        doc.undo()
        assert cell("inspect")["configured"]
        doc.save()
        return
    elif n == 342:
        grip = cell("seek", seconds=1)
        assert grip["slides"] == [16] and grip["pose"]["values"] == [16]
    elif n == 343:
        travel = cell("seek", seconds=1.8)
        assert travel["pose"]["tip"] == [120, 0, 50]
        assert travel["routes"][0]["minimumClearanceMM"] >= 1
        assert cell("route", route=config["routes"][0]["route"])["route"]["feasible"]
        short = dict(config["routes"][0]["route"], lengthMM=200)
        assert not cell("route", route=short)["route"]["feasible"]
        assert study["services"][0]["recommendedLengthMM"] > 220
    elif n == 344:
        assert end["centers"] == [[-210, 0, 540]]
    elif n == 345:
        assert math.dist(end["centers"][0], [68, 0, 0]) < 0.001
        assert cell("seek", seconds=4.9)["slides"] == [4, 4]
    elif n == 346:
        assert len(config["arm"]["joints"]) == 6 and len(config["steps"]) == 32
        assert len(end["linkClearances"]) == 6
        assert study["minimumClearanceMM"] > 5 and not study["services"][0]["warnings"]
        assert "firstViolationSeconds" not in cell("check", samples=128, clearanceMM=5)["study"]
        assert "firstViolationSeconds" in cell("check", samples=128, clearanceMM=10)["study"]
        print(f'Volta: {len(study["samples"])} samples, {study["minimumClearanceMM"]:.3f} mm minimum proxy gap')
        cell("close")
        config["steps"][0]["seconds"] += 0.25
        cell("save", setup=config, preview=True)
        assert cell("inspect")["duration"] == duration
        assert all(not s["singular"] for s in study["samples"])
        assert len(cell("reach", samples=193)["points"]) == 193
        assert abs(duration-22.4) < 0.001
        pose = cell("inverse", point=[635, 0, 540], orientation=[0, 0, 0])["pose"]
        assert math.dist(cell("forward", values=pose["values"])["pose"]["tip"], [635, 0, 540]) < 0.01
        rejected("inverse", point=[1e5, 0, 0])
        seed = [0]*6
        for step in config["steps"]:
            plan = cell("plan", seed=seed, values=step["values"], clearanceMM=5, samples=2)
            assert not plan["detour"], step["name"]
            seed = step["values"]
        cell("showPlan", values=pose["values"], clearanceMM=5)
        assert cell("scrub", progress=0.5)["progress"] == 0.5
        assert cell("playPath")["playing"]
        cell("pause")
        cell("display", overlays=True, showReach=True, toolLocked=True)
        assert cell("inspect")["showReach"]
        for t, expected, carrier in [(20.3, [350, -570, 540], -1), (15.3, [350, 570, 540], 5),
                                     (6.3, [350, 570, 540], -1), (1.5, [635, 0, 540], 5)]:
            state = cell("seek", seconds=t)
            assert math.dist(state["centers"][0], expected) < 0.001 and state["carriers"] == [carrier], state["centers"]
        assert cell("seek", seconds=9.8)["slides"][2] == 555
        cell("seek", seconds=0)
        cell("play", speed=2)
        time.sleep(0.25)
        assert cell("pause")["seconds"] > 0
        if renders:
            renders.mkdir(exist_ok=True, parents=True)
            for seconds, label in [(0, "home"), (4.2, "transfer"), (10.5, "gauge"), (20.3, "inspect")]:
                cell("seek", seconds=seconds)
                doc.call("export_image", subject="viewport", resolution="hd",
                         path=str(renders/(label+".png")), overwrite=True)
            assert len({(renders/(name+".png")).read_bytes() for name in ("home","transfer","gauge","inspect")}) == 4
    cell("close")
    assert not cell("inspect")["active"] and doc.revision == saved


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("executable", type=Path)
    cli.add_argument("--renders", type=Path)
    cli.add_argument("--models", nargs="+", type=int, default=range(340, 347))
    args = cli.parse_args()
    examples = Path(__file__).resolve().parents[1]/"Examples"
    with temp_client(args.executable.resolve(), name="Volta Gallery", isolate_home=True) as (client, _):
        assert "maccad_robot_cell" in client.tool_names()
        gallery = client.call("examples", action="list", collection="robotics")
        assert sorted(item["id"] for item in gallery["examples"]) == list(range(340, 347))
        decode_png(client.call_with_content("examples", action="read", example=346, image=True), strict=True)
    with temp_client(args.executable.resolve(), "--mcp-tools", "motion", name="Volta", isolate_home=True) as (client,tmp):
        assert "maccad_robot_cell" in client.tool_names()
        for code in args.models:
            source, = examples.glob(f"{code} *.maccad")
            original = (source/"manifest.json").read_bytes()
            print("Checking", source.stem, flush=True)
            with DocSession.open_copy(client, source, tmp) as doc:
                exercise(doc, code, args.renders.resolve() if args.renders else None)
            assert (source/"manifest.json").read_bytes() == original
    print("Robot Cell checks passed. Original models unchanged.")
