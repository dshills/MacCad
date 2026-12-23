#!/usr/bin/env python3
"""MOD-91…96. Exercise Torricelli through the native MCP host on disposable copies."""
import argparse
import json
import math
import time
from pathlib import Path

from maccad_mcp import (DEFAULT_APP, EXAMPLES, PNG_SIGNATURE, DocSession,
                        check_joint_rotation, expect_error, near, param, temp_client)
from torricelli_holder import SHIM, LIFT, PULL


def holder(s, views, out):
    """MOD-94…96. Exercise actual seats and a shim swap on the saved compound."""
    model = s.manifest()
    ids = {b["name"]:b["id"] for b in model["bodies"]}
    scope = [b for b in model["compoundMotion"]["turning"]["tools"] if b != ids["Quick change post"]]
    assert len(scope) == 13

    def check_assembly(**changes):
        args = dict(bodyIDs=scope)
        if changes:
            args["variation"] = [dict(name=k,value=v) for k,v in changes.items()]
        report = s.edit("check_assembly", **args)
        assert report["complete"], report["issues"]
        return report

    def set_stack(shim=1, lift=0, pull=0):
        s.edit("set_parameters", parameters=[param(SHIM,shim), param(LIFT,lift), param(PULL,pull)])

    def check_fit(a, b, gap=0):
        result = s.call("measure", kind="clearance", body=ids[a], otherBody=ids[b])
        near(result["distanceMM"], gap, .0001)
        near(result["overlapMM3"], 0, .0001)

    def check_stack(lift):
        insert, = s.call("design_brief",query="Carbide insert")["items"]
        near(insert["maximumMM"][2], lift)
        near(insert["maximumMM"][1], -22)
        check_fit("Setting shim", "T16 carrier")
        check_fit("Tool holder", "Setting shim")
        check_fit("Tool holder", "T16 carrier")
        check_fit("Carbide insert", "Tool holder")
        check_fit("Insert lock", "Carbide insert")
        check_fit("Insert lock", "Tool holder", .01)
        for suffix in ("", " · 2", " · 3"):
            check_fit("M8 clamp"+suffix, "T16 carrier", .01)
            check_fit("M8 clamp"+suffix, "Tool holder")
            check_fit("M8 clamp"+suffix, "Jam nut"+suffix, .01)

    check_fit("T16 carrier", "Quick change post")
    for suffix in ("", " · 2"):
        check_fit("Carrier bolt"+suffix, "Quick change post", .01)
        check_fit("Carrier bolt"+suffix, "T16 carrier")
    check_stack(0)
    home = check_assembly()
    assert home["passed"], home["overlaps"]
    oversize = check_assembly(**{SHIM:3.1})
    assert not oversize["passed"]
    hit, = oversize["overlaps"]
    assert set(hit["names"]) == {"T16 carrier", "Tool holder"}
    near(hit["volumeMM3"],104.92,.01)
    print(f"T16 fit passed over {home['scopePairCount']} pairs. 3.1 mm shim blocked the slot.")
    if out:
        for name in ("Torricelli", "Seat", "T16"):
            s.call("saved_view", action="recall", viewID=views[name])
            s.call("export_image", subject="viewport", resolution="hd",
                   path=str(out / (name+".png")), overwrite=True)
        for i,name in enumerate(("Tool holder", "T16 carrier", "Carbide insert")):
            pdf = out / f"t16-{i}.pdf"
            s.edit("shop_drawing", action="export", body=ids[name], path=str(pdf), overwrite=True)
            assert pdf.read_bytes().startswith(b"%PDF-")
    for travel in (0,12,24,32):
        pose = check_assembly(**{LIFT:1,PULL:travel})
        assert pose["passed"], pose["overlaps"]
    set_stack(lift=1,pull=32)
    check_fit("Setting shim", "T16 carrier", 10.5)
    check_fit("Carbide insert", "Tool holder")
    check_fit("Jam nut", "T16 carrier", 1)
    if out:
        s.call("export_image", subject="viewport", resolution="hd",
               path=str(out / "Released.png"), overwrite=True)
    set_stack(shim=1.25)
    assert not s.reopen(compact=True)["rebuildIssues"]
    check_stack(.25)
    print("T16 carrier, screw clearances, clamp and seat contacts passed at center and +0.25 mm.")


def axis(result, name):
    return next(a for a in result["machine"]["axes"] if a["axis"] == name)


