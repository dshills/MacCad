#!/usr/bin/env python3
"""Build the editable Argento II mirrorless camera from native features."""
import argparse
import json
from math import cos, sin, pi, radians
from pathlib import Path
from uuid import UUID

import nautilus
from nautilus import X, Y, Z, angles, uid, black, rubber, chrome, steel
from argento import Argento, coating, ink, oxide, ivory, pebble, champagne, ebony, violet, blue
from regulator import radial, front
from falco_pro import Pro

NS = UUID("8388f358-8090-4262-9ab9-9a78bdab6f26")
MODEL = "358 Argento II.maccad"
C = (9, 40)
MAG = dict(hex="#9A9D9F", metallic=.78, roughness=.32, texture="brushed")
CARMINE = dict(hex="#FD3223", metallic=.26, roughness=.22, texture="enamel")
AQUA = dict(hex="#13779E", metallic=.83, roughness=.13, texture="polished")
DISPLAY = dict(hex="#131D26", metallic=.65, roughness=.11, texture="polished")
BRONZE = dict(hex="#CB8D4B", metallic=.77, roughness=.27, texture="brushed")

# Single-stroke stencil outlines for the bezel and finder. Slits keep the
# counter of each glyph joined to the unpainted portion of the casting.
GLYPH = {
    "A": [(0,0),(3,10),(5,10),(8,0),(6.4,0),(5.7,2.5),(2.7,2.5),(3.1,3.9),
          (5.3,3.9),(4,8.4),(1.6,0)],
    "R": [(0,0),(0,10),(5,10),(7,8),(7,5.6),(5.2,3.9),(7.6,0),(5.7,0),
          (3.5,3.8),(2,3.8),(2,5.2),(4.4,5.2),(5.4,6.1),(5.4,7.6),(4.4,8.6),(1.6,8.6),(1.6,0)],
    "G": [(7.5,8),(6.3,6.9),(5,8.5),(2.8,8.5),(1.6,7.1),(1.6,3),(3,1.5),(5.9,1.5),(5.9,4),
          (4,4),(4,5.4),(7.5,5.4),(7.5,0),(2.2,0),(0,2.3),(0,7.7),(2,10),(5.8,10)],
    "E": [(0,0),(0,10),(7,10),(7,8.5),(1.6,8.5),(1.6,5.8),(6,5.8),(6,4.3),
          (1.6,4.3),(1.6,1.5),(7,1.5),(7,0)],
    "N": [(0,0),(0,10),(1.6,10),(6,2.9),(6,10),(7.6,10),(7.6,0),(6,0),(1.6,7.1),(1.6,0)],
    "T": [(0,8.5),(0,10),(8,10),(8,8.5),(4.8,8.5),(4.8,0),(3.2,0),(3.2,8.5)],
    "O": [(4.2,10),(5.8,10),(8,7.7),(8,2.3),(5.8,0),(2.2,0),(0,2.3),(0,7.7),(2.2,10),
          (3.8,10),(3.8,8.5),(2.8,8.5),(1.6,7.1),(1.6,2.9),(2.8,1.5),(5.2,1.5),
          (6.4,2.9),(6.4,7.1),(5.2,8.5),(4.2,8.5)],
    "F": [(0,0),(0,10),(7,10),(7,8.5),(1.6,8.5),(1.6,5.8),(6,5.8),(6,4.3),(1.6,4.3),(1.6,0)],
    "M": [(0,0),(0,10),(1.6,10),(4,4.8),(6.4,10),(8,10),(8,0),(6.5,0),(6.5,6.5),
          (4.3,2.1),(3.7,2.1),(1.5,6.5),(1.5,0)],
    "1": [(1,7),(3.5,10),(5,10),(5,0),(3.4,0),(3.4,7.8),(2,6)],
    "4": [(5,0),(5,2),(0,2),(0,3.5),(4,10),(5.7,10),(1.8,3.5),(5,3.5),(5,6),(6.6,6),
          (6.6,3.5),(8,3.5),(8,2),(6.6,2),(6.6,0)],
    "5": [(7.3,10),(7.3,8.5),(2,8.5),(1.8,6.1),(5.6,6.1),(7.4,4.5),(7.4,1.8),
          (5.5,0),(1.6,0),(0,1.5),(1,2.7),(2.2,1.4),(5,1.4),(5.9,2.4),(5.9,3.8),(5,4.7),(0,4.7),(.6,10)],
    ".": [(3,0),(3,1.6),(4.6,1.6),(4.6,0)]
}
GLYPH["0"] = GLYPH["O"]


