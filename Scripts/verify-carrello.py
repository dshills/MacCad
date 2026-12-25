#!/usr/bin/env python3
"""MOD-147–149. Operate both rigs using the native MCP host and optional ELab."""
import argparse
from copy import deepcopy
import json
from pathlib import Path
import sys
from carrello import TITLES
from maccad_mcp import DEFAULT_APP, DocSession, EXAMPLES, decode_png, expect_error, temp_client


def compare_motor(folder, path, expected):
    # ELab's own reference client negotiates the local host protocol.
    sys.path.insert(0, str(folder / "scripts"))
    from mcp_client import MCPClient
    client = MCPClient(args.agent, None, cwd=str(path.parent))
    try:
        client.ask("project.load", dict(path=str(path), discard_changes=True), True)
        client.ask("simulation.pause", mutate=True)
        client.ask("simulation.wait")
        for _ in range(20):
            client.ask("simulation.step", dict(duration_s=.01), True)
        motor = client.ask("simulation.wait")["mixed"]["motors"][0]
        print("Loaded at 200 ms, ELab / MacCad rpm", motor["rpm"], expected["motorRPM"])
        assert abs(motor["rpm"] - expected["motorRPM"]) < .1
        assert abs(motor["armature_current_a"] - expected["currentA"]) < .0001
    finally:
        client.close()


