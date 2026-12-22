#!/usr/bin/env python3
"""MOD-69. Exercise path fitting through public stdio on disposable parts."""
from pathlib import Path
import argparse
import math
import shutil
from maccad_mcp import DocSession, temp_client, DEFAULT_APP, EXAMPLES, expect_error

LEAF = [[-36,0],[-29,9],[-13,15],[7,16],[27,11],[36,1],[30,-6],[14,-10],[-9,-13],[-27,-10]]
MODEL = "318 Foglia Tracing Linkage.maccad"


def exercise(client, folder, out):
    for family in ("sixBar", "crankSlider", "fourBar"):
        with DocSession.new(client) as s:
            target = [[-21,0],[21,0]] if family=="crankSlider" else LEAF
            spec = dict(path=target, families=[family], plane="XY", rpm=12, samples=72)
            report=s.edit("motion_designer",**spec,detailRank=1)
            first=report["candidates"][0]
            print(family, "peak",first["maxErrorMM"],"RMS",first["rmsErrorMM"])
            assert len(first["frames"])==72 and first["family"]==family
            if family=="sixBar":
                assert len(s.edit("motion_designer",path=LEAF)["candidates"])==3
                expect_error(lambda:s.edit("motion_designer",**spec,buildRank=1,maxErrorMM=0),"exceeds")
                assert not s.edit("motion_designer",path=target,maxSpanMM=2)["candidates"]
            old=s.revision
            preview=s.edit("motion_designer",**spec,buildRank=1,preview=True)
            assert not preview["built"] and old==s.revision and not s.manifest()["features"]
            built=s.edit("motion_designer",**spec,buildRank=1)
            assert built["built"] and s.revision!=old
            expect_error(lambda:s.call("motion_designer",**spec,revision=old,buildRank=1))
            m=s.edit("linkage")
            assert m["complete"] and len(m["frames"])==73
            for a,b in zip(m["frames"][:-1],first["frames"],strict=True):
                assert math.dist(a["trace"][:2],b["point"])<.002,(a,b)
            s.undo()
            assert not s.manifest()["features"]
            s.redo()
            assert not s.reopen(folder/(family+".maccad"),compact=True)["rebuildIssues"]
            assert s.edit("linkage")["complete"]
            if family=="sixBar" and out:
                s.edit("linkage", previewStep=-1)
                out.mkdir(parents=True,exist_ok=True)
                shutil.copytree(s.path,out/MODEL)
                s.call("studio",action="show")
                s.call("export_image",subject="studio",resolution="hd",path=str((out/"318-foglia.png").resolve()))
            print("Preview, replay, undo and reopen passed")


def verify_foglia(client, folder):
    with DocSession.open_copy(client, EXAMPLES / MODEL, folder) as s:
        assert not s.opened["rebuildIssues"]
        start = s.revision
        original = s.edit("linkage")
        assert original["study"]["rpm"] == 12 and original["complete"]
        fast = s.edit("linkage", study=dict(original["study"], rpm=24), previewStep=21)
        assert fast["complete"] and fast["study"]["rpm"] == 24
        assert fast["previewStep"] == 21
        for a, b in zip(original["frames"], fast["frames"], strict=True):
            assert math.dist(a["trace"], b["trace"]) < 0.002
        s.edit("linkage", previewStep=-1)
        plan = s.edit("print_studio", action="plan",
                      profile=dict(width=256, depth=256, height=256, margin=5, nozzle=.4))
        assert not plan["blocked"] and s.revision == start
        assert len(plan["report"]["placements"]) == s.opened["activeBodyCount"]
        print("Foglia at 12 and 24 rpm matched. Plate placements:", len(plan["report"]["placements"]),
              "blocked:", plan["blocked"], "findings:", len(plan["report"]["findings"]))


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app",nargs="?",default=DEFAULT_APP)
    parser.add_argument("--out",type=Path)
    args=parser.parse_args()
    with temp_client(args.app,"--mcp-tools","motion,studio,printing",name="Path design",isolate_home=True) as (client,folder):
        exercise(client,folder,args.out)
        if (EXAMPLES / MODEL).exists():
            verify_foglia(client,folder)
