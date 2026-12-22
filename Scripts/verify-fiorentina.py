#!/usr/bin/env python3
"""MOD-80/81/83. Drive the diamond comb and validate the measured cut over MCP."""
import argparse
import shutil
from pathlib import Path
from math import pi, cos, sin, radians
from maccad_mcp import DEFAULT_APP, EXAMPLES, DocSession, temp_client, expect_error, near, decode_png

NAME="331 Fiorentina Rose Engine.maccad"


def generate(s, folder, out):
    rev=s.revision
    trial=s.call_with_content("rose_engine",revision=rev,action="compare")
    result=trial["structuredContent"]
    (out/"comparison.png").write_bytes(decode_png(trial,strict=True))
    assert len(result["candidates"])==6 and result["feasible"]
    for i,item in enumerate(result["candidates"],1):
        print(i,item["style"],item["pattern"]["gearing"],item["camLobes"],item["torqueNm"],item["warnings"])
    expect_error(lambda:s.edit("rose_engine",action="build",stockLimitMM=20))
    expect_error(lambda:s.edit("rose_engine",action="build",torqueLimitNm=.001))
    expect_error(lambda:s.edit("rose_engine",action="build",petals=7,gearing=2))
    for rank in range(2,7):
        volume=s.edit("rose_engine",action="preview",rank=rank)["result"]["removedMM3"]
        assert 0 < volume < 100
    check=s.edit("rose_engine",action="preview")["result"]
    assert not s.manifest()["features"] and s.revision==rev
    result=s.edit("rose_engine",action="build")["result"]
    near(result["removedMM3"],check["removedMM3"])
    near(result["finishedMM3"]+result["removedMM3"],pi*(19**2-1.5**2)*3,1e-4)
    print("Kernel volume",result)
    assert not s.reopen(folder/"Machine.maccad",compact=True)["rebuildIssues"]
    shutil.copytree(s.path,out/"Machine.maccad")


def exercise(s, out=None, video=False):
    m=s.manifest()
    current=s.edit("rose_engine",action="inspect")
    p=current["pattern"]
    assert p["petals"]==12 and p["lanes"]==3
    visible=s.edit("rose_engine",action="trace")
    print(len(m["bodies"]),"bodies,",visible["removedMM3"],"mm³ cut")
    assert len(visible["pathsMM"])==3
    for path in visible["pathsMM"]:
        assert path[0]==path[-1]
    phases=[0,15,90,180,271.25,360,-180]
    for a in phases:
        trace=s.edit("rose_engine",action="trace",degrees=a)
        show=s.edit("compound_motion",action="show",angleDegrees=a,detail=True)
        body=next(b for b in show["transforms"] if b["body"]==current["dialID"])["transform"]
        near(body["translation"][0]+100*sin(radians(a)),trace["travelMM"],1e-5)
        x,y=trace["pathsMM"][0][-1]
        near(y*cos(radians(a))-x*sin(radians(a)),0,1e-6)
        if a==15: near(trace["travelMM"],6.6)
        if abs(a)==180: near(trace["removedMM3"],visible["removedMM3"]/2)
        if a==0: near(trace["removedMM3"],0)
        s.edit("compound_motion",action="close")
    print("Seven spindle positions and three stock volumes verified")
    expect_error(lambda:s.edit("rose_engine",action="trace",degrees=-361))
    standard=s.edit("connected_drive",action="analyze",handleDegrees=[180])
    assert standard["spindleDegrees"]>170
    drive=s.edit("connected_drive",action="show",handleDegrees=[90,180],detail=True,backlashDegrees=0,loadNM=0.05,dragNM=0,efficiency=1,torqueLimitNM=10)
    near(drive["spindleDegrees"],180)
    s.edit("connected_drive",action="close")
    if out:
        out.mkdir(parents=True,exist_ok=True)
        views=m["savedCameraViews"]
        def shot(v, name):
            s.call("export_image",subject="studio",resolution="uhd" if v==views[0] else "hd",path=str((out/f"331-{name}.png").resolve()),overwrite=True)
        for v in views:
            s.call("saved_view",action="recall",viewID=v["id"])
            shot(v,v["name"].lower())
            if v["name"]=="Diamond":
                for degree in [0,180]:
                    s.edit("compound_motion",action="show",angleDegrees=degree)
                    shot(v,str(degree))
                    s.edit("compound_motion",action="close")
            print(v["name"])
        if video:
            ids={v["name"]:v["id"] for v in views}
            film=s.edit("export_animation",mode="showreel",path=str((out/"331-fiorentina.mp4").resolve()),
                        viewIDs=[ids[n] for n in ["Fiorentina","Wheel","Face","Diamond","Fiorentina"]],
                        driveTurns=1,seconds=18,fps=24,holdPercent=45)
            assert film["frames"]==432
    old=s.revision
    change=dict(petals=8,gearing=2,depthMM=0.35)
    check=s.edit("rose_engine",action="preview",**change)
    assert old==s.revision and check["feasible"]
    new=s.edit("rose_engine",action="update",**change)["result"]
    expect_error(lambda:s.call("rose_engine",revision=old,action="update",**change))
    assert new["dialID"]==current["dialID"] and new["camID"]==current["camID"]
    assert new["removedMM3"]>visible["removedMM3"]
    s.undo()
    assert s.edit("rose_engine",action="inspect")==dict(current,revision=s.revision)
    s.redo()
    assert not s.reopen(compact=True)["rebuildIssues"]
    updated=s.edit("rose_engine",action="trace")
    assert updated["pattern"]["petals"]==8 and updated["pattern"]["gearing"]==2
    near(updated["removedMM3"],new["removedMM3"],1e-4)
    s.edit("rose_engine",action="update",depthMM=.26)
    assert s.edit("rose_engine",action="inspect")["pattern"]==dict(updated["pattern"],depth=.26)
    s.save()
    print("Eight petals, four lobes, 0.35 mm cut, undo/redo, stable IDs, stale rejection and reopen verified")


if __name__=="__main__":
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument("app",nargs="?",default=DEFAULT_APP)
    cli.add_argument("--stock",type=Path)
    cli.add_argument("--source",type=Path,default=EXAMPLES)
    cli.add_argument("--renders",type=Path)
    cli.add_argument("--movie",action="store_true")
    args=cli.parse_args()
    with temp_client(args.app,"--mcp-tools","motion,studio",name="Fiorentina",isolate_home=True,timeout=360) as (client,folder):
        if args.stock:
            args.stock.mkdir(parents=True)
            with DocSession.new(client) as s:
                generate(s,folder,args.stock)
                exercise(s)
            with DocSession.new(client) as s:
                dial=s.edit("rose_engine",action="dial")
                assert not s.reopen(folder/"Dial.maccad",compact=True)["rebuildIssues"]
                assert len(s.manifest()["bodies"])==1
                print("Standalone dial",dial["result"])
        else:
            with DocSession.open_copy(client,args.source/NAME,folder) as s:
                assert not s.opened["rebuildIssues"],s.opened["rebuildIssues"][:3]
                exercise(s,args.renders,args.movie)
