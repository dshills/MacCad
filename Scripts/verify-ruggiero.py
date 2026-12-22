#!/usr/bin/env python3
"""MOD-85. Drive native belt, spring, tine and chain studies over MCP."""
import argparse
import json
from math import pi, cos, sin, radians
from pathlib import Path

from toymaker import Toy, enamel, angles, uid
from nautilus import Nautilus
from maccad_mcp import DEFAULT_APP, EXAMPLES, DocSession, temp_client, near, expect_error

NAME = "333 Ruggiero Belt Drive.maccad"
TOOL = "flexible_motion"
GOLD, BRASS = "polishedGold", "turnedBrass"
BLACK, STEEL = "anodizedBlack", "hairlineSilver"
GREEN, INK = "emeraldGlaze", "midnightGlaze"
BONE, WOOD = "ceramicIvory", "pianoWalnut"
RUBY = dict(hex="#B90D2A", metallic=.46, roughness=.19, texture="glaze")
IVORY = enamel("FFE5AB",.38,.27)


class Bench(Toy):
    """Keep the complete working cartridge and add brass trim on its moving stations."""
    def __init__(self, stock):
        super().__init__(333)
        self.joints = stock["compoundMotion"]["joints"]
        self.recipe = stock["compoundMotion"]["flexibleMotion"]
        self.features = stock["features"]
        self.bodies = stock["bodies"]

    def gem(self,x,y,z,r):
        self.disc("Collar",x,y,z,z+.44,r,GOLD)
        self.egg("Cabochon",x,y,z+.44+r*.57,r*.76,r*.76,r*.57,RUBY)

    def wheel(self,j,x,y,r,c,n):
        self.joint=j
        for z,h,k,b,a in [(7,1,r-1.6,3.2,BRASS),(8,.45,r-3,3.2,c),
                          (8.45,.35,r-3.8,r-4.4,GOLD),(8.45,.4,9,3.2,BRASS),
                          (8.85,1.1,8,3.2,BLACK),(9.95,1,6.4,3.2,STEEL),
                          (-2,14,3.13,0,STEEL),(12,.77,5.6,0,BRASS)]:
            self.disc("Index wheel",x,y,z,z+h,k,a,b)
        self.gem(x,y,12.77,4.1)
        mid = (r+5)/2
        for i,t in enumerate(angles(n)):
            u,v=x+mid*cos(t),y+mid*sin(t)
            if i%2==0:
                self.pad("Ray",u,v,8.45,8.79,r-(20 if j==0 else 14.5),1.02,.37,GOLD,a=t)
            else:
                self.disc("Stud",u,v,8.45,8.93,1.36,BRASS)
                self.disc("Pearl",u,v,8.93,9.21,.74,BONE)
        if j == 0:
            for i,t in enumerate(angles(64)):
                self.pad("Minute",x+24.4*cos(t),y+24.4*sin(t),8.45,8.64,
                         2.1 if i%4==0 else 1,.48,.15,IVORY,a=t)
            for z,h,k,a in [(8.8,2.9,4.2,BRASS),(11.7,6,2.6,STEEL),
                            (17.7,1,4,GOLD),(18.7,9,3.7,WOOD),(27.7,1,4,GOLD)]:
                self.disc("Winding post",x-18,y,z,z+h,k,a)
            self.gem(x-18,y,28.7,3)
        self.joint=None

    def base(self):
        for x in (-111,111):
            for y in (-36,123):
                self.disc("Foot",x,y,-25,-21,9.8,BLACK)
                self.disc("Shoulder",x,y,-21,-20,10.2,BRASS)
                self.disc("Plate fastener",x,y,-6,-4,5.1,STEEL)
                self.pad("Slot",x,y,-4,-3.8,6,1,.34,BLACK,a=.45)
        for w,h,z,d,c in [(256,194,-20,2,WOOD),(258,196,-18,1.5,BRASS),
                          (255,193,-16.5,6.5,WOOD),(250,188,-10,1,BLACK),
                          (248,186,-9,1,BRASS),(245,183,-8,2,WOOD)]:
            self.pad("Instrument case",0,43.5,z,z+d,w,h,12,c)
        self.pad("Enamel plate",0,0,-6,-5.6,206,74,16,INK)
        for x,y,r in [(-65,0,36),(65,0,34)]:
            self.disc("Recess",x,y,-5.6,-5,r,BRASS)
            self.disc("Well",x,y,-5,-4,r-1.6,BLACK)
            for i,t in enumerate(angles(48)):
                self.pad("Tick",x+(r-3.3)*cos(t),y+(r-3.3)*sin(t),-4,-3.9,
                         3 if i%4==0 else 1.35,.52,.21,IVORY,a=t)
        self.disc("Hallmark",-1,4,-5.6,-5.1,15,GOLD)
        self.disc("Table",-1,4,-5.1,-4.8,14.4,GREEN)
        self.disc("Ring",-1,4,-4.8,-4.5,12.3,BRASS,11.8)
        for t in angles(12):
            self.pad("Diamond",-1+8.5*cos(t),4+8.5*sin(t),-4.8,-4.5,2.9,2.9,.32,GOLD,a=t+pi/4)
        self.gem(-1,4,-4.8,4)
        for sign in (-1,1):
            for y,w in [(0,7),(4,10),(8,7)]:
                self.pad("Wing",-1+sign*(17+w/2),y,-5.6,-5.1,w,1.2,.54,IVORY)
        self.pad("Axle slot",65,0,-4,-3.3,41,14,6,STEEL)
        self.pad("Guide surface",65,0,-3.3,-2.8,34,10,4,BLACK)
        self.pad("Stem",0,86,-6,-5.5,53,96,8,BRASS)
        self.pad("Spring channel",0,86,-5.5,-5.1,49,94,7,GREEN)
        for side in (-1,1):
            for x in (8.3,20):
                self.pad("Guide",side*x,88,-5.1,-3.1,1.5,85,.7,STEEL if x<10 else GOLD)
            for i in range(21):
                self.pad("Division",side*15,42+2*i,-5.1,-4.7,
                         5.3 if i%5==0 else 2.9,.4,.18,IVORY)
            # Inlaid star and diamond marquetry.
            x,y=side*76,94
            self.disc("Filigree",x,y,-6,-5.55,26,BRASS,25.4)
            self.disc("Medallion",x,y,-6,-5.5,20,BRASS)
            self.disc("Lacquer",x,y,-5.5,-5.2,19,INK)
            for i,t in enumerate(angles(16)):
                def pt(r,v=0):
                    return x+r*cos(t)-v*sin(t),y+r*sin(t)+v*cos(t)
                self.poly("Wind rose",[pt(5.25),pt(7,-1.25),pt(17 if i%2==0 else 12),
                                      pt(7,1.25)],-5.2,-4.9,GOLD if i%2==0 else IVORY)
                self.disc("Point",*pt(23),-6,-5.3,.73,GOLD)
            self.gem(x,y,-5.2,4.8)
        self.disc("Pedestal",0,132.5,-3,-.45,1.9,BRASS)
        self.disc("Oiler",0,129,-.45,2.7,5.6,BRASS)
        self.disc("Enamel",0,129,2.7,3.2,4,INK)
        self.gem(0,129,3.2,2.8)
        self.joint=3
        self.pad("Needle",0,62,-3,-2.5,36,.75,.32,RUBY)
        self.joint=None

    def views(self):
        rig=Nautilus.views(self)[0]["pose"]["studio"]
        rig.update(gradientStart="#070F1B",gradientEnd="#39465B",exposure=.32,gradientAngle=34,
                   occlusionRadiusMM=6,softboxShape="tall",softboxSize=125,rimIntensity=171,lightRotation=-40)
        def shot(name,p,h,yaw,tilt,**settings):
            return dict(id=uid("view "+name),name=name,pose=dict(center=p,radius=h*3,scale=1/(3*1.14),
                        yaw=radians(yaw),pitch=radians(tilt),projection="perspective",studio={**rig,**settings}))
        return [shot("Ruggiero",[0,26,0],114,-72,45),
                shot("Tensioner",[0,87,0],59,-89,83,lightRotation=30),
                shot("Drums",[-2,5,3],73,-110,23),
                shot("Chapter",[-65,0,7],42,-114,71),
                shot("Bench",[0,31,0],103,-106,36,lightRotation=27),
                shot("Plan",[0,43,0],118,-90,89)]

    def build(self):
        self.base()
        self.wheel(0,-65,0,30,GREEN,20)
        self.wheel(1,65,0,22,RUBY,16)
        self.wheel(2,0,62,17,INK,10)
        model=self.package()
        model["compoundMotion"]["flexibleMotion"]=self.recipe
        return model


