#!/usr/bin/env python3
"""MOD-86, 88, 89. Program and test three instruments on disposable MCP documents."""
import argparse
import base64
import shutil
import wave
from pathlib import Path
from maccad_mcp import DEFAULT_APP, EXAMPLES, DocSession, temp_client, expect_error, near

NAMES={334:"Campanella",336:"Orfeo II",337:"Bellagio"}
TOOL="mechanical_score"


def design(n):
    pins=[]
    def hit(step,pitch,v):
        pins.append(dict(step=step,pitch=pitch,velocity=v))
    if n==337:
        # Original eight-bar rondo. Two registers answer each other over a walking bass.
        right=[[76,79,81,84,83,81,79,76],[77,81,84,86,84,81,79,77],
               [74,77,81,84,83,79,77,74],[76,79,84,88,86,84,79,76],
               [81,84,88,86,84,81,76,74],[77,81,84,88,86,84,81,77],
               [74,79,83,86,84,83,79,77],[76,79,84,88,86,83,84,79]]
        left=[[60,67,64,67],[53,60,65,60],[55,62,59,67],[60,67,64,67],
              [57,64,60,64],[53,60,65,60],[55,62,59,62],[60,64,67,60]]
        for i,bar in enumerate(right):
            for j,k in enumerate(bar):hit(8*i+j,k,[113,69,83,91,106,64,85,66][j])
            for j,k in enumerate(left[i]):hit(8*i+2*j,k,101 if j%2==0 else 80)
            for j in (1,5):hit(8*i+j,72 if i not in [2,6] else 71,49)
    elif n==336:
        for i,key in enumerate([72,76,79,84,83,79,76,74,72,76,79,81,79,76,74,72]):
            hit(i*2,key,104 if i%4==0 else 76)
            if i%2==0:hit(2*i,60 if i%8==0 else 67,65)
    else:
        for i,key in enumerate([76,79,81,84,86,88,91,93,91,88,86,84,81,79,76,84]):
            hit(2*i,key,86+i%3*13)
    return dict(voice={334:"hammer",336:"comb",337:"marble"}[n],bpm=120,steps=64 if n==337 else 32,
                notes=sorted(pins,key=lambda n:(n["step"],n["pitch"])))


def make(s,n,d,folder):
    args=design(n)
    original=s.revision
    res=s.edit(TOOL,action="analyze",**args)
    print(n,res["report"]["notes"],"pins,",res["report"]["voices"],"keys")
    assert s.revision==original
    if n==334:
        assert not s.edit(TOOL,action="preview",**args)["committed"]
        assert not s.manifest()["features"]
    ans=s.edit(TOOL,action="build",**args)
    assert ans["committed"] and len(ans["cartridge"]["pins"])==len(args["notes"])
    assert not s.reopen(folder/f"{n}.maccad",compact=True)["rebuildIssues"]
    shutil.copytree(s.path,d/f"{n}.maccad")
    print(n,"built",len(s.manifest()["bodies"]),"solids")