def check(doc, n, tmp):
    assert not doc.opened["rebuildIssues"], doc.opened["rebuildIssues"][:1]
    print(n, doc.opened["activeBodyCount"], "active bodies")

    def exp(action, **kw):
        return doc.edit("experience", action=action, **kw)

    start = doc.revision
    inspection = exp("inspect")
    p = inspection["program"]
    assert len(inspection["joints"]) == (2 if n == 369 else 7)
    run = exp("simulate", samples=21)["run"]
    last = run["frames"][-1]["states"]
    print("Events", run["events"], "positions", [round(s["position"], 3) for s in last])
    assert exp("show", fraction=.5, mounted=n == 370)["frame"]["time"] == p["seconds"]/2
    try:
        assert exp("play", fraction=.2)["playing"]
        paused = exp("pause")
        assert not paused["playing"]
        assert paused["frame"]["time"] >= .2 * p["seconds"] - .01
        if n == 370:
            assert paused["mounted"]
            live = exp("command", axis=0, volts=-5)
            assert live["activeProgram"] != live["program"] and live["playing"]
        else:
            expect_error(lambda: exp("command", axis=0, volts=1))
        expect_error(lambda: exp("clear"))
    finally:
        assert not exp("close")["active"]
    if n == 369:
        assert run["contactCount"] == 1 and abs(last[1]["velocity"]-90) < 1e-6
        p["contacts"][0]["bounce"] = 0
        alt = exp("simulate", program=p, samples=2)["run"]
        assert all(abs(s["velocity"]-45) < 1e-6 for s in alt["frames"][-1]["states"])
        assert doc.revision == start
        exp("show", program=p)
        assert not exp("save")["active"]
        assert exp("inspect")["program"] == p
        assert "program" not in exp("clear")
        doc.undo()
        assert exp("inspect")["program"] == p
        doc.save()
        return

    assert all(s["tripped"] for s in last[:2]) and 292 < last[0]["position"] < 294
    assert 35 < run["minimumSlackMM"] < 37 and not run["contactCount"]
    slow = deepcopy(p)
    slow["axes"][0]["travel"] = .4
    slow_end = exp("simulate", program=slow, samples=2)["run"]["frames"][-1]["states"]
    assert not slow_end[0]["tripped"] and slow_end[1]["tripped"]
    test = deepcopy(p)
    test["lead"]["lengthMM"] = 600
    assert exp("simulate", program=test, samples=5)["run"]["minimumSlackMM"] < -20
    trials = [dict(travel=.4, costUSD=25), dict(travel=.65, costUSD=31), dict(travel=.9, costUSD=51)]
    result = doc.edit("experience_trials", axis=0, trials=trials, minimumTravel=580, maxAmps=2, budgetUSD=40)
    print("Reasons", [row["reasons"] for row in result["trials"]])
    assert result["passingIndicesByEnergy"] == [1]
    assert "Over budget" in result["trials"][2]["reasons"]
    assert doc.revision == start
    view = doc.manifest()["savedCameraViews"][0]
    doc.call("saved_view", action="recall", viewID=view["id"])
    for mode in ("experience", "mounted"):
        def export(path, **kw):
            return doc.edit("export_animation", mode=mode, path=str(path), fps=24, **kw)
        proofs = []
        for frame in (0,144,287):
            path = tmp/f"{mode}-{frame}.png"
            assert export(path, proofFrame=frame)["frames"] == 288
            proofs.append(path.read_bytes())
        assert len(set(proofs)) == 3
        if args.movies:
            print("Recording", mode)
            assert export(args.movies/(mode+".mp4"))["frames"] == 288

    def bench(action, **kw):
        return doc.edit("experience_bench", axis=0, action=action, **kw)
    template = EXAMPLES/"exchange/370-motor.elab"
    bad = json.loads(template.read_text())
    bad["graph"]["wires"][1]["connected"] = False
    (tmp/"bad.elab").write_text(json.dumps(bad))
    expect_error(lambda: bench("importMotor", path=str(tmp/"bad.elab")))
    assert bench("importMotor", path=str(template))["axis"]["volts"] == 12
    out = tmp/"Loaded.elab"
    bench("exportLoad", templatePath=str(template), path=str(out))
    expect_error(lambda: bench("exportLoad", templatePath=str(template), path=str(out)))
    assert json.loads(out.read_text())["graph"]["wires"] == json.loads(template.read_text())["graph"]["wires"]
    sample = exp("simulate", program=dict(axes=[p["axes"][0]], seconds=.2), samples=2)
    state = sample["run"]["frames"][-1]["states"][0]
    if args.agent:
        compare_motor(args.elab, out, state)
    expect_error(lambda: bench("calibrate", label="Impossible", speed=90))
    reading = bench("calibrate", label="Illustrative", speed=40)["axis"]["readings"][-1]
    assert 51 < reading["predicted"] < 52
    updated = exp("inspect")["program"]
    assert abs(exp("simulate", samples=13)["run"]["frames"][1]["states"][0]["velocity"] - 40) < .001
    exp("configure", program=updated)
    doc.undo()
    assert exp("inspect")["program"] == p
    doc.redo()
    doc.save()
    assert json.loads((doc.path/"manifest.json").read_text())["compoundMotion"]["experience"] == updated


def verify():
    if args.movies:
        args.movies = args.movies.resolve()
        args.movies.mkdir(parents=True)
    with temp_client(args.app, "--mcp-mode", "headless", name="Carrello", isolate_home=True, timeout=900) as (client, tmp):
        for n, title in TITLES.items():
            source = EXAMPLES/f"{n} {title}.maccad"
            before = (source/"manifest.json").read_bytes()
            if args.gallery:
                assert decode_png(client.call_with_content("examples", action="read", example=n, image=True), strict=True)
            with DocSession.open_copy(client, source, tmp, compact=True) as doc:
                check(doc, n, tmp)
            assert before == (source/"manifest.json").read_bytes()


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--app", type=Path, default=DEFAULT_APP)
    cli.add_argument("--movies", type=Path, help="New folder for both 12-second takes")
    cli.add_argument("--agent", type=Path, help="Also run the exported schematic with this ELab agent")
    cli.add_argument("--elab", type=Path, default=EXAMPLES.parent.parent/"ELab", help="ELab source tree for its MCP client")
    cli.add_argument("--gallery", action="store_true")
    args = cli.parse_args()
    verify()
