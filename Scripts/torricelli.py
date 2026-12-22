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
CAST = dict(hex="#BCD0CD", metallic=.13, roughness=.36)
PANEL = dict(hex="#E2E7E3", metallic=.13, roughness=.34)
BASE = dict(hex="#244055", metallic=.31, roughness=.39)
BLUE = dict(hex="#125D70", metallic=.31, roughness=.32)
SAFETY = dict(hex="#FFC20E", metallic=.12, roughness=.31)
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
        h,x,y=25,448,-55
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
        # Two pedestal castings, clear knee space, recessed pan and treadle.
        for x,w in [(-336,462),(849,331)]:
            for dx in (-w/2+60,w/2-60):
                for y in (-194,194):
                    self.discs("Levelling foot",(x+dx,y,0),Z,[
                        (-922,-905,42,rubber),(-905,-896,37,steel),(-896,-862,16,chrome)])
            self.column("Plinth",x,0,-874,w+10,505,35,15,SLATE)
            self.column("Pedestal",x,0,-839,w,498,404,14,BASE)
            self.column("Drip moulding",x,0,-435,w+14,513,26,12,SLATE)
            self.block("Access seal",x,-249,-635,w-74,5,329,black,9,True)
            self.block("Service access",x,-253,-635,w-81,6,322,BASE,7,True)
            self.block("Recessed grip",x,-257,-519,142,5,38,black,6,True)
            self.block("Handle return",x,-264,-508,130,17,9,TITANIUM,2)
            for z in (-559,-748):
                self.ring("Hinge",z-24,z+24,6,steel,base=(x-w/2+39,-257,0))
            self.discs("Latch",(x+w/2-64,-256,-614),FRONT,[(0,4,11,black),(4,9,9,chrome)])
            self.block("Latch slot",x+w/2-64,-266,-614,3,2,11,black)
            for i in range(6):
                self.block("Louvre",x,-257,-664-i*16,w-142,4,9,SLATE,3,True)
                self.block("Vent lip",x,-261,-659-i*16,w-142,8,5,BASE,2)
                self.block("Motor vent",x+w/2,0,-650-i*16,5,262,9,black)
        self.block("Rear stretcher",289,90,-593,790,170,368,BASE,5)
        self.block("Isolator plate",-384,-261,-597,56,14,69,SAFETY,5,True)
        self.discs("Main isolator",(-384,-268,-597),FRONT,[(0,8,23,black),(8,18,19,RED)])
        self.block("Isolator handle",-384,-292,-597,11,16,44,RED,3,True)
        self.block("Swarf drawer",289,-101,-448,775,416,74,BASE,6)
        self.block("Drawer lip",289,-315,-446,782,19,47,SLATE,4,True)
        self.block("Drawer pull",289,-331,-426,780,30,9,TITANIUM,2)
        self.ring("Brake shaft",-107,685,13,steel,axis=X,base=(0,-169,-743))
        for x in (-82,659):
            self.ring("Brake pivot",-25,25,31,SLATE,axis=X,base=(x,-169,-743))
            self.span("Pedal link",(x,-169,-743),(x,-282,-808),18,29,BASE)
        self.block("Foot brake",289,-282,-806,774,74,22,SLATE,6)
        for y in range(-310,-250,12):
            self.block("Anti-slip rib",289,y,-793,760,5,4,rubber)
        self.block("Treadle edge",289,-320,-804,740,3,9,ORANGE)
        self.fixed("Coolant pan", (0,0,-1),120)
        self.column("Coolant sump",215,0,-409,1620,626,24,21,BASE)
        self.column("Drain pan",215,0,-385,1617,623,8,18,TITANIUM)
        for side in (-1,1):
            self.block("Tray end",215+side*804,0,-353,12,617,66,CAST,5)
            self.block("Folded rim",215+side*804,0,-319,26,630,8,CAST,3)
            self.block("Tray side",215,side*305,-353,1596,12,66,CAST,4)
            self.block("Folded rim",215,side*305,-319,1596,26,8,CAST,3)
        for x,w in [(-336,380),(896,165)]:
            self.column("Bed riser",x,0,-377,w,350,82,8,CAST,.96)
        for i in range(18):
            self.block("Strainer slot",29+i*32,-192,-376,9,110,3,black,4)
        self.fixed("Splashback",Y,245)
        self.block("Splash shield",430,263,-88,1160,12,466,CAST,16,True)
        self.block("Rolled upper lip",430,248,145,1165,42,12,PANEL,5)
        self.block("Lower return",430,235,-305,1164,51,28,BASE,5)
        for x in (-132,988):
            self.block("Guard seam",x,251,-77,17,12,429,PANEL,4)
            for z in (-236,106):
                self.bolt((x,246,z),r=6)
        self.block("End splash wing",1004,171,-83,12,169,448,CAST,4)
        self.block("Return lip",1004,171,144,21,174,13,PANEL,5)
        self.fixed("Ways")
        self.block("Bed casting",-330,12,-235,360,260,120,CAST,12)
        for y in (-86,101):
            self.block("Cast bed rail",424,y,-235,1148,74,120,CAST,8)
        self.block("Bed skirt",415,-125,-254,1150,8,81,BASE,4,True)
        self.block("Lower bed rib",415,-118,-296,1150,43,16,CAST,4)
        self.block("Front rail",424,-100,-166,1147,55,18,steel)
        self.block("Rear rail",424,101,-166,1147,55,18,steel)
        for y in (-97,104):
            self.block("Ground way",424,y,-153,1147,33,9,chrome)
            self.block("Bed liner",424,y,-180,1148,58,10,black)
            for x in range(-120,987,87):
                self.ring("Recessed screw",-148,-147,5,SLATE,base=(x,y,0))
        # Gaps between the ties allow chips to fall into the pan.
        for i in range(11):
            self.block("Bridge rib",-90+i*103,5,-231,32,136,110,CAST,4)
            self.block("Bed cross tie",-90+i*103,0,-169,32,148,12,CAST,3)
        self.block("Gear rack",419,-127,-187,1130,18,20,TITANIUM)
        for i in range(127):
            self.block("Rack tooth",-138+8.8*i,-127,-200,5,18,6,steel)
        self.block("End bracket",961,-153,-237,74,95,129,CAST,10,True)
        for z in (-204,-262):
            self.bolt((961,-201,z),r=7)
        self.ring("Spindle control rod",-161,931,8,steel,axis=X,base=(0,-188,-277))
        for x in (-157,920):
            for y,z,r in ((-151,-243,19),(-151,-285,14),(-188,-277,12)):
                self.ring("Shaft journal",x-11,x+11,r,TITANIUM,axis=X,base=(0,y,z))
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
        self.discs("Selector",p,FRONT,[(6,13,28,steel),(13,23,25,black),(23,29,24,chrome),(29,31,18,SLATE)])
        self.block("Indicator",x,-249,z+16,4,3,18,ORANGE,1,True)
        self.discs("Shift lever",(x,-242,z),(0,-.6,-.8),[
            (18,42,5,chrome),(42,46,8,TITANIUM),(46,68,9,black),(68,70,8,ORANGE)])
        self.joint=None

    def housing(self):
        self.fixed("Headstock shell",Y,265)
        mark=len(self.bodies)
        self.block("Headstock skirt",-335,-184,-296,350,95,27,CAST,5)
        self.column("Headstock foot",-335,5,-175,350,416,57,24,CAST)
        self.block("Headstock back",-335,211,0,348,24,259,CAST,10)
        self.block("Headstock end",-514,8,0,22,421,266,BLUE,9)
        self.column("Top seam",-335,8,126,362,428,6,23,SLATE)
        self.column("Upper casting",-335,8,132,370,436,37,24,CAST,.97)
        self.column("Top inlay",-335,8,169,280,343,4,30,SLATE)
        for i in range(10):
            self.block("Top vent",-340,-84+i*18,172,209,10,4,black,4)
        self.fixed("Gearbox door",FRONT,239)
        self.block("Door",-335,-198,3,353,30,244,PANEL,10,True)
        self.block("Gear legend surround",-335,-214,-18,327,4,189,BLUE,5,True)
        self.block("Etched alloy plate",-335,-216,-18,320,2,182,silver,3,True)
        for x in (-489,-181):
            for z in (-103,66):
                self.bolt((x,-217,z),r=3)
        self.selector("Spindle range",-447,22,"gear",3)
        self.selector("Feed selector",-355,22,"feed",3)
        self.selector("Thread selector",-401,-66,"thread",4)
        self.discs("Oil window",(-470,-217,-79),FRONT,[
            (0,4,17,black),(4,7,15,chrome),(7,8,12,GLASS),(8,9,9,AMBER)])
        self.block("Oil level",-470,-227,-79,21,1,2,SLATE)
        self.chart()
        self.block("Inlaid plate",-334,-215,97,312,6,36,BASE,4,True)
        self.block("Badge",-469,-219,97,26,3,27,ORANGE,2,True)
        self.block("Monogram",-469,-221,97,5,2,18,black)
        self.block("Monogram",-469,-221,105,18,2,4,black)
        self.wordmark(-443,-219,87,20)
        self.block("Accent",-223,-219,97,70,2,4,ORANGE)
        self.fixed("Apron gearbox",FRONT,215)
        self.block("Feed box",-334,-166,-209,353,98,156,CAST,9,True)
        self.block("Lower fascia",-334,-217,-211,345,13,138,PANEL,10,True)
        self.block("Lower inlay",-334,-225,-211,330,6,123,BASE,7,True)
        self.lever("Spindle clutch",(-435,-228,-217),"clutch")
        self.lever("Reverse",(-337,-228,-217),"lever",gain=.1)
        self.joint=None
        for x,z,r,c in [(-231,-185,19,LIME),(-271,-185,15,RED),(-245,-237,27,RED)]:
            self.discs("Power",(x,-228,z),FRONT,[(0,7,r,steel),(7,12,r*.92,black),(12,23,r*.78,c)])
        self.discs("Emergency stop",(-245,-228,-237),FRONT,[(0,5,32,SAFETY),(22,33,29,RED)])
        for x,label in [(-436,"I"),(-335,"R")]:
            self.block("Switch label",x,-229,-164,47,3,15,SLATE,3,True)
            self.wordmark(x-4,-231,-169,10,label)
            for i in (-1,0,1):
                self.block("Switch graduation",x+27*i,-230,-250,7,2,2,ICE)
        for x in (-489,-180):
            for z in (-159,-264):
                self.bolt((x,-228,z),r=4)
        self.covers.extend(b["id"] for b in self.bodies[mark:])
        self.fixed("Headstock face",X,50)
        for z in (88,-88):
            self.block("End flange",-168,2,z,29,362,66,CAST,9)
        for y in (118,-118):
            self.block("End web",-168,y,0,29,126,119,CAST,8)
        self.discs("Spindle nose",O,X,[(-177,-155,82,SLATE,48),(-155,-151,77,steel,53)])
        self.bolts("Retainer",-151,67,8,4,X,washers=False)


    def chart(self):
        # Match the detents, left to right: input ratio, mm/rev, metric and TPI.
        self.block("Thread chart",-244,-218,-17,126,2,155,PANEL,3,True)
        self.block("Table header",-244,-220,44,126,2,29,BLUE)
        for x in (-307,-275,-243,-211,-181):
            self.block("Column rule",x,-220,-30,1,1,126,BASE)
        for z in (-94,-63,-32,-1,30):
            self.block("Row rule",-244,-220,z,125,1,1,BASE)
        for i,(title,values) in enumerate([("R",[".5","1","2"]),("F",[".1",".25",".5"]),
                                           ("M",["1.5","2"]),("TPI",["20","16"])]):
            x=-291+i*32
            self.wordmark(x-4*len(title),-222,39,10,title)
            for row,value in enumerate(values):
                self.legend(value,x,-221,14-row*31,12,black)
        # Diagrams under the two pitch columns indicate right-hand threads.
        for x in (-227,-195):
            for i in range(4):
                self.loft("Thread symbol",[(x-11+i*5,-221,-83),(x-6+i*5,-221,-72)],1.4,BASE)
        for x in (-291,-259):
            self.block("Row dash",x,-221,-79,12,1,1,BASE)

    def legend(self,value,x,y,z,h,color):
        x-=sum(.39 if c=="." else .75 for c in value)*h/2
        for c in value:
            if c==".":
                self.ring("Decimal",0,1,h*.08,color,axis=FRONT,base=(x+h*.11,y,z-h*.48))
                x+=.39*h
                continue
            for key in digits[int(c)]:
                pts=[(x+int(t[0])*h*.255,y,z+(int(t[1])-1)*h*.5) for t in strokes[key].split()]
                self.loft("Engraving",pts,h*.115,color)
            x+=.75*h

    def wordmark(self,x,y,z,h,text="TORRICELLI"):
        glyphs={
            "T":"04 34 / 1.54 1.50", "O":"10 20 31 33 24 14 03 01 10",
            "R":"00 04 24 33 22 02 / 12 30", "I":"14 10",
            "C":"33 24 14 03 01 10 20 31","E":"34 04 00 30 / 02 22", "L":"04 00 30"
        }
        glyphs.update(F="00 04 34 / 02 22", M="00 04 1.52 34 30", P="00 04 24 33 22 02")
        for char in text:
            path=glyphs[char].split(" / ")
            for part in path:
                pts=[(x+float(t[:-1])*h*.22,y,z+float(t[-1])*h*.25) for t in part.split()]
                for m,n in zip(pts,pts[1:]):
                    self.loft(text, [m,n],h*.1,ICE)
            x+=h*(.46 if char=="I" else .97)

    def slide(self):
        self.fixed("Saddle",Z,131)
        self.saddle=saddle=self.moving("Carriage","carriage",LEFT,linear=True)
        self.block("Saddle",222,-6,-135,190,309,27,CAST,11)
        self.block("Saddle slide",224,-11,-116,143,280,11,steel)
        self.fixed("Carriage apron",FRONT,185)
        self.joint=saddle
        self.block("Apron casting",221,-201,-215,247,55,153,CAST,12,True)
        self.block("Control fascia",221,-232,-215,240,10,146,CAST,12,True)
        self.block("Stripe",221,-238,-154,202,4,4,BLUE)
        self.discs("Traverse boss",(158,-238,-226),FRONT,[(0,6,47,BLUE),(6,10,42,steel)])
        self.discs("Clutch bearing",(353,-188,-277),X,[(0,28,19,CAST),(28,35,15,TITANIUM)])
        self.ring("Start lever",0,91,5,chrome,axis=FRONT,base=(367,-188,-277))
        self.discs("Lever grip",(367,-279,-277),FRONT,[(0,12,10,black),(12,44,13,RED)])
        self.block("Lever bracket",349,-194,-262,14,28,58,CAST,5)
        for x in (265,318):
            self.block("Feed label",x,-239,-174,38,4,20,silver,3,True)
            self.block("Feed symbol",x,-242,-174,24,2,2,black)
        for side in (-1,1):
            self.block("Axis marker",318+side*10,-242,-174,3,2,10,black)
            for z in (-5,5):
                self.loft("Feed arrow",[(265+side*12,-242,-174),(265+side*6,-242,-174+z)],2,black)
        self.wheel("Carriage wheel",(158,-238,-226),FRONT,59,"carriageWheel",saddle)
        self.lever("Power feed",(265,-238,-212),"engagement",saddle,gain=.1,r=20)
        self.lever("Half nut",(318,-238,-235),"halfNut",saddle,gain=.13,r=16)
        self.fixed("Cross slide",Z,170)
        cross=self.moving("Cross slide","cross",Y,parent=saddle,linear=True)
        self.block("Lower dovetail",227,-43,-102,125,335,17,SLATE,4)
        self.block("Cross slide",227,-43,-87,150,335,17,TITANIUM,5)
        self.block("Scale band",227,-210,-94,141,7,25,CAST,3,True)
        for x in (167,287):
            self.bolt((x,-214,-94),r=5)
        for x in (166,289):
            for y in (-90,-24,42):
                self.discs("Slide oiler",(x,y,-78),Z,[(0,1,4,BRASS),(1,2,2,steel)])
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
        self.loft("Lock grip",[(255,-159,78),(271,-215,95)],24,black,endScale=1.23)
        self.loft("Lever cap",[(271,-215,95),(272,-219,96)],29,ORANGE)
        for x in (211,263):
            for y in (-121,-71):
                self.bolt((x,y,41.5),Z,5)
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
        self.block("Carriage seal",103,-40,-135,48,236,23,CAST,6)
        for x in (89,347):
            self.block("Way wiper",x,-99,-142,22,66,15,black,3)
            self.block("Keeper",x,-99,-133,22,67,4,steel,2)
            for y in (-116,-82):
                self.bolt((x,y,-131),Z,4)
        self.block("Carriage seal",338,-40,-135,42,236,23,CAST,6)
        self.block("Oil lens",214,-238,-180,36,7,16,black,5,True)
        self.block("Oil sight",214,-242,-180,22,3,9,AMBER,4,True)

    def tail(self):
        self.fixed("Tailstock",X,166)
        self.block("Foot",564,0,-132,214,249,31,SLATE,14)
        self.block("Sole",564,0,-109,204,242,15,TITANIUM,8)
        self.column("Tail casting",564,0,-102,193,201,127,21,CAST,.78)
        self.block("Tail cap",564,0,16,174,147,38,CAST,17)
        self.ring("Barrel casting",465,647,57,CAST,axis=X)
        self.block("Clamp seat",570,0,54,54,61,9,CAST,7)
        self.block("Casting inlay",564,-92,-49,134,10,55,SLATE,10,True)
        self.block("Tail trim",564,-98,-49,78,3,28,BLUE,2,True)
        self.wordmark(542,-100,-55,12,"MT")
        self.legend("3",575,-100,-49,12,ICE)
        self.loft("Bed lock",[(633,-84,-69),(687,-127,34)],12,steel)
        self.loft("Lock grip",[(687,-127,34),(709,-145,76)],21,black)
        self.discs("Clamp pivot",(633,-82,-69),FRONT,[(0,23,19,TITANIUM),(23,29,14,black)])
        self.discs("Guide",O,X,[(412,466,54,CAST,33),(406,413,50,steel,33),
                              (402,406,47,SLATE,33),(399,402,46,chrome,33),
                              (640,662,51,SLATE,33),(662,667,47,chrome,33)])
        for x in (516,615):
            self.bolt((x,-97,-49))
        self.discs("Lock",(570,0,58),Z,[(0,4,24,black),(4,10,21,steel),(10,27,13,black)])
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
        for i in range(24):
            self.ring("Quill line",1,17 if i%5==0 else 10,.55,black,axis=Z,
                      base=(302+i*4,-30.5,0))
        self.moving("Live center bearing","spindle",parent=self.joint)
        self.discs("Live center ring",O,X,[(258,260,25.6,black,21),(262,265,28.7,steel,28)])

    def display(self):
        self.fixed("DRO",Z,225)
        # The readout mounts behind the rear way, leaving the rail clear.
        self.block("Readout bracket",869,187,-160,96,129,34,BASE,7)
        self.discs("Readout mount",(869,195,0),Z,[(-143,-106,39,black),(-106,224,13,steel),
                                      (224,258,23,SLATE),(258,261,21,ORANGE)])
        self.ring("Display arm",535,869,11,SLATE,axis=X,base=(0,195,239))
        self.ring("Readout swivel",2,195,16,steel,axis=Y,base=(535,0,239))
        self.discs("Display elbow",(535,195,0),Z,[(219,259,21,SLATE),(259,262,16,ORANGE)])
        self.block("DRO shell",537,-15,239,267,56,122,SLATE,10,True)
        self.block("DRO panel",537,-44,239,259,11,115,black,9,True)
        self.block("Screen",503,-51,239,175,4,97,GLASS,6,True)
        self.block("Screen band",506,-54,239,159,2,2,SLATE)
        self.number("X","cross",44,-2,251,TEAL)
        self.number("Z","carriage",185,-1,199,AMBER)
        for i in range(3):
            for j in range(4):
                x,z=607+20*i,272-j*21
                self.block("DRO key",x,-54,z,16,9,16,
                           ORANGE if i==2 and j==3 else BLUE,2,True)
                if j<3 or i==1:
                    self.legend(str(7-j*3+i) if j<3 else "0",x,-59,z,8,PANEL)
                else:
                    self.block("Key legend",x,-59,z,7,2,2,ICE)
        self.block("DRO trim",628,-50,287,52,3,3,ORANGE)
        for glyph,z,c in [("X",264,TEAL),("Z",212,AMBER)]:
            for i in (-1,1):
                if glyph=="X":
                    self.loft("X legend",[(427,-55,z+8*i),(435,-55,z-8*i)],2.1,c)
                else:
                    self.loft("Z legend",[(427,-55,z+8*i),(435,-55,z+8*i)],2.1,c)
            if glyph=="Z":
                self.loft("Z legend",[(427,-55,z-8),(435,-55,z+8)],2.1,c)
        for y in (-1,1):
            for x in (-1,1):
                self.bolt((537+122*x,-50,239+50*y),r=2.7)
        for z in (-56,201):
            self.ring("Column clamp",z,z+14,17,SLATE,13,base=(869,195,0))

    def lighting(self):
        self.fixed("Work lamp",Z,140)
        self.discs("Lamp stand",(-255,142,0),Z,[
            (173,180,36,SLATE),(180,201,21,steel),(201,221,17,black)])
        pivots=[(-255,142,217),(-175,150,389),(-50,-50,317)]
        for i,p in enumerate(pivots):
            self.discs("Lamp knuckle",p,FRONT,[(-23,23,21,BASE),(23,26,15,chrome),(26,29,10,black)])
            self.bolt(add(p,FRONT,29),r=5)
            if i:
                for y in (-13,13):
                    self.span("Lamp link",add(pivots[i-1],Y,y),add(p,Y,y),8,18,SLATE,Y)
                self.loft("Balance strut",[add(pivots[i-1],Z,-14),add(p,Z,-10)],6,chrome)
        beam=(.6,0,-.8)
        self.discs("Lamp shade",pivots[-1],beam,[(0,38,12,steel),(38,59,35,SLATE),
            (59,119,42,BASE),(119,122,43,ORANGE),(122,133,43,black,37),(122,128,37,ICE)])
        for i in range(5):
            self.ring("Cooling fin",60+10*i,64+10*i,45,black,axis=beam,base=pivots[-1])
        self.discs("Reflector",pivots[-1],beam,[(128,129,29,chrome),(129,131,26,PANEL)])
        self.ring("Lamp bezel",132,136,44,chrome,37,axis=beam,base=pivots[-1])
        self.loft("Power flex",[(-258,161,218),(-220,166,291),(-172,171,394),
                                (-87,33,348),(-48,-35,322),(-30,-44,284)],5,rubber)
        # The lamp lifts off with the lid in the transmission cutaway.
        self.covers.extend(self.groups["Work lamp"])
        self.fixed("Chuck hood",Y,170)
        # Raised partial hood, hinged behind the spindle so the jaws stay in view.
        self.sector("Chip deflector",-133,-19,118,114,BLUE,X,arc=(-8,90))
        for x in (-133,-23):
            self.sector("Hem",x,x+5,121,112,BASE,X,arc=(-8,90))
        self.ring("Hood hinge",-153,-17,10,steel,axis=X,base=(0,114,-16))
        self.block("Hood support",-145,114,-16,22,39,41,CAST,4)
        self.ring("Hinge pivot",-20,-12,13,black,axis=X,base=(0,114,-16))
        self.block("Hood handle",-78,-2,116,80,12,10,black,4)
        self.obstacles.extend(self.groups["Chuck hood"])

    def attachments(self):
        # Store the spare steady off the ways, facing the operator in a
        # cradle between pedestals. Its fingers are clear of the moving quill.
        self.fixed("Steady rest",FRONT,140)
        self.block("Rest shelf",517,-86,-778,306,168,17,SLATE,6)
        self.block("Shelf bracket",517,4,-760,302,16,55,BASE,4)
        self.block("Rest base",517,-95,-752,246,75,35,CAST,6)
        self.column("Foot",517,-95,-735,175,61,52,9,CAST,.86)
        hub=(517,-95,-623)
        self.ring("Steady rest",-23,23,94,CAST,67,FRONT,hub)
        self.ring("Steady trim",23,28,86,TITANIUM,70,FRONT,hub)
        for a in angles(3,pi/2):
            v=(cos(a),0,sin(a))
            self.discs("Rest finger",hub,v,[(34,39,11,BRASS),(39,72,9,chrome),
                       (83,108,18,SLATE),(108,116,16,steel),(116,122,14,ORANGE),
                       (122,128,17,black)])
            p=add(hub,v,34)
            self.ring("Pad",-11,11,11,BRASS,axis=FRONT,base=p)
            self.bolt(add(p,FRONT,11),FRONT,5)
        for a in angles(10):
            self.bolt(add(hub,(78*cos(a),-28,78*sin(a))),FRONT,4)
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
        self.block("Tool carrier",680,189,-86,234,96,48,SLATE,5)
        self.block("Rear shelf",680,240,-86,234,33,48,BASE,4)
        for x in (590,770):
            self.bolt((x,252,-126),r=6)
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
        return [shot("Torricelli",[209,0,-295],873,-68,12),
                shot("Operator",[211,-13,-18],543,-83,11),
                shot("Toolroom",[140,-7,2],536,-48,21),
                shot("Turning",[89,-26,-9],151,-87,38),
                shot("Insert",[185,-24,0],75,-64,57),
                shot("Chuck",[-57,-23,5],127,-53,4),
                shot("Gearbox",[-302,-136,-40],301,-65,11),
                shot("Transmission",[-363,65,0],171,-56,59),
                shot("Readout",[537,-43,239],97,-75,5),
                shot("Apron",[213,-149,-145],197,-58,21),
                shot("Tailstock",[580,8,-54],253,-49,17),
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
        self.lighting()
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
