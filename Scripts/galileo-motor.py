#!/usr/bin/env python3
"""MOD-148, MOD-150, MOD-156. Couple Galileo's measured RA inertia to an ELab motor."""
from argparse import ArgumentParser
from copy import deepcopy
import json
from math import isclose, radians
from pathlib import Path
import sys
from shutil import copyfile

from maccad_mcp import EXAMPLES, DocSession, temp_client


SOURCE = EXAMPLES / "383 Galileo Observatory Mount.maccad"
MOTOR = EXAMPLES / "exchange/383-motor.elab"
WORM, RA = 0, 1


def compare_elab(agent, tree, path, expected):
    # Use the project-owned MCP client with no attached browser workspace.
    sys.path.insert(0, str(tree / "scripts"))
    from mcp_client import MCPClient
    client = MCPClient(agent, None, cwd=str(path.parent))
    try:
        client.ask("project.load", dict(path=str(path), discard_changes=True), True)
        client.ask("simulation.pause", mutate=True)
        client.ask("simulation.wait")
        for _ in range(20):
            client.ask("simulation.step", dict(duration_s=.01), True)
        state = client.ask("simulation.wait")["mixed"]["motors"][0]
        print("ELab loaded motor at 200 ms", state["rpm"], state["armature_current_a"])
        assert abs(state["rpm"] - expected["motorRPM"]) < .1
        assert abs(state["armature_current_a"] - expected["currentA"]) < .0001
    finally:
        client.close()


def drive_parameters(doc):
    plan = doc.edit("machine_loads", action="inspect")["savedPlan"]
    axes = plan["axes"]
    assert axes[RA]["start"] == axes[WORM]["start"] == 0
    assert axes[RA]["end"] == 8 and axes[WORM]["end"] == -480 and plan["seconds"] == 6
    gain = axes[WORM]["end"] / axes[RA]["end"]
    # Freeze the declination stage and counterweight slide. At a fixed fraction
    # of the same move, gravity cancels when we compare two durations. The
    # remaining effort is I * alpha for this one rotary degree of freedom.
    draft = deepcopy(plan)
    for axis in draft["axes"][2:]:
        axis["end"] = axis["start"]

    def torque(seconds):
        draft["seconds"] = seconds
        report = doc.edit("machine_loads", action="simulate", plan=draft, samples=5)["report"]
        reaction = report["frames"][1]["reactions"]
        return reaction[RA]["effort"] + gain * reaction[WORM]["effort"]

    # MacCad quintic ramp: s''(u) = 60u(1-u)(1-2u).
    u = .25
    angular_acceleration = radians(axes[RA]["end"]) * 60*u*(1-u)*(1-2*u)
    inertia = (torque(1) - torque(2)) / (angular_acceleration * (1 - 1/4))
    assert inertia > 0
    print("Axis inertia including worm (kg m²)", inertia)
    return dict(seconds=6, axes=[dict(joint=RA, lower=-12, upper=12, inertia=inertia, damping=.3)],
                followers=[dict(joint=WORM, driver=RA, gain=gain)])


def run(doc, folder, args):
    assert not doc.opened["rebuildIssues"]
    saved = doc.edit("experience", action="inspect")["program"]
    traces = doc.edit("experience_control", action="compare", samples=61)["study"]
    assert abs(traces["controlled"]["frames"][-1]["states"][0]["position"] - 8) < .001
    assert traces["uncontrolled"]["frames"][-1]["states"][0]["position"] == 0
    half = deepcopy(saved)
    half["axes"][0]["control"]["target"] = 4
    test = doc.edit("experience", action="simulate", program=half, samples=61)["run"]
    position = test["frames"][-1]["states"][0]["position"]
    assert abs(position - 4) < .001 and abs(position * half["followers"][0]["gain"] + 240) < .001
    print("Half target at 6 s (degrees)", position)
    program = drive_parameters(doc)
    template = folder / MOTOR.name
    copyfile(MOTOR, template)
    doc.edit("experience", action="configure", program=program)
    imported = doc.edit("experience_bench", action="importMotor", axis=0, path=str(template), travel=.2)
    axis = imported["axis"]
    assert axis["volts"] == 12 and axis["travel"] == 360/(30*60)
    loaded = folder / "Loaded.elab"
    doc.edit("experience_bench", action="exportLoad", axis=0, templatePath=str(template), path=str(loaded))
    circuit = json.loads(loaded.read_text())["graph"]
    assert circuit["wires"] == json.loads(template.read_text())["graph"]["wires"]
    equivalent = next(part["power"]["motor"] for part in circuit["components"] if part["kind"] == "dc-motor")
    assert isclose(equivalent["inertia_kg_m2"], axis["motor"]["inertia"] + axis["inertia"]/(30*60)**2)
    assert isclose(equivalent["load_n_m_s_per_rad"], axis["motor"]["load"] + axis["damping"]/(30*60)**2)
    program["axes"] = [axis]
    response = doc.edit("experience", action="simulate", program=dict(program, seconds=.2), samples=2)
    expected = response["run"]["frames"][-1]["states"][0]
    print("MacCad loaded motor at 200 ms", expected["motorRPM"], expected["currentA"])
    if args.agent:
        compare_elab(args.agent, args.elab, loaded, expected)

    axis["control"] = dict(mode="position", target=8, limitV=12, kp=18, ki=0, kd=.6)
    run = doc.edit("experience", action="simulate", program=program, samples=601)["run"]
    final = run["frames"][-1]["states"][0]
    print("Closed loop at 6 s (degrees)", final["position"], "peak A", run["peakAmps"], "energy J", run["suppliedJ"])
    assert not run["events"] and abs(final["position"] - 8) < .001
    assert abs(final["velocity"]) < .001 and run["peakAmps"] < 2
    assert abs(final["position"] * program["followers"][0]["gain"] + 480) < .001
    # Save on the scratch copy only and round-trip the actual feedback program.
    doc.edit("experience", action="configure", program=program)
    doc.save()
    written = json.loads((doc.path / "manifest.json").read_text())["compoundMotion"]["experience"]
    assert written == program
    assert isclose(saved["axes"][0]["inertia"], axis["inertia"], rel_tol=1e-5), "Refresh saved inertia after geometry changes."
    saved["axes"][0]["inertia"] = axis["inertia"]
    assert saved == program


if __name__ == "__main__":
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=Path("/Applications/MacCad.app"))
    parser.add_argument("--source", type=Path, default=SOURCE, help="Galileo package to check on a copy")
    parser.add_argument("--agent", type=Path, help="ELab agent executable supporting --mcp-config")
    parser.add_argument("--elab", type=Path, default=EXAMPLES.parent.parent / "ELab", help="ELab source tree with its scripts")
    args = parser.parse_args()
    with temp_client(args.app, "--mcp-mode", "headless", name="Galileo motor", isolate_home=True) as (client, scratch):
        with DocSession.open_copy(client, args.source.resolve(), scratch) as doc:
            run(doc, scratch, args)