def make(client,folder):
    with DocSession.new(client) as s:
        result=s.edit(TOOL,action="build",kind="belt")
        assert result["count"]==189
        assert not s.reopen(folder/"Belt.maccad",compact=True)["rebuildIssues"]
        return Bench(s.manifest()).build()


def check_pose(s,home,degrees):
    pose=s.edit(TOOL,action="inspect",degrees=degrees,detail=True)
    view=s.edit("compound_motion",action="show",angleDegrees=degrees,detail=True)
    transforms={b["body"]:b["transform"] for b in view["transforms"]}
    s.edit("compound_motion",action="close")
    old=home["pose"]["stations"]
    new=pose["pose"]["stations"]
    assert len(pose["bodyIDs"])==len(old)==len(new)==pose["count"]
    for i,key in enumerate(pose["bodyIDs"]):
        t=transforms[key]
        x,y=old[i]["center"]
        a=t["rotation"][2]
        u,v,w=t["translation"]
        near(x*cos(a)-y*sin(a)+u,new[i]["center"][0],1e-5)
        near(x*sin(a)+y*cos(a)+v,new[i]["center"][1],1e-5)
        near(cos(new[i]["angle"]-old[i]["angle"]-a),1,1e-6)
        near(w,0)
    return pose["pose"]


def clearance(s):
    check=s.edit("check_assembly",limit=100)
    print("Pairs",check["scopePairCount"],check["solidProbes"],check["overlapCount"],check["issueCount"])
    assert check["passed"],(check["overlaps"][:3],check["issues"][:3])


