#!/usr/bin/env python3
"""Generate Leonardo, a working crank-driven ornithopter inspired by Renaissance flight studies."""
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

    def wheel(self):
        self.group = "Flywheel"
        center = (0,-100,-60)
        self.shaft("Crankshaft",(0,-22,-60),202,5.8,steel)
        for i,(r,inner,w,c) in enumerate([(57,49,10,WOOD),(58,56,9,PATINA),(50,48,11,gold),(18,6,10,PATINA),(11,6,18,gold)]):
            self.shaft(f"Florentine race {i+1}",center,w,r,c,inner)
        for j,t in enumerate(angles(16)):
            v = (cos(t),0,sin(t))
            self.loft("Radial spoke",[add(center,v,14),add(center,v,51)],4.2,OAK,endScale=.64)
            self.loft("Spoke ferrule",[add(center,v,42),add(center,v,49)],4.2,gold)
            self.shaft("Wheel spacer",add(add(center,v,53),Y,10),13,1.85,PATINA)
            self.shaft("Rim stud",add(add(center,v,53),Y,-5),3,1.45,gold)
        self.gear("Reduction wheel",60,2,7,100,(0,-87,-60),gold,(-pi/2,0,0))
        self.loft("Crank throw",[(0,-73,-60),(0,-73,-34)],13,PATINA,"rectangle",height=7,up=Y)
        self.pin("Big end",(0,-64,-34),22,7)
        self.hinge(center,None,self.group)
        self.load(center,.38,112)
        self.group = "Pinion"
        self.gear("Winding pinion",20,2,7,10,(80,-87,-60),steel,(-pi/2,0,0),pi/20)
        self.shaft("Winding shaft",(80,-84,-60),62,5,PATINA)
        self.shaft("Pinion boss",(80,-90,-60),9,10,gold)
        self.loft("Winding arm",[(80,-114,-60),(80,-114,-24)],9,WOOD)
        self.shaft("Hand grip",(80,-138,-24),44,6,HIDE)
        self.pin("Handle stud",(80,-138,-24),47,5)
        self.hinge((80,-84,-60),None,self.group)
        self.group = "Connecting rod"
        self.loft("Connecting rod",[(0,-60,-34),(0,-60,52)],8,OAK,"rectangle",height=7)
        for z in (-34,52):
            self.shaft("Rod bearing",(0,-60,z),8,9,PATINA,4)
            self.ring("Rod shoe",0,8,6,gold,base=(0,-60,z-8 if z==52 else z))
        self.hinge((0,-60,-34),"Flywheel",self.group)
        self.load((0,-60,9),.08,86)
        self.group = "Crosshead"
        self.loft("Crosshead bridge",[(-24,-45,52),(24,-45,52)],13,PATINA,"rectangle",height=10)
        self.pin("Crosshead trunnion",(0,-49,52),38,8)
        for s in (-1,1):
            self.ring("Guide bush",42,62,7,gold,4,Z,(s*20,-45,0))
        self.hinge((0,-60,52),"Connecting rod",self.group)
        self.hinge((0,-45,52),None,self.group,True)
        self.load((0,-45,52),.17,52)

    def wing(self,s):
        side = "Starboard" if s>0 else "Port"
        root, inner, wrist, tip = [side+" "+n for n in ("pushrod","elbow","tendon","hand")]
        y = -45+6*s
        self.group = root
        self.loft(side+" thrust link",[(0,y,52),(115*s,y,139)],7,WOOD)
        for t in (0.08,.85):
            self.loft(side+" thrust collar",[(115*s*k,y,52+87*k) for k in (t,t+.06)],8,gold)
        self.hinge((0,y,52),"Crosshead",root)
        self.group = inner
        self.shaft(side+" root axle",(45*s,16,122),156,6,gold)
        self.loft(side+" primary beam",[(45*s,-24,122),(260*s,-24,177)],12,WOOD,"rectangle",height=14,up=Z,endScale=.75)
        self.pin(side+" connecting pin",(115*s,-32,139),47,7)
        self.pin(side+" wrist pin",(260*s,-20,177),53,8)
        self.hinge((115*s,y,139),root,inner)
        self.hinge((45*s,-24,122),None,inner)
        self.load((148*s,26,155),.24,215)
        self.group = wrist
        self.loft(side+" folding tie",[(45*s,-13,108),(260*s,-13,131)],5,PATINA)
        self.pin(side+" tie clevis",(45*s,-13,108),16,5)
        self.hinge((45*s,-13,108),None,wrist)
        self.group = tip
        self.loft(side+" wrist horn",[(260*s,-24,177),(260*s,-24,131)],9,WOOD)
        self.pin(side+" horn stud",(260*s,-18,131),23,6)
        self.hinge((260*s,-24,177),inner,tip)
        self.hinge((260*s,-13,131),wrist,tip)
        # The wrist horn folds about Y. A separate journal lets the outer
        # spars turn about the local span without rotating the folding tie.
        carrier, tip = tip, side+" feathers"
        hub = (274*s,-24,177)
        # x, leading edge, trailing edge, spar height.
        sections = [(45,-30,106,122),(76,-50,136,130),(115,-66,157,139),(159,-79,171,152),
                    (208,-83,176,165),(260,-84,164,177),(302,-91,174,191),
                    (345,-93,152,201),(386,-90,156,211),(426,-82,129,218),
                    (468,-65,132,222),(510,-44,112,224),(552,-17,117,223),
                    (590,15,105,218),(625,49,110,211),(655,83,113,204),(680,115,121,198)]
        points = []
        for x,f,b,z in sections:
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
        self.cable(side+" wrist stay",self.anchor((260*s,-24,131),carrier),self.anchor(points[10][0],tip,True),.92)
        self.load((418*s,32,194),.15,420)
        self.flex.append(dict(name=side+" return",kind="spring",anchors=[self.anchor((s*20,-45,64),"Crosshead"),
                self.anchor((s*20,-45,108))],radiusMM=.97,coilMM=6,turns=10,restMM=62,rateNPerMM=.08))

    def feather(self,s):
        side = "Starboard" if s>0 else "Port"
        axis, base = (s,0,0), (260*s,-24,177)
        carrier, tip = side+" hand", side+" feathers"
        self.group = carrier
        self.ring(side+" pitch shaft",0,21,3,steel,axis=axis,base=base)
        self.ring(side+" inner collar",6,9,7,PATINA,3,axis,base)
        self.ring(side+" thrust washer",19,21,6,gold,3,axis,base)
        self.group = tip
        self.ring(side+" pitch journal",9.3,18.7,8,gold,3.1,axis,base)
        a,b = self.anchor(base,carrier),self.anchor(base,tip)
        a["axis"] = b["axis"] = axis
        self.rules.append(dict(kind="hinge",a=a,b=b))
        self.drivers.append(dict(constraint=len(self.rules),ratio=1,
                            cam=dict(startDegrees=180,durationDegrees=180,liftDegrees=-25*s)))

    def hull(self):
        self.group="Keel"
        for s in (-1,1):
            def at(x,y,z): return (s*x,y,z)
            for i,(y,w,z) in enumerate([(-73,45,122),(92,45,122),(194,25,70)]):
                self.loft("King post",[at(w,y,-81 if i<2 else -31),at(w,y,z)],12,WOOD,"rectangle",height=12)
                self.shaft("Shoulder plate",at(w,y,z),15,14,PATINA,6)
                self.pin("Shoulder bolt",at(w,y,z),18,10)
                for h in (z-21,z-29):
                    self.ring("Column binding",0,4,9,gold,base=at(w,y,h))
            self.ring("Guide rail",-19,111,3.9,steel,base=at(20,-45,0))
            self.loft("Sweep longeron",[at(45,-83,110),at(45,92,110),at(25,194,70),at(8,377,79)],12,OAK,endScale=.46)
            self.loft("Lower strake",[at(43,-77,-84),at(45,92,-81),at(25,194,-29),at(8,377,72)],13,WOOD,endScale=.48)
            self.loft("Knee brace",[at(45,-72,-70),at(45,92,104)],7,OAK)
            self.loft("Aft knee",[at(45,94,104),at(25,194,-26)],8,OAK)
            self.loft("Tail strut",[at(24,194,-29),at(9,318,74)],6,WOOD)
            self.loft("Cabane",[at(45,90,114),(0,22,219)],8,WOOD)
            self.loft("Forward cabane",[at(45,-72,120),(0,22,219)],6,PATINA)
            self.cable("Tail wire "+str(s),self.anchor((0,22,219)),self.anchor(at(9,377,76)),1.1)
            self.cable("Diagonal "+str(s),self.anchor(at(45,-72,104)),self.anchor(at(45,91,-62)),1.2)
            for y in (-73,92):
                self.loft("Skid support",[at(43,y,-75),at(67,y,-141)],11,OAK)
                self.ring("Skid foot",-144,-136,9,PATINA,base=at(67,y,0))
            self.loft("Landing runner",[at(67,-154,-106),at(67,-89,-143),at(67,16,-147),at(67,164,-142),at(67,211,-121)],12,WOOD)
            self.loft("Saddle strap",[at(37,7,-50),at(37,76,6),at(37,83,57)],8,HIDE)
            self.loft("Gusset",[at(40,-61,101),at(45,-13,108)],12,OAK)
        for j in range(7):
            y=10+j*10
            self.loft("Saddle slat",[(-36,y,-48),(0,y,-55),(36,y,-48)],8,HIDE)
        self.loft("Winding bracket",[(45,-65,-60),(80,-65,-60)],16,WOOD)
        self.shaft("Pinion pillow",(80,-66,-60),18,11,PATINA,5)
        for y,z in [(-73,-60),(72,-60),(-45,109),(93,108),(-73,-86),(92,-84),(194,61),(370,73)]:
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
        self.loft("Rudder mast",[(0,309,74),(0,388,195)],7,WOOD)
        self.loft("Swept rudder",[(0,388,195),(0,460,171),(0,523,83)],5,PATINA)
        corners=[(0,309,81),(0,388,195),(0,460,171),(0,523,83)]
        self.flex.append(dict(name="Rudder",kind="membrane",anchors=[self.anchor(p,self.group) for p in corners],camberMM=3))

    def views(self):
        studio=super().views()[0]["pose"]["studio"]
        studio.update(gradientStart="#0C111C",gradientEnd="#443127",keyFilter="#FFE3BB",rimFilter="#FFE7BD",
                      fillFilter="#DCEAFF",exposure=.25,lightRotation=27,occlusionRadiusMM=9,softboxShape="strip")
        def view(name,target,h,yaw,pitch,**options):
            return dict(id=str(uuid5(NS,name)),name=name,pose=dict(center=target,radius=820,scale=h/(820*1.14),
                        yaw=radians(yaw),pitch=radians(pitch),projection="perspective",studio={**studio,**options}))
        return [view("Leonardo",[51,69,70],442,-68,26),
                view("Clockwork",[0,-48,21],167,-72,12,lightRotation=-24),
                view("Planform",[0,182,107],460,-90,82),
                view("Feathers",[337,36,179],231,-51,35),
                view("Stroke",[0,0,30],457,-90,6),
                view("Workshop",[0,77,52],597,-58,22,explodedPercent=85)]

    def construct(self):
        self.wheel()
        for s in (1,-1): self.wing(s)
        moving=list(self.groups)
        self.hull()
        for s in (1,-1): self.feather(s)
        moving=[dict(name=k,bodies=self.groups[k]) for k in moving]
        self.explode={k:((1 if k.startswith("Starboard") else -1,0,0),185 if k.endswith("feathers") else 80)
                      for k in self.groups if k.startswith(("Starboard","Port"))}
        self.explode.update({"Flywheel":((0,-1,0),165),"Pinion":(X,145),"Crosshead":(Z,60),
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
