#!/usr/bin/env python3
"""Build editable robotics geometry in a fresh folder, ready for motion setup.

    python3 Scripts/volta_cell.py OUT --metadata OUT/groups.json

The names of the exploded groups identify the moving bodies, independent of
feature ordering. Model-specific UUID namespaces keep all seven files distinct.
"""
import argparse
import json
from math import cos, sin, pi, radians
from pathlib import Path
from uuid import UUID, uuid5

import nautilus
from nautilus import uid, angles, add, X, Y, Z, O, steel, chrome, silver, black, rubber
from torricelli import Torricelli, round_rect, FRONT, LEFT, TITANIUM, CAST, BASE, SLATE, RED, TEAL, LIME

MODELS = {
    340: "SCARA Pick and Place", 341: "Cartesian Gantry", 342: "Pneumatic Gripper",
    343: "Cable Drag Chain", 344: "Indexed Conveyor", 345: "Torricelli Lathe Loader",
}
NS = UUID("ed72bacc-f9d8-4127-a613-c29b5195cfc0")
DOWN = (0,0,-1)
PEARL = dict(hex="#F4F6F4", metallic=.18, roughness=.26, texture="enamel")
ORANGE = dict(hex="#FF5209", metallic=.25, roughness=.22, texture="enamel")
COPPER = dict(hex="#FF891E", metallic=.68, roughness=.21, texture="polished")
GRAPHITE = dict(hex="#273445", metallic=.46, roughness=.29)
NAVY = dict(hex="#0C1828", metallic=.28, roughness=.36)
LENS = dict(hex="#033451", metallic=.76, roughness=.105, texture="polished")
BLUE = dict(hex="#0096E5", metallic=.27, roughness=.2)
BILLET = dict(hex="#E3AC65", metallic=.88, roughness=.32, texture="turned")
WHITE = dict(hex="#DEEBEF", metallic=.37, roughness=.29)


