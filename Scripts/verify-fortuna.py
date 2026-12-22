#!/usr/bin/env python3
"""MOD-84. Generate the Fortuna flywheel and check reflected inertia via MCP."""
import argparse
import json
import time
from math import cos, sin, pi, radians
from pathlib import Path
from toymaker import Toy, enamel, angles, Z, uid
from nautilus import Nautilus
from maccad_mcp import DEFAULT_APP, DocSession, EXAMPLES, temp_client, near, expect_error, param

MODEL = "332 Fortuna Flywheel.maccad"
BLOOD = dict(hex="#98222E",metallic=.53,roughness=.29,texture="glaze")
TEAL = dict(hex="#0B6375",metallic=.54,roughness=.26,texture="glaze")
IVORY = enamel("F8E2AD",.21,.33)
BLACK, GILT, STEEL, BASE = "midnightGlaze", "turnedBrass", "hairlineSilver", "pianoWalnut"


class Fortuna(Toy):
    def __init__(self):
        super().__init__(332)

    def views(self):
        rig = Nautilus.views(self)[0]["pose"]["studio"]
        rig.update(gradientStart="#0A0C15",gradientEnd="#354D58",gradientAngle=34,occlusionRadiusMM=7,
                   softboxShape="tall",lightRotation=-27,softboxSize=144,exposure=.28,rimIntensity=174,
                   showsGroundShadow=True)
        def shot(n,p,h,yaw,tilt,**settings):
            return dict(id=uid("view "+n),name=n,pose=dict(center=p,radius=h*3,scale=1/(3*1.14),
                yaw=radians(yaw),pitch=radians(tilt),projection="perspective",studio={**rig,**settings}))
        return [shot("Fortuna",[-4,-11,17],132,-68,45),
                shot("Weights",[64,0,47],67,-63,56,lightRotation=28),
                shot("Overhead",[-5,0,36],123,-90,89),
                shot("Pinion",[37,-12,27],37,-87,4),
                shot("Lift",[-6,-7,49],142,-77,39,explodedPercent=100)]

    def jewel(self,x,y,z,r,c=BLOOD):
        self.disc("Setting",x,y,z,z+.5,r,GILT)
        self.ring("Enamel",z+.5,z+.5+r*.51,r*.79,c,base=(x,y,0),endScale=.075,
                  controls=[dict(fraction=q,scale=(1-q*q)**.5,twistDegrees=0) for q in (.3,.6,.8,.95,.985)])

    def bed(self):
        for a,b,w,d,c in [(0,3,300,200,BLACK),(3,5,302,202,GILT),(5,13,298,198,BASE),
                          (13,14,294,194,GILT),(14,16,290,190,BLACK)]:
            self.pad("Footing",-5,0,a,b,w,d,18,c)
        for x in (-135,125):
            for y in (-78,78):
                self.disc("Bun",x,y,-7,-1,13,BASE)
                self.disc("Collar",x,y,-1,0,14,GILT)
                self.disc("Head",x,y,16,18,9,STEEL)
                self.jewel(x,y,18,7.4)
        for x,r in [(-44,89),(64,67)]:
            self.disc("Pier",x,0,16,18,17,TEAL,6)
            self.disc("Journal",x,0,18,20,14,GILT,6)
            self.disc("Bushing",x,0,20,22,8,STEEL,6)
            self.disc("Bearing ring",x,0,18,18.4,16,GILT,15)
        # The arc on the free side leaves room for the gear teeth.
        self.sector("Dial",16,16.4,78,66,GILT,base=(64,0,0),arc=(-109,109))
        self.sector("Enamel",16.4,16.8,76,68,TEAL,base=(64,0,0),arc=(-108,108))
        for i in range(-17,18):
            a=radians(i*6)
            self.pad("Dial scale",64+72*cos(a),72*sin(a),16.8,17,7 if i%5==0 else 4,1,.42,IVORY,a=a)
        self.sector("Track",16,16.5,89,86,GILT,base=(-44,0,0),arc=(80,280))
        for i in range(32):
            a=radians(87+i*6)
            self.disc("Track inset",-44+87.5*cos(a),87.5*sin(a),16.5,17,.86,BLOOD)

    def crank(self):
        x=-44
        self.drive("Great wheel",None,Z,(x,0,0),(1,0,0))
        self.disc("Arbor",x,0,16,37,5.9,STEEL)
        self.disc("Spacer",x,0,22,24,11,GILT,6)
        self.gear("Great wheel",54,3,8,12,(x,0,24),GILT)
        self.features[-2]["parameters"].update(toothThinning=.12,
            spokes=dict(angle=0,cornerRadius=2,count=8,width=9,innerDiameter=43,outerDiameter=130))
        for r,b,c in [(76,75,BLOOD),(74,67,BLACK),(66.7,66,STEEL)]:
            self.disc("Wheel inlay",x,0,32,32.4,r,c,b)
        for i,t in enumerate(angles(64)):
            self.pad("Index",x+70.5*cos(t),70.5*sin(t),32.4,32.8,
                     5 if i%4==0 else 2,.92,.4,IVORY,a=t)
        for t in angles(8):
            self.pad("Spoke inlay",x+43*cos(t),43*sin(t),32,32.3,39,6,2.8,BLOOD,a=t)
            self.jewel(x+57*cos(t),57*sin(t),32.3,2.3,IVORY)
        self.disc("Shoulder",x,0,32,35,21,"engineTurnedGold",6)
        self.disc("Collar",x,0,35,37,18,TEAL,6)
        self.pad("Crank",x-28,0,37,42,84,19,9,GILT)
        self.pad("Crank inlay",x-28,0,42,42.7,32,11,5.2,BLACK)
        self.disc("Keeper",x,0,42,44,10,STEEL)
        self.jewel(x,0,44,8.3)
        self.disc("Post",x-59,0,42,48,5.6,STEEL)
        self.disc("Grip",x-59,0,48,72,9,BASE)
        for z in [49,52,67,70]:
            self.disc("Band",x-59,0,z,z+.8,9.8,GILT,9)
        self.disc("Cap",x-59,0,72,73,9,GILT)
        self.jewel(x-59,0,73,6,TEAL)

    def rotor(self):
        x=64
        self.drive("Flywheel",None,Z,(x,0,0),(-3,0,0))
        self.disc("Pinion arbor",x,0,16,54,5.9,STEEL)
        self.disc("Bearing",x,0,22,24,9,GILT,6)
        self.gear("Pinion",18,3,8,12,(x,0,24),STEEL,phase=pi/18)
        self.features[-2]["parameters"]["toothThinning"]=.12
        self.disc("Shoulder",x,0,32,36,12,GILT,6)
        self.disc("Lower hub",x,0,36,39,17,TEAL,6)
        self.disc("Spoked disc",x,0,39,43,51,"emeraldGlaze",6)
        self.disc("Rim",x,0,36,51,61,STEEL,51)
        self.disc("Lip",x,0,51,52,60,"engineTurnedGold",52)
        self.disc("Edge",x,0,52,52.5,59,TEAL,58)
        self.disc("Ring",x,0,43,44,49,GILT,48)
        self.disc("Upper boss",x,0,43,48,17,GILT,6)
        self.disc("Collar",x,0,48,52,13,BLACK,6)
        self.disc("Boss",x,0,52,54,11,STEEL,6)
        self.jewel(x,0,54,9)
        for i,a in enumerate(angles(48)):
            self.pad("Handwheel mark",x+55*cos(a),55*sin(a),52,52.4,4 if i%6==0 else 1.9,
                     .86,.36,BLOOD if i%6==0 else BLACK,a=a)
        for i,a in enumerate(angles(8)):
            u,v=x+38*cos(a),38*sin(a)
            self.pad("Strap",x+31*cos(a),31*sin(a),43,44,28,9,4,GILT,a=a)
            self.jewel(x+22*cos(a),22*sin(a),44,2.4,BLACK)
            self.disc("Flyweight",u,v,44,59,5,STEEL)
            self.diameter("weight_diameter",10)
            self.disc("Socket",u,v,59,60,4.6,GILT)
            self.jewel(u,v,60,3.8,BLOOD if i else IVORY)
        self.joint=None

    def model(self):
        self.bed()
        self.crank()
        self.rotor()
        m=self.package()
        m["explodedView"]=dict(groups=[dict(id=uid("Stage "+str(i)),name=j["name"],
             bodyIds=j["bodies"],direction=Z,distance=25+53*i) for i,j in enumerate(self.joints)])
        for b in m["bodies"]:
            c=b["appearance"]
            b["densityKgM3"]=8500 if c in (GILT,"engineTurnedGold") else 680 if c==BASE else 7850
        return m