def check(s,n,folder,renders=None,movie=False):
    original=s.edit(TOOL,action="inspect")
    p=original["program"]
    rig=original["cartridge"]
    report=original["report"]
    assert p["notes"]==design(n)["notes"]
    print(n,len(s.manifest()["bodies"]),"solids",len(p["notes"]),"pins")
    for id,res in zip(rig["keys"],report["resonators"]):
        answer=s.edit("acoustics",action="analyze",body=id,kind=res["kind"],material=res["material"])
        if "frequencyHz" not in answer: print("acoustics keys",answer.keys())
        near(answer["frequencyHz"],res["hz"],0.15)
    t=report["seconds"]
    if n==337:
        clearance=report["ballClearance"]
        assert clearance["lowerBoundMM"]>0
        print("Continuous same-lane surface gap",clearance)
        s.edit(TOOL,action="play",timeSeconds=t/3,sound=False)
        assert s.edit("compound_motion",action="inspect")["playing"]
        expect_error(lambda:s.call(TOOL,action="play",revision=s.revision+1))
        expect_error(lambda:s.edit(TOOL,action="update",bpm=90))
        s.edit(TOOL,action="play",timeSeconds=t/2,sound=False)
        assert s.edit(TOOL,action="inspect")["program"]==p
        near(s.edit(TOOL,action="trace",timeSeconds=t/2)["degrees"],180)
        assert not s.edit("compound_motion",action="pause")["playing"]
        s.edit("compound_motion",action="close")
    events=s.edit(TOOL,action="trace",timeSeconds=0)["events"]
    for e in events:
        near(e["strikeSeconds"],(e["step"]+0.5)*t/p["steps"])
    for index in [0,len(events)//2,len(events)-1]:
        onset=events[index]["strikeSeconds"]
        pose=s.edit("compound_motion",action="show",detail=True,angleDegrees=360*onset/t)
        s.edit("compound_motion",action="close")
        if n==337:
            event=s.edit(TOOL,action="trace",timeSeconds=onset)["events"][index]
            near(event["centerMM"][2],80)
            b=next(b["transform"] for b in pose["transforms"] if b["body"]==rig["balls"][index])
            for a,x,y in zip(b["translation"],events[index]["centerMM"],event["centerMM"]):
                near(x+a,y,1e-5)
    print("All resonator pitches, beats and three drive poses checked")
    root=renders or folder
    root.mkdir(exist_ok=True,parents=True)
    for ext in ["mid","wav"]:
        path=root/f"{n}.{ext}"
        s.edit(TOOL,action="wav" if ext=="wav" else "midi",path=str(path.resolve()),overwrite=True)
    with wave.open(str(root/f"{n}.wav"),'rb') as w:
        assert w.getframerate()==48000
        near(w.getnframes()/48000,t)
        assert any(w.readframes(w.getnframes()))
    data=base64.b64encode((root/f"{n}.mid").read_bytes()).decode()
    midi=s.edit(TOOL,action="analyze",midiBase64=data)
    assert midi["program"]["notes"]==p["notes"]
    expect_error(lambda:s.edit(TOOL,action="analyze",midiBase64="AA=="))
    trials=s.edit(TOOL,action="compare")["trials"]
    assert len(trials)==3 and trials[1]["feasible"]
    if renders:
        views=s.manifest()["savedCameraViews"]
        for view in views:
            s.call("saved_view",action="recall",viewID=view["id"])
            path=root/f'{n}-{view["name"].lower().replace(" ","-")}.png'
            s.call("export_image",subject="studio",resolution="uhd" if view==views[0] else "hd",
                   path=str(path.resolve()),overwrite=True)
            print(path.name)
        if movie and n==337:
            by={v["name"]:v["id"] for v in views}
            ids=[by[key] for key in ["Bellagio","Cylinder","Cascade","Ivories","Bellagio"]]
            film=s.edit("export_animation",mode="showreel",seconds=t,driveTurns=1,fps=24,sound=True,holdPercent=36,
                path=str((root/"337-bellagio.mp4").resolve()),viewIDs=ids,overwrite=True)
            assert film["frames"]==384 and film["sound"]
    old=s.revision
    notes=p["notes"][1:]
    expect_error(lambda:s.edit(TOOL,action="update",notes=notes+[notes[0]]))
    assert old==s.revision
    revised=s.edit(TOOL,action="update",notes=notes,bpm=105)
    assert revised["cartridge"]["pins"]==rig["pins"][1:]
    assert revised["cartridge"]["keys"]==rig["keys"]
    near(revised["report"]["seconds"],p["steps"]*30/105)
    if n==337:assert revised["cartridge"]["balls"]==rig["balls"][1:]
    expect_error(lambda:s.call(TOOL,action="update",revision=old,bpm=90))
    s.undo()
    assert s.edit(TOOL,action="inspect")["program"]==p
    s.redo()
    assert not s.reopen(compact=True)["rebuildIssues"]
    assert s.edit(TOOL,action="inspect")["program"]["notes"]==notes
    print("MIDI, WAV, compare, duplicate pin rejection, stable IDs, undo/redo and reopening verified")


if __name__=="__main__":
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument("app",nargs="?",default=DEFAULT_APP)
    cli.add_argument("--stock",type=Path)
    cli.add_argument("--source",type=Path,default=EXAMPLES)
    cli.add_argument("--renders",type=Path)
    cli.add_argument("--only",type=int,choices=NAMES)
    cli.add_argument("--movie",action="store_true")
    args=cli.parse_args()
    if args.stock:args.stock.mkdir(parents=True,exist_ok=True)
    with temp_client(args.app,"--mcp-tools","motion,studio",name="Bellagio",isolate_home=True,timeout=400) as (client,folder):
        for n,name in NAMES.items():
            if args.only and args.only!=n:continue
            if args.stock:
                with DocSession.new(client) as s:make(s,n,args.stock,folder)
            else:
                with DocSession.open_copy(client,args.source/f"{n} {name}.maccad",folder) as s:
                    assert not s.opened["rebuildIssues"],s.opened["rebuildIssues"][:3]
                    check(s,n,folder,args.renders,args.movie)