class Volta(Torricelli):
    def __init__(self, model):
        self.model = model
        self.identity = uuid5(NS, str(model))
        nautilus.NAMESPACE = self.identity
        super().__init__()
        self.shots = []

    def shot(self, name, center, half, yaw=-54, pitch=25, **settings):
        self.shots.append((name, center, half, yaw, pitch, settings))

    def views(self):
        studio = super().views()[0]["pose"]["studio"]
        studio.update(gradientStart="#030914", gradientEnd="#405870", gradientAngle=35,
                      lightRotation=-29, keyIntensity=137, fillIntensity=76, rimIntensity=160,
                      exposure=.69, softboxSize=135, occlusionRadiusMM=14)
        return [dict(name=n, id=uid("view "+n), pose=dict(center=p, radius=h, scale=1/1.14,
                     yaw=radians(y), pitch=radians(a), projection="perspective", studio={**studio, **kw}))
                for n,p,h,y,a,kw in self.shots]

    def construct(self):
        {340:self.scara, 341:self.gantry, 342:self.gripper_model, 343:self.chain,
         344:self.indexer, 345:self.loader}[self.model]()
        model = self.package()
        # The loader borrows Torricelli's castings, not its manual drive.
        del model["compoundMotion"]
        model["documentId"] = str(self.identity)
        model["components"] = [dict(name=n, id=uid("component "+n)) for n in ["Root", *self.groups]]
        owners = {bid:n for n,ids in self.groups.items() for bid in ids}
        by_id = {b["id"]:b for b in self.bodies}
        counts = {}
        for i,f in enumerate(self.features):
            if not f["outputs"]:
                continue
            body_id = f["outputs"][0]["bodyId"]
            component = uid("component "+owners[body_id])
            f["componentId"] = component
            if f["type"] == "transform":
                continue
            name = f["name"]
            counts[name] = counts.get(name,0)+1
            if counts[name] > 1:
                name += " · "+str(counts[name])
            f["name"] = by_id[body_id]["name"] = name
            if f["type"] == "spatial":
                self.features[i-1].update(name=name+" axis", componentId=component)
        return model

    def fasteners(self, center, radius, size=4, axis=Z, n=8):
        for a in angles(n, pi/n):
            u = X if axis in (Z,FRONT,Y,DOWN) else Y
            v = Y if axis in (Z,DOWN) else Z
            p = add(add(center,u,radius*cos(a)),v,radius*sin(a))
            self.bolt(p,axis,size)

    def round_drive(self, center, axis, radius, width):
        """Reducer cartridge with an exposed mounting circle and encoder cap."""
        rows = [(0,.18,1,GRAPHITE),(.18,.24,.93,silver),(.24,.72,.95,PEARL),
                (.72,.83,.965,ORANGE),(.83,.88,.92,chrome),(.88,.95,.93,black),
                (.95,1,.62,GRAPHITE),(1,1.035,.35,TITANIUM),(1.035,1.05,.26,black)]
        for a,b,r,c in rows:
            self.ring("Reducer",a*width,b*width,r*radius,c,axis=axis,base=center)
        self.fasteners(add(center,axis,.95*width),.8*radius,.07*radius,axis)
        self.ring("Resolver",1.05*width,1.07*width,.145*radius,ORANGE,axis=axis,base=center)

    def link(self, start, end, w, h, up, color=PEARL, taper=.8):
        controls = [dict(fraction=f,scale=s,twistDegrees=0) for f,s in
                    [(.08,1.03),(.35,.91),(.68,taper),(.92,taper*1.025)]]
        self.loft("Cast arm",[start,end],w,color,"polygon",polygon=round_rect(w,h,min(w,h)*.32),
                  up=up,controls=controls,endScale=taper)

    def feet(self, x, y, z, w, d, h, scale=1):
        for s in (-1,1):
            for t in (-1,1):
                p = (x+s*(w/2-34*scale),y+t*(d/2-34*scale),z)
                self.discs("Level foot",p,Z,[(0,12*scale,28*scale,rubber),(12*scale,18*scale,25*scale,steel),
                                             (18*scale,h,11*scale,chrome)])

    def warning(self,x,y,z,n=6,scale=1):
        for i in range(n):
            a = x + 24*i*scale
            self.loft("Caution mark",[(a,y,z),(a+10*scale,y,z+18*scale)],12*scale,ORANGE,
                      "polygon",polygon=round_rect(scale,12*scale,0),up=Y)

    def sensors(self,x,y,z,axis=FRONT):
        for i,c in enumerate([ORANGE,LIME,TEAL]):
            self.discs("Status lamp",(x+i*14,y,z),axis,[(0,3,6,black),(3,5,4.5,c)])

    def blank(self,center,r=40,h=80,group="Billet"):
        self.fixed(group,Z,95)
        self.ring("Round blank",-h/2,h/2,r,BILLET,base=center)

    def seat(self,x,y,z,r):
        self.discs("Transfer nest",(x,y,z),Z,[(-15,-11,r*1.45,black),(-11,-3,r*1.4,TITANIUM),
                                              (-3,0,r*1.26,ORANGE,r*1.12),(-3,0,r*1.12,steel)])
        for a in angles(4,pi/4):
            self.ring("Locator",0,6,r*.085,chrome,base=(x+r*1.09*cos(a),y+r*1.09*sin(a),z))

    def frame(self,x,y,z,w,d,h):
        self.block("Extrusion",x,y,z,w,d,h,silver,2)
        if h>w and h>d:
            for s in (-1,1):
                self.block("T slot",x+s*w/2,y,z,1,d*.23,h-2,GRAPHITE)
                self.block("T slot",x,y+s*d/2,z,w*.23,1,h-2,GRAPHITE)
        elif w>d:
            self.block("T slot",x,y-d/2,z,w-2,1,h*.21,GRAPHITE)
            self.block("T slot",x,y,z+h/2,w-2,d*.23,1,GRAPHITE)
        else:
            self.block("T slot",x+w/2,y,z,1,d-2,h*.21,GRAPHITE)
            self.block("T slot",x,y,z+h/2,w*.23,d-2,1,GRAPHITE)

    def vacuum(self,x,y,z):
        self.discs("Vacuum tool",(x,y,z),Z,[(0,4,27,rubber),(4,11,23,black),(11,15,25,rubber),
                 (15,19,24,ORANGE),(19,34,16,silver),(34,39,23,GRAPHITE),(39,45,23,steel)])
        self.fasteners((x,y,z+45),19,2.5,n=4)
        self.discs("Vacuum inlet",(x,y,z+26),FRONT,[(14,23,6,steel),(23,26,7,BLUE)])

    def scara(self):
        self.fixed("Table",DOWN,70)
        self.feet(170,60,-65,890,740,32)
        self.block("Fixture plate",170,60,-24,890,740,18,GRAPHITE,24)
        self.block("Rim",170,60,-11,880,730,8,silver,22)
        self.block("Table",170,60,-3.5,864,714,7,NAVY,18)
        for x in range(-196,580,96):
            for y in range(-196,420,96):
                self.ring("Threaded insert",0,.8,5.5,steel,base=(x,y,0))
        self.fixed("Nest",Y)
        for x,y in [(440,-145),(300,300)]:
            self.block("Pallet",x,y,12.5,150,150,25,GRAPHITE,12)
            self.seat(x,y,40,40)
        self.blank((440,-145,80))
        self.fixed("Column",DOWN)
        self.discs("Column",O,Z,[(0,24,125,black),(24,37,113,silver),(37,68,97,ORANGE),
                                 (68,250,93,PEARL),(250,258,92,black),(258,280,91,chrome)])
        self.fasteners((0,0,24),119,4,n=12)
        self.block("Controller",0,-93,161,102,24,116,GRAPHITE,11,True)
        self.sensors(-14,-105,184)
        for i in range(4):
            self.block("Vent",0,-106,131+i*9,71,2,4,black)
        self.fixed("J1",Z,120)
        self.link((0,0,320),(260,0,320),165,78,Y)
        self.discs("Shoulder",O,Z,[(280,360,87,PEARL),(360,367,81,ORANGE),(367,379,75,GRAPHITE)])
        self.fasteners((0,0,379),62,4)
        self.discs("Elbow",(260,0,320),Z,[(-36,36,72,PEARL),(36,42,69,ORANGE),(42,50,68,steel)])
        self.fixed("J2",Y,180)
        self.link((260,0,410),(440,-145,410),134,79,Z)
        self.round_drive((260,0,370),Z,76,120)
        self.discs("Linear guide",(440,-145,410),Z,[(-70,-54,41,black,24),(-54,-45,46,ORANGE,24),
                    (-45,45,52,PEARL,24),(45,54,47,black,24),(54,63,42,chrome,24)])
        self.fasteners((440,-145,473),33,3)
        self.fixed("J3",Z,145)
        self.ring("Vertical spline",210,626,22,chrome,base=(440,-145,0))
        for a in angles(6):
            self.ring("Spline channel",217,620,2,GRAPHITE,base=(440+21*cos(a),-145+21*sin(a),0))
        self.discs("Stroke stop",(440,-145,626),Z,[(0,12,30,black),(12,18,29,ORANGE)])
        self.fixed("J4",DOWN,85)
        self.ring("Wrist",205,210,25,steel,base=(440,-145,0))
        self.vacuum(440,-145,160)
        self.shot("SCARA",(174,49,143),506,-58,29)
        self.shot("Spline",(376,-70,368),240,-51,15)
        self.shot("Pick",(440,-145,137),108,-73,8)

    def bridge(self,x,y,z,w,d):
        """Three-axis transfer carriage shared by the mill and lathe cells."""
        self.fixed("Bridge",Z,130)
        for s in (-1,1):
            for t in (-1,1):
                self.frame(s*w/2,t*d/2,z/2,42,42,z)
                self.block("Post foot",s*w/2,t*d/2,10,68,68,20,GRAPHITE,6)
                self.block("Bridge gusset",s*w/2,t*d/2,z-14,62,62,28,ORANGE,5)
            self.frame(0,s*d/2,z+31,w+90,51,62)
            self.block("Ground guide",0,s*d/2,z+66,w+48,17,8,chrome)
            for i in range(16):
                self.ring("Rail screw",0,1.5,3,black,base=((i/15-.5)*w,s*d/2,z+70))
            self.discs("Servo",(w/2+45,s*d/2,z+31),X,[(0,10,25,steel),(10,80,24,GRAPHITE),
                                                       (80,87,24,ORANGE),(87,92,23,black)])
        self.fixed("J1",X,130)
        for s in (-1,1):
            self.block("X shoe",x,s*d/2,z+83,91,47,26,GRAPHITE,7)
            self.block("X end seal",x,s*d/2,z+81,95,30,12,ORANGE,3)
        self.frame(x,0,z+124,80,d+145,56)
        self.block("Y rail",x+40,0,z+124,8,d+87,18,chrome)
        self.discs("Y servo",(x,d/2+72.5,z+124),Y,[(0,8,26,silver),(8,79,25,black),(79,86,25,ORANGE)])
        self.fixed("J2",Y,140)
        self.block("Cross slide",x+61,y,z+124,34,101,106,GRAPHITE,9)
        self.block("Linear stage",x+87,y,z+124,25,88,139,ORANGE,7)
        self.sensors(x+50,y-50.5,z+143)

    def ram(self,x,y,z,lower,length):
        self.fixed("J3",Z,170)
        self.frame(x,y,lower+length/2,47,49,length)
        self.block("Z shoe",x-25,y,z+124,7,58,89,black,3)
        self.discs("Plunge servo",(x,y,lower+length),Z,[(0,11,35,TITANIUM),(11,91,33,NAVY),
                                                            (91,103,33,ORANGE),(103,111,32,black)])

    def gantry(self):
        self.fixed("Table",DOWN,100)
        self.block("Work bed",-85,0,-34,1120,710,60,GRAPHITE,23)
        self.block("Slotted deck",-85,0,-2,1100,690,4,silver,19)
        for i in range(17):
            self.block("Hold-down slot",-85,-304+38*i,0,1040,6,1,black)
        for x,y in [(220,120),(-210,-125)]:
            self.block("Pallet",x,y,12.5,154,154,25,PEARL,12)
            self.seat(x,y,40,40)
        self.blank((220,120,80))
        self.bridge(-125,0,310,918,564)
        self.ram(0,0,310,255,455)
        self.vacuum(0,0,210)
        self.shot("Gantry",(-47,0,235),669,-65,46)
        self.shot("Transfer",(40,12,210),300,-35,19)
        self.shot("Slide",(-50,0,452),166,-32,24)

    def gripper(self,x,y,z,standalone=False):
        self.fixed("Cylinder" if standalone else "J6",DOWN,170)
        self.discs("Tool coupler",(x,y,z),Z,[(146,154,49,GRAPHITE),(154,165,55,silver),(165,175,53,ORANGE),
                  (175,180,51,black),(180,194,44,steel),(194,205,43,black)])
        self.fasteners((x,y,z+165),51,2.4,n=8)
        self.block("Pneumatic body",x,y,z+116,96,210,60,WHITE,15)
        self.block("Guide cassette",x,y,z+79,88,207,14,GRAPHITE,6)
        for s in (-1,1):
            self.ring("Guide rod",-105,105,6,chrome,axis=Y,base=(x+s*29,y,z+73))
            self.block("End cap",x,y+s*108,z+116,92,10,57,black,6,True)
            self.block("Stroke indicator",x,y+s*113,z+116,44,2,9,ORANGE)
            for i in (-1,1):
                for j in (-1,1):
                    self.bolt((x+32*i,y+s*113,z+116+j*17),(0,s,0),5)
                self.bolt((x+31*i,y+s*80,z+146),Z,4)
            self.discs("Air fitting",(x+48,y+36*s,z+121),X,[(0,9,9,TITANIUM),(9,14,8,black),(14,18,8,BLUE)])
            self.loft("Polyurethane air line",[(x+66,y+36*s,z+121),(x+77,y+33*s,z+138),
                      (x+62,y+20*s,z+178),(x+42,y+10*s,z+186)],7.5,BLUE if s>0 else ORANGE)
        for j in range(3):
            self.block("Piston relief",x-48,y,z+100+11*j,1,163,4,GRAPHITE)
        for s,g in [(1,"J1" if standalone else "Jaw A"),(-1,"J2" if standalone else "Jaw B")]:
            self.fixed(g,(0,s,0),93)
            self.block("Finger shoe",x,y+s*74,z+62,82,51,20,TITANIUM,5)
            self.block("Finger web",x,y+s*84,z+15,58,24,76,GRAPHITE,5)
            self.block("Jaw liner",x,y+s*69,z,50,6,43,rubber,4,True)
            self.block("Grip datum",x,y+s*96,z+14,39,1,10,ORANGE)
            for t in (-1,1):
                for i in (0,36):
                    self.bolt((x+t*19,y+s*96,z-6+i),(0,s,0),4)
                self.bolt((x+t*26,y+s*76,z+52),DOWN,4.5)

    def gripper_model(self):
        self.gripper(0,0,0,True)
        self.blank(O,50,80)
        self.shot("Pneumatic",(5,0,85),178,-31,22)
        self.shot("Fingers",(0,0,17),116,-16,-8)
        self.shot("Service",(0,0,34),260,-31,15,explodedPercent=70)

    def chain(self):
        self.fixed("Channel",DOWN,42)
        self.block("Slot base",0,0,5,320,111,10,GRAPHITE,8)
        for y in [-43,43]:
            self.block("Track",0,y,14,307,12,8,chrome,3)
            for i in range(10):
                self.ring("Track screw",18,18.7,2,black,base=(-140+i*31,y,0))
        self.fixed("Drive",Y,92)
        self.block("Servo keepout",0,0,40,70,48,60,SLATE,4,True)
        self.discs("Encoder",(0,-24,40),FRONT,[(0,1,22,black),(1,4,20,TITANIUM),(4,6,17,ORANGE),
                                              (6,9,13,black),(9,10,8,chrome)])
        self.fasteners((0,-25,40),18,1.2,FRONT,6)
        for x,group in [(-110,"Fixed terminal"),(110,"J1")]:
            self.fixed(group,X,56)
            self.block("Fastening foot",x,0,22,40,96,8,TITANIUM,4)
            self.block("End bracket",x,0,34,28,45,17,ORANGE,3)
            self.discs("Strain relief",(x,0,50),X,[(-10,10,13,steel,6),(-11,-10,11,black,6),(10,11,11,black,6)])
            for y in [-41,41]:
                self.bolt((x,y,26),Z,3)
        # Fit the shoe centers to the 12 mm radius cable with 6 mm of service slack.
        self.fixed("Return",Z,52)
        pth = [(-110+11.44*i,50+6.673*i) for i in range(6)]
        pth += [(-40,85.55),(-29,89.1),(-19,95),(-10,98.45)]
        pth += [(0,99.644)] + [(-x,z) for x,z in reversed(pth)]
        for i,((xa,za),(xb,zb)) in enumerate(zip(pth,pth[1:])):
            for s in (-1,1):
                y = s*(12+2*(i%2))
                self.span("Side plate",(xa,y,za),(xb,y,zb),2,14,GRAPHITE,Y)
                self.ring("Link bearing",-1,1,7,black,axis=Y,base=(xa,y,za))
                self.ring("Pivot pin",10,15.5,4,steel,axis=(0,s,0),base=(xa,0,za))
                self.ring("Retaining clip",15.5,16,2.5,ORANGE,axis=(0,s,0),base=(xa,0,za))
            self.block("Bridge strap",xa,0,za+6,7,24,2,GRAPHITE,1)
        self.shot("Carrier",(0,0,45),138,-66,24)
        self.shot("Bend",(-55,0,70),69,-53,18)
        self.shot("Drive",(0,0,50),95,-90,2)

    def conveyor(self,x,alone):
        self.fixed("Conveyor",FRONT,175)
        # Infeed points along -X. The first stop is the transfer position.
        start, end = x-162, x+644
        mid = (start+end)/2
        for u in (start+65,end-65):
            for y in (-102,102):
                self.frame(u,y,221,48,48,380)
                self.discs("Adjuster",(u,y,0),Z,[(0,13,36,rubber),(13,22,32,silver),(22,31,14,chrome)])
                self.block("Knee",u,y,387,86,55,66,GRAPHITE,7)
            self.frame(u,0,110,35,164,35)
        for s in (-1,1):
            self.frame(mid,s*110,440,end-start+58,43,62)
            self.block("Side stripe",mid,s*132,441,end-start,1,13,ORANGE)
            for i in range(5):
                u=start+i*200
                self.block("Guide stop",u,s*110,478,18,35,14,GRAPHITE,2)
                self.bolt((u,s*114,485),Z,5)
            self.ring("Edge guide",start,end,5,chrome,axis=X,base=(0,s*99,485))
        for u in (start,end):
            self.discs("Return pulley",(u,0,440),Y,[(-151,-134,15,black),(-134,134,22,steel),(134,150,15,black)])
            self.bolt((u,-151,440),FRONT,6)
        for i in range(20):
            u=start+22+i*40
            self.ring("Drive roller",-91,91,17,chrome,axis=Y,base=(u,0,443))
            self.ring("Roller stud",-136,-132,5,TITANIUM,axis=Y,base=(u,0,443))
        self.discs("Motor",(end,126,440),Y,[(0,18,49,black),(18,120,42,PEARL),(120,144,42,ORANGE),(144,151,40,black)])
        self.block("Inductive switch",x,-146,466,57,30,75,black,6,True)
        self.sensors(x-14,-161,482)
        for i in range(3):
            u=x+i*210
            self.fixed("J1" if alone else "Pallets",X,170)
            self.block("Transfer plate",u,0,472.5,168,162,25,GRAPHITE,12)
            self.seat(u,0,500,50)
            self.blank((u,0,540),50,80,"Billet" if not i else ("J1" if alone else "Pallets"))

    def indexer(self):
        self.conveyor(0,True)
        self.shot("Index",(218,0,257),459,-54,26)
        self.shot("Rollers",(173,4,448),230,-52,34)
        self.shot("Stop",(0,-70,467),117,-58,24)

    def loader(self):
        self.spindle()
        self.housing()
        self.workholding("Scroll chuck","scroll",3)
        self.fixed("Bed",DOWN,100)
        self.block("Toolroom casting",0,0,-332,1090,452,72,CAST,24)
        self.block("Swarf tray",0,0,-379,1140,690,22,BASE,12)
        self.block("Swarf lip",0,-338,-357,1140,14,40,BASE,6)
        self.block("Bed casting",-330,12,-235,360,260,120,CAST,12)
        for y in (-86,101):
            self.block("Long rail",188,y,-235,676,72,120,CAST,6)
            self.block("Ground way",188,y,-166,676,44,18,chrome)
        for i in range(8):
            self.block("Cross tie",-97+84*i,0,-181,28,146,18,CAST,4)
        for y in (-295,295):
            for x in (-459,459):
                self.frame(x,y,-184,42,42,368)
        self.block("Rear guard",116,209,-85,775,14,395,BASE,16,True)
        for x in [120,260]:
            self.block("Stock tower",x,-259,-196,48,70,344,GRAPHITE,5)
            self.block("V rest",x,-260,-24,70,74,8,ORANGE,4)
            for y in [-287,-233]:
                self.ring("Rest roller",-37,37,10,steel,axis=X,base=(x,y,-14))
        self.bridge(65,-260,477,918,590)
        self.ram(190,-260,477,85,830)
        self.block("Gripper",190,-260,61,74,143,48,GRAPHITE,8)
        self.discs("Loader neck",(190,-260,85),Z,[(0,7,37,ORANGE),(7,12,31,silver)])
        for s,name in [(1,"Jaw A"),(-1,"Jaw B")]:
            self.fixed(name,(0,s,0))
            self.block("Fingers",190,-260+s*38,15,57,20,56,steel,5)
            self.block("Insert",190,-260+s*26,0,57,4,25,ORANGE,1)
            for dx in [-17,17]:
                self.bolt((190+dx,-260+s*48,0),(0,s,0),5)
        self.fixed("Billet",X,140)
        self.ring("Feed stock",90,290,20,BILLET,axis=X,base=(0,-260,0))
        self.shot("Loader",(-5,-23,205),857,-57,17)
        self.shot("Scroll",(9,-81,0),319,-42,11)
        self.shot("V rest",(198,-253,15),173,-60,14)

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output",type=Path)
    parser.add_argument("--metadata",type=Path,help="Export per-model moving group body IDs")
    parser.add_argument("--models",type=int,nargs="+",choices=list(MODELS),default=list(MODELS))
    args=parser.parse_args()
    metadata={}
    args.output.mkdir(exist_ok=True)
    for code in args.models:
        cell=Volta(code)
        model=cell.construct()
        path=args.output/f"{code} {MODELS[code]}.maccad"
        path.mkdir()
        (path/"manifest.json").write_text(json.dumps(model,separators=(",",":"),sort_keys=True,ensure_ascii=False)+"\n")
        metadata[code]=cell.groups
        print(path.name,len(model["bodies"]),"bodies",len(model["features"]),"features")
    if args.metadata:
        args.metadata.write_text(json.dumps(metadata,indent=2)+"\n")


if __name__=="__main__":
    main()
