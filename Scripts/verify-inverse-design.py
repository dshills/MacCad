#!/usr/bin/env python3
"""MOD-72. Fit timed curves, generate the rotor instruments and compare independent hinge replay."""
import argparse
from math import cos, dist, pi, sin, sqrt
from pathlib import Path
import shutil
from maccad_mcp import DEFAULT_APP, DocSession, EXAMPLES, expect_error, temp_client

MODELS = [
    ("319 Galileo Harmonograph.maccad", "319-galileo.png"),
    ("320 Fibonacci Spiral.maccad", "320-fibonacci.png"),
]


def problem(spiral):
    phases = [2.5 * i for i in range(144)]
    points = []
    for deg in phases:
        t = (deg + (55 if spiral else 22.5)) * pi / 180
        if spiral:
            angle = pi * (1 - cos(t)) + .45 * sin(t)**2 + .3 * sin(2*t) * sin(t)
            radius = 7 * ((1+sqrt(5))/2)**(2*angle/pi)
            points.append([radius*cos(angle), radius*sin(angle)])
        else:
            points.append([46*sin(2*t), 34*sin(3*t + pi/5)])
    return dict(path=points, phasesDegrees=phases, samples=len(phases),
                rpm=12, markTrace=True, families=["harmonic"], harmonicArms=8 if spiral else 4)


def compare(s, fit):
    assert not s.opened["rebuildIssues"]
    report = s.edit("linkage")
    assert report["complete"] and len(report["frames"]) == 145
    first = report["study"]
    assert first["rpm"] == 12 and len(first["drivers"]) == fit["linkCount"]
    trace = [f["trace"] for f in report["frames"]]
    assert dist(trace[-1], trace[0]) < .002
    for p, f in zip(trace[:-1], fit["frames"], strict=True):
        assert dist(p[:2], f["point"]) < .002
    fast = s.edit("linkage", study=dict(first, rpm=24), previewStep=36)
    assert fast["complete"] and fast["study"]["rpm"] == 24
    assert fast["previewStep"] == 36
    assert all(dist(p, f["trace"]) < .002 for p, f in zip(trace, fast["frames"], strict=True))
    reverse = s.edit("linkage", study=dict(first, sweepDegrees=-360), previewStep=36)
    assert reverse["complete"] and reverse["previewStep"] == 36
    assert all(dist(p, f["trace"]) < .002 for p, f in zip(reversed(trace), reverse["frames"], strict=True))
    s.edit("linkage", previewStep=-1)
    print("145 positions matched at 12 and 24 rpm and in reverse")


def dial(s, index, pin):
    body = next(b["id"] for b in s.manifest()["bodies"] if b["name"] == "Dial")
    s.edit("set_body", body=body, customFinish=dict(hex="#073C3E" if index else "#0D2445", metallic=.42, roughness=.3))
    depth = .05 * pin
    name = "F I B O N A C C I" if index else "G A L I L E O"
    cut = s.edit("engrave", support=dict(body=body, cap="end"), text=name,
                 height=3.2 if index else 5, offsetY=-51 if index else -65, depth=depth,
                 font="AvenirNext-DemiBold")
    assert cut["removedMM3"] > 0
    faces = s.call("get_topology", body=body, kind="face", space="authored", limit=500,
                   filter=dict(surface="plane", nearPointMM=[0,-55,-.4*pin],withinMM=48))
    floors = [f["reference"] for f in faces["items"] if abs(f["pointMM"][2] + .4*pin + depth) < 1e-5]
    assert len(floors) == len(name.replace(" ", ""))
    for face in floors:
        s.edit("set_body", body=body, faceReference=face,
               customFinish=dict(hex="#FFE58D", metallic=.16, roughness=.35))


def verify(client, folder, index, out):
    model, image = MODELS[index]
    spec = problem(index)
    with DocSession.new(client) as s:
        before = s.revision
        preset = "fibonacci" if index else "galileo"
        default = s.edit("motion_designer", preset=preset)["candidates"][0]
        assert default["markTrace"] and default["linkCount"] == spec["harmonicArms"]
        expect_error(lambda:s.edit("motion_designer", preset=preset, **spec))
        expect_error(lambda:s.edit("motion_designer"))
        fit = s.edit("motion_designer", **spec, detailRank=1)["candidates"][0]
        assert abs(default["maxErrorMM"] - fit["maxErrorMM"]) < .001
        assert fit["maxErrorMM"] < (.75 if index else .001), fit["maxErrorMM"]
        assert fit["linkCount"] == spec["harmonicArms"]
        print(model, "peak", fit["maxErrorMM"], "RMS", fit["rmsErrorMM"], "pin", fit["pinDiameterMM"])
        bad = dict(spec, phasesDegrees=[0, 120])
        expect_error(lambda:s.edit("motion_designer", **bad))
        assert not s.edit("motion_designer", **spec, minPinMM=100)["candidates"]
        if index:
            expect_error(lambda:s.edit("motion_designer", **spec, buildRank=1, maxErrorMM=.1))
        else:
            options = s.edit("motion_designer", **dict(spec, families=["sixBar", "fourBar", "crankSlider", "harmonic"]),
                             objective="fabrication")["candidates"]
            # A brief demand between output frames must still disqualify the build.
            pulse = dict(path=[[0,0],[36,0],[290,0],[36,0]], phasesDegrees=[0,90,92,94],
                         families=["crankSlider","harmonic"], samples=72)
            peaks = s.edit("motion_designer", **pulse)["candidates"]
            assert len(peaks) == 2 and all(p["peakErrorDegrees"] == 92 for p in peaks)
            expect_error(lambda:s.edit("motion_designer", **pulse, buildRank=1, maxErrorMM=200), "exceeds")
            assert len(options) == 4
            assert all(c["stockLengthMM"] > 0 and c["fabricationPenalty"] > 0 for c in options)
            assert [c["score"] for c in options] == sorted(c["score"] for c in options)
        s.edit("motion_designer", **spec, buildRank=1, preview=True)
        assert before == s.revision and not s.manifest()["features"]
        assert s.edit("motion_designer", **spec, buildRank=1)["built"]
        expect_error(lambda:s.call("motion_designer", **spec, revision=before, buildRank=1))
        s.undo()
        assert not s.manifest()["features"]
        s.redo()
        dial(s, index, fit["pinDiameterMM"])
        s.call("studio", action="show", preset="interactive", frameFill=.93,
               cameraAngles=dict(azimuth=-90, elevation=42),
               settings=dict(lightRotation=-32, exposure=.24, rimIntensity=165,
                             gradientStart="#07111F", gradientEnd="#253C52", gradientAngle=38))
        s.edit("saved_view", action="save", name="Fibonacci" if index else "Galileo")
        s.reopen(folder/model, compact=True)
        compare(s, fit)
        if out:
            shutil.copytree(s.path, out/model)
            view = s.manifest()["savedCameraViews"][0]
            s.call("saved_view", action="recall", viewID=view["id"])
            s.call("export_image", subject="studio", resolution="hd", path=str((out/image).resolve()))
    if (EXAMPLES/model).exists():
        with DocSession.open_copy(client, EXAMPLES/model, folder, name="Copy "+model) as s:
            compare(s, fit)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("app", nargs="?", default=DEFAULT_APP)
    cli.add_argument("--out", type=Path)
    args = cli.parse_args()
    if args.out:
        args.out.mkdir(parents=True)
    with temp_client(args.app, "--mcp-tools", "motion,studio,spatial", name="Inverse design", isolate_home=True,
                     timeout=180) as (client, tmp):
        for index in range(len(MODELS)):
            verify(client, tmp, index, args.out)