def motion(s, run, view, render):
    initial = run("inspect", detail=True)
    assert initial["configured"] and not initial["active"]
    setup, joints = initial["setup"], initial["joints"]
    controls = {}
    for binding in setup["bindings"]:
        controls.setdefault(binding["channel"], joints[binding["joint"]]["bodies"][0])

    def pick(channel, **kwargs):
        return run("operate", bodyID=controls[channel], **kwargs)

    def control(**kwargs):
        return run("control", commands=[kwargs])

    revision = s.revision
    assert pick("gear")["machine"]["gearName"] == "Direct"
    reduced = dict(setup, gears=setup["gears"][:1])
    expect_error(lambda: run("save", setup=reduced, preview=True), "Close Machine Controls")
    expect_error(lambda: run("clear"), "Close Machine Controls")
    assert run("inspect")["machine"]["gearName"] == "Direct"
    near(pick("feed")["machine"]["feedMMPerTurn"], .25)
    assert pick("engagement")["machine"]["state"]["engagement"] == "feed"
    fed = run("control", commands=[{"turns": 8}], detail=True)
    transforms = {t["body"]: t["transform"] for t in fed["transforms"]}
    near(transforms[controls["carriage"]]["translation"][0], -2)
    near(axis(fed, "carriage")["positionMM"], 2)
    near(fed["machine"]["state"]["feedRodTurns"], 1)
    expect_error(lambda: pick("carriageWheel"))
    assert pick("halfNut")["machine"]["state"]["engagement"] == "thread"
    near(pick("thread")["machine"]["threadMMPerTurn"], 2)
    near(pick("thread")["machine"]["threadMMPerTurn"], 25.4 / 20)
    threaded = run("control", commands=[{"turns": 1}], detail=True)
    near(axis(threaded, "carriage")["positionMM"], 3.27)
    near(threaded["machine"]["state"]["feedRodTurns"], 1)
    near(threaded["machine"]["state"]["leadScrewTurns"], 1.27 / 6)
    screw = next(t for t in threaded["transforms"] if t["body"] == controls["leadScrew"])
    check_joint_rotation(screw["transform"]["rotation"], (1, 0, 0), 360 * 1.27 / 6)
    for direction, expected in (("neutral", 9), ("reverse", 8)):
        assert pick("lever")["machine"]["state"]["direction"] == direction
        near(control(turns=1)["machine"]["state"]["spindleTurns"], expected)
    assert not pick("clutch")["machine"]["state"]["clutch"]
    near(control(turns=1)["machine"]["state"]["spindleTurns"], 8)
    cross = control(clutch=True, direction="forward", engagement="cross", gear=2, turns=2)
    near(cross["machine"]["state"]["spindleTurns"], 12)
    near(axis(cross, "cross")["positionMM"], 1)
    expect_error(lambda: pick("crossWheel"))
    print("Body picks, feed, threading, reversing, clutch and world transforms passed.")

    run("reset")
    view("Transmission")
    cutaway = run("control", cutaway=True)
    assert cutaway["cutaway"] and set(cutaway["hidden"]) - set(initial["hidden"]) == set(setup["covers"])
    render("Cutaway")
    run("reset")
    if "readout" in initial:
        view("Readout")
        pick("gear")
        pick("halfNut")
        direct = control(turns=1)
        near(axis(direct, "carriage")["positionMM"], 1.5)
        assert direct["readings"] == [44, 183.5]
        render("Readout")
        run("reset")
    near(axis(pick("crossWheel", wheelTurns=.5), "cross")["positionMM"], 1)
    near(axis(control(zero="cross"), "cross")["droMM"], 0)
    near(axis(pick("crossWheel", wheelTurns=-.01), "cross")["positionMM"], 1)
    moved = pick("crossWheel", wheelTurns=-.02)
    near(axis(moved, "cross")["droMM"], -.02)
    near(axis(moved, "cross")["positionMM"], .98)
    for wheel in ("carriage", "compound", "quill"):
        moved = pick(wheel + "Wheel")
        near(axis(moved, wheel)["wheelTurns"], .25)
    if "readout" in initial:
        readings = {r["axis"]: value for r, value in zip(initial["readout"], moved["readings"])}
        near(readings["cross"], 42.04)
        near(readings["carriage"], 184)
        assert set(moved["hidden"]) != set(initial["hidden"])
    expect_error(lambda: run("control", commands=[{"gear": 2}, {"wheel": "quill", "wheelTurns": 1000}]))
    expect_error(lambda: run("reset", revision=revision + 1))
    assert run("inspect")["machine"] == moved["machine"]
    print("Four handwheels, backlash, DRO, atomic travel rejection and stale revisions passed.")

    run("reset")
    view("Turning")
    sets = {row["chuck"]: {body for i in row["joints"] for body in joints[i]["bodies"]}
            for row in setup["chuckSets"]}
    for chuck in ("scroll", "independent", "collet"):
        independent = chuck == "independent"
        command = dict(chuck=chuck, openingMM=2)
        if independent:
            command["jaw"] = 2
        result = run("control", commands=[command], detail=True)
        assert result["machine"]["chuck"] == chuck
        assert result["machine"]["state"]["openings"] == ([0, 2, 0, 0] if independent else [2] * 4)
        for group, ids in sets.items():
            assert ids.isdisjoint(result["hidden"]) if group == chuck else ids.issubset(result["hidden"])
        transforms = {t["body"]: t["transform"] for t in result["transforms"]}
        for binding in setup["bindings"]:
            joint = joints[binding["joint"]]
            body = joint["bodies"][0]
            if body in sets[chuck] and binding["channel"].startswith("jaw"):
                offset = 2 if not independent or binding["channel"] == "jaw2" else 0
                expected = [component * offset for component in joint["axis"]]
                near(math.dist(transforms[body]["translation"], expected), 0)
        # Include the stationary chip hood and only the mounted chuck.
        survey = run("check", samples=24, clearanceMM=2)["clearance"]
        assert survey["complete"] and survey["passed"] and survey["posesChecked"] == 34, (chuck, survey)
        if independent:
            render("Independent")
            expect_error(lambda: control(openingMM=3))
    run("reset")
    assert run("play", rpm=30)["playing"]
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline and run("inspect")["machine"]["state"]["inputTurns"] == 0:
        time.sleep(.05)
    paused = run("pause")
    assert not paused["playing"] and paused["machine"]["state"]["spindleTurns"] > 0
    assert not run("close")["active"] and s.revision == revision
    print("Three chuck assemblies, clearance, visibility, playback and non-destructive close passed.")

    # Change one ratio on the copy. Keep the optional path and physical display.
    payload = {key: initial[key] for key in ("setup", "turning", "readout") if key in initial}
    setup["gears"][0]["ratio"] = .75
    proposed = run("save", preview=True, **payload)
    assert proposed["preview"]
    near(proposed["machine"]["ratio"], .75)
    near(run("inspect")["machine"]["ratio"], .5)
    run("save", **payload)
    assert s.revision > revision and not s.reopen(compact=True)["rebuildIssues"]
    reopened = run("inspect", detail=True)
    assert all(reopened[k] == v for k, v in payload.items())
    near(reopened["machine"]["ratio"], .75)
    assert not run("clear", preview=True)["configured"]
    assert run("inspect")["configured"]
    assert not run("clear")["configured"] and not run("inspect")["configured"]
    s.undo()
    restored = run("inspect", detail=True)
    assert all(restored[k] == v for k, v in payload.items())
    s.save()
    print("Setup preview, save, reopen, clear preview, clear and undo passed.")


