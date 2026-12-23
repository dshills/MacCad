#!/usr/bin/env python3
"""MOD-103…108. Verify saved Digital Factory programs using an isolated native host."""
import argparse
from copy import deepcopy
import json
import math
from pathlib import Path
import struct
import time

from maccad_mcp import DocSession, decode_png, temp_client


def exercise(doc, n, folder, renders, model, deep):
    def factory(action, **args):
        return doc.edit("factory", action=action, **args)

    def reject(action, **args):
        try:
            factory(action, **args)
        except RuntimeError as error:
            assert "schema" not in str(error).lower(), error
            return
        raise AssertionError(f"Expected rejection of {action}")

    assert not doc.opened["rebuildIssues"]
    info = factory("inspect", detail=True)
    assert info["configured"] and not info["active"]
    setup, duration = info["setup"], info["duration"]
    slots = {s["name"]: s["end"] for s in info["slots"]}
    saved = doc.revision
    result = factory("study")
    study = result["study"]
    assert result["acceptable"], (study["issues"], study["readings"])
    assert len(study["slots"]) == len(setup["operations"])
    check = factory("collision", budget=16384)["collision"]
    if n in (349, 352, 353):
        assert check["status"] == "contact", check
        hit = check["hit"]
        assert setup["body"] in (hit["first"], hit["second"])
        expected = {349: 0.55, 352: 1.699, 353: 6.459}[n]
        assert abs(hit["seconds"]-expected) <= 0.002, hit
        print(f'First uncut stock contact at {hit["seconds"]:.4f} s')
    else:
        assert check["status"] == "clear", check
    if n in (347, 348):
        if n == 347:
            contacts = factory("contacts", seconds=slots["Clamp"], allowed=[])["contacts"]
            assert len(contacts["hits"]) == 3 and "reason" not in contacts
            raw = factory("collision", allowed=[])["collision"]
            assert raw["status"] == "contact" and abs(raw["hit"]["seconds"]-1) < 0.001
            reject("save", setup=dict(setup, blank=dict(length=50, diameter=90)), preview=True)
        dimension, size, travel = ("diameter", 56, 12) if n == 347 else ("depth", 72, 16)
        setup["blank"][dimension] = size
        setup["operations"][0]["waitFor"] = "ready"
        factory("save", setup=setup, preview=True)
        assert factory("inspect")["grip"]["travelMM"] != travel and saved == doc.revision
        factory("save", setup=setup)
        assert doc.revision != saved
        reject("clear", revision=saved)
        doc.reopen(compact=True)
        assert factory("seek", seconds=1)["waiting"] == "ready"
        factory("signal", signals=["ready"])
        clamped = factory("seek", seconds=slots["Clamp"])
        assert clamped["grip"]["travelMM"] == travel
        assert clamped["slides"] == [travel]*len(setup["fixture"]["slides"])
        factory("close")
        factory("clear")
        assert not factory("inspect")["configured"]
        doc.undo()
        assert factory("inspect")["configured"]
        doc.save()
        return
    if n == 349:
        fast, invalid = deepcopy(setup), deepcopy(setup)
        fast["operations"][0]["seconds"] *= 0.9
        op = next(s for s in invalid["operations"] if s["name"] == "Rough 3")
        op["tool"].update(reach=1, cornerRadius=3, accessWidth=12)
        invalid.update(finishedSize=[120, 80, 32], allowance=1)
        issues = factory("study", setup=invalid)["study"]["issues"]
        assert {"reach", "corner", "access", "allowance"} <= {i["code"] for i in issues}
        ranking = factory("compare", candidates=[invalid, setup, fast], goal="time")
        assert ranking["recommended"] == 2 and not ranking["ranking"][-1]["feasible"]
        assert 0 < factory("seek", seconds=slots["Rough 3"])["removedMM3"] < study["wasteMM3"]
        assert "polygonal" in study["volumeMethod"] and abs(study["wasteMM3"]-45494.42) < 0.05
    elif n == 350:
        before = factory("seek", seconds=slots["Sub clamp"]-0.0001)
        after = factory("seek", seconds=slots["Main release"])
        assert math.dist(before["centers"][0], after["centers"][0]) < 0.001
        assert before["carriers"] != after["carriers"]
    elif n == 351:
        assert len(study["readings"]) == 6
        setup["blank"]["diameter"] = 59
        failure = factory("study", setup=setup)
        assert not failure["acceptable"] and sum(not p["passed"] for p in failure["study"]["readings"]) == 4
    elif n in (352, 353):
        assert abs(study["wasteMM3"]-116481.64) < 0.05
        if deep:
            # Against the raw stock only. Never store these extra exemptions in the program.
            interfaces = [dict(first=setup["body"], second=b["id"]) for b in model["bodies"]
                          if b["name"].split(" · ")[0] in {"Carbide insert", "Insert nose", "Boring bar",
                                                           "Boring insert", "Optical probe"}
                          or b["name"] in {"Soft insert · 4", "Soft insert · 5", "Soft insert · 6"}]
            assert len(interfaces) == (20 if n == 353 else 17)
            clearance = factory("collision", budget=65536, allowed=setup["contacts"]+interfaces)["collision"]
            assert clearance["status"] == "clear", clearance
            assert math.isclose(clearance["clearThroughSeconds"], duration)
            print(f'{n}: {clearance["probes"]} probes clear with {len(interfaces)} extra stock pairs excluded')
        if n == 353:
            serial = deepcopy(setup)
            for step in serial["operations"]:
                step.pop("parallel", None)
            assert factory("compare", candidates=[serial, setup], goal="time")["recommended"] == 1
            assert abs(study["savedSeconds"]-3.2) < 0.001
            assert len(study["readings"]) == 1
            assert math.dist(info["grip"]["center"], [-176.5, 0, 780]) < 0.001, info["grip"]
            assert factory("play", speed=2)["playing"]
            time.sleep(0.25)
            assert factory("pause")["seconds"] > 0
    end = factory("seek", seconds=duration)
    assert "waiting" not in end and end["removedMM3"] == study["wasteMM3"]
    if n in (350, 352, 353):
        center = [323, -380, 780] if n == 353 else [275, 0, 0]
        assert math.dist(end["centers"][0], center) < 0.001
    if n in (349, 352, 353):
        stl = folder/f"{n}.stl"
        factory("export", path=str(stl))
        binary = stl.read_bytes()
        assert len(binary) == 84+50*struct.unpack_from("<I", binary, 80)[0] > 84
        if n == 353 and (folder/"352.stl").exists():
            assert binary == (folder/"352.stl").read_bytes()
        print(f'{n}: {duration:.2f} s, {study["wasteMM3"]:.2f} mm³ removed, {len(binary)} STL bytes')
    assert factory("seek", seconds=0)["removedMM3"] == 0
    factory("close")
    if renders and n in (349, 352, 353):
        renders.mkdir(exist_ok=True, parents=True)
        for view, position in {349: [("Pocket", duration)], 352: [("Counterspindle", duration)],
                               353: [("Vettore", 0), ("Operator", 0), ("Tooling", slots.get("Thread")), ("Spindles", slots.get("Thread")),
                                     ("Inspection", slots.get("Inspect"))]}[n]:
            camera = next(v for v in model["savedCameraViews"] if v["name"] == view)
            doc.call("saved_view", action="recall", viewID=camera["id"])
            factory("seek", seconds=position)
            doc.call("export_image", subject="viewport", resolution="hd",
                     path=str(renders/f"{n}-{view}.png"), overwrite=True)
            factory("close")
    assert not factory("inspect")["active"] and doc.revision == saved


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("executable", type=Path)
    cli.add_argument("--renders", type=Path)
    cli.add_argument("--deep", action="store_true", help="Also sweep past expected raw-blank contacts on 352 and 353")
    cli.add_argument("--examples", type=Path, default=Path(__file__).resolve().parents[1]/"Examples")
    cli.add_argument("--models", nargs="+", type=int, default=range(347, 354))
    args = cli.parse_args()
    examples = args.examples
    with temp_client(args.executable.resolve(), name="Factory Gallery", isolate_home=True) as (client, _):
        assert "maccad_factory" in client.tool_names()
        gallery = client.call("examples", action="list", collection="factory")
        assert sorted(item["id"] for item in gallery["examples"]) == list(range(347, 354))
        decode_png(client.call_with_content("examples", action="read", example=353, image=True), strict=True)
    with temp_client(args.executable.resolve(), "--mcp-tools", "motion", name="Factory", isolate_home=True, timeout=900 if args.deep else 300) as (client, tmp):
        assert "maccad_factory" in client.tool_names()
        for code in args.models:
            source, = examples.glob(f"{code} *.maccad")
            original = (source/"manifest.json").read_bytes()
            print("Checking", source.stem, flush=True)
            with DocSession.open_copy(client, source, tmp) as document:
                exercise(document, code, tmp, args.renders.resolve() if args.renders else None, json.loads(original), args.deep)
            assert (source/"manifest.json").read_bytes() == original
    print("Digital Factory checks passed. Original models unchanged.")