def verify(s,out):
    assert not s.opened["rebuildIssues"],s.opened["rebuildIssues"][:2]
    print(s.opened["activeBodyCount"],"solids")
    if out:
        out.mkdir(exist_ok=True,parents=True)
        for view in s.manifest()["savedCameraViews"]:
            s.call("saved_view",action="recall",viewID=view["id"])
            target=out/("332-"+view["name"].lower()+".png")
            s.call("export_image",subject="studio",resolution="hd",path=str(target.resolve()),overwrite=True)
    s.call("studio",action="model")
    rest=s.edit("check_assembly",limit=80)
    assert rest["passed"],rest["overlaps"][:6]
    revision=s.revision

    def dynamics(action="analyze",**kw):
        return s.edit("dynamic_drive",action=action,**kw)

    sample=dynamics(seconds=2,samples=7)
    assert sample["source"]=="spur"
    motor,rotor=sample["rotors"]
    assert motor["fallbackBodies"]==rotor["fallbackBodies"]==0
    near(rotor["gain"],-3)
    near(sample["inertiaKgM2"],motor["inertiaKgM2"]+9*rotor["inertiaKgM2"],1e-10)
    near(sample["readings"][1]["rpm"],-3*sample["sample"]["rpm"])
    assert sample["readings"][1]["degrees"] < 0
    assert sample["trace"][2]["phase"]=="coasting"
    near(sample["trace"][2]["rpm"],sample["sample"]["rpm"])
    assert 0 <= sample["trace"][-1]["rpm"] < sample["sample"]["rpm"]
    for t in sample["trace"]:
        near(t["motorWorkJ"],t["kineticJ"]+t["outputWorkJ"]+t["frictionJ"],1e-9)
    print("Nominal inertia, crank rpm, pinion rpm",sample["inertiaKgM2"],sample["sample"]["rpm"],sample["readings"][1]["rpm"])
    ideal=dict(loadNM=0,dragNM=0,dampingNMS=0)
    fly=dynamics(startRPM=50,motorSeconds=0,samples=5,**ideal)
    for t in fly["trace"]:
        near(t["rpm"],50)
        near(t["kineticJ"],fly["sample"]["kineticJ"])
    added=dynamics(overrides=[dict(joint=1,addedKgM2=.001)],**ideal)
    near(added["inertiaKgM2"],sample["inertiaKgM2"]+.009,1e-10)
    reversed_drive=dynamics(startRPM=12,motorNM=-.1,**ideal)
    assert reversed_drive["sample"]["rpm"] < 0
    locked=dynamics(seconds=1,loadNM=1)
    assert locked["sample"]["phase"]=="stalled" and locked["sample"]["rpm"]==0
    expect_error(lambda:dynamics(duration=2,motorSeconds=3))
    expect_error(lambda:dynamics(overrides=[dict(joint=3,addedKgM2=.001)]))
    expect_error(lambda:s.call("dynamic_drive",revision=revision+1,action="show"))
    active=dynamics("show",seconds=1,detail=True)
    ids=s.manifest()["compoundMotion"]["joints"][1]["bodies"]
    assert set(ids) <= {r["body"] for r in active["transforms"]}
    expect_error(lambda:s.edit("connected_drive",action="advance",handleDegrees=[10]))
    coast=dynamics("seek",seconds=2)
    near(coast["sample"]["rpm"],sample["sample"]["rpm"])
    assert dynamics("play",slow=True)["playing"]
    deadline=time.monotonic()+4
    while time.monotonic()<deadline:
        time.sleep(.05)
        if dynamics("inspect")["sample"]["seconds"]>2:
            break
    paused=dynamics("pause")
    assert paused["slow"] and paused["sample"]["seconds"]>2
    assert dynamics("inspect")["sample"]==paused["sample"]
    assert not dynamics("close")["active"]
    assert s.revision==revision
    s.edit("set_parameters",parameters=[param("weight_diameter",18)])
    assert not s.reopen(compact=True)["rebuildIssues"]
    assert s.edit("check_assembly")["passed"]
    revised=dynamics(seconds=2)
    assert revised["sample"]["rpm"] < sample["sample"]["rpm"]
    # Eight steel cylinders, each 15 mm tall, 38 mm from the flywheel axis.
    def inertia(radius):
        return 8 * 7850*pi*radius**2 * .015 * (.038**2 + radius**2/2)
    difference=9*(inertia(.009)-inertia(.005))
    near(revised["inertiaKgM2"]-sample["inertiaKgM2"],difference,difference*.001)
    print("18 mm weights after reopen",revised["inertiaKgM2"],revised["sample"]["rpm"],revised["readings"][1]["rpm"])


if __name__=="__main__":
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument("app",nargs="?",default=DEFAULT_APP)
    cli.add_argument("--generate",type=Path)
    cli.add_argument("--renders",type=Path)
    args=cli.parse_args()
    source=EXAMPLES/MODEL
    if args.generate:
        source=args.generate/MODEL
        source.mkdir(parents=True)
        (source/"manifest.json").write_text(json.dumps(Fortuna().model())+"\n")
    with temp_client(args.app,"--mcp-tools","motion,studio",name="Fortuna",isolate_home=True,timeout=300) as (client,folder):
        with DocSession.open_copy(client,source,folder) as session:
            verify(session,args.renders)
