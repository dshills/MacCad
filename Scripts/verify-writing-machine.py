#!/usr/bin/env python3
"""MOD-74, MOD-77. Rebuild three cartridges and verify the contact-driven nib through stdio."""
from pathlib import Path
import argparse
import shutil
from maccad_mcp import DEFAULT_APP, EXAMPLES, temp_client, DocSession, expect_error, near

MODELS = {322: "Stella Constellation Plotter", 323: "Calligrafia", 324: "Scrivano"}
STARS = "M 0 32 L 15 21 L 24 26 L 40 20 L 46 7 L 64 4 L 67 17 L 40 20"
PATTERNS = {322: dict(svg=STARS), 323: dict(text="LUNA"), 324: {}}


def trace(s, folder, n):
    m = s.manifest()
    rig = m["compoundMotion"]
    assert all("track" not in j and "swing" not in j for j in rig["joints"])
    assert "rims" not in rig["writingBank"]
    a = s.edit("writing_machine", action="trace", path=str(folder/f"{n}.svg"))
    assert a["ink"] and len(a["camIDs"])==3
    near(a["point"][2],18)
    grips = []
    for angle in [0, 62.5, 120, 173.25, 240, 300, 360]:
        frame = s.edit("writing_machine",action="trace",degrees=angle)
        result = s.edit("compound_motion",action="show",angleDegrees=angle,detail=True)
        pose = next(t for t in result["transforms"] if t["body"]==a["nibID"])["transform"]
        for value, rest, delta in zip(frame["point"], [0,-102,18], pose["translation"]):
            near(value,rest+delta)
        if n == 324 and len(rig["joints"]) > 7:
            fingers = [j for j in rig["joints"] if "liftLever" in j]
            assert len(fingers) == 4
            grips.append(next(t for t in result["transforms"] if t["body"]==fingers[0]["bodies"][0])["transform"]["rotation"])
        s.edit("compound_motion",action="close")
    if grips:
        assert grips[0] == grips[-1] and any(g != grips[0] for g in grips)
    print(n, len(m["bodies"]), "solids", len(a["ink"]), "ink strokes, seven nib positions match")
    return a


def check(s,folder,n):
    original = trace(s,folder,n)
    old=s.revision
    change=dict(text="CAD",widthMM=40)
    s.edit("writing_machine",action="preview",**change)
    assert s.revision==old
    s.edit("writing_machine",action="update",**change)
    revised=s.edit("writing_machine",action="trace")
    assert revised["ink"]!=original["ink"] and revised["camIDs"]==original["camIDs"]
    expect_error(lambda:s.call("writing_machine",action="update",revision=old,**change))
    s.undo()
    assert s.edit("writing_machine",action="trace")["ink"]==original["ink"]
    s.redo()
    assert not s.reopen(compact=True)["rebuildIssues"]
    assert s.edit("writing_machine",action="trace")["ink"]==revised["ink"]
    print("Replaced artwork, kept cam IDs, stale rejection, undo, redo and reopen passed")


def invent(client, folder):
    """Hold stock, output load and the torque ceiling fixed. Negotiate the span."""
    with DocSession.new(client) as s:
        rev = s.revision
        limits = dict(compactM3=True, bedMM=220, torqueLimitNm=2, forceN=14)
        for width in (48, 40, 32, 24):
            request = dict(limits, widthMM=width)
            result = s.edit("writing_machine", action="analyze", **request)
            assert len(result["candidates"]) == 3
            print("Butterfly", width, "mm", [round(c["peakTorqueNm"],3) for c in result["candidates"]])
            if result["feasible"]:
                break
            expect_error(lambda:s.edit("writing_machine", action="build", **request))
        assert width < 48 and result["feasible"] and s.revision == rev
        chosen = result["candidates"][0]
        assert chosen["peakTorqueNm"] <= 2 and chosen["requiredBedMM"] == 220
        s.edit("writing_machine",action="preview", **request)
        assert s.revision == rev and not s.manifest()["features"]
        s.edit("writing_machine",action="build", **request)
        assert not s.reopen(folder/"Compact.maccad", compact=True)["rebuildIssues"]
        stock = s.manifest()["features"][-2]["parameters"]["entities"]
        assert sum(edge.get("radius")==1.7 for edge in stock)==4
        assert max(e["start"][1] for e in stock if "start" in e) == 66
        ink = s.edit("writing_machine", action="trace", path=str(folder/"Compact.svg"))
        assert len(ink["ink"]) == 8
        print("Compact M3 desk and eight strokes verified")


def build(client, folder, out):
    invent(client, folder)
    for n,pattern in PATTERNS.items():
        with DocSession.new(client) as s:
            def perform(action, **kw):
                return s.edit("writing_machine",action=action,**kw)
            plans=perform("analyze",**pattern)
            print(n, plans["candidates"])
            assert len(plans["candidates"])==3 and plans["feasible"]
            expect_error(lambda:perform("build",bedMM=20,**pattern))
            expect_error(lambda:perform("build",torqueLimitNm=.001,**pattern))
            rev=s.revision
            perform("preview",**pattern)
            assert s.revision==rev and not s.manifest()["features"]
            perform("build",**pattern)
            assert not s.reopen(folder/f"{n}.maccad",compact=True)["rebuildIssues"]
            trace(s,folder,n)
            shutil.copytree(s.path,out/f"{n}.maccad")


if __name__=="__main__":
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument("app",nargs="?",default=DEFAULT_APP)
    cli.add_argument("--stock",type=Path)
    cli.add_argument("--source",type=Path,default=EXAMPLES)
    cli.add_argument("--renders",type=Path)
    cli.add_argument("--movie",type=Path)
    args=cli.parse_args()
    with temp_client(args.app,"--mcp-tools","motion,studio",name="Writing machine",isolate_home=True,timeout=360) as (client, folder):
        if args.stock:
            args.stock.mkdir(parents=True,exist_ok=True)
            build(client,folder,args.stock)
        else:
            for n,name in MODELS.items():
                with DocSession.open_copy(client,args.source/f"{n} {name}.maccad",folder) as s:
                    assert not s.opened["rebuildIssues"],s.opened["rebuildIssues"][:3]
                    views=s.manifest()["savedCameraViews"]
                    if args.renders:
                        args.renders.mkdir(parents=True,exist_ok=True)
                        for v in views:
                            s.call("saved_view",action="recall",viewID=v["id"])
                            f=args.renders/f"{n}-{v['name'].lower()}.png"
                            ink = v["name"] != "Layers"
                            if ink:
                                s.edit("compound_motion",action="show",angleDegrees=360)
                            s.call("export_image",subject="studio",resolution="uhd" if n==324 and v==views[0] else "hd",path=str(f.resolve()),overwrite=True)
                            if ink:
                                s.edit("compound_motion",action="close")
                            print(f)
                    if args.movie and n==324:
                        reel=s.edit("export_animation",mode="showreel",path=str(args.movie.resolve()),driveTurns=2,
                            viewIDs=[views[i]["id"] for i in (0,1,2,3,0)],seconds=16,fps=24,holdPercent=38)
                        assert reel["frames"]==384
                    check(s,folder,n)
