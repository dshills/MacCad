#!/usr/bin/env python3
"""MOD-70. Generate Doppio and check both physical cam profiles in disposable MCP documents."""
from pathlib import Path
import argparse
import shutil
from maccad_mcp import DocSession, temp_client, DEFAULT_APP, expect_error, near

MODEL = "317 Doppio Camshaft.maccad"
TRACKS = [{"kind":"disk"}, {"kind":"groove","delay":60}]


def check_motion(session, travel):
    frame = session.edit("compound_motion", action="show", angleDegrees=60, detail=True)
    roller = next(b["id"] for b in session.manifest()["bodies"] if b["name"] == "Roller 2")
    offset = next(t["transform"]["translation"] for t in frame["transforms"] if t["body"] == roller)
    near(offset[1], travel)
    session.edit("compound_motion", action="close")


def verify(s):
    original = s.edit("design_cam", action="analyze")
    assert original["generatedSet"], original["request"]
    assert original["request"]["tracks"][1]["delay"] == 60
    before = s.manifest()
    ids = {body["name"]: body["id"] for body in before["bodies"]}
    assembly = s.edit("check_assembly", limit=6)
    assert assembly["passed"] and assembly["complete"], assembly.get("overlaps")
    for i, expected in [(1, 0.04), (2, 0.18)]:
        fit = s.call("measure", kind="clearance", body=ids[f"Cam {i}"], otherBody=ids[f"Roller {i}"])
        assert abs(fit["distanceMM"]-expected) < 0.002 and fit["overlapMM3"] < 1e-6, fit
    print("55 home pairs clear, disk and groove roller allowances checked")
    check_motion(s, 0)
    change = original["request"]["tracks"]
    change[1]["delay"] = 20
    s.edit("design_cam", action="update", tracks=change)
    assert s.manifest()["bodies"] == before["bodies"]
    s.undo()
    assert s.edit("design_cam", action="analyze")["request"]["tracks"][1]["delay"] == 60
    s.redo()
    assert not s.reopen(compact=True)["rebuildIssues"]
    check_motion(s, 4.224)
    assert s.edit("design_cam", action="analyze")["request"]["tracks"][1]["delay"] == 20
    print("Follower 2 moves 4.224 mm after the edit and reopen")


def run(client, folder, out, saved):
    if saved:
        with DocSession.open_copy(client, saved, folder) as s:
            verify(s)
        return
    with DocSession.new(client) as s:
        old = s.revision
        bad = [{"rise":20, "rollerRadiusMM":14}]
        assert not s.edit("design_cam",action="analyze",tracks=bad)["withinLimits"]
        expect_error(lambda:s.edit("design_cam",action="build",tracks=bad))
        d = s.edit("design_cam", action="analyze", tracks=TRACKS, detailTrack=2)
        assert d["withinLimits"] and len(d["samples"]) >= 720
        print("Groove",d["reports"][1])
        s.edit("design_cam", action="preview", tracks=TRACKS)
        assert s.revision == old and not s.manifest()["features"]
        print("Preview preserved the empty document")
        s.edit("design_cam", action="build", tracks=TRACKS)
        expect_error(lambda:s.call("design_cam",action="update",revision=old,tracks=TRACKS))
        assert len(s.manifest()["bodies"]) == 11
        s.undo()
        assert not s.manifest()["features"]
        s.redo()
        s.call("studio",action="show",preset="interactive",frameFill=0.86,
               cameraAngles=dict(azimuth=16,elevation=23),settings=dict(exposure=0.05,lightRotation=13,rimIntensity=210))
        s.edit("saved_view",action="save",name="Doppio")
        if out:
            out.mkdir(parents=True,exist_ok=True)
            s.call("export_image",subject="studio",resolution="hd",path=str((out/"317-doppio.png").resolve()))
        assert not s.reopen(folder/MODEL,compact=True)["rebuildIssues"]
        print("Reopened native 11-body cam set")
        if out:
            shutil.copytree(s.path,out/MODEL)
        verify(s)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("app", nargs="?", default=DEFAULT_APP)
    options = cli.add_mutually_exclusive_group()
    options.add_argument("--out", type=Path)
    options.add_argument("--saved", type=Path)
    args = cli.parse_args()
    with temp_client(args.app, name="Doppio", isolate_home=True) as (client, folder):
        run(client, folder, args.out, args.saved)
