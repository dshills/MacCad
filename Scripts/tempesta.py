#!/usr/bin/env python3
"""Build Tempesta from native MacCad features. X forward, Y across the axles, Z up, in mm."""
import argparse
import hashlib
import json
from math import atan2, cos, dist, pi, radians, sin, tau
from pathlib import Path
from uuid import UUID

import nautilus
from nautilus import Nautilus, uid, add, angles, X, Y, Z, O, steel, black, rubber, chrome
from argento import Argento
from falco_pro import Pro
from portofino import Runabout

MODEL = "366 Tempesta.maccad"
NS = UUID("3549b68a-a877-4215-8efc-a523fa6a8468")
FRONT, REAR = (720,0,305), (-720,0,325)
PIVOT = (-114,0,443)
RAKE = (-sin(radians(24)),0,cos(radians(24)))
UPPER = add(add(FRONT,RAKE,710),X,-38)
RED, CF, TIRE = "rossoMetallic","carbonTwill","slickRubber"
MG, TI, MILLED = "forgedMagnesium","brushedTitanium","milledAluminum"
GOLD = dict(hex="#EBA637",metallic=.84,roughness=.23,texture="anodized")
ICE = dict(hex="#CCF7FF",metallic=.13,roughness=.12)
INK = dict(hex="#090C11",metallic=.31,roughness=.29)
RUBY = dict(hex="#920518",metallic=.61,roughness=.21,texture="metallicFlake")
ORANGE = dict(hex="#E75815",metallic=.23,roughness=.36)
FRAME, BODY, DRIVE, TAIL = "Deltabox", "Aerodynamic shell", "Traction unit", "Seat unit"
PARAMS = {"tank_rise": 0, "screen_lift": 0}


def polar(c,r,a,y=0):
    return add(c,(r*cos(a),y,r*sin(a)))


