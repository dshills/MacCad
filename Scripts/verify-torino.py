#!/usr/bin/env python3
"""MOD-78. Construct Torino and exercise a 12:1, three-mesh drive via stdio."""
import argparse
import json
import time
from math import cos, sin, pi, radians
from pathlib import Path
from toymaker import Toy, enamel, angles, Z, uid
from nautilus import Nautilus
from maccad_mcp import DEFAULT_APP, DocSession, EXAMPLES, temp_client, near, expect_error, param

MODEL = "330 Torino Reduction Bench.maccad"
LAPIS = dict(hex="#0C367B", metallic=.58, roughness=.24, texture="glaze")
MIDNIGHT = enamel("061833", .32, .27)
RUBY = dict(hex="#AD0E39", metallic=.52, roughness=.21, texture="glaze")
GILT = enamel("F9BB52", .77, .245)
CREAM = enamel("FFE2A5", .42, .285)
BRASS, STEEL, POLISHED, WALNUT = "turnedBrass", "hairlineSilver", "polishedSteel", "pianoWalnut"
CENTERS = [-104, -32, 28, 100]
RATES = [1, -0.5, 0.25, -1/12]


class Torino(Toy):
    def __init__(self):
        super().__init__(330)

    def views(self):
        rig = Nautilus.views(self)[0]["pose"]["studio"]
        rig.update(gradientStart="#080D1C",gradientEnd="#394860",exposure=.32,gradientAngle=24,
                   occlusionRadiusMM=6,softboxShape="tall",softboxSize=120,rimIntensity=179,lightRotation=-32)
        def shot(name,center,half,yaw,pitch,**settings):
            return dict(id=uid("view "+name),name=name,pose=dict(center=center,radius=half*3,scale=1/(3*1.14),
                     yaw=radians(yaw),pitch=radians(pitch),projection="perspective",studio={**rig,**settings}))
        return [shot("Torino",[0,0,4],131,-69,44),
                shot("Ratios",[0,0,33],112,-90,89),
                shot("Escutcheon",[93,0,51],71,-118,49,lightRotation=37),
                shot("Stages",[0,0,48],149,-61,21,explodedPercent=100)]

    def annulus(self,x,z,r,width,depth,material):
        self.disc("Piping",x,0,z,z+depth,r,material,r-width)

    def gem(self,x,y,z,r):
        self.disc("Setting",x,y,z,z+.65,r+0.46,GILT)
        self.ring("Garnet",z+.65,z+.65+.85*r,r,RUBY,base=(x,y,0),endScale=.125,
                  controls=[dict(fraction=q,scale=(1-q*q)**.5,twistDegrees=0) for q in (.2,.5,.75,.92,.975)])

    def frame(self):
        for z,h,w,d,r,c in [(-6,3,336,144,18,MIDNIGHT),(-3,1.5,338,146,19,GILT),
                             (-1.5,9,334,142,17,WALNUT),(7.5,1.5,335,143,17.5,BRASS),
                             (9,2,330,138,15,LAPIS),(11,.8,322,130,12,MIDNIGHT)]:
            self.pad("Plinth",0,0,z,z+h,w,d,r,c)
        for a in (-1,1):
            for b in (-1,1):
                x,y=151*a,55*b
                self.disc("Foot",x,y,-12,-6,9,MIDNIGHT)
                self.disc("Corner",x,y,11.8,14,7,BRASS)
                self.disc("Tile",x,y,14,14.6,6,LAPIS)
                self.gem(x,y,14.6,3.5)
            self.pad("Stringing",0,a*60,11.8,12.1,280,1.05,.47,GILT)
            self.pad("Stringing",a*156,0,11.8,12.1,1.05,90,.47,GILT)
        self.annulus(-104,11.8,48,1.5,.7,GILT)
        self.annulus(-104,11.8,43,.65,.5,BRASS)
        for i,t in enumerate(angles(48)):
            self.pad("Chapter mark",-104+39*cos(t),39*sin(t),11.8,12.45,6 if i%4==0 else 2.8,1.0,.42,CREAM,a=t)
        for x in CENTERS:
            for z,top,r,mat in [(11.8,13.7,17,BRASS),(13.7,16,15,LAPIS),(16,18,13,STEEL),(18,20,10,GILT)]:
                self.disc("Pedestal",x,0,z,top,r,mat,5)
            self.disc("Sleeve",x,0,11.8,20,5,POLISHED,4.15)

    def wheel(self,x,z,n,driven):
        self.gear(("Driven " if driven else "Driver ")+str(n),n,2,7,8.1,(x,0,z),
                  BRASS if driven else STEEL,phase=pi/n if driven else 0)
        p = self.features[-2]["parameters"]
        p["toothThinning"]=0.14
        if driven:
            p["spokes"]=dict(angle=0,cornerRadius=1.2,count=6,width=5,
                             innerDiameter=28,outerDiameter=2*(n-9))
            self.annulus(x,z+7,n-3.4,.64,.36,"engineTurnedGold")
            self.annulus(x,z+7,n-5.8,.6,.35,LAPIS)
            for a in angles(6):
                r=n-7.60
                self.disc("Rim stud",x+r*cos(a),r*sin(a),z+7,z+7.5,1.03,MIDNIGHT)
                self.disc("Spoke enamel",x+(n-15)*cos(a),(n-15)*sin(a),z+7,z+7.28,1.31,LAPIS)
        else:
            self.annulus(x,z+7,n-3.4,.9,.32,GILT)
            for a in angles(6):
                self.disc("Rivet",x+(n-6)*cos(a),(n-6)*sin(a),z+7,z+7.45,1.42,GILT)

    def transmission(self):
        layers = [23,40,57]
        for i,x in enumerate(CENTERS):
            self.drive(["Crank","Countershaft","Transfer","Dial"][i],None,Z,(x,0,0),(RATES[i],0,0))
            lo=[23,23,40,57][i]
            top=[30,47,64,64][i]
            self.disc("Arbor",x,0,12,top+6,4,POLISHED)
            self.disc("Lower collar",x,0,20.1,lo,8.8,BRASS,4.1)
            if i in (1,2):
                self.disc("Intermediate collar",x,0,lo+7,lo+17,10.5,MIDNIGHT,4.1)
            if i:
                self.wheel(x,layers[i-1],[0,48,40,54][i],True)
            if i < 3:
                self.wheel(x,layers[i],[24,20,18][i],False)
            for z,h,r,c in [(top,2,9,BRASS),(top+2,3,8,LAPIS),(top+5,1,8.4,GILT)]:
                self.disc("Collet",x,0,z,z+h,r,c,4.1)
            if i==0:
                self.pad("Wind",x-17,0,36,41,49,12,5.5,BRASS)
                self.pad("Wind enamel",x-17,0,41,41.65,18,5,2.4,LAPIS)
                self.disc("Pin",x-34,0,41,46,5,STEEL)
                self.disc("Handle",x-34,0,46,62,7,LAPIS)
                self.diameter("handle_diameter",14)
                self.disc("Button",x-34,0,62,63,7.5,BRASS)
                self.gem(x-34,0,63,4.4)
                self.gem(x,0,41,4)
            elif i==3:
                self.pad("Dial pointer",x+24,0,70,72,60,4.8,2.3,LAPIS)
                self.poly("Index",[(x+59,0),(x+54,-3),(x+54,3)],70,72,RUBY)
                self.disc("Cap",x,0,72,74,6.8,BRASS)
                self.gem(x,0,74,4.6)
            else:
                self.disc("Cap",x,0,top+6,top+7,6.2,MIDNIGHT)
                self.gem(x,0,top+7,4)
        self.joint=None

    def dial(self):
        x=100
        for a in [pi/3,-pi/3,0,pi*.7,-pi*.7]:
            u,v=x+60*cos(a),60*sin(a)
            self.disc("Post",u,v,11.8,66,2.6,BRASS)
            for h in [12,16,61,64]:
                self.disc("Capital",u,v,h,h+1,3.4,GILT,2.6)
        for z,top,r,w,color in [(66,67.6,63,8,BRASS),(67.6,68,62,6,LAPIS),(68,68.3,61.8,.5,GILT)]:
            self.sector("Scale",z,top,r,r-w,color,base=(x,0,0),arc=(-135,135))
        for i,t in enumerate(angles(60)):
            if 22 < i < 38:
                continue
            self.pad("Index tick",x+58.5*cos(t),58.5*sin(t),68,68.4,3 if i%5==0 else 1.45,.78,.34,CREAM,a=t)

    def model(self):
        self.frame()
        self.transmission()
        self.dial()
        m=self.package()
        m["explodedView"]=dict(groups=[dict(id=uid("Stage "+str(i)),name=j["name"],
             bodyIds=j["bodies"],direction=Z,distance=22+16*i) for i,j in enumerate(self.joints)])
        return m