class Camera(Argento):
    join = Pro.join

    def __init__(self):
        nautilus.NAMESPACE = NS
        super().__init__()
        self.consumed = set()
        self.explode = {}

    def section(self, name, axis, distance):
        self.fixed(name)
        self.explode[name] = (axis, distance)

    def feature(self, *args, **kwargs):
        result = super().feature(*args, **kwargs)
        self.features[-1]["componentId"] = uid("part "+self.group)
        return result

    def cut(self, body):
        self.join(body, len(self.bodies)-1, op="cut")

    def screw(self, name, x, y, z, axis, size=1.4):
        self.ring(name,0,.35,size,steel,axis=axis,base=(x,y,z))
        self.ring(name+" socket",.35,.42,size/2,ink,axis=axis,base=(x,y,z),
                  profile="polygon",polygon=[(size*.5*cos(a),size*.5*sin(a)) for a in angles(6,.18)])

    def chassis(self):
        self.section("Magnesium chassis", Z, 1)
        for i,(z,t,finish) in enumerate([(0,3,MAG),(3,4,black),(4,66,pebble),(66,67,black),(67,77,MAG)]):
            self.rect(("Base plate","Lower seam","Chassis","Deck seam","Magnesium deck")[i],
                      (0,0),144,36,9,z,t,finish,True)
            body = len(self.bodies)-1
            if i in (2,3,4):
                self.disk("Gate cutter "+str(i),C,-20,27.6,steel,d=12)
                self.cut(body)
            if i < 3:
                self.rect("Cell cutter "+str(i),(-52,-10),24,43,3,-2,61,steel,True)
                self.cut(body)
        self.section("Palm casting",(-1,0,0),32)
        for i,(z,t,finish) in enumerate([(0,3,MAG),(3,4,black),(4,65,pebble),(65,66,black),(66,74,MAG)]):
            self.rect(("Heel plate","Heel seam","Grip frame","Trigger seam","Trigger housing")[i],
                      (-52,-29.5),39,23,6,z,t,finish,True)
            if i<3:
                body = len(self.bodies)-1
                self.rect("Pocket cutter "+str(i),(-52,-10),24,43,3,-2,61,steel,True)
                self.cut(body)
        self.section("Palm pad",front,36)
        surface = dict(origin=[-66,-43,7],axisU=X,axisV=Z,width=27,height=55,depth=2,
                       trimU=[0,1],trimV=[0,1],continuity="G2",
                       patches=[dict(heights=[0,0,0,0, 0,8,9,0, 0,10,11,0, 0,0,0,0])])
        self.feature("Palm rest","spatial",{"surface":{"_0":surface}},pebble)
        for i,z in enumerate([5.5,63.5]):
            self.rect("Grip edge "+str(i),(-52,z),25,1.6,.65,-42,-41,ebony)
        self.section("Battery cartridge",(0,0,-1),65)
        self.rect("Battery pack",(-52,-10),23.3,42,2.9,3,59,oxide,True)
        self.rect("Battery collar",(-52,-10),23.3,42,2.9,2,3,CARMINE,True)
        self.rect("Battery hatch",(-52,-10),23.5,42.5,3,.6,2,black,True)
        self.ring("Hatch lock",0,.6,5,steel,base=(-52,-4,0))
        self.rect("Lock slot",(-52,-4),7,.85,.42,-.08,0,ink,True)
        for k in range(5):
            self.rect("Cell contact "+str(k),(-52+3*(k-2),-18),2,8,.35,59,59.3,champagne,True)
        self.section("Image plane",Y,24)
        self.disk("IBIS carrier",C,-10,27.4,ebony,d=2)
        self.rect("Full frame sensor",C,36,24,.35,-11,-10,AQUA)
        self.rect("Low pass filter",C,36,24,.35,-11.4,-11,"glass")
        for i in range(11):
            self.disk("Signal pad "+str(i),radial(pi+(i-5)*.122,24.5,C),-10.6,1,champagne,d=.6)

    def controls(self):
        self.section("Electronic finder",Z,41)
        self.poly("Finder shell",[(-18,77),(-14,80),(-8,90),(-5,92),(23,92),(26,90),(32,80),(36,77)],
                  -24,18,MAG)
        self.rect("Hot shoe",(9,-1),23,25,2,92,93,black,True)
        for i,x in enumerate([-1,19]):
            self.rect("Flash rail "+str(i),(x,-1),3,23,.65,93,95,steel,True)
            self.rect("Shoe lip "+str(i),(x+1-i*2,-1),5,23,.65,95,96,chrome,True)
        for i in range(5):
            self.ring("TTL pin "+str(i),93,93.5,1,champagne,base=(3+i*3,-4 if i%2 else -8,0))
        for j,ch in enumerate("ARGENTO"):
            self.poly("Finder mark "+ch,[(9+(j-3)*4.85+(x-4)*.4,81.8+y*.51) for x,y in GLYPH[ch]],
                      -24.12,-24,ink)
        for j,(w,h,y,t,material) in enumerate([(35,20,18,22,black),(38,23,22,28,rubber),
                                                (32,18,28,28.3,ebony),(24,13,28.3,28.6,coating),
                                                (22,11,28.6,29,"glass")]):
            self.rect("Eyecup "+str(j),(9,81),w,h,h*.25,y,t,material)
        self.section("Controls",Z,20)
        for name,x,y,base,r,cap in [("Command",-49,0,77,13,black),("Mode",53,-1,77,14,black),
                                     ("Release",-52,-30,74,10,steel)]:
            p = (x,y,0)
            for i,(z,h,scale,finish) in enumerate([(0,1,1,ebony),(1,.65,1,CARMINE if x<0 else chrome),
                                                    (1.65,4,1,cap),(5.65,.55,.94,cap)]):
                self.ring(name+" level "+str(i),base+z,base+z+h,r*scale,finish,base=p)
            n = 32 if r<11 else 56
            for i,a in enumerate(angles(n)):
                self.ring(f"{name} knurl {i}",base+1.8,base+5.5,.355,cap,
                          base=(x+(r+.355)*sin(a),y+(r+.355)*cos(a),0))
                if not i%4 and name!="Release":
                    self.loft(f"{name} tick {i}",[(x+(r*.69)*sin(a),y+(r*.69)*cos(a),base+6.25),
                                                  (x+(r*.89)*sin(a),y+(r*.89)*cos(a),base+6.25)],
                              .41,CARMINE if i==0 else ivory,profile="rectangle",height=.1,up=(cos(a),-sin(a),0))
            self.ring(name+" boss",base+6.2,base+6.7,r*.52,ebony,base=p)
            self.ring(name+" button",base+6.7,base+(8 if name=="Release" else 6.98),
                      r*.46,CARMINE if name=="Release" else cap,base=p,endScale=.9)
        for i,x in enumerate([-28,39]):
            self.ring("Function "+str(i),77,78,2.45,steel,base=(x,-13.8,0))
            self.ring("Function cap "+str(i),78,79,2.1,CARMINE if i==0 else black,base=(x,-13.8,0))
        for x in [-64,64]:
            for y in [-11.5,11.5]:
                self.screw(f"Deck screw {x} {y}",x,y,77,Z,1.05)
        for i,x in enumerate([-70,70]):
            self.rect(f"Lug {i}",(x+(-5 if i==0 else 5),1),6,9,2.9,55,60,steel,True)
            self.ring(f"Eye cutter {i}",54,61,1.9,chrome,base=(x+(-5 if i==0 else 5),1,0))
            self.cut(len(self.bodies)-2)
        self.disk("Bayonet release",(52,27),-20,5.6,steel,d=2)
        self.disk("Lens catch",(52,27),-22,4.5,black,d=2)
        self.rect("AF window",(53,54),15,8,3,-19,-18,ink)
        self.disk("Assist",(50,54),-19.5,2.8,CARMINE,d=.5)
        self.disk("Meter",(56,54),-19.5,2.8,coating,d=.5)
        for i,x in enumerate([50,54]):
            self.rect("Edition "+str(i),(x,72),2.4,6,.25,-18.16,-18,black)

    def monitor(self):
        self.section("Monitor pivot",Y,55)
        for side,x in enumerate([-24,60]):
            self.rect(f"Pivot lug {side}",(x,64),5,8,1.8,18,27,black)
            self.ring(f"Socket cutter {side}",x-3,x+3,4,steel,axis=X,base=(0,27,64))
            self.cut(len(self.bodies)-2)
            self.ring(f"End cap {side}",x-2.5,x+2.5,4,black,axis=X,base=(0,27,64))
        self.ring("Monitor axle",-21.5,57.5,1.5,steel,axis=X,base=(0,27,64))
        self.rect("Cradle",(18,34),80,50,2.5,18,21.5,black)
        for x in [-54,-34]:
            for z in [11,57]:
                self.screw(f"Rear screw {x} {z}",x,18,z,Y)
        for j,(x,z,r) in enumerate([(-44,31,13),(-44,50,4),(-58,49,4),(-30,49,4)]):
            self.disk(f"Rear wheel {j}",(x,z),18,r,black,d=2)
            self.disk(f"Rear annulus {j}",(x,z),20,r*.93,steel,r*.86,d=.7)
            self.disk(f"Rear key {j}",(x,z),20,r*.66,rubber,d=1.3)
        self.disk("OK",(-44,31),21.3,5,steel,d=.45)
        self.section("Tilt display",Y,55)
        self.track("Tilt monitor",[(25,0),(145,90),(215,90),(335,0)],X,(0,27,64))
        self.ring("Hinge barrel",-21,57,3.4,ebony,1.6,X,(0,27,64))
        self.rect("Display frame",(18,34.25),81,52.5,3,24,29,oxide)
        self.rect("Display glass",(18,34.25),79,50.5,2.5,29,29.5,DISPLAY)
        self.rect("Display image",(18,34.25),73,44,1.2,29.5,29.6,coating)
        # A miniature graphic milled as three regions on the screen face.
        for i,(z,c) in enumerate([(16,"#243D54"),(19,"#344E60"),(22,"#526A76"),(25,"#797D80"),
                                   (28,"#B1806D"),(31,"#EA9063"),(34,"#EEAB71"),(37,"#908A8A"),
                                   (40,"#717E8C"),(43,"#576776"),(46,"#354F6B"),(49,"#183D5C")]):
            self.box(f"Sky strip {i}",18,29.63,z-1.5,69,.06,3,dict(hex=c,metallic=.05,roughness=.7))
        self.disk("Setting sun",(30,35.5),29.66,6.3,dict(hex="#FFDFA8",metallic=.03,roughness=.85),d=.06)
        self.poly("Ridge",[(-16,15),(-16,33),(-4,39),(0,37),(12,44),(22,36),(28,37),(34,32),(52,36),(52,15)],
                  29.72,29.78,dict(hex="#344359",metallic=.08,roughness=.64))
        self.poly("Valley",[(-16,15),(-16,29),(6,34),(20,27),(39,32),(52,39),(52,15)],29.78,29.84,DISPLAY)
        for i in range(4):
            for j in range(4):
                x,z=18+(-1 if i%2 else 1)*(8-j*.35),34.25+(-1 if i<2 else 1)*7
                self.rect(f"Focus guide {i} {j}",(x,z),.34,2.5 if j==0 else .32,.07,29.85,29.93,
                          ivory)
        self.rect("Recording lamp",(-13,52),3.6,1.6,.6,29.6,29.72,CARMINE)

    def optics(self):
        self.section("Eighteen millimetre mount",front,21)
        for i,(y,t,r,h,c) in enumerate([(-20,-18,34,26,steel),(-21,-20,32,26,chrome),
                                         (-24,-21,30,26,black),(-25,-24,30.3,26,CARMINE),
                                         (-27,-25,30,26,steel)]):
            self.disk(f"Mount {i}",C,y,r,c,h,d=t-y)
        for i,a in enumerate(angles(6,.52)):
            x,z = radial(a,32.9,C)
            self.screw(f"Mount screw {i}",x,-20,z,front,.74)
        self.disk("Index stud",radial(0,32.9,C),-20.4,.85,CARMINE,d=.4)
        self.section("Prime barrel",front,82)
        sections = [(-28,30,chrome),(-32,30,ebony),(-33,31,champagne),(-35,33,oxide),
                    (-39,35,black),(-49,35,oxide),(-50,35,black),(-51,35,chrome),
                    (-53,35,black),(-54,35,CARMINE),(-55,35,ebony),(-76,35,rubber),
                    (-78,35,black),(-79,35,MAG),(-82,35,black),(-84,35,oxide)]
        t = -27
        for i,(y,r,c) in enumerate(sections):
            self.disk("Focus sleeve" if y==-76 else f"Barrel {i}",C,y,r,c,26,d=t-y)
            t = y
        for i,a in enumerate(angles(112)):
            self.disk(f"Focus rib {i}",radial(a,35.515,C),-75,.515,oxide,d=19)
        for i,a in enumerate(angles(60)):
            self.disk(f"Stop mark {i}",radial(a,35.19,C),-48,.19,
                      CARMINE if i==0 else ivory if i%5==0 else steel,d=7 if i%5==0 else 3)
        self.disk("Focus marker",radial(0,35.42,C),-53,.42,ivory,d=2)
        for i in range(3):
            self.disk(f"Front chase {i}",C,-83+i*.75,35.18,ebony,35,d=.35)
        self.section("Optical cell",front,114)
        # Aspheric front surfaces represented by scaled circular stations.
        for i,(y,t,r) in enumerate([(-82.6,-74,23),(-70,-62,18),(-51,-45,16),(-38,-31,17)]):
            control=[(.03,.26),(.084,.43),(.155,.58),(.235,.71),(.32,.82),(.42,.91),(.50,.96),(.61,.994),(.67,1),(.89,1)]
            self.disk(f"Element {i+1}",C,y,1.2,"glass",d=t-y,endScale=r/1.2,
                      controls=[dict(fraction=u,scale=s*r/1.2,twistDegrees=0) for u,s in control])
            self.disk(f"Retainer {i+1}",C,y,26,black,r+.25,d=t-y)
            self.disk(f"Reflection {i+1}",C,t,r-.1,[coating,AQUA,violet,blue][i],r*.7,d=.15)
        self.disk("Aperture seat",C,-59,26,ebony,21,d=3)
        for i,a in enumerate(angles(11)):
            pts=[radial(a+h,r,C) for h,r in [(0,10),(.4,10),(.93,15),(1,20),(.16,19)]]
            self.poly(f"Iris leaf {i}",pts,-58+i*.16,-57.88+i*.16,oxide if i%2 else ebony)
        self.disk("Circular polarizer",C,-84,23.05,dict(hex="#0B2130",metallic=.76,roughness=.115,opacity=.58),d=.3)
        self.section("Nameplate",front,144)
        for j,(r,h,c,y) in enumerate([(35,34.3,chrome,-87),(34.3,33.6,black,-87),
                                       (33.6,28,ink,-86.8),(28,27.7,champagne,-86.8),
                                       (27.7,26,black,-86.6),(26,25,violet,-86.2),
                                       (25,24,coating,-85.7),(24,23.1,AQUA,-85.1)]):
            self.disk("Lens bezel" if j==2 else f"Filter seat {j}",C,y,r,c,h,d=-84-y)
        for word,sign in [("ARGENTO",1),("50 MM  F1.4",-1)]:
            for j,ch in enumerate(word):
                if ch==" ":continue
                a=(j-(len(word)-1)*.5)*.142*sign+(pi if sign<0 else 0)
                pts=[radial(a,30.8+(z-5)*.335*sign,C,(x-4)*.335*sign) for x,z in GLYPH[ch]]
                self.poly(f"Bezel {ch} {j}",pts,-86.92,-86.8,ivory)
        for i,a in enumerate([-pi/2,pi/2]):
            self.disk(f"Alignment dot {i}",radial(a,30.8,C),-86.93,1.3,CARMINE,d=.13)
            for j in range(-6,7):
                if not j:continue
                b = a+j*.092
                self.poly(f"Index {i} {j}",[radial(b,r,C,x) for r,x in
                          [(30,-.11),(30,.11),(31.6,.11),(31.6,-.11)]],-86.94,-86.8,champagne)
        self.section("Lens shade",front,164)
        for name,y,t,r,h,c in [("Shade",-88.8,-87,35,34,ebony),("Shade lip",-89.4,-88.8,35.1,34,black),
                               ("Shade stripe",-88.4,-88.05,35.2,35,BRONZE)]:
            self.disk(name,C,y,r,c,h,d=t-y)
            f = self.features[-2]
            for i,station in enumerate(f["parameters"]["path"]["_0"]["stations"]):
                if station["point"][1] < -87:
                    f.setdefault("expressions",[]).append(dict(field=dict(stationCoordinate={"_0":i+1,"_1":1}),
                        formula=dict(text=f"{station['point'][1]+2.4} mm - shade_depth",lengthUnit="mm",
                                     parameterBindings={"shade_depth":uid("shade_depth")})))

    def views(self):
        style = super().views()[0]["pose"]["studio"]
        style.update(softboxLift=15,exposure=.91,gradientStart="#070B11",gradientEnd="#485768")
        def view(name,center,h,yaw,pitch,**settings):
            return dict(name=name,id=uid("view "+name),pose=dict(center=center,radius=154,scale=h/(154*1.14),
                        yaw=radians(yaw),pitch=radians(pitch),projection="perspective",studio={**style,**settings}))
        return [view("Argento II",[0,-27,46],77,-117,17),
                view("Palm rest",[-49,-32,38],44,-133,14),
                view("Fifty",[9,-73,40],43,-90,0,lightRotation=43,environmentRotation=100),
                view("Monitor",[0,4,45],66,114,17),
                view("Exchange",[0,-83,46],146,-33,25,explodedPercent=100,rayTracing=False,exposure=.46),
                view("Battery",[-36,-21,3],68,-142,-27,explodedPercent=56,rayTracing=False,exposure=.52)]

    def construct(self):
        self.chassis()
        self.controls()
        self.monitor()
        self.optics()
        for body_ids in self.groups.values():
            body_ids[:] = [b for b in body_ids if b not in self.consumed]
        model = self.package()
        model.update(documentId=str(NS),parameterIdentities={"shade_depth":uid("shade_depth")},
                     parameters=[dict(name="shade_depth",kind="length",formula=dict(text="2.4 mm",lengthUnit="mm"))])
        model["components"] = [dict(id=uid("part "+name),name=name) for name in ["Root", *self.groups]]
        assert len(set(b["name"] for b in self.bodies))==len(self.bodies)
        return model


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output",type=Path)
    out = parser.parse_args().output
    camera = Camera()
    model = camera.construct()
    out.mkdir()
    (out/"manifest.json").write_text(json.dumps(model,ensure_ascii=False,separators=(",",":"),sort_keys=True)+"\n")
    print(len(camera.bodies)-len(camera.consumed), "active bodies,",len(camera.features),"features")