def verify(s,out):
    assert not s.opened["rebuildIssues"],s.opened["rebuildIssues"][:3]
    home=s.edit(TOOL,action="inspect",detail=True)
    print(s.opened["activeBodyCount"],"solids",home["count"],"stations")
    assert home["design"]["kind"]=="belt"
    if out:
        out.mkdir(parents=True,exist_ok=True)
        for view in s.manifest()["savedCameraViews"]:
            s.call("saved_view",action="recall",viewID=view["id"])
            path=out/("333-"+view["name"].lower()+".png")
            s.call("export_image",subject="studio",resolution="hd",path=str(path.resolve()),overwrite=True)
        s.call("studio",action="model")
    clearance(s)
    for angle in [-90,-25.1,0,90,187.5,360]:
        pose=check_pose(s,home,angle)
        near(pose["beltLengthMM"],home["pose"]["beltLengthMM"],1e-6)
        if angle==90: near(pose["idlerHeightMM"],52.53874,.0001)
    old=s.revision
    expect_error(lambda:s.edit(TOOL,action="preview",travelMM=12))
    check=s.edit(TOOL,action="preview",travelMM=3,degrees=90)
    assert s.revision==old and not check["committed"]
    fresh=s.edit(TOOL,action="update",travelMM=3,degrees=90)
    expect_error(lambda:s.call(TOOL,action="update",revision=old,travelMM=4))
    assert fresh["bodyIDs"]==home["bodyIDs"]==check["bodyIDs"]
    assert 52.54<fresh["pose"]["idlerHeightMM"]<62
    s.undo()
    assert s.edit(TOOL,action="inspect",detail=True)["design"]==home["design"]
    s.redo()
    assert not s.reopen(compact=True)["rebuildIssues"]
    after=s.edit(TOOL,action="inspect",degrees=90)
    assert after["pose"]==fresh["pose"] and after["bodyIDs"]==fresh["bodyIDs"]
    print("At 90° after 6 to 3 mm stroke change:",after["pose"])
    print("Six complete motion checks, stable IDs, undo, redo, reopen and stale edit rejection passed")


def check_others(client,folder):
    for kind,edit in [("chain",dict(pitchMM=9)),("spring",dict(travelMM=10)),("tine",dict(lengthMM=85))]:
        with DocSession.new(client) as s:
            if kind=="chain":
                expect_error(lambda:s.edit(TOOL,action="analyze",kind=kind,teeth=13))
            ids=s.edit(TOOL,action="build",kind=kind)["bodyIDs"]
            updated=s.edit(TOOL,action="update",**edit)
            assert ids==updated["bodyIDs"]
            assert not s.reopen(folder/(kind+".maccad"),compact=True)["rebuildIssues"]
            home=s.edit(TOOL,action="inspect",detail=True)
            clearance(s)
            pose=check_pose(s,home,90)
            if kind=="tine": near(pose["tipTravelMM"],6)
            if kind=="spring": near(pose["springForceN"],24)
            if kind=="chain": near(pose["chainLengthMM"],468)
            print(kind,len(ids),"solids rebuilt and verified")


if __name__=="__main__":
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument("app",nargs="?",default=DEFAULT_APP)
    cli.add_argument("--generate",type=Path)
    cli.add_argument("--renders",type=Path)
    args=cli.parse_args()
    with temp_client(args.app,"--mcp-tools","motion,studio",name="Ruggiero",isolate_home=True,timeout=300) as (client,folder):
        source=EXAMPLES/NAME
        if args.generate:
            model=make(client,folder)
            source=args.generate/NAME
            source.mkdir(parents=True)
            (source/"manifest.json").write_text(json.dumps(model)+"\n")
        with DocSession.open_copy(client,source,folder) as s:
            verify(s,args.renders)
        check_others(client,folder)