class Tempesta(Nautilus):
    rect = Argento.rect
    join = Pro.join

    def __init__(self):
        super().__init__()
        nautilus.NAMESPACE = NS
        self.consumed = set()
        self.explode = {}
        self.sketches = {}

    def feature(self,*args,**kwargs):
        fid = super().feature(*args,**kwargs)
        self.features[-1]["componentId"] = uid("component "+self.group)
        return fid

    def section(self,name,direction=Z,travel=1,joint=None):
        self.group,self.joint = name,joint
        self.explode[name] = (direction,travel)

    def skin(self,name,rows,finish,depth=2):
        return Runabout.surface(self,name,rows,depth,finish,False)

    def tube(self,name,start,end,dia,color,**kw):
        self.loft(name,[start,end],dia,color,**kw)

    def plate(self,name,xz,y0,y1,color):
        self.ring(name,y0,y1,1,color,axis=Y,profile="polygon",up=X,
                  polygon=[(x,-z) for x,z in xz])

    def socket(self,name,p,s,r=6,finish=steel):
        self.ring(name,0,s*r*.62,r,finish,axis=Y,base=p)
        self.ring(name+" drive",s*r*.62,s*r*.66,r*.55,INK,axis=Y,base=p,up=X,
                  profile="polygon",polygon=[(r*.55*cos(a),r*.55*sin(a)) for a in angles(6)])

    def tyre(self,name,c,wide):
        # Closed casing section around the bead seats, revolved about the axle.
        w,h = (100,325) if wide else (60,305)
        profile = [(215,-w*.82),(226,-w*.85),(232,-w*.86)]
        profile += [(235+(h-235)*cos(t),w*sin(t)) for t in
                    [pi*(i/32-.5) for i in range(33)]]
        profile += [(232,w*.86),(226,w*.85),(215,w*.82),(215,w*.76),
                    (242,w*.84),(267,w*.76),(h-19,w*.43),(h-10,0),
                    (h-19,-w*.43),(267,-w*.76),(242,-w*.84),(215,-w*.76)]
        ids = [uid(f"{name} edge {i}") for i in range(len(profile))]
        entities = [dict(id=k,kind="line",start=p,end=profile[(i+1)%len(ids)],construction=False)
                    for i,(p,k) in enumerate(zip(profile,ids))]
        constraints = [dict(id=uid(k+" join"),kind="coincident",
                       refs=[dict(entityId=k,role="end"),dict(entityId=ids[(i+1)%len(ids)],role="start")])
                       for i,k in enumerate(ids)]
        frame = dict(origin=O,xDirection=X,yDirection=Y)
        sketch = self.feature(name+" section","sketch",dict(frame=frame,entities=entities,constraints=constraints))
        self.features[-1]["inputs"] = [dict(kind="datum",plane="XY",role="support")]
        self.sketches[sketch] = False
        turn = self.feature(name,"revolve",dict(mode="newBody",axis="sketchY",angle=tau),TIRE)
        body = self.bodies[-1]["id"]
        self.features[-1]["inputs"] = [dict(kind="feature",role="profile",featureId=sketch)]
        self.features[-1]["outputs"][0]["provenanceKey"] = "profile/"+hashlib.sha256(",".join(sorted(ids)).encode()).hexdigest()
        self.feature(name+" seat","transform",dict(rotation=O,translation=c))
        self.features[-1].update(inputs=[dict(kind="body",role="target",bodyId=body,featureId=turn)],
                                 outputs=[dict(bodyId=body,disposition="update",provenanceKey="target/"+body)])

    def wheel(self,front,parent):
        c = FRONT if front else REAR
        side = "Front" if front else "Rear"
        w = 49 if front else 81
        name = side+" wheel"
        self.section(name,X if front else (-1,0,0),360)
        self.drive(name,parent,Y,c,(1 if front else 305/325,0,0))
        self.tyre(side+" slick",c,not front)
        def rim(n,a,b,r,t,finish):
            self.ring(side+" "+n,a,b,r,finish,t,Y,c)
        rim("rim well",-w,w,215,203,MG)
        rim("carrier",-57,57,50,22,MG)
        for s in (-1,1):
            rim("rolled lip",s*(w-6),s*(w+4),224,204,MG)
            rim("pinstripe",s*(w+4),s*(w+5),219,214,RED)
            rim("bead",s*(w+4),s*(w+5),211,209,TI)
            rim("bearing",s*57,s*60,36,21,steel)
            rim("seal",s*60,s*61,31,21,black)
        for a in angles(5,.14):
            def fan(label,coords,d):
                pts = [polar(c,r,a+b) for r,b in coords]
                self.plate(side+" "+label,[(x,z) for x,y,z in pts],-d,d,MG)
            fan("forged root",[(42,-.36),(42,.43),(119,.25),(130,.05),(110,-.01)],17)
            fan("trailing spoke",[(92,.02),(117,.13),(210,-.07),(210,-.16),(149,-.02)],12)
            fan("leading spoke",[(91,.15),(99,.31),(210,.57),(210,.45),(141,.24)],12)
        for s in ([-1,1] if front else [-1]):
            self.rotor(side,c,s,front)
        if not front:
            rim("belt flange",111,118,135,110,black)
            rim("toothed pulley",118,144,131,109,TI)
            rim("belt retainer",144,148,135,110,MG)
            rim("pulley hub",61,144,46,22,TI)
            for a in angles(7):
                self.tube("Pulley web",polar(c,40,a,134),polar(c,117,a+.25,134),22,MG)
                self.socket("Pulley bolt",polar(c,37,a,144),1)
        self.joint = None

    def rotor(self,side,c,s,front):
        y,r = (76,165) if front else (101,115)
        inner = r-38
        face = s*y
        # Through-drilled rings and separate bobbins rotate with the wheel.
        target = len(self.bodies)
        self.ring(side+" floating disc",face-3,face+3,r,steel,inner,Y,c)
        for a in angles(18 if front else 12):
            for k in range(3):
                p = polar(c,r-7-k*11,a+.045*k,face)
                self.ring("Cooling drill",-5,5,3.8,steel,axis=Y,base=p)
        for start in range(target+1,len(self.bodies),30):
            self.join(target,*range(start,min(start+30,len(self.bodies))),op="cut")
        self.ring("Disc spider",face-3,face+3,inner,MG,inner-18,Y,c)
        self.ring("Carrier flange",s*60,face+3*s,57,black,30,Y,c)
        for a in angles(10 if front else 8):
            self.tube("Spider arm",polar(c,49,a,face),polar(c,inner-11,a+.20,face),13,MG)
            p = polar(c,inner-4,a+.2,face)
            self.ring("Drive bobbin",-5,5,9,GOLD,4,Y,p)
            self.socket("Hub bolt",polar(c,45,a,face+s*3),s,5,TI)

    def chassis(self):
        self.section("Steering head",Z,170)
        self.steer = self.drive("Steering",None,RAKE,UPPER,(0,1,0))
        self.section("Fork sliders",X,196)
        self.fork = self.drive("Fork compression",self.steer,RAKE,FRONT,(1,0,0),True)
        self.joints[-1]["track"] = [dict(phase=a,value=v) for a,v in [(0,0),(90,48),(205,0),(360,0)]]
        self.section("Swingarm",(-1,0,0),150)
        self.arm = self.drive("Swingarm",None,Y,PIVOT,(1,0,0))
        self.joints[-1]["track"] = [dict(phase=a,value=v) for a,v in [(0,0),(145,4.5),(270,0),(360,0)]]
        self.wheel(True,self.fork)
        self.wheel(False,self.arm)

    def views(self):
        studio = super().views()[0]["pose"]["studio"]
        studio.update(exposure=.08,lightRotation=-18,occlusionRadiusMM=30,gradientStart="#090F1A",
                      gradientEnd="#526479",keyFilter="#FFF0DB",softboxSize=130, rimIntensity=130)
        def view(name,p,h,a,b,**opts):
            return dict(id=uid("view "+name),name=name,pose=dict(center=p,radius=1200,scale=h/(1200*1.14),
                        yaw=radians(a),pitch=radians(b),projection="perspective",studio={**studio,**opts}))
        return [view("Tempesta",[50,0,552],657,-57,12),
                view("Profile",[0,0,550],672,-90,2),
                view("Belt drive",[-50,0,520],670,124,17),
                view("Caliper",[720,-40,327],348,-68,13),
                view("Bodywork",[0,0,646],1050,-62,25,explodedPercent=80)]

    def construct(self):
        self.chassis()
        for ids in [*self.groups.values(),*[j["bodies"] for j in self.joints]]:
            ids[:] = [k for k in ids if k not in self.consumed]
        self.explode = {k:v for k,v in self.explode.items() if k in self.groups}
        m = self.package()
        m.update(documentId=str(NS),sketchVisibility=self.sketches,
                 components=[dict(id=uid("component "+k),name=k) for k in ["Root",*self.groups]],
                 parameterIdentities={k:uid(k) for k in PARAMS},
                 parameters=[dict(name=k,kind="length",formula=dict(text=f"{v} mm",lengthUnit="mm")) for k,v in PARAMS.items()])
        return m


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output",type=Path)
    out=parser.parse_args().output
    model=Tempesta().construct()
    out.mkdir()
    (out/"manifest.json").write_text(json.dumps(model,ensure_ascii=False,separators=(",",":"),sort_keys=True)+"\n")
    print(len(model["bodies"]),"bodies",len(model["features"]),"features")