def verify(s, out):
    assert not s.opened["rebuildIssues"], s.opened["rebuildIssues"][:3]
    print(s.opened["activeBodyCount"],"solids")
    if out:
        out.mkdir(exist_ok=True,parents=True)
        for view in s.manifest()["savedCameraViews"]:
            s.call("saved_view",action="recall",viewID=view["id"])
            target=out/("330-"+view["name"].lower()+".png")
            s.call("export_image",subject="studio",resolution="hd",path=str(target.resolve()),overwrite=True)
    s.call("studio",action="model")
    rest=s.edit("check_assembly",limit=100)
    print("Interference",rest["scopePairCount"],rest["solidProbes"],rest["overlapCount"],rest["issueCount"])
    assert rest["passed"], rest["overlaps"][:3]
    revision=s.revision
    gears=s.edit("compound_motion",action="checkGears")["gearCheck"]
    assert len(gears["pairs"])==3 and not gears["skipped"] and not gears["unpaired"],gears
    for pair in gears["pairs"]:
        assert not pair["issues"],pair
        gap=s.call("measure",kind="clearance",body=pair["first"],otherBody=pair["second"])
        assert gap["distanceMM"]>0 and gap["overlapMM3"]==0,gap

    def drive(action="analyze",**kw):
        return s.edit("connected_drive",action=action,**kw)
    settings=dict(rpm=120,dragNM=0,loadNM=3,efficiency=1,backlashDegrees=0)
    drive_report=drive("show",handleDegrees=[360],detail=True,**settings)
    assert drive_report["source"]=="spur" and drive_report["active"]
    pose=drive("inspect")["pose"]
    shaft=pose["shafts"][-1]
    near(shaft["degrees"],-30)
    near(shaft["rpm"],-10)
    near(pose["shafts"][0]["torqueNM"],.25)
    near(pose["inputW"],pi)
    near(pose["lossW"],0)
    bodies=s.manifest()["compoundMotion"]["joints"][-1]["bodies"]
    transforms={row["body"]:row["transform"] for row in drive_report["transforms"]}
    assert bodies and set(bodies).issubset(transforms)
    for id in bodies:
        near(transforms[id]["rotation"][2],-pi/6)
    back=drive("advance",handleDegrees=[359],detail=True)
    near(back["pose"]["shafts"][-1]["rpm"],10)
    assert drive("inspect")["pose"]==back["pose"]
    expect_error(lambda:s.call("connected_drive",revision=revision+1,action="advance",handleDegrees=[10]))
    expect_error(lambda:drive("advance",rpm=10,handleDegrees=[360]))
    expect_error(lambda:s.edit("compound_motion",action="show",angleDegrees=120))
    moving = drive("play",reverse=True,slow=True)
    assert moving["playing"] and moving["slow"] and moving["reverse"]
    until = time.monotonic()+5
    while time.monotonic() < until:
        time.sleep(.05)
        if drive("inspect")["pose"]["reachedDegrees"] < 359:
            break
    paused = drive("pause")
    assert not paused["playing"] and paused["pose"]["reachedDegrees"] < 359
    time.sleep(.1)
    assert drive("inspect")["pose"] == paused["pose"]
    print("Live playback, slow reverse and pause verified")
    assert not drive("close")["active"]
    near(drive(handleDegrees=[360],declared=True,**settings)["pose"]["shafts"][-1]["degrees"],-30)
    play=drive(handleDegrees=[360,357,353,351],detail=True)
    a,b,c,d=play["frames"]
    near(a["shafts"][-1]["degrees"],b["shafts"][-1]["degrees"])
    assert c["shafts"][-1]["degrees"] > b["shafts"][-1]["degrees"]
    assert d["shafts"][-1]["degrees"] > c["shafts"][-1]["degrees"]
    print("Reverse play",a["shafts"][-1]["degrees"],b["shafts"][-1]["degrees"],d["shafts"][-1]["degrees"])
    overload=drive(handleDegrees=[360],torqueLimitNM=.1)
    assert overload["pose"]["stop"]=="Crank"
    print("Crank stopped at",overload["pose"]["reachedDegrees"])
    assert drive(handleDegrees=[120],overrides=[dict(joint=2,torqueLimitNM=.01)])["pose"]["stop"]=="Transfer"
    expect_error(lambda:drive(overrides=[dict(joint=10,loadNM=8)]))
    assert s.revision==revision
    s.edit("set_parameters",parameters=[param("handle_diameter",16)])
    assert not s.reopen(compact=True)["rebuildIssues"]
    assert s.edit("check_assembly")["passed"]
    feature, = (f for f in s.manifest()["features"] if f.get("expressions"))
    handle, = (body for body in s.model()["document"]["bodies"] if body["id"]==feature["outputs"][0]["bodyId"])
    near(handle["maximumMM"][0]-handle["minimumMM"][0],16,0.001)
    near(drive(handleDegrees=[360],**settings)["pose"]["shafts"][-1]["degrees"],-30)
    print("Handle changed to 16 mm, reopened, speed and ratio unchanged")


if __name__=="__main__":
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument("app",nargs="?",default=DEFAULT_APP)
    cli.add_argument("--generate",type=Path)
    cli.add_argument("--renders",type=Path)
    a=cli.parse_args()
    source=EXAMPLES/MODEL
    if a.generate:
        source=a.generate/MODEL
        source.mkdir(parents=True)
        (source/"manifest.json").write_text(json.dumps(Torino().model())+"\n")
    with temp_client(a.app,"--mcp-tools","motion,studio",name="Torino",isolate_home=True,timeout=240) as (client,folder):
        with DocSession.open_copy(client,source,folder) as s:
            verify(s,a.renders)
