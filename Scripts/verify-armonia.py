#!/usr/bin/env python3
"""MOD-87. Tune the individual tines from the rebuilt Armonia comb and synthesize a short phrase."""
import argparse
import json
import wave
from math import cos, pi, radians, sin, sqrt
from pathlib import Path

from maccad_mcp import DEFAULT_APP, DocSession, EXAMPLES, expect_error, near, param, temp_client
from nautilus import Nautilus, X, Y, angles, uid
from printable import xy
from toymaker import Toy

NAME = "335 Armonia.maccad"
WOOD, JADE, INK = "pianoWalnut", "emeraldGlaze", "midnightGlaze"
BRASS, GOLD, GILT = "turnedBrass", "polishedGold", "engineTurnedGold"
SILVER, STEEL = "hairlineSilver", "satinSteel"
GARNET = dict(hex="#A21438", texture="glaze", metallic=.32, roughness=.23)
BLACK, BONE = "anodizedBlack", "ceramicIvory"
SCALE = ("C4","D4","E4","F4","G4","A4","B4","C5","D5","E5","F5","G5","A5","B5","C6")
PITCH = dict(zip(SCALE,[440*2**((midi-69)/12) for midi in (60,62,64,65,67,69,71,72,74,76,77,79,81,83,84)]))


class Comb(Toy):
    def views(self):
        rig = Nautilus.views(self)[0]["pose"]["studio"]
        rig.update(gradientStart="#08141F", gradientEnd="#37464B", gradientAngle=28,
                   lightRotation=-34, exposure=.18, rimIntensity=175, softboxShape="tall",
                   softboxSize=104, occlusionRadiusMM=5)

        def shot(name, center, half, yaw, pitch, **settings):
            return dict(id=uid("view "+name), name=name, pose=dict(
                center=center, radius=half*3, scale=1/(3*1.14), yaw=radians(yaw),
                pitch=radians(pitch), projection="perspective", studio={**rig, **settings}))

        return [shot("Armonia",[0,0,4],80,-63,31,lightRotation=91,exposure=.10,rayTracing=True,reflectionShadows=True,softboxShape="strip",softboxSize=110),
                shot("Comb",[0,9,23],52,-68,32,lightRotation=135,rayTracing=True,reflectionShadows=True),
                shot("Rose",[0,-47,17],32,-118,47,lightRotation=-115)]

    def rivet(self,x,y,z,r,color):
        self.disc("Collet",x,y,z,z+.55,r,GOLD)
        self.egg("Cabochon",x,y,z+.55,.8*r,.8*r,.45*r,color)

    def case(self):
        for x in (-56,56):
            for y in (-60,60):
                self.disc("Foot",x,y,0,3,6,BLACK)
                self.disc("Foot trim",x,y,3,4,7,BRASS)
        for z,top,w,h,c in [(4,6,146,167,WOOD),(6,7,147,168,GOLD),(7,15,146,167,WOOD),
                             (15,16,145,166,BLACK),(16,17,144,165,GOLD),(17,18,141,162,WOOD)]:
            self.pad("Sound box",0,0,z,top,w,h,18,c)
        self.pad("Lacquer",0,0,18,18.6,136,157,16,JADE)
        self.pad("Binding",0,0,18.6,18.9,133,154,14,GOLD)
        self.pad("Walnut veneer",0,0,18.9,19,131,152,13,WOOD)
        for side in (-1,1):
            for i in range(14):
                x, y = side*61, -58+i*9
                self.pad("Pearl lozenge",x,y,19,19.3,3.2,3.2,.3,BONE,a=pi/4)
                self.disc("Pin",x,y,19.3,19.6,.61,BRASS)
            self.pad("Finger rest",side*42,-42,19,19.7,25,48,12,GOLD)
            self.pad("Thumb pad",side*42,-42,19.7,20,23,46,11,INK)
            for a in angles(8):
                points=[xy(u,v,a,side*42,-42) for u,v in [(1.8,0),(5,-1.2),(10 if abs(sin(a))<.9 else 20,0),(5,1.2)]]
                self.poly("Inlaid star",points,20,20.35,GILT)
            self.rivet(side*42,-42,20.35,2.6,GARNET)

    def rose(self):
        cy=-49
        self.disc("Shadow",0,cy,19,19.2,24,BLACK)
        self.disc("Bronze rim",0,cy,19.2,21.5,24,BRASS,22.8)
        self.disc("Shell",0,cy,19.2,20,22.3,JADE,20.1)
        self.disc("Gilded lip",0,cy,20,20.4,20.6,GOLD,20.1)
        for i,a in enumerate(angles(24)):
            self.disc("Pearl",*xy(21.2,0,a,0,cy),20,20.4,.58,BONE)
            shape=[xy(u,v,a,0,cy) for u,v in [(4,0),(13,-1.1),(19.4,0),(13,1.1)]]
            self.poly("Filigree",shape,19.2,20.3,GILT if i%2 else BRASS)
            if i%2==0:
                self.rivet(*xy(13,0,a,0,cy),20.3,.92,GARNET)
        self.disc("Hub",0,cy,19.2,21.3,5.8,GILT)
        self.rivet(0,cy,21.3,4.3,JADE)

    def keys(self):
        self.pad("Socket rail",0,40,19,26,114,18,5,JADE)
        self.pad("Rail trim",0,40,26,27,114,18,5,GOLD)
        self.pad("Root clamp",0,40,27,32,113,18,4,INK)
        self.pad("Treble rib",0,40,32,33,110,1,.4,GOLD)
        # Each finger starts at the clamp face and runs in -Y. Give every
        # span its own parameter so edits and measurements are independent.
        for index,key in enumerate(SCALE):
            x = (index+1)//2 * 7.1 * (-1 if index%2 else 1)
            length = 1000*sqrt(1.875104068711961**2 * .001 * sqrt(200e9/(12*7850)) / (2*pi*PITCH[key]))
            self.loft("Tine "+key,[(x,31,28),(x,31-length,28)],5.5,SILVER if index%3 else STEEL,
                      profile="polygon",polygon=[(-2.75,-.5),(2.75,-.5),(2.75,.5),(-2.75,.5)],up=X)
            gauge = "span_"+key.lower()
            self.gauges[gauge]=length
            self.features[-2]["expressions"]=[dict(field=dict(stationCoordinate={"_0":2,"_1":1}),
                formula=dict(lengthUnit="mm",parameterBindings={gauge:uid(gauge)},text="31 mm - "+gauge))]
            self.disc("Bezel "+key,x,40,33,33.6,2.9,BRASS)
            self.disc("Index "+key,x,40,33.6,34,2.24,GARNET if key=="A4" else JADE)
            self.disc("Pearl "+key,x,40,34,34.4,1,BONE)
            self.pad("Pointer",x,34,32,32.45,2.3,2.3,.22,GOLD,a=pi/4)
        for x in (-48,-24,0,24,48):
            self.disc("Pin",x,59,19,20,7.5,BRASS)
            self.disc("String anchor",x,59,20,23,6,INK)
            self.disc("Post",x,59,23,27,3.4,STEEL)
            self.disc("Crown",x,59,27,29,4.8,GILT)
            self.pad("Screw slot",x,59,29,29.2,6,.75,.3,BLACK,a=.8)
            for a in angles(12):
                self.disc("Ferrule",*xy(6.7,0,a,x,59),20,20.5,.52,GOLD)
        self.disc("Retainer",50.5,22,-56,56,1.5,BRASS,axis=X)
        for x in (-52,52):
            self.pad("Clamp foot",x,51,19,22,6,4,1,JADE)

    def build(self,folder):
        self.case()
        self.rose()
        self.keys()
        model=folder/NAME
        model.mkdir(parents=True)
        (model/"manifest.json").write_text(json.dumps(self.package()))
        return model

