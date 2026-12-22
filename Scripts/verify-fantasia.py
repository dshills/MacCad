#!/usr/bin/env python3
"""MOD-71. Verify timed characters, round-trip edits and native renders in a disposable host."""
import argparse
import json
from pathlib import Path
from fantasia import MODEL, Forest
from maccad_mcp import DocSession, temp_client, DEFAULT_APP, EXAMPLES, near, param, expect_error


def verify(s,model,out,movie,trial):
    assert not s.opened["rebuildIssues"],s.opened["rebuildIssues"][:3]
    assert s.opened["activeBodyCount"]==len(model["bodies"])
    print(len(model["bodies"]),"solids",len(model["features"]),"features")
    views=model["savedCameraViews"]
    if out:
        out.mkdir(exist_ok=True,parents=True)
        for v in views:
            s.call("saved_view",action="recall",viewID=v["id"])
            f=out/("316-"+v["name"].lower()+".png")
            s.call("export_image",subject="studio",resolution="hd" if trial or v!=views[0] else "uhd",
                   path=str(f.resolve()),overwrite=True)
            print("Rendered",v["name"])
            if trial: return
    if movie:
        assert not movie.exists()
        order=[0,4,1,3,2,0]
        result=s.edit("export_animation",mode="showreel",path=str(movie.resolve()),driveTurns=4,
                       viewIDs=[views[i]["id"] for i in order],seconds=16,fps=24,
                       viewFractions=[0,.16,.34,.53,.72,1],holdPercent=42)
        assert result["frames"]==384
        print("384 frames")
    joints=model["compoundMotion"]["joints"]
    def joint(n):return next(i for i,j in enumerate(joints) if j["name"]==n)
    def body(n):return joints[joint(n)]["bodies"][0]
    def pose(a):
        r=s.edit("compound_motion",action="show",angleDegrees=a,detail=True)
        return {t["body"]:t["transform"] for t in r["transforms"]}
    a=pose(0)
    for t in (45,90,135,180,225,270,315,360):
        b=pose(t)
        assert len(b)==len(a)
        if t==90:
            near(b[body("Bunny")]["translation"][2],16)
            near(b[body("Trout 1")]["translation"][0],16)
        if t==360:
            for k in b:
                for field in ["rotation","translation"]:
                    for x,y in zip(a[k][field],b[k][field]):near(x,y)
    s.edit("compound_motion",action="close")
    print(len(joints),"joints",len(a),"moving solids return home")
    base=s.revision
    track=joint("Bunny")
    cues=[dict(joint=track,start=30,rise=90,hold=80,fall=120,travel=20),
          dict(joint=joint("Fox leap"),start=0,rise=90,hold=20,fall=120,travel=18)]
    def seq(action,**kw):
        return s.edit("motion_sequence",action=action,joint=track,steps=120,rpm=6,**kw)
    old=seq("inspect")["study"]
    tall = seq("preview", cues=[dict(cues[0],start=0,hold=90,fall=110)])["study"]
    near(tall["samples"][30]["point"][2]-tall["anchor"][2],20)
    preview=seq("preview",cues=cues)["study"]
    assert s.revision==base
    near(old["samples"][30]["point"][2]-old["anchor"][2],16)
    near(preview["samples"][40]["point"][2]-preview["anchor"][2],20)
    expect_error(lambda:seq("save",cues=[cues[0],cues[0]]))
    expect_error(lambda:seq("preview",cues=[dict(cues[0],fall=340)]))
    assert s.revision==base
    assert seq("save",cues=cues)["study"]==preview
    expect_error(lambda:s.call("motion_sequence",action="save",revision=base,cues=cues))
    s.undo()
    assert seq("inspect")["study"]==old
    s.redo()
    assert seq("inspect")["study"]==preview
    s.edit("set_parameters",parameters=[param("foot_diameter",28)])
    assert not s.reopen(compact=True)["rebuildIssues"]
    assert seq("inspect")["study"]==preview
    near(pose(120)[body("Bunny")]["translation"][2],20)
    s.edit("compound_motion",action="close")
    print("Multi-cue preview, apply, stale rejection, undo, redo, 28 mm feet and 20 mm lift reopened")


if __name__=="__main__":
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument("app",nargs="?",default=DEFAULT_APP)
    cli.add_argument("--renders",type=Path)
    cli.add_argument("--movie",type=Path)
    cli.add_argument("--trial",action="store_true")
    cli.add_argument("--generate",action="store_true")
    args=cli.parse_args()
    with temp_client(args.app,name="Fantasia",isolate_home=True,timeout=600) as (client,folder):
        model=Forest().build()
        source=EXAMPLES/MODEL
        if args.generate:
            source=folder/"generated"/MODEL
            source.mkdir(parents=True)
            (source/"manifest.json").write_text(json.dumps(model))
        assert json.loads((source/"manifest.json").read_text())==json.loads(json.dumps(model))
        with DocSession.open_copy(client,source,folder) as s:
            verify(s,model,args.renders,args.movie,args.trial)
