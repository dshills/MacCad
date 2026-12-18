#!/usr/bin/env python3
"""Generate Leonardo, a working pedal-driven ornithopter inspired by Renaissance flight studies."""
from pathlib import Path
from math import pi, sin, cos, radians
import argparse
import json
from uuid import UUID, uuid5

from nautilus import Nautilus, add, angles, X, Y, Z, gold, steel, chrome

WOOD, OAK, PATINA, HIDE = "walnut", "oak", "agedBrass", "leather"
RED, DARK = "garnetMetallic", "anodizedBlack"
NS = UUID("8b97f05b-e6dc-4912-be08-e52c64df04ed")


def formula(text):
    return dict(text=text, lengthUnit="mm")


def span(x):
    return f"wing_span * {x/1360:.12g}" if abs(x) > 260 else None


class Leonardo(Nautilus):
    def __init__(self):
        super().__init__()
        self.rules, self.flex, self.loads = [], [], []
        self.drivers = [dict(constraint=1,ratio=1),dict(constraint=2,ratio=-3)]
        self.group = "Keel"

    def anchor(self, p, link=None, driven=False):
        a = dict(point=p)
        if link:
            a["body"] = self.groups[link][0]
        if driven and span(p[0]):
            a["xFormula"] = span(p[0])
        return a

    def hinge(self, p, left, right, slide=False):
        a, b = self.anchor(p,left), self.anchor(p,right)
        a["axis"] = b["axis"] = Z if slide else Y
        self.rules.append(dict(kind="slider" if slide else "hinge",a=a,b=b))

    def load(self, p, mass, length):
        j = mass*length**2/12
        self.loads.append(dict(body=self.groups[self.group][0],center=p,massKG=mass,inertiaKGMM2=[0.1*j,j,j]))

    def cable(self, name, a, b, r=0.8, **extra):
        self.flex.append(dict(kind="cable",name=name,anchors=[a,b],radiusMM=r,**extra))

    def shaft(self, name, p, length, r, finish=gold, inner=0):
        self.ring(name,-length/2,length/2,r,finish,inner,Y,p)

    def pin(self, name, p, length=16, r=6):
        self.shaft(name,p,length,r*.65,steel)
        for side in (-1,1):
            q = add(p,Y,side*length/2)
            self.shaft(name+" · race",q,2.5,r,gold)
            self.shaft(name+" · cap",add(q,Y,side*1.7),1.8,r*.7,PATINA)
            self.shaft(name+" · pin",add(q,Y,side*2.9),1.2,r*.36,RED)

    def journal_link(self, name, a, b, width, color, radius, bore):
        # Trim both ends to the bronze eyes. Keep the swinging link out of the pin bores.
        v=[q-p for p,q in zip(a,b)]
        k=(radius-1)/sum(x*x for x in v)**.5
        self.loft(name,[add(a,v,k),add(b,v,-k)],width,color)
        for end in (a,b):
            self.shaft(name+" bearing",end,width,radius,PATINA,bore)

    def wheel(self):
        self.group = "Flywheel"
        center = (0,-136,-60)
        self.shaft("Crankshaft",(0,-121,-60),58,5.8,steel)
        for i,(r,inner,w,c) in enumerate([(57,49,10,WOOD),(58,56,9,PATINA),(50,48,11,gold),(18,6,10,PATINA),(11,6,18,gold)]):
            self.shaft(f"Florentine race {i+1}",center,w,r,c,inner)
        for j,t in enumerate(angles(16)):
            v = (cos(t),0,sin(t))
            self.loft("Radial spoke",[add(center,v,14),add(center,v,51)],4.2,OAK,endScale=.64)
            self.loft("Spoke ferrule",[add(center,v,42),add(center,v,49)],4.2,gold)
            self.shaft("Wheel spacer",add(add(center,v,53),Y,10),13,1.85,PATINA)
            self.shaft("Rim stud",add(add(center,v,53),Y,-5),3,1.45,gold)
        self.gear("Reduction wheel",60,2,7,100,(0,-123,-60),gold,(-pi/2,0,0))
        self.loft("Crank throw",[(0,-96,-60),(0,-96,-34)],7,PATINA,"rectangle",height=13,up=Y)
        self.pin("Big end",(0,-86,-34),24,5)
        self.hinge(center,None,self.group)
        self.load(center,.38,112)

        self.group = "Pinion"
        self.gear("Reduction pinion",20,2,7,8,(80,-123,-60),steel,(-pi/2,0,0),pi/20)
        self.shaft("Longitudinal countershaft",(80,-78,-60),100,4,steel)
        self.shaft("Miter driving hub",(80,-34,-60),10,4.5,gold)
        for y in (-125,-113,-39):
            self.shaft("Pinion boss",(80,y,-60),4,7,gold)
        self.gear("Countershaft bevel",20,2,6,9,(80,-34,-60),gold,(-pi/2,0,0),pi/20,20)
        self.hinge((80,-84,-60),None,self.group)

        self.group = "Connecting rod"
        self.journal_link("Connecting rod",(0,-82,-34),(0,-82,52),8,OAK,9,4)
        self.hinge((0,-82,-34),"Flywheel",self.group)
        self.load((0,-82,9),.08,86)
        self.group = "Crosshead"
        self.loft("Crosshead bridge",[(-15,-45,52),(15,-45,52)],12,PATINA,"rectangle",height=9,up=Z)
        self.pin("Crosshead trunnion",(0,-64,52),50,5)
        for side in (-1,1):
            self.ring("Guide bush",42,62,7,gold,4.3,Z,(side*20,-45,0))
        self.hinge((0,-82,52),"Connecting rod",self.group)
        self.hinge((0,-45,52),None,self.group,True)
        self.load((0,-45,52),.17,52)

    def pedals(self):
        # The two miter cones share the apex at (80, -14, -60).
        base=(0,-14,-60)
        def drive(point,parent,ratio):
            a,b=self.anchor(point,parent),self.anchor(point,self.group)
            a["axis"]=b["axis"]=X
            self.rules.append(dict(kind="hinge",a=a,b=b))
            self.drivers.append(dict(constraint=len(self.rules),ratio=ratio))

        self.group="Pedal crank"
        self.gear("Pedal bevel",20,2,6,9,(60,-14,-60),steel,(0,pi/2,0),mate=20)
        self.ring("Miter driven hub",57,66,4.5,gold,axis=X,base=base)
        self.ring("Starboard half shaft",32,60,4,steel,axis=X,base=base)
        self.ring("Port half shaft",-54,-32,4,steel,axis=X,base=base)
        self.loft("Central crank web",[(0,-14,-80),(0,-14,-40)],6,gold,"rectangle",height=8,up=Y)
        drive(base,None,3)
        self.load(base,.10,104)
        for side,sign in [("Port",-1),("Starboard",1)]:
            self.group="Pedal crank"
            axis=(sign,0,0)
            pin=(0,-14,-60+20*sign)
            self.loft(side+" crank cheek",[(sign*32,-14,-60),(sign*32,-14,pin[2])],6,PATINA,"rectangle",height=8,up=Y)
            self.ring(side+" crank boss",29,36,6,gold,axis=axis,base=base)
            self.ring(side+" pedal spindle",0,35,2.6,steel,axis=axis,base=pin)
            self.ring(side+" spindle cap",34,36,4,gold,axis=axis,base=pin)
            self.ring(side+" spindle ruby",36,37,2,RED,axis=axis,base=pin)
            self.ring(side+" axle collar",51,54,6,gold,axis=axis,base=base)
            self.group=side+" treadle"
            self.ring(side+" pedal bearing",5,27,4.6,gold,3.05,axis,pin)
            for y in (-21,-14,-7):
                self.loft(side+" pedal cleat",[(sign*x,y,pin[2]+5.5) for x in (5,27)],2.6,WOOD,"rectangle",height=5,up=Z)
            for x in (7,25):
                self.loft(side+" foot rail",[(sign*x,y,pin[2]+4.1) for y in (-24,-4)],2.3,steel)
            self.loft(side+" toe loop",[(sign*x,-19,pin[2]+h) for x,h in
                      [(6,5),(8,14),(16,16),(24,14),(26,5)]],2.3,HIDE)
            drive(pin,"Pedal crank",-3)
            self.load((16*sign,-14,pin[2]+5),.03,23)

    def wing(self,s):
        side = "Starboard" if s>0 else "Port"
        root, inner, wrist, tip = [side+" "+n for n in ("pushrod","elbow","tendon","hand")]
        y = -63+6*s
        self.group = root
        self.journal_link(side+" thrust link",(0,y,52),(115*s,y,139),6,WOOD,7,3.8)
        for t in (0.08,.85):
            self.loft(side+" thrust collar",[(115*s*k,y,52+87*k) for k in (t,t+.06)],8,gold)
        self.hinge((0,y,52),"Crosshead",root)
        self.group = inner
        self.shaft(side+" root axle",(45*s,-33,122),30,4,gold)
        self.loft(side+" primary beam",[(45*s,-24,122),(260*s,-24,177)],12,WOOD,"rectangle",height=14,up=Z,endScale=.75)
        self.pin(side+" connecting pin",(115*s,(y-24)/2,139),-y-9,5)
        self.pin(side+" wrist pin",(260*s,-31,177),32,5)
        self.hinge((115*s,y,139),root,inner)
        self.hinge((45*s,-24,122),None,inner)
        self.load((148*s,26,155),.24,215)
        self.group = wrist
        self.journal_link(side+" folding tie",(45*s,-13,108),(260*s,-13,131),5,PATINA,6,3.4)
        self.hinge((45*s,-13,108),None,wrist)
        self.group = tip
        self.journal_link(side+" wrist horn",(260*s,-38,177),(260*s,-38,131),7,WOOD,7,3.8)
        self.pin(side+" horn stud",(260*s,-25,131),38,4.5)
        self.hinge((260*s,-24,177),inner,tip)
        self.hinge((260*s,-13,131),wrist,tip)
        # The wrist horn folds about Y. A separate journal lets the outer
        # spars turn about the local span without rotating the folding tie.
        carrier, tip = tip, side+" feathers"
        hub = (280*s,-38,177)
        # x, leading edge, trailing edge, spar height.
        sections = [(45,-30,106,122),(76,-50,136,130),(115,-66,157,139),(159,-79,171,152),
                    (208,-83,176,165),(260,-84,164,183),(302,-91,174,191),
                    (345,-93,152,201),(386,-90,156,211),(426,-82,129,218),
                    (468,-65,132,222),(510,-44,112,224),(552,-17,117,223),
                    (590,15,105,218),(625,49,110,211),(655,83,113,204),(680,115,121,198)]
        points = []
        for x,f,b,z in sections:
            if x<=159: f+=26
            arch = min((b-f)/9,20)
            points.append([(s*x,f,z),(s*x,f+.38*(b-f),z+arch),(s*x,b,z-arch*.9)])
        path = dict(smooth=False,closed=False,stations=[])
        expressions = []
        for j,row in enumerate(points):
            if j == 6:
                hub_index = len(path["stations"])
                path["stations"].append(dict(point=hub))
            for p in row:
                path['stations'].append(dict(point=p))
                if span(p[0]):
                    expressions.append(dict(field=dict(stationCoordinate={"_0":len(path['stations']),"_1":0}),
                                            formula=formula(span(p[0]))))
        master=self.feature(side+" · wing skeleton","spatial",{"path":{"_0":path}})
        self.features[-1]["expressions"]=expressions

        def member(name,a,b,w,h,c):
            m = dict(profile="rectangle",width=w,height=h,to=b+1)
            m["from"]=a+1
            self.feature(side+" "+name,"spatial",{"member":{"_0":m}},c,master)

        for j,row in enumerate(points):
            self.group = inner if j<=5 else tip
            i=3*j + (j>=6)
            member(f"rib {j+1} nose",i,i+1,4,5,OAK)
            member(f"rib {j+1} tail",i+1,i+2,3,4,WOOD)
            if not j: continue
            # At the pitch joint all three rigid members fan out from a
            # common rotating hub. Only fabric crosses the changing seam.
            a,b,c = (hub_index,)*3 if j==6 else (i-3,i-2,i-1)
            member(f"spar {j}",a,i,6,7,WOOD)
            member(f"keel {j}",b,i+1,3.2,4,OAK)
            member(f"hem {j}",c,i+2,2.6,2.6,PATINA)
            prev = inner if j<=6 else tip
            for k in range(2):
                corners=[self.anchor(points[n][a],body,True) for n,a,body in
                         [(j-1,k,prev),(j,k,self.group),(j,k+1,self.group),(j-1,k+1,prev)]]
                self.flex.append(dict(name=f"{side} linen {j}.{k}",kind="membrane",anchors=corners,camberMM=s*min(4,(row[2][1]-row[0][1])/10)))
            if j%2:
                self.cable(f"{side} stitch {j}",self.anchor(points[j-1][1],prev,True),self.anchor(row[2],self.group,True),.77)
        self.cable(side+" suspension",self.anchor((0,22,219)), self.anchor(points[5][0],inner),1.05,restMM=274,rateNPerMM=.14)
        self.cable(side+" bridle",self.anchor((45*s,91,122),inner),self.anchor(points[8][1],tip,True),.85)
        self.cable(side+" wrist stay",self.anchor((260*s,-38,131),carrier),self.anchor(points[10][0],tip,True),.92)
        self.load((418*s,32,194),.15,420)
        self.flex.append(dict(name=side+" return",kind="spring",anchors=[self.anchor((s*20,-45,64),"Crosshead"),
                self.anchor((s*20,-45,108))],radiusMM=.97,coilMM=6,turns=10,restMM=62,rateNPerMM=.08))

    def feather(self,s):
        side = "Starboard" if s>0 else "Port"
        axis, base = (s,0,0), (260*s,-38,177)
        carrier, tip = side+" hand", side+" feathers"
        self.group = carrier
        self.ring(side+" pitch sleeve",5,14,6,PATINA,3.3,axis,base)
        self.group = tip
        self.ring(side+" pitch shaft",7.6,21,3,steel,axis=axis,base=base)
        self.ring(side+" thrust washer",14.4,16,6,gold,3,axis,base)
        self.ring(side+" pitch journal",16,23,8,gold,axis=axis,base=base)
        a,b = self.anchor(base,carrier),self.anchor(base,tip)
        a["axis"] = b["axis"] = axis
        self.rules.append(dict(kind="hinge",a=a,b=b))
        self.drivers.append(dict(constraint=len(self.rules),ratio=1,
                            cam=dict(startDegrees=180,durationDegrees=180,liftDegrees=-25*s)))

    def hull(self):
        self.group="Keel"
        for s in (-1,1):
            def at(x,y,z): return (s*x,y,z)
            for y,w,z,bottom in [(-38,45,113,-81),(114,40,82,-73),(194,25,70,-31)]:
                self.loft("King post",[at(w,y,bottom),at(w,y,z)],10,WOOD,"rectangle",height=10)
                for h in (z-17,z-24):
                    self.ring("Column binding",0,4,8,gold,base=at(w,y,h))
            self.shaft("Shoulder plate",at(45,-38,122),10,10,PATINA,4.5)
            self.loft("Tendon tower",[at(45,-25,85),at(45,-25,105)],8,OAK)
            self.shaft("Clevis carrier",at(45,-25,108),14,5,PATINA)
            self.shaft("Tie pin",at(45,-19,108),27,2.9,steel)
            self.ring("Guide rail",-19,89,3.9,steel,base=at(20,-45,0))
            self.loft("Sweep longeron",[at(45,-38,86),at(40,114,82),at(25,194,70),at(8,377,79)],12,OAK,endScale=.46)
            self.loft("Lower strake",[at(43,-109,-84),at(45,92,-81),at(25,194,-29),at(8,377,72)],13,WOOD,endScale=.48)
            self.loft("Knee brace",[at(45,-38,-70),at(40,114,82)],7,OAK)
            self.loft("Aft knee",[at(40,114,82),at(25,194,-26)],8,OAK)
            self.loft("Tail strut",[at(24,194,-29),at(9,318,74)],6,WOOD)
            self.loft("Cabane",[at(30,110,82),(0,22,219)],8,WOOD)
            self.loft("Forward cabane",[at(30,-38,86),(0,22,219)],6,PATINA)
            self.cable("Tail wire "+str(s),self.anchor((0,22,219)),self.anchor(at(9,377,76)),1.1)
            self.cable("Diagonal "+str(s),self.anchor(at(45,-36,86)),self.anchor(at(45,91,-62)),1.2)
            for y in (-73,92):
                self.loft("Skid support",[at(43,y,-75),at(67,y,-141)],11,OAK)
                self.ring("Skid foot",-144,-136,9,PATINA,base=at(67,y,0))
            self.loft("Landing runner",[at(67,-154,-106),at(67,-89,-143),at(67,16,-147),at(67,164,-142),at(67,211,-121)],12,WOOD)
            self.loft("Cradle rail",[at(42,29,-52),at(32,41,-25),at(32,90,-24),at(32,112,59)],8,WOOD)
            self.loft("Harness", [at(29,46,-20),at(33,70,3),at(27,99,41)],5,HIDE)
            self.loft("Armrest",[at(31,44,-24),at(31,35,9),at(31,91,14)],5,PATINA)
            self.shaft("Leather arm pad",at(31,63,12),32,4,HIDE)
            self.ring("Pedal pillow",38,49,9,PATINA,4.5,(s,0,0),(0,-14,-60))
            self.loft("Pedal hanger",[at(44,-14,-83),at(44,-14,-68)],10,OAK)
            self.loft("Cradle brace",[at(42,29,-81),at(42,29,-52)],7,PATINA)
            self.loft("Flywheel bearer",[at(43,-106,-84),at(9,-106,-63)],8,OAK)
        self.shaft("Flywheel pillow",(0,-107,-60),9,11,gold,6.3)
        for j in range(7):
            y=34+j*9
            self.loft("Cradle slat",[(-32,y,-23),(0,y,-29),(32,y,-23)],8,HIDE)
        for j in range(8):
            z=-17+j*10
            self.loft("Backrest",[(-32,90+.23*(z+17),z),(0,98+.23*(z+17),z),(32,90+.23*(z+17),z)],9,HIDE)
        self.loft("Headrest",[(-29,110,61),(29,110,61)],13,HIDE)
        for y in (-100,-54):
            self.loft("Countershaft bearer",[(43,y,-84),(80,y,-68)],9,WOOD)
            self.shaft("Pinion pillow",(80,y,-60),10,10,PATINA,4.5)
        for y,z in [(72,-60),(-45,86),(114,82),(194,61),(370,73)]:
            r=32 if y>150 else 48
            self.loft("Transom",[(-r,y,z),(r,y,z)],13,WOOD,"rectangle",height=11,up=Z)
            for s in (-1,1):
                self.shaft("Transom stud",(s*(r-6),y,z),18,4,gold)
        self.ring("Mast socket",207,223,8,PATINA,base=(0,22,0))
        self.ring("Finial",223,244,6,gold,base=(0,22,0),endScale=.06)
        self.group="Tail fan"
        for s in (-1,1):
            fan=[]
            for j in range(6):
                t=j/5
                p=(s*15*t,302-22*t,81)
                q=(s*168*t,531-113*t*t,81+15*t)
                self.loft("Fantail rib",[p,q],5.5,WOOD,endScale=.5)
                self.shaft("Tail eye",q,6,3,gold)
                if fan:
                    a,b=fan[-1]
                    self.loft("Scallop",[b,q],3,OAK)
                    self.flex.append(dict(name=f"Tail {s} {j}",kind="membrane",camberMM=-s*4,
                                          anchors=[self.anchor(v,self.group) for v in (a,b,q,p)]))
                fan.append((p,q))
            self.cable("Tail stay "+str(s),self.anchor((0,220,72)),self.anchor(fan[-1][1],self.group))
        self.ring("Rudder gudgeon",81,92,8,gold,3.5,Z,(0,309,0))
        for side in (-1,1):
            self.loft("Dashboard",[(side*43,5,54),(side*6,5,54)],8,WOOD)
        self.ring("Helm bearing",39,58,7,gold,3.5,Z,(0,5,0))

    def steering(self):
        # One fixed-length steering line closes the parallelogram. The
        # second line follows the same motion without adding a redundant row.
        for name,y,z in [("Tiller",5,24),("Rudder",309,104)]:
            self.group=name
            self.loft(name+" crossbar",[(-60,y,z),(60,y,z)],5,PATINA)
            self.ring(name+" pivot",-17 if y==309 else 0,4 if y==309 else 38,3,steel,axis=Z,base=(0,y,z))
            self.ring(name+" knob",3,7,6,gold,base=(0,y,z))
            if name=="Rudder":
                self.ring("Rudder cap",-11,-9,6,gold,base=(0,y,z))
            for side in [-1,1]:
                self.ring(name+" fairlead",-4,4,4,gold,axis=Z,base=(60*side,y,z))
                if name=="Tiller":
                    self.shaft("Hand control",(23*side,14,24),21,4,HIDE)
                    self.shaft("Grip finial",(23*side,25,24),3,5,gold)
            a,b=self.anchor((0,y,z)),self.anchor((0,y,z),name)
            a["axis"]=b["axis"]=Z
            self.rules.append(dict(kind="hinge",a=a,b=b))
            if name=="Tiller":
                self.drivers.append(dict(constraint=len(self.rules),ratio=1,
                                     cam=dict(startDegrees=0,durationDegrees=360,liftDegrees=8)))
        for side in [-1,1]:
            a=self.anchor((60*side,5,24),"Tiller")
            b=self.anchor((60*side,309,104),"Rudder")
            self.cable("Steering line "+str(side),a,b,1.2)
            if side==1:
                self.rules.append(dict(kind="distance",a=a,b=b,value=(304**2+80**2)**.5))
        self.loft("Rudder mast",[(0,309,95),(0,388,195)],7,WOOD)
        self.loft("Swept rudder",[(0,388,195),(0,460,181),(0,523,105)],5,PATINA)
        self.loft("Rudder boom",[(0,309,95),(0,523,105)],5,OAK)
        corners=[(0,309,95),(0,388,195),(0,460,181),(0,523,105)]
        self.flex.append(dict(name="Rudder",kind="membrane",anchors=[self.anchor(v,self.group) for v in corners],camberMM=3))

    def views(self):
        studio=super().views()[0]["pose"]["studio"]
        studio.update(gradientStart="#0C111C",gradientEnd="#443127",keyFilter="#FFE3BB",rimFilter="#FFE7BD",
                      fillFilter="#DCEAFF",exposure=.25,lightRotation=27,occlusionRadiusMM=9,softboxShape="strip")
        def view(name,target,h,yaw,pitch,**options):
            return dict(id=str(uuid5(NS,name)),name=name,pose=dict(center=target,radius=820,scale=h/(820*1.14),
                        yaw=radians(yaw),pitch=radians(pitch),projection="perspective",studio={**studio,**options}))
        return [view("Leonardo",[51,69,70],442,-68,26),
                view("Clockwork",[5,-46,-14],161,-32,17,lightRotation=-24),
                view("Planform",[0,182,107],460,-90,82),
                view("Feathers",[337,36,179],231,-51,35),
                view("Stroke",[0,0,30],457,-90,6),
                view("Pilot",[0,19,-12],113,-170,11),
                view("Pedals",[0,-14,-50],79,-170,9),
                view("Miter gears",[31,-43,-53],90,-42,34),
                view("Workshop",[0,77,52],597,-58,22,explodedPercent=85)]

    def construct(self):
        self.wheel()
        for s in (1,-1): self.wing(s)
        for s in (1,-1): self.feather(s)
        self.pedals()
        self.steering()
        moving=list(self.groups)
        self.hull()
        moving=[dict(name=k,bodies=self.groups[k]) for k in moving]
        self.explode={k:((1 if k.startswith("Starboard") else -1,0,0),185 if k.endswith("feathers") else 80)
                      for k in self.groups if k.startswith(("Starboard","Port"))}
        self.explode.update({"Flywheel":((0,-1,0),165),"Pinion":(X,145),"Pedal crank":((0,0,-1),94),
                             "Rudder":(Z,98),"Tiller":(Z,58),"Crosshead":(Z,60),
                             "Connecting rod":((0,-1,0),82),"Keel":((0,0,-1),100),"Tail fan":(Y,105)})
        result=self.package()
        del result["compoundMotion"]
        result["documentId"]=str(NS)
        result["parameters"]=[dict(name="wing_span",kind="length",formula=formula("1360 mm"))]
        result["mechanism"]=dict(groups=moving,constraints=self.rules,
                study=dict(drivers=self.drivers,
                           steps=120,sweepDegrees=360,rpm=15,inputRadiusMM=26,loads=self.loads,
                           tracer=self.anchor((680,115,198),"Starboard feathers")))
        result["flexibleComponents"]=self.flex
        # Give this model its own stable IDs, independent of sibling examples.
        def remap(v):
            if isinstance(v,list): return list(map(remap,v))
            if isinstance(v,dict): return {k:remap(x) for k,x in v.items()}
            if isinstance(v,str) and len(v)>=36:
                try: return v[:-36]+str(uuid5(NS,str(UUID(v[-36:]))))
                except ValueError: pass
            return v
        return remap(result)


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output",type=Path)
    options=parser.parse_args()
    model=Leonardo().construct()
    options.output.mkdir()
    (options.output/"manifest.json").write_text(json.dumps(model,ensure_ascii=False,separators=(",",":"),sort_keys=True)+"\n")
    print(len(model["bodies"]),"bodies,",len(model["flexibleComponents"]),"flexible components")
