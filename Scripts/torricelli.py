#!/usr/bin/env python3
"""Build Torricelli from editable MacCad features. Pass a new .maccad package path."""
import argparse
import json
from math import cos, sin, pi, radians
from pathlib import Path
from uuid import UUID

import nautilus
from nautilus import Nautilus, uid, angles, add, vector, X, Y, Z, O, steel, silver, black, chrome, rubber
from argento import digits, strokes

MODEL = "339 Torricelli.maccad"
NS = UUID("ad658812-657c-4ddb-b880-57bff4a4c7de")
FRONT, LEFT = (0,-1,0), (-1,0,0)
TITANIUM, BRASS = "brushedTitanium", "turnedBrass"
CAST = dict(hex="#344759", metallic=.54, roughness=.36, texture="metallicFlake")
SLATE = dict(hex="#192835", metallic=.42, roughness=.34)
ICE = dict(hex="#C8D6DB", metallic=.56, roughness=.28)
ORANGE = dict(hex="#FF590B", metallic=.3, roughness=.21)
LIME = dict(hex="#42FCA6", metallic=.05, roughness=.14)
AMBER = dict(hex="#FFBE55", metallic=.04, roughness=.22)
TEAL = dict(hex="#45F7FF", metallic=.04, roughness=.19)
RED = dict(hex="#BF112A", metallic=.25, roughness=.27)
GLASS = dict(hex="#061322", metallic=.56, roughness=.11)
MOTOR = (0,120,0)
LEAD, FEED = (0,-151,-243), (0,-151,-285)
TIP = (185,-22,0)


def round_rect(w,h,r):
    if not r:
        return [(w*i/2,h*j/2) for i,j in [(1,1),(-1,1),(-1,-1),(1,-1)]]
    return [(i*(w/2-r)+r*cos(a),j*(h/2-r)+r*sin(a))
            for k,(i,j) in enumerate([(1,1),(-1,1),(-1,-1),(1,-1)])
            for a in [pi/2*(k+p/5) for p in range(6)]]


