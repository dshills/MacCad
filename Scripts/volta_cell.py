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
    346: "Volta Industrial Robotics Cell",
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
         344:self.indexer, 345:self.loader, 346:self.cell}[self.model]()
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
        # The 168 mm pallet travels 210 mm. Its leading edge must still sit
        # inside the rails at full stroke, including on the standalone conveyor.
        start, end = x-310, x+644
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
        for i in range(20 if alone else 23):
            u=start+22+i*(47 if alone else 40)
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
        self.shot("Index",(174,0,245),510,-54,26)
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

    def brand(self,x,y,z,h,color):
        """Machine badge drawn as editable strokes on a -Y instrument face."""
        glyphs = ["04 1.50 34","10 20 31 33 24 14 03 01 10","04 00 30",
                  "04 34 / 1.54 1.50","00 1.54 30 / .82 2.22"]
        for glyph in glyphs:
            for part in glyph.split(" / "):
                points = [(x+float(v[:-1])*h/4,y,z+float(v[-1])*h/4) for v in part.split()]
                for a,b in zip(points,points[1:]):
                    self.loft("Volta badge",[a,b],h*.102,color)
            x+=h*1.03

    def arm(self):
        self.fixed("Foundation",DOWN,140)
        self.block("Machined riser",0,0,22,480,480,44,GRAPHITE,55)
        for x in (-194,194):
            for y in (-194,194):
                self.ring("Foundation washer",44,49,25,steel,base=(x,y,0))
                self.bolt((x,y,49),Z,16)
        self.discs("Turret",O,Z,[(44,65,220,black),(65,79,220,TITANIUM),(79,91,196,ORANGE),
                   (91,162,192,PEARL),(162,176,186,GRAPHITE),(176,186,174,chrome)])
        self.fasteners((0,0,79),207,8,n=16)
        self.fixed("J1",Z,220)
        self.discs("Turntable",O,Z,[(186,196,177,black),(196,208,189,ORANGE),(208,238,188,PEARL)])
        self.column("Shoulder saddle",2,0,238,373,298,108,66,PEARL,.84)
        self.block("Rear counterweight",-95,0,337,110,255,139,GRAPHITE,26,True)
        self.block("Counterweight cover",-101,-131,341,121,11,119,PEARL,22,True)
        for i in range(5):
            self.block("Intake",-101,-137,320+i*12,80,2,5,NAVY,2,True)
        # Load cheek sits behind the cantilevered upper arm.
        self.link((80,99,270),(115,99,440),219,92,X)
        self.discs("Shoulder bearing",(115,0,440),Y,[(75,136,125,PEARL),(136,144,115,black),
                                                    (144,159,109,ORANGE),(159,171,81,steel)])
        self.fasteners((115,171,440),64,6,Y)
        self.discs("Cabling socket",(-126,-86,269),FRONT,[(0,55,25,black),(55,70,22,steel),(70,77,22,ORANGE)])
        self.fixed("J2",FRONT,240)
        self.link((115,0,440),(-130,0,1090),170,230,Y,taper=.85)
        self.discs("Shoulder casting",(115,0,440),Y,[(-95,75,140,PEARL)])
        self.round_drive((115,-95,440),FRONT,123,100)
        self.discs("Elbow casting",(-130,0,1090),Y,[(-84,74,122,PEARL),(74,89,106,steel)])
        self.round_drive((-130,89,1090),Y,96,94)
        # Inlaid graphite cheek and the orange witness stripe follow the taper.
        self.link((71,-85,553),(-91,-73,991),22,98,Y,GRAPHITE,.78)
        self.loft("Witness line",[(86,-98,576),(-42,-86,926)],10,ORANGE)
        for i in range(8):
            self.loft("Load graduation",[(26-i*8,-95+i,631+i*21),(47-i*8,-95+i,638+i*21)],6,WHITE)
        for x,y,z in [(65,-93,588),(-70,-81,945)]:
            self.bolt((x,y,z),FRONT,9)
        # Fixed-to-link air conduit turns back through the shoulder.
        for dx,color in [(0,rubber),(-18,ORANGE)]:
            self.loft("Service loop",[(-40+dx,50,447),(-119+dx,40,535),(-161+dx,35,719),
                      (-245+dx,40,912),(-228+dx,45,1032)],16,color)
        self.fixed("J3",Y,240)
        self.round_drive((-130,-84,1090),FRONT,117,84)
        self.link((-130,0,1090),(61,0,1090),223,207,Z)
        self.discs("Hollow shaft",(0,0,1090),X,[(55,75,108,PEARL),(75,86,105,black),(86,96,100,silver)])
        self.discs("Servo",(-130,0,1090),LEFT,[(70,130,97,PEARL),(130,143,95,GRAPHITE),
                   (143,150,93,ORANGE),(150,178,89,PEARL),(178,183,73,GRAPHITE)])
        self.fasteners((-313,0,1090),58,6,LEFT)
        self.discs("Cable gland",(-130,0,1150),Y,[(60,88,21,black),(88,100,18,ORANGE)])
        self.fixed("J4",X,260)
        self.discs("Forearm race",(0,0,1090),X,[(96,103,107,black),(103,126,114,ORANGE),
                   (126,137,110,chrome),(137,163,107,GRAPHITE),(163,178,103,PEARL)])
        self.link((177,0,1090),(548,0,1090),185,191,Z,taper=.65)
        self.block("Harness bracket",140,67,1164,32,82,34,GRAPHITE,9)
        self.ring("Harness eye",-12,12,17,ORANGE,12,X,(140,100,1190))
        self.discs("Forearm outlet",(465,0,1160),Y,[(39,72,17,black),(72,90,15,TITANIUM)])
        self.block("Outlet bracket",465,42,1139,33,48,51,GRAPHITE,8)
        self.block("Machine plaque",304,-89,1090,228,23,74,GRAPHITE,15,True)
        self.brand(222,-101,1072,36,PEARL)
        for x in (203,405):
            self.bolt((x,-100,1090),FRONT,5)
        for y,c in [(-46,ORANGE),(-18,black)]:
            self.loft("Dress conduit",[(188,y,1160),(232,y,1210),(335,y,1227),(447,y,1200),(490,y,1139)],17,c)
            for x,z in [(188,1173),(490,1149)]:
                self.discs("Gland",(x,y,z),Z,[(-12,3,15,steel),(3,8,15,black)])
        self.discs("Wrist adapter",(0,0,1090),X,[(534,550,69,black),(550,560,70,ORANGE)])
        self.link((545,49,1090),(635,49,1090),137,52,Z)
        self.discs("Pitch fork",(635,0,1090),Y,[(24,77,75,PEARL),(77,85,67,GRAPHITE),
                                                    (85,94,55,ORANGE),(94,97,45,silver)])
        self.fixed("J5",FRONT,125)
        self.round_drive((635,-37,1090),FRONT,68,61)
        self.ring("Pitch boss",-37,24,72,PEARL,axis=Y,base=(635,0,1090))
        self.link((635,0,1090),(635,0,983),103,85,X,PEARL,.91)
        self.discs("Roll cartridge",(635,0,0),Z,[(970,980,51,chrome),(980,997,54,ORANGE),(997,1003,53,black)])
        self.gripper(635,0,765)

    def panel(self,x,y,z):
        self.block("Pendant",x,y,z,238,68,401,GRAPHITE,21,True)
        self.block("Bezel",x,y-35,z+51,209,6,245,black,11,True)
        self.block("Display",x,y-39,z+51,185,3,217,LENS,6,True)
        self.block("Header",x,y-41,z+132,169,1,29,BLUE,3,True)
        self.brand(x-77,y-42,z+123,18,PEARL)
        for j,v in enumerate([.71,.44,.53,.88,.23,.57]):
            a=z+96-j*24
            self.block("Readout",x-57,y-41,a,29,1,6,WHITE)
            self.block("Readout field",x+20,y-41,a,112,1,8,GRAPHITE)
            self.block("Signal",x-36+v*56,y-42,a,v*112,1,8,ORANGE if j==3 else TEAL)
        self.discs("Emergency stop",(x-58,y-34,z-130),FRONT,[(0,7,35,COPPER),(7,21,20,black),
                                                                  (21,47,26,RED)])
        for i,c in enumerate([TEAL,LIME]):
            self.discs("Switch",(x+13+i*55,y-34,z-130),FRONT,[(0,11,22,black),(11,20,17,c)])

    def cnc(self):
        self.fixed("CNC",Y,260)
        # Open roof above the working aperture for vertical access.
        self.feet(340,677,0,1470,630,59)
        self.block("Pedestal",340,677,205,1470,630,292,GRAPHITE,37)
        self.block("Pedestal belt",340,677,362,1470,628,22,ORANGE,35)
        self.block("Machine tray",340,677,397,1470,628,48,PEARL,35)
        self.block("Way cover",344,670,427,691,502,12,steel,22)
        self.discs("Work spindle",(350,570,0),Z,[(433,449,172,black),(449,474,155,silver),
                                          (474,485,136,GRAPHITE)])
        self.fasteners((350,570,474),145,6,n=12)
        self.seat(350,570,500,50)
        for s in (-1,1):
            x=350+245*s
            self.frame(x,685,900,52,500,46)
            self.ring("Ball screw",433,933,11,chrome,axis=Y,base=(x,0,852))
        self.block("Machine back",340,964,720,1465,52,600,WHITE,15)
        self.fixed("Cutter",Z,170)
        self.block("Spindle saddle",350,869,900,456,64,147,GRAPHITE,12)
        self.discs("Cutter",(350,813,0),Z,[(590,651,9,chrome),(651,731,16,steel),(731,773,29,steel),(773,782,37,black),
                  (782,794,35,ORANGE),(794,827,46,steel),(827,973,69,PEARL),(973,1000,66,black)])
        self.fixed("CNC",Y,260)
        for x,w in [(-162,468),(855,454)]:
            self.block("Enclosure",x,661,722,w,600,602,PEARL,33)
            self.block("Access seal",x,361,728,w-81,5,529,NAVY,19,True)
            self.block("Service panel",x,357,728,w-94,5,516,WHITE,17,True)
            self.block("Top reveal",x,665,1027,w-41,530,8,GRAPHITE,14)
            for i in range(7):
                self.block("Air return",x,649+48*i,1032,w-95,24,4,black,10)
            for off in (-1,1):
                for h in (511,959):
                    self.bolt((x+off*(w/2-83),354,h),FRONT,8)
        self.panel(-147,320,718)
        for x in (-162,855):
            self.block("Upper track",x,349,1037,406,39,28,black,6)
        self.block("Door track",350,351,420,1357,35,22,black,6)
        self.block("Threshold",350,361,406,440,7,15,NAVY)
        self.warning(153,355,396,17)
        self.fixed("Door",X,555)
        x=905
        for u in (x-245,x+245):
            self.block("Vertical stile",u,309,724,84,61,608,GRAPHITE,9)
        for z in (483,965):
            self.block("Door rail",x,309,z,411,61,126,GRAPHITE,10,True)
        self.block("Glass",x,309,724,406,11,356,"acrylic",5,True)
        self.block("Pull",x-244,266,718,24,43,247,ORANGE,9)
        self.block("Door identification",x,277,955,316,3,67,black,6,True)
        self.warning(x-135,274,933,6,2.2)
        self.fixed("Signal tower",Z,190)
        self.discs("Tower",(933,803,1031),Z,[(0,28,51,black),(28,99,16,chrome),(99,126,39,GRAPHITE)])
        for i,c in enumerate([LIME,COPPER,RED]):
            p=(933,803,1157+64*i)
            self.discs("Tower light",p,Z,[(0,54,35,c),(54,64,38,black)])

    def inspection(self):
        self.fixed("Inspection",FRONT,205)
        self.feet(350,-570,0,490,399,48)
        self.block("Gauge pedestal",350,-570,194,490,399,292,PEARL,41)
        self.block("Gauge trim",350,-570,349,490,399,18,ORANGE,36)
        self.block("Granite",350,-570,394,505,420,72,NAVY,29)
        self.discs("Rotary table",(350,-570,0),Z,[(430,440,149,TITANIUM),(440,454,147,black),
                                                       (454,464,142,ORANGE),(464,485,137,steel)])
        self.fasteners((350,-570,485),117,7,n=12)
        self.seat(350,-570,500,50)
        self.block("Vision trim",350,-770,207,374,6,174,GRAPHITE,20,True)
        self.block("Inspection status",350,-775,207,324,7,121,LENS,12,True)
        self.legend("100.00",310,-781,207,45,TEAL)
        self.sensors(431,-780,207)
        for s in (-1,1):
            p=(350+193*s,-570,430)
            self.discs("Laser mast",p,Z,[(0,13,36,GRAPHITE),(13,23,35,silver),(23,123,22,chrome)])
            self.block("Triangulation gauge",p[0],p[1],544,65,84,87,GRAPHITE,9)
            self.block("Gauge jacket",p[0],p[1],569,68,88,23,ORANGE,7)
            self.discs("Receiver",add(p,Z,104),(-s,0,0),[(32,46,25,silver),(46,55,23,black),
                                                             (55,57,18,LENS),(57,58,8,TEAL)])

    def stage(self):
        self.fixed("Stage",DOWN,180)
        self.feet(300,60,-171,2210,2000,51)
        self.block("Plinth",300,60,-100,2230,2010,40,black,55)
        self.block("Rim",300,60,-68,2244,2021,24,TITANIUM,58)
        self.block("Racing stripe",300,60,-48,2240,2016,16,ORANGE,58)
        self.block("Welded plate",300,60,-20,2230,2010,40,GRAPHITE,56)
        for x in (-786,1386):
            for y in range(-780,1060,170):
                self.bolt((x,y,0),Z,8)
        for y in (-915,1035):
            for x in range(-646,1337,161):
                self.bolt((x,y,0),Z,8)
        for x in range(-600,1400,300):
            self.block("Deck groove",x,60,.1,2,1880,.2,black)
        for y in range(-750,1050,300):
            self.block("Deck groove",300,y,.2,2110,2,.2,black)
        for x in (-652,1252):
            self.block("Fork pocket",x,-947,-57,211,7,71,black,13,True)
            self.block("Fork socket",x,-952,-57,190,5,51,NAVY,9,True)
        self.block("Loading zone",953,-463,1,798,16,2,ORANGE,6)
        self.block("Loading zone",766,-698,1,18,452,2,ORANGE,6)
        for x in range(820,1335,70):
            self.span("Chevron",(x,-817,2),(x+96,-615,2),32,3,ORANGE,up=(.903,-.429,0))
        self.block("Keep clear",-321,-570,1,684,15,2,ORANGE,7)
        self.block("Keep clear",-639,-370,1,15,393,2,ORANGE,7)
        self.fixed("Safety enclosure",Y,240)
        for x,y in [(-716,-841),(-716,74),(-716,995),(110,995),(1320,995),(1320,390)]:
            self.frame(x,y,571,41,41,1142)
            self.block("Post base",x,y,21,77,77,42,black,6)
            self.block("Post cap",x,y,1147,46,46,10,GRAPHITE,5)
            self.block("Identification",x,y,1103,44,44,35,ORANGE,4)
        for z in [88,1120]:
            self.frame(-716,76,z,35,1804,33)
            self.frame(302,995,z,2010,35,33)
            self.frame(1320,692,z,35,562,33)
        for y in (-382,535):
            self.block("Guard glazing",-716,y,604,5,872,995,"acrylic")
        self.block("Guard glazing",1320,692,604,5,562,995,"acrylic")
        for x,w in [(-303,774),(715,1162)]:
            self.block("Guard glazing",x,995,604,w,5,995,"acrylic")
        for x in (-662,1320):
            self.block("Light curtain",x,-841,365,46,45,730,black,7)
            self.block("Safety edge",x,-865,365,30,4,713,ORANGE,5,True)
            for z in range(35,720,52):
                self.ring("Emitter",0,2,6,TEAL,axis=FRONT,base=(x,-867,z))

    def cell(self):
        self.stage()
        self.cnc()
        self.conveyor(635,False)
        self.inspection()
        self.arm()
        self.shot("Volta",(300,50,499),1360,-111,20)
        self.shot("Manipulator",(193,0,775),668,-67,16)
        self.shot("Wrist",(491,-34,930),318,-46,7)
        self.shot("Pick",(662,0,678),275,-50,14)
        self.shot("Drive",(10,0,678),356,-54,21)
        self.shot("Inspection",(350,-551,364),383,-28,31)
        self.shot("Plan",(268,61,305),1330,-90,85)
        self.shot("Service",(275,50,485),1630,-57,30,explodedPercent=100)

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