def turning(s, run, view, render):
    revision = s.revision
    profile = run("inspect", detail=True)["turning"]
    view("Turning")
    manual = run("control", commands=[{"gear": 1, "feed": 1, "thread": 0}])["machine"]
    previous = 0
    step_volume = math.pi * ((20**2 - 17**2) * 115 + (17**2 - 14**2) * 65)
    for t, phase in ((0, "Approach"), (.05, "Infeed"), (.17, "Turn 1"), (.32, "Retract"),
                     (1/3, "Approach"), (.5, "Turn 2"), (2/3, "Approach"),
                     (.88, "Thread"), (1, "Retract")):
        result = run("cut", fraction=t)
        cut = result["cut"]
        assert cut["phase"] == phase and cut["removedMM3"] >= previous - 1e-6
        previous = cut["removedMM3"]
        near(cut["fraction"], t)
        near(cut["tipMM"][0], 185 - axis(result, "carriage")["positionMM"])
        near(cut["tipMM"][1], -22 + axis(result, "cross")["positionMM"])
        near(cut["spindleTurns"], result["machine"]["state"]["spindleTurns"])
        if t == 2/3:
            near(cut["removedMM3"], step_volume)
            near(cut["diameterMM"], 28)
            near(result["machine"]["state"]["leadScrewTurns"], 0)
            render("Stepped")
    assert cut["removedMM3"] > step_volume
    near(cut["threadLengthMM"], 45)
    near(cut["spindleTurns"], 750)
    near(result["machine"]["state"]["feedRodTurns"], 90)
    near(result["machine"]["state"]["leadScrewTurns"], 7.5)
    render("Threaded")
    expect_error(lambda: run("control", commands=[{"turns": 1}]))
    assert run("inspect")["cut"] == cut
    near(run("cut", fraction=0)["cut"]["removedMM3"], 0)
    assert run("cut", fraction=.8, play=True, seconds=30)["playing"]
    assert not run("pause")["playing"]
    assert run("manual")["machine"] == manual
    print(f"Stepped blank and 45 mm thread passed at 750 turns, {cut['removedMM3']:.1f} mm³ removed.")

    clear = run("check", samples=24, clearanceMM=2)["clearance"]
    assert clear["passed"] and clear["complete"] and clear["posesChecked"] > 25, clear
    short = run("check", fraction=.1, samples=1, clearanceMM=15)["clearance"]
    assert short["complete"] and not short["passed"] and short["posesChecked"] == 4, short
    conflict = short["firstConflict"]
    assert conflict["tool"] in profile["tools"] and conflict["obstacle"] in profile["obstacles"]
    near(conflict["fraction"], .2 / 3)
    near(conflict["gapMM"], 13.86375, .01)
    assert run("inspect")["machine"] == manual
    print(f"Tool-to-fixture survey passed at {clear['posesChecked']} poses. "
          f"Raised clearance detected {conflict['gapMM']:.2f} mm gap.")
    run("control", commands=[{"thread": 2}])
    turns = run("cut", fraction=1)["cut"]["spindleTurns"]
    near(turns, 720 + 45 * 20 / 25.4)
    if view("Insert", optional=True):
        run("control", commands=[{"gear": 1, "feed": 1, "thread": 0}])
        run("cut", fraction=.92)
        render("Insert")
    assert not run("close")["active"] and s.revision == revision
    print("20 TPI selection, scrub, cut playback and manual return passed.")