class Torricelli(Nautilus):
    def __init__(self):
        super().__init__()
        self.bindings, self.chucks, self.covers, self.obstacles, self.tools = [], [], [], [], []
        self.explode = {}
        self.readout = []
        self.loose_gears = []

    def fixed(self,name,axis=Z,travel=60):
        self.group, self.joint = name, None
        self.explode[name] = axis,travel

    def moving(self,name,channel,axis=X,center=O,parent=None,linear=False,gain=1):
        j = self.drive(name,parent,axis,center,slide=linear)
        self.bindings.append(dict(joint=j,channel=channel,gain=gain))
        return j

    def block(self,name,x,y,z,w,d,h,c,r=0,front=False):
        axis = FRONT if front else Z
        depth = d if front else h
        self.ring(name,-depth/2,depth/2,w/2,c,axis=axis,base=(x,y,z),
                  profile="polygon",polygon=round_rect(w,h if front else d,r),up=X)

    def span(self,name,p,q,w,h,c,up=X):
        self.loft(name,[p,q],w,c,"polygon",polygon=round_rect(w,h,0),up=up)

    def column(self,name,x,y,z,w,d,h,r,c,taper=1):
        self.ring(name,0,h,w/2,c,base=(x,y,z),profile="polygon",
                  polygon=round_rect(w,d,r),up=X,endScale=taper)

    def discs(self,name,p,axis,rows):
        for start,end,rad,c,*bore in rows:
            self.ring(name,start,end,rad,c,bore[0] if bore else 0,axis,p)

    def bolt(self,p,axis=FRONT,r=4):
        self.ring("Fastener",0,r*.43,r,steel,axis=axis,base=p)
        self.ring("Hex socket",r*.43,r*.45,r*.55,black,axis=axis,base=p,
                  profile="polygon",polygon=[(r*.55*cos(a),r*.55*sin(a)) for a in angles(6)])

    def number(self,label,axis,offset,scale,z,c):
        # Individual LEDs let the viewport follow shaft travel without committed edits.
        h,x,y=34,244,-55
        self.block("DRO "+label+" minus",x-13,y,z+h/2,12,1,3,c)
        self.bodies[-1]["visible"]=False
        row=dict(axis=axis,offset=offset,scale=scale,decimals=2,digits=[],minus=self.bodies[-1]["id"])
        self.readout.append(row)
        for i,char in enumerate(f"{offset:7.2f}".replace(".","")):
            if i==4:
                self.ring("Decimal point",0,1,h*.063,c,axis=FRONT,base=(x-h*.04,y,z))
                x+=h*.25
            bits=[]
            for letter,code in strokes.items():
                ends=[(x+int(t[0])*h*.28,y,z+int(t[1])*h*.5) for t in code.split()]
                self.loft(f"DRO {label} {i} {letter}",ends,h*.084,c)
                self.bodies[-1]["visible"]=char!=" " and letter in digits[int(char)]
                bits.append(self.bodies[-1]["id"])
            row["digits"].append(bits)
            x+=h*.85

    def spindle(self):
        self.fixed("Motor",Y,240)
        self.moving("Countershaft","input",LEFT,MOTOR)
        self.discs("Input shaft",MOTOR,X,[(-480,-183,19,steel),(-482,-480,23,chrome),
                                          (-465,-440,35,black,19)])
        for x,t in [(-416,30),(-361,45),(-306,60)]:
            self.gear("Drive pinion",t,8/3,22,38,(x,120,0),steel,(0,pi/2,0))
        self.fixed("Spindle",LEFT,300)
        self.moving("Hollow spindle","spindle")
        self.discs("Hollow spindle",O,X,[(-497,-208,32,steel,26),(-208,-177,37,chrome,26),
                   (-177,-152,47,steel,26),(-152,-149,51,black,26),(-149,-135,57,silver,26),
                   (-135,-126,73,steel,26),(-493,-476,39,BRASS,32)])
        for x,t in [(-416,60),(-361,45),(-306,30)]:
            self.gear("Range wheel",t,8/3,22,65,(x,0,0),BRASS,(0,pi/2,0),pi/t)
            self.loose_gears.append((self.joints[1]["bodies"].pop(),(90-t)/t))
        for x in (-453,-247,-223):
            self.discs("Spindle bearing",(x,0,0),X,[(0,18,39,chrome,32),(0,18,55,steel,49)])
            for a in angles(18):
                self.ring("Bearing roller",0,18,4.9,silver,axis=X,base=(x,44*cos(a),44*sin(a)))
        self.fixed("Work",X,240)
        self.moving("Workpiece","spindle")
        self.ring("Billet",-32,220,20,silver,axis=X)
        self.billet=self.bodies[-1]["id"]

    def workholding(self,name,chuck,n):
        mark=len(self.bodies)
        self.fixed(name,X,130)
        j=self.moving(name,"spindle")
        collet=chuck=="collet"
        if collet:
            self.discs("Collet carrier",O,X,[(-126,-107,73,steel,24),(-107,-75,49,black,24),
                                              (-75,-67,54,chrome,24),(-67,-35,48,TITANIUM,24)])
            for a in angles(24):
                self.ring("Clamp flute",-61,-39,2,black,axis=X,base=(0,47*cos(a),47*sin(a)))
        else:
            self.discs("Chuck body",O,X,[(-126,-116,78,black,26),(-116,-112,87,chrome,26),
                       (-112,-51,89,TITANIUM,26),(-51,-48,89,black,26),
                       (-48,-42,89,silver,26),(-42,-40,87,steel,26)])
            for a in angles(n,pi/2+pi/n):
                radial=vector(a,X)
                self.ring("Key boss",88,90,13,steel,axis=radial,base=(-81,0,0))
                self.ring("Square key",90,90.5,8,black,axis=radial,base=(-81,0,0),
                          profile="polygon",polygon=round_rect(12,12,0),up=X)
                self.bolt(add((-30,0,0),radial,66),X,6)
                for r,inside,c in [(41,26,steel),(42,41,black),(55,42,silver),(56,55,SLATE),
                                   (74,56,steel),(75,74,black),(87,75,silver)]:
                    self.sector("Turned face",-40,-30,r,inside,c,X,
                                arc=(a*180/pi-180/n+24,a*180/pi+180/n-24))
                self.ring("Jaw pin",89,91,7,steel,axis=radial,base=(-60,0,0))
        for i,a in enumerate(angles(n,pi/2)):
            radial=vector(a,X)
            self.moving(name+" "+str(i+1),"jaw1" if collet else "jaw"+str(i+1),radial,parent=j,linear=True)
            if collet:
                self.sector("Collet finger",-35,0,32,20,steel,X,arc=(a*180/pi-43,a*180/pi+43))
                continue
            def rib(title,x,r0,r1,w,h,c):
                self.span(title,add((x,0,0),radial,r0),add((x,0,0),radial,r1),w,h,c)
            rib("Jaw slide",-31,20,84,18,24,black)
            rib("Soft jaw",-11,20,44,22,22,steel)
            rib("Jaw step",-15,44,65,14,22,chrome)
            rib("Jaw heel",-18,65,84,8,22,steel)
            for k,r in enumerate((34,54,74)):
                self.bolt(add(((0,-8,-14)[k],0,0),radial,r),X,4)
        self.chucks.append(dict(chuck=chuck,joints=list(range(j,len(self.joints)))))
        for b in self.bodies[mark:]:
            b["visible"]=chuck=="scroll"
            self.obstacles.append(b["id"])


    def base(self):
        self.fixed("Foundation",(0,0,-1),210)
        for x in (-328,765):
            for y in (-164,173):
                for dx in (-135,135):
                    for z,h,r,c in [(-855,19,45,rubber),(-836,11,39,steel),(-825,19,20,chrome)]:
                        self.ring("Levelling foot",z,z+h,r,c,base=(x+dx,y,0))
            for z,h,w,d,r,mat in [(-806,37,445,445,35,SLATE),(-769,6,425,430,29,ORANGE),
                                  (-763,353,435,435,31,CAST),(-410,31,458,464,35,black)]:
                self.column("Plinth",x,0,z,w,d,h,r,mat)
            self.block("Access seal",x,-218,-588,364,5,309,black,28,True)
            self.block("Service access",x,-222,-588,355,5,300,SLATE,24,True)
            for y in (-112,112):
                self.block("Grip bracket",x+y,-235,-479,29,28,29,steel,6,True)
            self.ring("Service handle",-130,130,8,TITANIUM,axis=X,base=(x,-248,-479))
            for i in range(8):
                self.block("Air inlet",x,-225,-598-i*14,241,4,8,black,3,True)
            for i in range(8):
                self.block("Vent",x+218,0,-598-i*14,6,250,8,black,2)
        self.block("Cabinet bridge",219,10,-550,640,382,330,SLATE,28)
        for z in (-459,-556,-653):
            self.block("Tool drawer",219,-188,z,600,23,91,CAST,8,True)
            self.block("Inset grip",219,-201,z+22,369,5,20,black,5,True)
            self.block("Grip",219,-209,z+28,376,19,8,silver,3)
        for z,h,w,d,r,c in [(-379,36,1430,565,47,SLATE),(-343,9,1452,579,53,ORANGE),
                            (-334,25,1460,593,54,CAST),(-309,8,1420,552,40,TITANIUM),
                            (-301,6,1402,534,38,SLATE)]:
            self.column("Chip tray",216,0,z,w+168,d,h,r,c)
        self.fixed("Ways")
        self.block("Cast bed",234,12,-235,1488,260,120,CAST,15)
        self.block("Front rail",424,-100,-166,1147,55,18,steel)
        self.block("Rear rail",424,101,-166,1147,55,18,steel)
        for y in (-97,104):
            self.block("Ground way",424,y,-153,1147,33,9,chrome)
            self.block("Bed liner",424,y,-180,1148,58,10,black)
            for x in range(-120,987,87):
                self.ring("Recessed screw",-148,-147,5,SLATE,base=(x,y,0))
        self.block("Web",424,0,-173,1147,90,7,SLATE)
        self.block("Gear rack",419,-127,-187,1130,18,20,TITANIUM)
        for i in range(127):
            self.block("Rack tooth",-138+8.8*i,-127,-200,5,18,6,steel)
        self.block("End bracket",961,-138,-233,74,69,121,CAST,14,True)
        for z in (-204,-262):
            self.bolt((961,-172,z),r=7)
        self.fixed("Power shafts")
        self.moving("Lead screw","leadScrew",X,LEAD)
        # A continuous square thread split at full turns within the native coil limit.
        self.ring("Screw root",-161,931,10,steel,axis=X,base=LEAD)
        for k in range(5):
            fid=self.feature("Square thread","helicalCoil",dict(hand="right",phase=0,
                              turns=36,meanDiameter=23,wireDiameter=3,pitch=6,stripThickness=3),chrome)
            self.features[-1]["outputs"][0]["provenanceKey"]="helical-coil/"+fid
            bid=self.bodies[-1]["id"]
            self.feature("Screw station "+str(k+1),"transform",
                         dict(translation=add(LEAD,X,-155+216*k),rotation=(0,pi/2,0)))
            self.features[-1].update(inputs=[dict(bodyId=bid,featureId=fid,kind="body",role="target")],
                                     outputs=[dict(bodyId=bid,disposition="update",provenanceKey="target/"+bid)])
        self.moving("Feed rod","feedRod",X,FEED)
        self.ring("Keyed feed rod",-162,931,9,chrome,axis=X,base=FEED)
        self.block("Long key",385,-160,-285,1086,2,4,black)

    def wheel(self,name,center,axis,r,channel,parent):
        self.moving(name,channel,axis,center,parent)
        self.discs(name,center,axis,[(0,25,.63*r,steel),(25,30,.61*r,black),(30,35,.57*r,ORANGE),
                    (35,38,.59*r,chrome),(38,56,.26*r,TITANIUM),(56,58,.2*r,black),
                    (40,54,r,chrome,.82*r),(43,49,1.02*r,TITANIUM,r)])
        up=Z if axis==FRONT else Y
        for a in angles(3,.22):
            p=(cos(a),0,sin(a)) if axis==FRONT else vector(a,X)
            self.span("Wheel spoke",add(center,axis,47),add(add(center,axis,47),p,r*.85),
                      9,12,steel,axis)
        divisions={"carriageWheel":100,"crossWheel":100,"compoundWheel":50,"quillWheel":60}[channel]
        for i,a in enumerate(angles(divisions)):
            radial=(cos(a),0,sin(a)) if axis==FRONT else vector(a,X)
            p=add(center,radial,r*.63)
            self.ring("Graduation",4 if i%10==0 else (9 if i%5==0 else 15),23,.38,black,axis=axis,base=p)
        hub=add(add(center,axis,54),up,.91*r)
        self.discs("Handle",hub,axis,[(0,10,6,silver),(10,49,10,black),(49,52,9,chrome)])
        self.bolt(add(center,axis,58),axis,r*.11)

    def lever(self,name,p,channel,parent=None,gain=.12,r=23):
        self.moving(name,channel,FRONT,p,parent,gain=gain)
        self.discs(name,p,FRONT,[(0,8,r,black),(8,14,r*.97,chrome),
                  (14,23,r*.84,TITANIUM),(23,25,r*.77,black),(25,26,r*.48,ORANGE)])
        v=(.55,0,.8351646544)
        q=add(p,FRONT,18)
        self.discs(name,q,v,[(r*.8,2.1*r,4,steel),(2.1*r,2.3*r,6,ORANGE),(2.3*r,3.3*r,8,black)])

    def selector(self,name,x,z,channel,n):
        p=(x,-217,z)
        self.discs("Escutcheon",p,FRONT,[(0,3,44,black),(3,5,42,TITANIUM),(5,6,37,SLATE)])
        for i in range(12):
            a=pi/2+i*pi/6
            q=add(p,(cos(a),0,sin(a)),34)
            self.ring("Detent",6,7,2.4 if i<n else 1,ORANGE if i<n else ICE,axis=FRONT,base=q)
        self.moving(name,channel,FRONT,p,gain=1/12)
        self.discs("Selector",p,FRONT,[(6,18,27,steel),(18,33,25,black),(33,36,24,chrome),(36,38,20,SLATE)])
        self.block("Indicator",x,-256,z+13,4,2,21,ORANGE,1,True)
        self.block("Switch bar",x,-262,z,11,13,30,TITANIUM,4,True)
        self.joint=None

    def housing(self):
        self.fixed("Headstock shell",Y,265)
        mark=len(self.bodies)
        self.column("Headstock foot",-335,5,-175,350,416,57,24,CAST)
        self.block("Headstock back",-335,211,0,348,24,259,CAST,10)
        self.block("Headstock end",-514,8,0,22,421,266,SLATE,9)
        self.column("Top seam",-335,8,126,362,428,6,40,ORANGE)
        self.column("Upper casting",-335,8,132,370,436,37,41,CAST,.97)
        self.column("Top inlay",-335,8,169,280,343,4,30,SLATE)
        for i in range(10):
            self.block("Top vent",-340,-84+i*18,172,209,10,4,black,4)
        self.fixed("Gearbox door",FRONT,239)
        self.block("Door",-335,-198,3,353,30,244,CAST,20,True)
        self.block("Selector seal",-335,-213,-27,324,5,146,black,14,True)
        self.block("Quick change plate",-335,-216,-27,319,2,141,SLATE,12,True)
        for x in (-486,-184):
            for z in (-89,36):
                self.bolt((x,-217,z))
        self.selector("Spindle range",-437,-30,"gear",3)
        self.selector("Feed selector",-335,-30,"feed",3)
        self.selector("Thread selector",-233,-30,"thread",4)
        self.block("Inlaid plate",-334,-215,84,315,7,56,SLATE,8,True)
        self.block("Badge",-467,-220,84,40,4,42,ORANGE,6,True)
        self.block("Monogram",-467,-223,82,7,3,24,black)
        self.block("Monogram",-467,-223,96,28,3,6,black)
        self.wordmark(-434,-220,69,28)
        self.fixed("Apron gearbox",FRONT,215)
        self.block("Feed box",-334,-163,-209,353,97,156,SLATE,16,True)
        self.block("Lower fascia",-334,-217,-211,345,13,138,CAST,19,True)
        self.block("Lower inlay",-334,-225,-211,333,6,125,black,14,True)
        self.lever("Spindle clutch",(-435,-228,-217),"clutch")
        self.lever("Reverse",(-337,-228,-217),"lever",gain=.1)
        self.joint=None
        for x,z,r,c in [(-231,-185,19,LIME),(-271,-185,15,RED),(-245,-237,27,RED)]:
            self.discs("Power",(x,-228,z),FRONT,[(0,7,r,steel),(7,12,r*.92,black),(12,23,r*.78,c)])
        self.covers.extend(b["id"] for b in self.bodies[mark:])
        self.fixed("Headstock face",X,50)
        for z in (88,-88):
            self.block("End flange",-168,2,z,29,362,66,CAST,9)
        for y in (118,-118):
            self.block("End web",-168,y,0,29,126,119,CAST,8)
        self.discs("Spindle nose",O,X,[(-177,-155,82,SLATE,48),(-155,-151,77,steel,53)])
        self.bolts("Retainer",-151,67,8,4,X,washers=False)


    def wordmark(self,x,y,z,h):
        glyphs={
            "T":"04 34 / 1.54 1.50", "O":"10 20 31 33 24 14 03 01 10",
            "R":"00 04 24 33 22 02 / 12 30", "I":"14 10",
            "C":"33 24 14 03 01 10 20 31","E":"34 04 00 30 / 02 22", "L":"04 00 30"
        }
        for char in "TORRICELLI":
            path=glyphs[char].split(" / ")
            for part in path:
                pts=[(x+float(t[:-1])*h*.22,y,z+float(t[-1])*h*.25) for t in part.split()]
                for m,n in zip(pts,pts[1:]):
                    self.loft("Torricelli", [m,n],h*.1,ICE)
            x+=h*(.46 if char=="I" else .97)

    def slide(self):
        self.fixed("Saddle",Z,131)
        self.saddle=saddle=self.moving("Carriage","carriage",LEFT,linear=True)
        self.block("Saddle",222,-6,-135,190,309,27,CAST,11)
        self.block("Saddle slide",224,-11,-116,143,280,11,steel)
        self.fixed("Carriage apron",FRONT,185)
        self.joint=saddle
        self.block("Apron casting",221,-201,-215,247,55,153,SLATE,16,True)
        self.block("Control fascia",221,-232,-215,240,10,146,CAST,12,True)
        self.block("Stripe",221,-238,-154,210,4,5,ORANGE)
        self.wheel("Carriage wheel",(158,-238,-226),FRONT,59,"carriageWheel",saddle)
        self.lever("Power feed",(265,-238,-212),"engagement",saddle,gain=.1,r=20)
        self.lever("Half nut",(318,-238,-235),"halfNut",saddle,gain=.13,r=16)
        self.fixed("Cross slide",Z,170)
        cross=self.moving("Cross slide","cross",Y,parent=saddle,linear=True)
        self.block("Lower dovetail",227,-43,-102,125,335,17,SLATE,4)
        self.block("Cross slide",227,-43,-87,150,335,17,TITANIUM,5)
        self.block("Scale band",227,-210,-94,141,7,25,CAST,3,True)
        self.wheel("Cross wheel",(227,-215,-94),FRONT,40,"crossWheel",cross)
        self.fixed("Compound rest",Z,215)
        self.joint=cross
        self.discs("Swivel ring",(230,-88,0),Z,[(-78,-67,64,black),(-67,-61,61,silver)])
        rest=self.moving("Compound","compound",LEFT,parent=cross,linear=True)
        self.block("Compound slide",242,-88,-49,150,102,23,CAST,9)
        self.block("Gib",242,-141,-49,144,6,10,TITANIUM)
        self.block("Compound slide",242,-88,-32,164,93,11,steel,7)
        self.wheel("Compound wheel",(323,-88,-44),X,30,"compoundWheel",rest)
        self.fixed("Quick change",Z,278)
        self.joint=rest
        self.block("Quick change post",237,-96,4,75,72,61,black,6)
        self.tools.append(self.bodies[-1]["id"])
        self.block("Clamp plate",237,-96,38,77,74,7,TITANIUM,5)
        self.discs("Cam lock",(237,-96,0),Z,[(41,51,19,black),(51,55,18,chrome),(55,68,12,steel)])
        self.loft("Lock spindle",[(237,-96,60),(255,-159,78)],9,chrome)
        self.loft("Lock grip",[(255,-159,78),(271,-215,95)],21,ORANGE)
        self.block("Cartridge",186,-96,8,27,83,20,SLATE,2)
        self.tools.append(self.bodies[-1]["id"])
        self.block("Holder gib",186,-96,-21,27,83,10,SLATE,2)
        self.tools.append(self.bodies[-1]["id"])
        self.block("Side cheek",175,-96,-9,5,83,14,black,1)
        self.tools.append(self.bodies[-1]["id"])
        self.block("Mount",197,-96,-9,5,83,14,black,1)
        for y in (-123,-98,-73):
            self.ring("Clamp stud",18,25,6,steel,base=(186,y,0))
            self.bolt((186,y,25),Z,4)
        self.block("Tool holder",186,-78,-11,17,105,10,steel,1)
        self.tools.append(self.bodies[-1]["id"])
        self.ring("Carbide insert",-6,0,8,BRASS,base=TIP,
                  profile="polygon",polygon=[(0,0),(-7,-13),(0,-21),(7,-13)],up=X)
        self.tools.append(self.bodies[-1]["id"])
        self.bolt((185,-35,0),Z,3)
        self.joint=cross
        for i in range(32):
            a=i*pi/16
            self.ring("Swivel scale",-66,-62,.74,black,base=(230+61*cos(a),-88+61*sin(a),0))
        for x in (174,279):
            for y in (-178,92):
                self.bolt((x,y,-78),Z,4)
        self.joint=saddle
        for x in (111,328):
            for z in (-270,-158):
                self.bolt((x,-238,z),r=5)
        self.block("Oil lens",214,-238,-180,36,7,16,black,5,True)
        self.block("Oil sight",214,-242,-180,22,3,9,AMBER,4,True)

    def tail(self):
        self.fixed("Tailstock",X,166)
        self.block("Foot",564,0,-132,214,249,31,SLATE,14)
        self.block("Sole",564,0,-109,204,242,15,TITANIUM,8)
        self.column("Tail casting",564,0,-102,193,201,127,21,CAST,.78)
        self.block("Tail cap",564,0,27,171,148,52,CAST,21)
        self.block("Casting inlay",564,-92,-49,134,10,55,SLATE,10,True)
        self.block("Tail emblem",564,-98,-49,95,3,5,ORANGE)
        self.discs("Guide",O,X,[(444,471,56,SLATE,33),(440,444,52,ORANGE,33),(438,440,52,chrome,33),
                              (640,662,51,SLATE,33),(662,667,47,chrome,33)])
        for x in (516,615):
            self.bolt((x,-97,-49))
        self.discs("Lock",(570,0,53),Z,[(0,4,24,black),(4,10,21,steel),(10,27,13,black)])
        self.loft("Binder",[(570,0,72),(608,-70,89)],12,chrome)
        self.loft("Lock sleeve",[(608,-70,89),(631,-112,100)],23,black)
        self.loft("Latch",[(631,-112,100),(635,-119,102)],21,ORANGE)
        for x in (487,643):
            for y in (-100,100):
                self.bolt((x,y,-101),Z,7)
        self.wheel("Quill wheel",(667,0,0),X,53,"quillWheel",None)
        self.fixed("Quill",X,93)
        self.moving("Quill","quill",X,linear=True)
        start=len(self.bodies)
        self.discs("Quill",O,X,[(288,562,32,chrome),(284,288,33,black),
                         (262,284,28,TITANIUM),(260,262,27,ORANGE),(256,260,25,steel)])
        self.ring("Live center",220,256,1.2,steel,axis=X,endScale=17.3)
        self.obstacles.extend(b["id"] for b in self.bodies[start:])
        for i in range(32):
            self.ring("Quill line",1,17 if i%5==0 else 10,.55,black,axis=Z,
                      base=(302+i*4,-30.5,0))
        self.moving("Live center bearing","spindle",parent=self.joint)
        self.discs("Live center ring",O,X,[(258,260,25.6,black,21),(262,265,28.7,steel,28)])

    def display(self):
        self.fixed("DRO",Z,225)
        self.discs("Readout mount",(837,99,0),Z,[(-153,-93,44,black),(-93,270,16,steel),
                                      (267,320,32,SLATE),(320,324,27,ORANGE)])
        self.ring("Display arm",326,837,16,SLATE,axis=X,base=(0,99,295))
        self.ring("Readout swivel",36,99,23,steel,axis=Y,base=(362,0,295))
        self.discs("Display elbow",(362,99,0),Z,[(265,323,31,SLATE),(323,328,28,ORANGE)])
        self.block("DRO shell",365,-3,282,350,75,166,CAST,22,True)
        self.block("DRO panel",365,-44,282,340,11,156,black,18,True)
        self.block("Screen",319,-51,282,230,4,133,GLASS,10,True)
        self.block("Screen band",319,-54,282,208,2,2,SLATE)
        self.number("X","cross",44,-2,298,TEAL)
        self.number("Z","carriage",185,-1,227,AMBER)
        for i in range(3):
            for j in range(4):
                self.block("DRO key",457+26*i,-54,325-j*29,20,10,18,
                           ORANGE if i==2 and j==3 else SLATE,3,True)
                self.block("Key legend",457+26*i,-60,325-j*29,8,2,2,ICE)
        self.block("DRO trim",489,-50,346,65,3,3,ORANGE)
        for glyph,z,c in [("X",317,TEAL),("Z",246,AMBER)]:
            for i in (-1,1):
                if glyph=="X":
                    self.loft("X legend",[(216,-55,z+8*i),(226,-55,z-8*i)],2.1,c)
                else:
                    self.loft("Z legend",[(216,-55,z+8*i),(226,-55,z+8*i)],2.1,c)
            if glyph=="Z":
                self.loft("Z legend",[(216,-55,z-8),(226,-55,z+8)],2.1,c)
        for y in (-1,1):
            for x in (-1,1):
                self.bolt((365+160*x,-50,282+68*y),r=3)
        for z in (-56,245):
            self.ring("Column clamp",z,z+14,20,SLATE,16,base=(837,99,0))

    def attachments(self):
        self.fixed("Steady rest",X,110)
        self.block("Rest base",921,0,-130,75,246,37,SLATE,9)
        self.column("Foot",921,0,-112,61,175,54,9,CAST,.86)
        self.ring("Steady rest",898,944,94,CAST,67,X)
        self.ring("Steady trim",944,949,86,TITANIUM,70,X)
        for a in angles(3,pi/2):
            v=vector(a,X)
            self.discs("Rest finger",(921,0,0),v,[(34,39,11,BRASS),(39,72,9,chrome),
                       (83,108,18,SLATE),(108,116,16,steel),(116,122,14,ORANGE),
                       (122,128,17,black)])
            p=add((921,0,0),v,34)
            self.ring("Pad",-11,11,11,BRASS,axis=X,base=p)
            self.bolt(add(p,X,11),X,5)
        for i in range(10):
            self.bolt((949,78*cos(i*pi/5),78*sin(i*pi/5)),X,4)
        self.fixed("Follower rest",Y,144)
        self.joint=self.saddle
        self.block("Follower foot",161,95,-109,51,77,24,SLATE,3)
        self.block("Follower yoke",161,92,-32,42,39,133,CAST,4)
        self.block("Follower crown",161,52,54,42,119,40,CAST,6)
        for radial in [Y,Z]:
            self.discs("Support adjuster",(161,0,0),radial,[
                (29,36,10,BRASS),(36,79,9,steel),(79,98,12,black),
                (98,114,9,silver),(114,123,11,ORANGE),(123,132,12,black)])
        self.fixed("Coolant",Y,102)
        self.block("Pump base",13,135,-208,72,50,91,CAST,7)
        self.discs("Coolant mast",(13,145,0),Z,[(-166,-151,23,steel),(-151,-131,17,black),
                    (-131,114,12,TITANIUM),(114,148,16,black)])
        points=[(13,145,146),(18,145,171),(46,139,188),(88,123,181),
                (121,98,153),(130,66,125),(131,30,91)]
        self.loft("Flex hose",points,22,SLATE)
        for a,b in zip(points,points[1:]):
            delta=[y-x for x,y in zip(a,b)]
            for t in (.15,.62):
                self.loft("Hose joint",[add(a,delta,t),add(a,delta,t+.29)],26,black,endScale=.92)
        self.loft("Coolant tip",[(131,30,91),(131,10,63)],26,ORANGE,endScale=.5)
        self.loft("Nozzle",[(131,10,63),(131,4,55)],13,steel,wall=2)
        self.fixed("Tool rack",Y,118)
        self.block("Tool carrier",680,169,-86,234,96,48,SLATE,5)
        self.block("Bracket",680,135,-141,171,22,62,steel,3)
        for i in range(3):
            x=600+80*i
            self.block("Spare block",x,180,-36,62,64,58,black,3)
            self.block("Cartridge rail",x,145,-36,55,13,43,steel,1)
            self.ring("Height adjuster",-7,19,12,chrome,base=(x,169,0))
            self.ring("Adjustment ring",6,14,18,ORANGE,12,base=(x,169,0))
            self.bolt((x,169,19),Z,6)

    def views(self):
        studio=super().views()[0]["pose"]["studio"]
        studio.update(gradientStart="#040913",gradientEnd="#425968",gradientAngle=38,lightRotation=-26,
                      keyIntensity=153,fillIntensity=88,rimIntensity=158,softboxSize=142,
                      exposure=.83,occlusionRadiusMM=14,rayTracing=True,softboxShape="tall",softboxLift=12)
        def shot(name,center,h,yaw,pitch,**kw):
            return dict(name=name,id=uid("view "+name),pose=dict(center=center,radius=780,scale=h/(780*1.14),
                        yaw=radians(yaw),pitch=radians(pitch),projection="perspective",studio={**studio,**kw}))
        return [shot("Torricelli",[205,0,-279],810,-65,19),
                shot("Operator",[204,-15,-43],549,-83,13),
                shot("Toolroom",[70,-7,-68],473,-48,20),
                shot("Turning",[89,-26,-9],151,-87,38),
                shot("Insert",[185,-24,0],75,-64,57),
                shot("Chuck",[-39,0,0],126,24,27),
                shot("Gearbox",[-319,-122,-45],270,-52,15),
                shot("Transmission",[-363,65,0],171,-56,59),
                shot("Readout",[370,-43,282],124,-75,5),
                shot("Apron",[213,-149,-145],197,-58,21),
                shot("Tailstock",[679,8,-73],249,-41,19),
                shot("Service",[214,0,-203],990,-53,20,explodedPercent=100)]

    def construct(self):
        self.spindle()
        self.workholding("Scroll chuck","scroll",3)
        self.workholding("Independent chuck","independent",4)
        self.workholding("Collet","collet",4)
        self.base()
        self.housing()
        self.slide()
        self.tail()
        self.display()
        self.attachments()
        for k,(bid,ratio) in enumerate(self.loose_gears):
            self.moving("Freewheel "+str(k+1),"input",gain=ratio)
            self.joints[-1]["bodies"].append(bid)
        model=self.package()
        model["compoundMotion"]["readout"]=self.readout
        slides=[("carriage",4,-50,160,.10,100),("cross",2,-30,22,.04,100),
                ("compound",1,-22,25,.025,50),("quill",3,0,66,.06,60)]
        model["compoundMotion"]["toolroom"]=dict(
            bindings=self.bindings, covers=self.covers, chuckSets=self.chucks, chuck="scroll",
            jawMinimum=0,jawMaximum=9,screwPitch=6,feedPitch=2,
            axes=[dict(axis=a,pitch=p,minimum=lo,maximum=hi,backlash=b,divisions=n)
                  for a,p,lo,hi,b,n in slides],
            gears=[dict(name=n,ratio=v) for n,v in [("Low",.5),("Direct",1),("High",2)]],
            feeds=[dict(name=n,mmPerTurn=v) for n,v in [("Fine",.1),("General",.25),("Rough",.5)]],
            threads=[dict(name="Metric 1.5",mmPerTurn=1.5),dict(name="Metric 2",mmPerTurn=2),
                     dict(name="20 TPI",tpi=20),dict(name="16 TPI",tpi=16)])
        model["compoundMotion"]["turning"]=dict(
            stock=self.billet,tools=self.tools,obstacles=self.obstacles,origin=[-32,0,0],radius=20,length=252,
            tip=TIP,feed=.25,steps=[dict(end=115,radius=17),dict(end=65,radius=14)],pitch=1.5,threadLength=45)
        model["documentId"]=str(NS)
        def cid(name):return uid("component "+name)
        model["components"]=[dict(id=cid(k),name=k) for k in ["Root",*self.groups]]
        owners={bid:cid(name) for name,ids in self.groups.items() for bid in ids}
        counts={}
        bodies={b["id"]:b for b in self.bodies}
        for i,f in enumerate(self.features):
            if not f["outputs"]:continue
            output=f["outputs"][0]
            bid=output["bodyId"]
            f["componentId"]=owners[bid]
            if f["type"]=="transform":continue
            name=bodies[bid]["name"]
            counts[name]=counts.get(name,0)+1
            label=name+(" · "+str(counts[name]) if counts[name]>1 else "")
            bodies[bid]["name"]=f["name"]=label
            if f["type"]=="spatial":
                self.features[i-1].update(name=label+" axis",componentId=owners[bid])
        return model


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output",type=Path)
    output=parser.parse_args().output
    nautilus.NAMESPACE=NS
    model=Torricelli().construct()
    output.mkdir()
    (output/"manifest.json").write_text(json.dumps(model,ensure_ascii=False,separators=(",",":"),sort_keys=True)+"\n")
    print(len(model["bodies"]),"bodies",len(model["features"]),"features")