def verify(session,folder,out):
    assert not session.opened["rebuildIssues"], session.opened["rebuildIssues"][:3]
    print(session.opened["activeBodyCount"],"active solids")
    m = session.manifest()
    ids = {body["name"]:body["id"] for body in m["bodies"]}
    if out:
        out.mkdir(parents=True,exist_ok=True)
        for view in m["savedCameraViews"]:
            session.call("saved_view",action="recall",viewID=view["id"])
            path=(out/f"335-{view['name'].lower()}.png").resolve()
            session.call("export_image",subject="studio",resolution="hd",path=str(path),overwrite=True)
            print(path)
    def acoustic(action,**args):
        return session.edit("acoustics",action=action,**args)

    def tine(name):
        return dict(kind="tine",material="steel",body=ids["Tine "+name])

    initial = session.revision
    for key in SCALE:
        result = acoustic("analyze",**tine(key))
        near(result["frequencyHz"],PITCH[key],.01)
    a4=tine("A4")
    base=acoustic("analyze",**a4)
    near(base["thicknessMM"],1,.0001)
    near(base["lengthMM"],43.048089,.0001)
    fixed=acoustic("analyze",**a4,clampMM=2)
    assert fixed["frequencyHz"] > base["frequencyHz"]
    other=acoustic("analyze",kind="bell",material="bronze",body=ids["Bronze rim"])
    near(other["lengthMM"],46.8,.0001)
    near(other["thicknessMM"],1.2,.0001)
    manual=acoustic("analyze",kind="bell",material="bronze",lengthMM=46.8,thicknessMM=1.2)
    near(manual["frequencyHz"],other["frequencyHz"],.02)
    near(acoustic("analyze",lengthMM=100,thicknessMM=1)["frequencyHz"],518.847157,.001)
    expect_error(lambda:acoustic("analyze",**a4,lengthMM=50))
    expect_error(lambda:acoustic("analyze",**a4,clampMM=45))
    expect_error(lambda:acoustic("analyze",kind="bell",body=a4["body"]))
    expect_error(lambda:acoustic("tune",**a4,targetHz=0))
    print("15 rebuilt steel tines, bronze rim and free bar checked")

    notes = [dict(seconds=0.12+i*.28,strength=.83 if i%3==0 else .52,**tine(key))
             for i,key in enumerate(("C4","E4","G4","C5","E5","G5","A5","G5","D5","F5","B4","G4"))]
    notes += [dict(seconds=3.50,strength=.43,**tine(key)) for key in ("C4","E4","G4","C5")]
    path=((out or folder)/"335-armonia.wav").resolve()
    audio=dict(notes=notes,path=str(path),duration=6)
    response=acoustic("export",**audio,overwrite=True)
    assert response["count"]==len(notes)
    expect_error(lambda:acoustic("export",**audio))
    expect_error(lambda:acoustic("export",notes=[dict(seconds=-.5,**a4)],path=str(path),overwrite=True))
    with wave.open(str(path),"rb") as wav:
        assert wav.getframerate()==48000 and wav.getnchannels()==1 and wav.getsampwidth()==2
        assert wav.getnframes()==288000
        assert not any(wav.readframes(5760))
        assert any(wav.readframes(4800))
    print(path,"6 seconds, 16 timed notes, 48 kHz mono PCM")

    tuned=acoustic("tune",**a4,targetHz=493.8833)
    assert session.revision == initial
    span=tuned["tunedLengthMM"]
    near(span,base["lengthMM"]+tuned["changeMM"])
    session.edit("set_parameters",parameters=[param("span_a4",span) if p["name"]=="span_a4" else p for p in m["parameters"]])
    expect_error(lambda:acoustic("analyze",**a4,revision=initial))
    near(acoustic("analyze",**a4)["frequencyHz"],493.8833,.01)
    session.undo()
    near(acoustic("analyze",**a4)["frequencyHz"],440,.01)
    session.redo()
    assert not session.reopen(compact=True)["rebuildIssues"]
    near(acoustic("analyze",**a4)["frequencyHz"],493.8833,.01)
    print("span_a4",span,"mm, 440 to 493.883 Hz, stale rejection, undo, redo and reopen")


if __name__ == "__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app",nargs="?",default=DEFAULT_APP)
    parser.add_argument("--out",type=Path,help="Generate a model in a new folder")
    parser.add_argument("--renders",type=Path,help="Write Studio images and WAV")
    args=parser.parse_args()
    location=Comb(335).build(args.out) if args.out else EXAMPLES/NAME
    with temp_client(args.app,"--mcp-tools","motion,studio",name="Mechanical acoustics",
                     isolate_home=True,timeout=240) as (client,folder):
        with DocSession.open_copy(client,location,folder) as session:
            verify(session,folder,args.renders)