def verify(s, exercise, views, out):
    assert not s.opened["rebuildIssues"] and s.opened["activeBodyCount"] > 1000

    def run(action, **kwargs):
        return s.edit("toolroom", action=action, **kwargs)

    def view(name, optional=False):
        if not out or optional and name not in views:
            return False
        run("close")
        s.call("saved_view", action="recall", viewID=views[name])
        return True

    def render(label):
        if out:
            path = out / f"{label}.png"
            s.call("export_image", subject="viewport", resolution="hd", path=str(path), overwrite=True)
            assert path.read_bytes().startswith(PNG_SIGNATURE)

    exercise(s, run, view, render)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("app", nargs="?", default=DEFAULT_APP)
    cli.add_argument("--model", type=Path, default=EXAMPLES / "339 Torricelli.maccad")
    cli.add_argument("--renders", type=Path)
    args = cli.parse_args()
    if args.renders:
        args.renders = args.renders.resolve()
        args.renders.mkdir(parents=True, exist_ok=True)
    source = args.model / "manifest.json"
    original = source.read_bytes()
    views = {v["name"]: v["id"] for v in json.loads(original)["savedCameraViews"]}
    with temp_client(args.app, name="T16 fit", isolate_home=True) as (client,tmp):
        with DocSession.open_copy(client, args.model, tmp) as doc:
            holder(doc, views, args.renders)
    for exercise in (motion, turning):
        with temp_client(args.app, "--mcp-tools", exercise.__name__, name="Torricelli",
                         isolate_home=True, timeout=300) as (client, tmp):
            assert "maccad_toolroom" in client.tool_names()
            with DocSession.open_copy(client, args.model, tmp) as doc:
                verify(doc, exercise, views, args.renders)
    assert source.read_bytes() == original
    if args.renders:
        assert (args.renders / "Stepped.png").read_bytes() != (args.renders / "Threaded.png").read_bytes()
    print("Both MCP catalogs passed. Source manifest unchanged.")
