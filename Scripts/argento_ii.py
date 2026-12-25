#!/usr/bin/env python3
"""Build the editable Argento II mirrorless camera from native features."""
import argparse
import json
from math import cos, sin, pi, radians, sqrt
from pathlib import Path
from uuid import UUID

import nautilus
from nautilus import X, Y, Z, angles, uid, black, rubber, chrome, steel
from argento import Argento, coating, ink, oxide, ivory, pebble, champagne, ebony, violet, blue
from regulator import radial, front
from falco_pro import Pro

# This revision rearranges the feature sequence. A fresh namespace prevents a
# saved link to the first prototype from assigning its finishes to new parts.
NS = UUID("8388f358-8090-4272-9ab9-9a78bdab6f26")
MODEL = "358 Argento II.maccad"
C = (9, 40)
MAG = dict(hex="#BFC1C0", metallic=.78, roughness=.32, texture="brushed")
CARMINE = dict(hex="#C01F17", metallic=.26, roughness=.22, texture="enamel")
AQUA = dict(hex="#13779E", metallic=.83, roughness=.13, texture="polished")
DISPLAY = dict(hex="#131D26", metallic=.65, roughness=.11, texture="polished")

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


GLYPH.update({
    "I":[(3,0),(3,10),(4.7,10),(4.7,0)],
    "2":[(0,7),(0,8),(2,10),(6,10),(8,8),(8,6),(2,1.5),(8,1.5),(8,0),(0,0),(0,1.8),(6.4,6.7),(6.4,7.5),(5.5,8.5),(2.5,8.5),(1.6,7.6),(1.6,7)],
    "3":[(0,8.5),(0,10),(8,10),(8,8.5),(4.6,6),(6.5,6),(8,4.5),(8,1.6),(6.4,0),(1.5,0),(0,1.6),(0,2.6),(1.6,2.6),(1.6,2.1),(2.3,1.5),(5.7,1.5),(6.4,2.2),(6.4,3.9),(5.7,4.6),(2,4.6),(2,6),(5.5,8.5)],
    "6":[(7.8,8),(6.4,7.4),(5.6,8.5),(3,8.5),(1.6,7),(1.6,5.5),(2.7,6.2),(6.2,6.2),(8,4.6),(8,1.7),(6,0),(4.2,0),(4.2,1.4),(5.7,1.4),(6.4,2.2),(6.4,4),(5.5,4.8),(2.7,4.8),(1.6,4),(1.6,2.3),(2.4,1.4),(3.8,1.4),(3.8,0),(2,0),(0,2),(0,7.4),(2.3,10),(6,10)],
    "7":[(0,8.5),(0,10),(8,10),(8,8.5),(4,0),(2,0),(6,8.5)],
    "8":[(3.8,0),(2,0),(0,1.8),(0,4),(1.2,5.2),(.3,6.2),(.3,8.4),(2,10),(3.8,10),(3.8,8.6),(2.6,8.6),(1.9,7.9),(1.9,6.7),(2.6,6),(5.4,6),(6.1,6.7),(6.1,7.9),(5.4,8.6),(4.2,8.6),(4.2,10),(6,10),(7.7,8.4),(7.7,6.2),(6.8,5.2),(8,4),(8,1.8),(6,0),(4.2,0),(4.2,1.4),(5.4,1.4),(6.4,2.4),(6.4,3.6),(5.4,4.6),(2.6,4.6),(1.6,3.6),(1.6,2.4),(2.6,1.4),(3.8,1.4)]
})
WINDOW = dict(hex="#0C1A23",metallic=.74,roughness=.17,texture="polished")
OPTIC = dict(hex="#142438",metallic=.81,roughness=.105,texture="polished")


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
        for i,(z,t,finish) in enumerate([(0,3,MAG),(3,4,black),(4,64,pebble),(64,64.6,black),(64.6,80,MAG)]):
            self.rect(("Base plate","Lower seam","Chassis","Deck seam","Magnesium deck")[i],
                      (0,0),144,36,13,z,t,finish,True)
            body = len(self.bodies)-1
            if i == 2:
                self.disk("Gate cutter "+str(i),C,-20,22.2,steel,d=12)
                self.cut(body)
            if i < 3:
                self.rect("Cell cutter "+str(i),(-52,-6),24,40,3,-2,61,steel,True)
                self.cut(body)
        self.section("Palm casting",(-1,0,0),32)
        for i,(z,t,finish) in enumerate([(0,3,MAG),(3,4,black),(4,64,pebble),(64,64.6,black),(64.6,66,MAG)]):
            self.rect(("Heel plate","Heel seam","Grip frame","Trigger seam","Trigger housing")[i],
                      (-52,-25),38,14,5,z,t,finish,True)
            if i<3:
                body = len(self.bodies)-1
                self.rect("Pocket cutter "+str(i),(-52,-6),24,40,3,-2,61,steel,True)
                self.cut(body)
        self.section("Palm pad",front,36)
        surface = dict(origin=[-66,-34,7],axisU=X,axisV=Z,width=27,height=55,depth=2,
                       trimU=[0,1],trimV=[0,1],continuity="G2",
                       patches=[dict(heights=[0,0,0,0, 0,8,9,0, 0,10,11,0, 0,0,0,0])])
        self.feature("Palm rest","spatial",{"surface":{"_0":surface}},pebble)
        for i,z in enumerate([5.5,63]):
            self.rect("Grip edge "+str(i),(-52,z),25,1.6,.65,-33,-32,ebony)
        self.section("Battery cartridge",(0,0,-1),65)
        self.rect("Battery pack",(-52,-6),23.3,39,2.9,3,59,oxide,True)
        self.rect("Battery collar",(-52,-6),23.3,39,2.9,2,3,CARMINE,True)
        self.rect("Battery hatch",(-52,-6),23.5,39.5,3,.6,2,black,True)
        self.ring("Hatch lock",0,.6,5,steel,base=(-52,-4,0))
        self.rect("Lock slot",(-52,-4),7,.85,.42,-.08,0,ink,True)
        for k in range(5):
            self.rect("Cell contact "+str(k),(-52+3*(k-2),-18),2,8,.35,59,59.3,champagne,True)
        self.section("Image plane",Y,24)
        self.disk("IBIS carrier",C,-10,22,ebony,d=2)
        self.rect("Full frame sensor",C,36,24,.35,-11,-10,AQUA)
        self.rect("Low pass filter",C,36,24,.35,-11.4,-11,"glass")
        for i in range(11):
            self.disk("Signal pad "+str(i),radial(pi+(i-5)*.122,20,C),-10.6,1,champagne,d=.6)

    def lettering(self, name, word, center, y, h, material):
        for j,ch in enumerate(word):
            if ch==" ": continue
            x0=center[0]+(j-(len(word)-1)*.5)*h
            self.poly(f"{name} {j}",[(x0+(x-4)*h*.087,center[1]+(z-5)*h*.1)
                                     for x,z in GLYPH[ch]],y-.06,y,material)

    def controls(self):
        self.section("Hybrid finder",Z,32)
        # Step the roof up over the optical path. The front and rear frames sit
        # above the bayonet and hinge, with an uninterrupted rail between them.
        self.rect("Finder roof",(15,0),79,36,3,80,82,MAG,True,bevel=.28)
        self.lettering("Serial", "NO. 358047", (-45,68.5),-18,1.48,ink)
        self.rect("Flash shoe",(8,3),22,23,1,82,82.7,ebony,True)
        self.rect("Contact bed",(8,3),15,22,.8,82.7,83,steel,True)
        for i,x in enumerate([-1,17]):
            self.rect("Flash rail "+str(i),(x,3),3,22,.55,82.7,84.3,steel,True)
            self.rect("Shoe lip "+str(i),(x+1-i*2,3),5,22,.55,84.3,85.1,MAG,True,bevel=.17)
            for j,y in enumerate([-5,11]):
                self.screw(f"Shoe screw {i} {j}",x,y,85.1,Z,.82)
        for i in range(5):
            self.ring("TTL pin "+str(i),83,83.22,.86,champagne,base=(2+i*3,-1 if i%2 else -5,0))
        for j,(x,z,w,h) in enumerate([(-19,73.4,12,8.8),(26,74.3,14,12),(48,74,22,13.4)]):
            for k,(inset,start,end,mat) in enumerate([(0,-18.5,-18,steel),(.41,-19.1,-18.5,MAG),
                    (1,-19.26,-19.1,ink),(1.65,-19.36,-19.26,DISPLAY if j!=1 else steel)]):
                self.rect(f"Finder {j} frame {k}",(x,z),w-2*inset,h-2*inset,1.0-inset*.35,start,end,mat)
            if j==1:
                for k in range(13):
                    self.rect(f"Illuminator flute {k}",(x+.79*(k-6),z),.37,8.42,.14,-19.53,-19.36,MAG)
            else:
                self.rect(f"Finder lens {j}",(x,z),w-5,h-4.5,1.6,-19.52,-19.36,WINDOW)
                self.rect(f"Finder pupil {j}",(x+.12*w,z),w*.42,h*.41,h*.16,-19.62,-19.52,coating)
                self.rect(f"Finder mask {j}",(x-.245*w,z),w*.066,h*.43,.22,-19.64,-19.52,steel)
                self.rect(f"Finder glint {j}",(x+.09*w,z+h*.16),w*.29,.19,.08,-19.68,-19.62,MAG)
        self.lettering("Signature","ARGENTO",(-45,73.8),-18,3.95,ink)
        self.lettering("Edition","II",(-34,69.1),-18,2.35,ink)
        for i,x in enumerate([-28,61]):
            self.disk(f"Finder fastener {i}",(x,74),-18.3,1.12,chrome,d=.3,endScale=1.13)
            self.poly(f"Driver slot {i}",[radial(.69,u,(x,74),v) for u,v in
                       [(-1,-.14),(1,-.14),(1,.14),(-1,.14)]],-18.36,-18.3,ink)
        self.disk("Seal foot",(3,74.1),-18.31,4.65,steel,d=.31)
        self.disk("Seal enamel",(3,74.1),-18.65,4.22,CARMINE,d=.34,endScale=1.05)
        self.lettering("Seal","A",(3,74.1),-18.65,5.2,ivory)
        for j,(w,h,y,t,material) in enumerate([(22,13,18,20,black),(24,13.4,20,24,rubber),
                                                (21,11,24,24.3,ebony),(17,9,24.3,24.6,coating),
                                                (15,8,24.6,24.9,WINDOW)]):
            self.rect("Eyecup "+str(j),(48,74.9),w,h,h*.25,y,t,material)
        self.section("Controls",Z,20)
        for name,x,y,base,r,labels in [
                ("Shutter",-37,0,80,10.4,["1","2","4","8","15","30","60","125","250","500","1000","A"]),
                ("ISO",62,0,80,6.6,["100","200","400","800","A"])]:
            p = (x,y,0)
            for i,(z,h,scale,finish) in enumerate([(0,.55,.94,ebony),(.55,.38,1,chrome),
                                                    (.93,3.2,1,MAG),(4.13,.48,.99,steel),(4.61,.25,.95,MAG)]):
                self.ring(name+" level "+str(i),base+z,base+z+h,r*scale,finish,base=p)
            for i,a in enumerate(angles(80 if r>8 else 52)):
                self.ring(f"{name} knurl {i}",base+1,base+4.08,.19,steel,
                          base=(x+(r+.19)*sin(a),y+(r+.19)*cos(a),0))
            for i,label in enumerate(labels):
                for j,ch in enumerate(label):
                    a=pi+i*2*pi/len(labels)+(j-(len(label)-1)*.5)*.166*10/r
                    pts=[radial(a,.72*r+(v-5)*.18,(x,y),(u-4)*.109) for u,v in GLYPH[ch]]
                    self.poly(f"{name} scale {i} {j}",pts,84.86,84.91,CARMINE if label=="A" else ink,True)
            self.ring(name+" washer",84.86,85.1,r*.33,chrome,base=p)
            self.ring(name+" pin",85.1,85.5,r*.29,steel,base=p,endScale=.89)
            self.rect(name+" slot",(x,y),r*.36,.32,.15,85.5,85.56,ink,True)
            self.poly(name+" pointer",[(x-.9,-r-3),(x+.9,-r-3),(x,-r-1)],80,80.1,ink,True)
        p=(-58,0,0)
        for i,(z,h,r,bore,mat) in enumerate([(80,.6,8,0,black),(80.6,1.2,7.8,0,steel),
                (81.8,1.3,7.3,0,MAG),(83.1,.55,6.8,0,ebony),(83.65,1.2,5.7,0,chrome),
                (84.85,.45,5.1,1.6,MAG)]):
            self.ring("Release "+str(i),z,z+h,r,mat,bore,base=p)
        self.ring("Clutch flange",81.42,81.8,8.25,MAG,7.8,base=p)
        self.ring("Cable socket",84.85,84.95,1.58,ink,base=p)
        # A short thumb lever clears the dial and the back of the display.
        self.poly("Thumb lever",[(-64,6),(-62,8),(-48,17),(-45,18),(-28,18),(-26,15),
                  (-27,13),(-44,12),(-51,6),(-54,4),(-62,4)],81.8,83.1,MAG,True)
        self.ring("Lever relief",81.6,83.5,7.31,steel,base=p)
        self.cut(len(self.bodies)-2)
        self.rect("Lever grip",(-35,15),14,3.7,1.55,83.1,83.65,ebony,True)
        for i,x in enumerate([-70,70]):
            self.rect(f"Lug {i}",(x+(-5 if i==0 else 5),0),6,9,2.9,55,60,steel,True)
            self.ring(f"Eye cutter {i}",54,61,1.9,chrome,base=(x+(-5 if i==0 else 5),0,0))
            self.cut(len(self.bodies)-2)
        for i,(x,z,direction) in enumerate([(-25,43,-1),(47,42,1)]):
            self.disk(f"Pivot seat {i}",(x,z),-19.5,5.1,chrome,d=1.5)
            self.poly(f"Cam lever {i}",[(x+direction*u,z+v) for u,v in
                      [(-4,0),(-3,-3),(0,-4),(3,-3),(4,0),(6,14),(5,15),(1,15)]],-21,-19.5,MAG)
            self.disk(f"Cam pivot {i}",(x,z),-21.55,3.4,steel,d=.55)
            self.disk(f"Cam button {i}",(x,z),-21.94,2.84,chrome,d=.39,endScale=1.1)
            for j in range(6):
                self.rect(f"Cam ridge {i} {j}",(x+direction*(2.15+j*.15),z+9+j*.84),3.1,.32,.12,-21.26,-21,steel)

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

    def barrel_text(self,name,y,r,h,labels,step,color):
        # Separate tangential strokes on the cylindrical lands of the lens.
        for j,word in enumerate(labels):
            for k,ch in enumerate(word):
                a=(j-(len(labels)-1)*.5)*step+(k-(len(word)-1)*.5)*h*.8/r
                x,z=radial(a,r,C)
                direction=(sin(a),0,cos(a))
                self.ring(f"{name} {j} {k}",0,.055,1,color,base=(x,y,z),axis=direction,
                          up=(cos(a),0,-sin(a)),profile="polygon",
                          polygon=[((u-4)*h*.078,(v-5)*h*.1) for u,v in GLYPH[ch]])

    def optics(self):
        self.section("Eighteen millimetre mount",front,19)
        for i,(y,t,r,h,c) in enumerate([(-19.4,-18,28.5,22,steel),(-20.2,-19.4,27,22,chrome),
                                         (-22,-20.2,25,22,black),(-23,-22,25.2,22,chrome),
                                         (-24,-23,25,22,steel)]):
            self.disk(f"Mount {i}",C,y,r,c,h,d=t-y)
        for i,a in enumerate(angles(6,.52)):
            x,z = radial(a,27.78,C)
            self.screw(f"Mount screw {i}",x,-19.4,z,front,.57)
        self.disk("Index stud",radial(-.68,27.75,C),-19.8,.6,CARMINE,d=.4)
        self.section("Prime barrel",front,66)
        sections = [(-25,25.5,chrome),(-26,26,ebony),(-30,26,oxide),(-30.48,26,steel),
                    (-35,26,black),(-35.45,26,chrome),(-36.2,26,ebony),(-46.2,26.8,black),
                    (-46.65,26.8,steel),(-47.3,26,ebony),(-48.5,24.5,chrome),(-51.5,24,oxide),
                    (-52,24.5,steel),(-56.8,25.4,black),(-57.4,25.4,ebony),(-61.1,25.55,black),
                    (-61.5,25.45,chrome),(-62.5,24.8,ebony),(-64,25.2,black)]
        t = -24
        for i,(y,r,c) in enumerate(sections):
            self.disk("Focus sleeve" if y==-46.2 else f"Barrel {i}",C,y,r,c,22,d=t-y)
            t = y
        for name,r,n,y,d in [("Focus",26.8,144,-46,9.55),("Aperture",25.55,132,-61,3.45)]:
            for i,a in enumerate(angles(n)):
                if name=="Focus" and i%18 in (0,1,2): continue
                self.disk(f"{name} rib {i}",radial(a,r+.245,C),y,.245,ebony,d=d)
        # Paired index and distance scales, with a central witness line.
        for i in range(-7,8):
            a=i*.123
            self.disk(f"Witness {i}",radial(a,26.105,C),-30,.105,
                      CARMINE if not i else ivory,d=3.6 if not i else 1.1+.26*abs(i))
        self.barrel_text("Distance",-32.8,26,2.15,[".7","1","1.5","2","3","5","10","20","50"],.239,ivory)
        self.barrel_text("Stops",-54.5,25.4,2.28,["1.4","2","2.8","4","5.6","8","11","16"],.275,ivory)
        self.disk("Stop index",radial(0,24.18,C),-51.5,.18,ivory,d=2.5)
        self.disk("Register",radial(-1.07,26.5,C),-34.1,.5,CARMINE,d=2.5)
        self.section("Optical cell",front,93)
        for i,(y,t,r) in enumerate([(-63.6,-56,19.6),(-54,-49,17),(-40,-35,15),(-32,-26,16)]):
            # Sample a spherical cap at equal radial steps. Closer stations at
            # the pole keep the central highlight smooth on the coated element.
            sag=.63*(t-y)
            radius=(r*r+sag*sag)/(2*sag)
            control=[((radius-sqrt(radius**2-(r*j/11)**2))/(t-y),j/11) for j in range(1,12)]
            control.append((.87,1))
            self.disk(f"Element {i+1}",C,y,.22,OPTIC if i==0 else "glass",d=t-y,endScale=r/.22,
                      controls=[dict(fraction=u,scale=s*r/.22,twistDegrees=0) for u,s in control])
            self.disk(f"Retainer {i+1}",C,y,22,ink,r+.25,d=t-y)
            self.disk(f"Reflection {i+1}",C,t,r-.1,[coating,AQUA,violet,blue][i],r*.7,d=.15)
        self.disk("Aperture seat",C,-47,22,ebony,19.5,d=3)
        for i,a in enumerate(angles(11)):
            pts=[radial(a+h,r,C) for h,r in [(0,9),(.4,9),(.93,14),(1,19),(.16,18)]]
            self.poly(f"Iris leaf {i}",pts,-46.85+i*.16,-46.73+i*.16,oxide if i%2 else ebony)
        self.section("Nameplate",front,115)
        for j,(r,h,c,y) in enumerate([(25.25,24.88,chrome,-67),(24.88,24.5,black,-67),
                                       (24.5,20.52,ink,-66.82),(20.52,20.3,steel,-66.75),
                                       (20.3,20,black,-66.4),(20,19.74,ebony,-66),
                                       (19.74,19.48,ink,-65.45),(19.48,19.22,ebony,-64.85)]):
            self.disk("Lens bezel" if j==2 else f"Filter seat {j}",C,y,r,c,h,d=-64-y)
        for word,sign in [("ARGENTO  F1.4  50 MM",1),("NO. 358047",-1)]:
            for j,ch in enumerate(word):
                if ch==" ":continue
                a=(j-(len(word)-1)*.5)*.103*sign+(pi if sign<0 else 0)
                pts=[radial(a,22.45+(z-5)*.204*sign,C,(x-4)*.181*sign) for x,z in GLYPH[ch]]
                self.poly(f"Bezel {sign} {j}",pts,-66.9,-66.82,ivory)
        for i,a in enumerate([-pi/2,pi/2]):
            self.disk(f"Spanner socket {i}",radial(a,22.5,C),-66.88,.58,ebony,d=.06)
        self.section("Lens shade",front,131)
        for name,y,t,r,h,c in [("Shade",-68.8,-67,25.25,24.75,ebony),("Shade lip",-69.4,-68.8,25.38,24.75,black),
                               ("Shade stripe",-68.4,-68.05,25.33,25.25,steel)]:
            self.disk(name,C,y,r,c,h,d=t-y)
            f = self.features[-2]
            for i,station in enumerate(f["parameters"]["path"]["_0"]["stations"]):
                if station["point"][1] < -67:
                    f.setdefault("expressions",[]).append(dict(field=dict(stationCoordinate={"_0":i+1,"_1":1}),
                        formula=dict(text=f"{station['point'][1]+2.4} mm - shade_depth",lengthUnit="mm",
                                     parameterBindings={"shade_depth":uid("shade_depth")})))

    def views(self):
        style = super().views()[0]["pose"]["studio"]
        style.update(softboxLift=5,exposure=.6,fillIntensity=103,gradientStart="#080D13",gradientEnd="#414950",
                     lightRotation=-122,environmentRotation=135,softboxShape="wide",
                     keyFilter="#FFFAF5",fillFilter="#F4F1EF",rimFilter="#DCEBFF")
        def view(name,center,h,yaw,pitch,**settings):
            return dict(name=name,id=uid("view "+name),pose=dict(center=center,radius=154,scale=h/(154*1.14),
                        yaw=radians(yaw),pitch=radians(pitch),projection="perspective",studio={**style,**settings}))
        return [view("Argento II",[0,-16,42],68,-111,13),
                view("Palm rest",[-49,-24,38],43,-133,14),
                view("Fifty",[9,-60,40],34,-90,0),
                view("Monitor",[0,4,45],66,114,17),
                view("Exchange",[0,-62,42],131,-33,25,explodedPercent=100,rayTracing=False,exposure=.46),
                view("Dials",[-11,0,74],61,-101,69,lightRotation=-51),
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
