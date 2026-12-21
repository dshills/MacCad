#!/usr/bin/env python3
"""Build the editable 10 mm marble lift on two 148 mm plinths."""
from math import cos, sin, pi, radians
from pathlib import Path
import json
import argparse

from printable import Build, uid, X, Y, Z, angles
from nautilus import Nautilus

MODEL = "298 Cascata Marble Machine.maccad"
FRONT = (0,-1,0)
CX, CZ, TOWER = -74, 91, 74
M = 1.3
PITCH = M*18


def silk(code, metal=.52):
    return dict(hex="#"+code, metallic=metal, roughness=.29)


BLUE, GOLD, CREAM = silk("123965",.31),silk("FFBD49",.68),silk("FFE8BD",.18)
COPPER, RED, BLACK = silk("F67532"),silk("B61A3B",.29),silk("0B1E32",.22)


class Cascata(Build):
    def __init__(self):
        super().__init__(298)
        self.shifts = {}

    def layer(self, name, direction=Z, distance=0):
        self.group = name
        self.shifts[name] = (direction,distance)
        self.joint = None

    def face(self, name, y, top, r, c=BLUE, bore=0, x=CX, z=CZ):
        return self.disc(name,x,z,y,top,r,c,bore,Y)

    def port(self, angle, r, radius, start=-18, end=18):
        return self.face(None,start,end,radius,x=CX+r*cos(angle),z=CZ+r*sin(angle))

    def decks(self):
        for x,n in [(-74,"L"),(74,"R")]:
            self.layer("Plinth "+n, (0,0,-1),15)
            self.pad("Lower deck "+n,x,0,0,4,148,146,13,BLACK)
            self.pad("Gilt seam "+n,x,0,4,5.6,147,145,12,GOLD)
            self.pad("Upper deck "+n,x,0,5.6,9,146,144,12,BLUE)

    def cheek(self, front):
        y = -14.6 if front else 9.6
        side = "Fore" if front else "Aft"
        self.layer(side+" cheek",FRONT if front else Y,45)
        # Both plates stand independently on the deck. The lower arc ties
        # the two feet together, allowing the wheel to be dropped in.
        rim=self.face(side+" arcade",y,y+5,72,BLUE,41 if front else 6.5)
        feet=[]
        for i in (-1,1):
            feet.append(self.poly(None,[(CX+i*x,z) for x,z in
                                        [(18,9),(49,9),(38,48),(21,43)]],y,y+5,axis=Y))
        self.join(rim,feet,"Raise "+side+" feet")
        holes=[self.port(a,60,4,y-1,y+6) for a in angles(32,pi/32)
               if (sin(a) if front else -sin(a))<.97]
        holes.append(self.port(pi/2 if front else -pi/2,60,9.8,y-1,y+6))
        if front:
            holes.append(self.face(None,-16,-10.8,44))
        if not front:
            holes.extend(self.port(a,29,10,y-1,y+6) for a in angles(8))
        self.cut(rim,holes[:30],"Pierce "+side+" cheek")
        if len(holes)>30: self.cut(rim,holes[30:],"Open "+side+" port")
        sy=-16 if front else 14.6
        self.face(side+" rim",sy,sy+1.4,71.5,GOLD,68.5)
        self.face(side+" rail",sy,sy+1.4,48,COPPER,45.5)
        for i in (-1,1):
            self.pad(side+" pad "+str(i),CX+33*i,12.1*(-1 if front else 1),9,13,36,16,2,GOLD)
            self.cut(self.bodies[-1]["id"],[self.pad(None,CX+33*i,12.1*(-1 if front else 1),8,14,33,5.5,1)],"Mortise")

    def mechanism(self):
        self.layer("Pocket wheel",Y,22)
        rotor=self.face("Pocket wheel",-9,9,71.5,COPPER,6.1)
        holes=[]
        for a in angles(16):
            x,z=CX+60*cos(a),CZ+60*sin(a)
            # Ø13.2 at back opening to Ø18.6 at front. Gravity biases
            # each ball to the front of the vertical wheel.
            self.ring(self.tool(),-10,10,9.45,BLUE,axis=Y,base=(x,0,z),endScale=6.45/9.45)
            holes.append(self.finish())
        holes.extend(self.port(a,39,9) for a in angles(12,pi/12))
        holes.extend(self.port(a,PITCH,3.15,-10,-5) for a in angles(3))
        self.cut(rotor,holes,"Sixteen tapered buckets and twelve lightening holes")
        carrier=self.drive("Pocket wheel",None,FRONT,(CX,0,CZ),(.25,0,0))
        self.joints[carrier]["bodies"]=[rotor]
        self.face("Main bearing",-9,21,6,CREAM,3.5)
        self.face("Thrust plate",15.1,17,14,COPPER,6)
        self.counter(carrier)
        self.layer("Drive",FRONT,90)
        self.drive("Hand crank",None,FRONT,(CX,0,CZ),(1,0,0))
        self.face("Drive shaft",-26,24.5,3,GOLD)
        self.face("Tail stop",21.6,24.5,7,GOLD,3)
        self.gear("Sun",18,M,7,6,(CX,-10,CZ),GOLD,(pi/2,0,0))
        self.face("Nose spacer",-21,-17,7,COPPER,3)
        arm=self.pad("Crank",CX-12,CZ,-26,-21,44,17,8,CREAM,Y)
        holes=[self.face(None,-27,-20,3),self.face(None,-27,-20,3,x=CX-25)]
        self.cut(arm,holes,"Two journals")
        self.face("Grip arbor",-47,-21,3,BLUE,x=CX-25)
        self.resize("grip_reach",21,station=0,coord=1)
        self.features[-2]["expressions"][0]["formula"]["text"]="-26 mm - grip_reach"
        self.face("Grip",-47,-26,6,RED,3,x=CX-25)
        self.resize("grip_reach",21,station=0,coord=1)
        self.features[-2]["expressions"][0]["formula"]["text"]="-26 mm - grip_reach"
        self.face("Crown",-28,-26,6,RED)
        self.layer("Annulus",FRONT,63)
        self.gear("Fixed annulus",54,M,7,0,(CX,-10.8,CZ),GOLD,(pi/2,0,0),rim=7)
        for j,a in enumerate(angles(3),1):
            x,z=CX+PITCH*cos(a),CZ+PITCH*sin(a)
            self.layer("Planet "+str(j),FRONT,73)
            self.joint=carrier
            self.face("Planet pin "+str(j),-20,-5,3,BLACK,x=x,z=z)
            self.face("Retainer "+str(j),-20,-17.6,5,RED,3,x=x,z=z)
            self.drive("Pinion "+str(j),carrier,FRONT,(x,0,z),(-.75,0,0))
            self.gear("Planet "+str(j),18,M,7,6.8,(x,-10,CZ+PITCH*sin(a)),CREAM,(pi/2,0,0),phase=pi/18)

    def flume(self,name,sections,c,ruled=False):
        refs=[]
        for j,(x,y,z,a,r) in enumerate(sections,1):
            # Keep every end face vertical for a flush butt joint at the pier.
            pairs=[(-2.5,-r-2),(-2.5,r+2),(11,r+2),(11,r),(0,r),
                   (0,-r),(11,-r),(11,-r-2)]
            pts=[(x+w*cos(a),y+w*sin(a),z+h) for h,w in pairs]
            path=dict(closed=True,smooth=False,stations=[dict(point=p) for p in pts])
            fid=self.feature(f"{name} · section {j}","spatial",{"path":{"_0":path}})
            refs.append(dict(kind="feature",role="source",featureId=fid))
        shape=dict(profile="sections",width=2,height=2,wall=0,endScale=1,twist=0,
                   railCount=0,ruled=ruled)
        self.feature(name,"spatial",{"loft":{"_0":shape}},c)
        self.features[-1]["inputs"]=refs
        return self.finish()

    def cascade(self):
        self.layer("Spirals",Z,25)
        for radius,name,c in [(53,"Grand",CREAM),(33,"Sprint",GOLD)]:
            for j in range(3):
                sections=[]
                for i in range(8):
                    phase=j+i/7
                    a=pi*phase
                    sections.append((TOWER+radius*sin(a),-radius*cos(a),120-22*phase,a-pi/2,7))
                self.flume(f"{name} spiral {j+1}",sections,c)
        for side in (-1,1):
            upper=side<0
            tag="Summit" if upper else "Return"
            self.layer(tag,(0,side,0),70)
            z0,z1,z2=(141.7,134,120) if upper else (24,33,54)
            path=[]
            for i in range(7):
                a=pi*i/12
                path.append((CX+27*(1-cos(a)),side*(16+27*sin(a)),z0+(z1-z0)*i/6,-side*a,7))
            self.flume(tag+" bend",path,COPPER if upper else CREAM)
            z=z1+(z2-z1)*47/121
            self.flume(tag+" bell",[path[-1],(0,side*43,z,-side*pi/2,17)],COPPER,True)
            bridge=self.flume(tag+" bridge",[(0,side*43,z,-side*pi/2,17),
                                        (74,side*43,z2,-side*pi/2,17)],CREAM,True)

            if upper:
                self.cut(bridge,[self.disc(None,43,-43,117,126,1.6)],"Drill switch pivot")

    def tower(self):
        self.layer("Lantern",Z,69)
        self.disc("Tower footing",TOWER,0,9,14,15,GOLD)
        self.disc("Tower plinth",TOWER,0,14,21,16.8,COPPER)
        self.disc("Beacon",TOWER,0,21,131,11,RED)
        for j,a in enumerate(angles(8,pi/8)):
            self.disc("Flute "+str(j+1),TOWER+14*cos(a),14*sin(a),21,131,2.5,CREAM)
        for i,(z,h,r,c) in enumerate([(131,4,18,BLUE),(135,3,20,GOLD),(138,3,18.5,COPPER)]):
            self.disc("Gallery "+str(i+1),TOWER,0,z,z+h,r,c)
        for j,a in enumerate(angles(8,pi/8)):
            self.disc("Belfry "+str(j+1),TOWER+15*cos(a),15*sin(a),141,158,1.9,BLUE)
        self.disc("Lantern",TOWER,0,141,158,10,GOLD)
        self.disc("Cornice",TOWER,0,158,161,20,GOLD)
        self.ring("Dome",161,175,19,BLUE,base=(TOWER,0,0),
                  endScale=.25,controls=[dict(fraction=.5,scale=.88,twistDegrees=0)])
        self.disc("Finial",TOWER,0,175,181,4.5,RED)
        for side in (-1,1):
            word="Near" if side<0 else "Far"
            self.layer(word+" arcade",(0,side,0),40)
            z=117.5 if side<0 else 95.5
            for i,y in enumerate([20,66]):
                x=TOWER
                self.pad(word+" foot "+str(i),x,y*side,9,14,14,9,2,GOLD)
                self.pad(word+" post "+str(i),x,y*side,14,z,8,6,1,BLUE)
                self.pad(word+" capital "+str(i),x,y*side,z,z+3,10,7,1,COPPER)
                self.pad(word+" picket "+str(i),x,y*side,z+3,z+(8 if i==0 else 17),6,6,1,BLUE)
                self.disc(word+" lamp "+str(i),x,y*side,z+(8 if i==0 else 17),z+(12 if i==0 else 22),4,GOLD)
            for j in [0,1]:
                # Both grades meet along x = 74. Relieve the ends of
                # each saddle so either track can come out of the fixture.
                h=z-44*j
                yz=[(23,h-3),(23,h-18)]
                yz.extend((43-20*cos(a*pi/24),h-18+10*sin(a*pi/24)) for a in range(1,25))
                yz.append((63,h-3))
                self.poly(word+" arch "+str(j),[(side*y,p) for y,p in yz],70,78,BLUE,X)
                self.poly(word+" saddle "+str(j),[(70,h-3),(78,h-3),(78,h-1.45),(74,h),(70,h-1.45)],
                          *sorted([23*side,63*side]),GOLD,Y)

    def east(self):
        self.layer("Eastern arches",X,40)
        for j,x in enumerate((94.5,140)):
            self.pad("Buttress "+str(j+1),x,0,9,15,6.5,20,2,GOLD)
            self.pad("East post "+str(j+1),x,0,15,111,4,13,1,BLUE)
            self.pad("East pilaster "+str(j+1),x,-7.5,15,111,4,2,.5,CREAM)
            self.pad("East crown "+str(j+1),x,0,111,115,4.3,13,1,COPPER)
            self.disc("East cap "+str(j+1),x,0,115,120,2.4,GOLD)
        for j,h in enumerate((62.5,106.5)):
            left,right=96.5,138
            profile=[(left,h-3),(left,h-21)]
            profile.extend((117.25-20.75*cos(a*pi/24),h-21+13*sin(a*pi/24)) for a in range(1,25))
            profile.append((right,h-3))
            self.poly("East arch "+str(j+1),profile,-4,4,BLUE,Y)
            self.poly("East saddle "+str(j+1),[(-4,h-3),(4,h-3),(4,h-1.5),(0,h),(-4,h-1.5)],
                      left,right,GOLD,X)
            self.poly("East keystone "+str(j+1),[(112,h-4),(122,h-4),(118,h-11),(116,h-11)],-6,-4,COPPER,Y)

    def viaduct(self):
        for side in (-1,1):
            upper=side<0
            y=43*side
            n="High" if upper else "Low"
            self.layer(n+" viaduct",(0,side,0),38)
            start,end=(134,120) if upper else (33,54)
            def height(x):
                return start+(end-start)*(x+47)/121-2.5
            # Two arched trestles meet at the joint between plinths.
            rightEdge=24 if upper else 59
            leftEdge=-38 if upper else -46
            for i,(left,right) in enumerate([(leftEdge,0),(0,rightEdge)]):
                label=n+" arcade "+str(i+1)
                u,v=left+5,right-5
                a=(u+v)/2
                h=min(height(u),height(v))
                profile=[(left,9),(u,9),(u,h-16)]
                profile.extend((a-(a-u)*cos(q*pi/24),h-16+11*sin(q*pi/24)) for q in range(1,25))
                profile.extend([(v,9),(right,9),(right,height(right)),(left,height(left))])
                frame=self.poly(label,profile,y-4,y+4,BLUE,Y)

            for j,x in enumerate((leftEdge+2.5,0,rightEdge-2.5)):
                w=5 if j!=1 else 10
                p=[(x-w/2,9),(x+w/2,9),(x+w/2,height(x+w/2)),(x-w/2,height(x-w/2))]
                self.poly(n+" pilaster "+str(j),p,*sorted((y+4*side,y+6*side)),CREAM,Y)
                self.pad(n+" pedestal "+str(j),x,y+8*side,9,14,w+4,4,1,GOLD)
            if upper:
                self.poly("Return crest",[(-1,119),(1,119),(8,112),(8,110),(1,101),(-1,101),(-8,110),(-8,112)],y-8,y-6,COPPER,Y)
                self.face("Crest seal",y-10,y-8,5,GOLD,x=0,z=111)
                self.face("Crest ruby",y-11.5,y-10,3,RED,x=0,z=111)
                for j,x in enumerate((leftEdge+2.5,0,rightEdge-2.5)):
                    for k,z in enumerate((20,92)):
                        self.pad(f"Boss {j}.{k}",x,-50,z,z+3,7 if j!=1 else 12,2,.65,COPPER)
        # The two inlaid stripes stiffen the outer bridge parapet.
        self.poly("Summit stripe",[(3,129.7),(66,122.41),(66,124.41),(3,131.7)],-63.6,-62,GOLD,Y)
        self.poly("Summit lintel",[(3,136.4),(66,129.11),(66,131.11),(3,138.4)],-63.6,-62,BLUE,Y)
        self.layer("Switch",Z,78)
        # Centre tongue fits between the two 14 mm lanes.
        self.poly("Splitter",[(48,120+26*14/121),(74,120),(74,130),(48,130+26*14/121)],-45,-41,BLUE,Y)
        self.drive("Choose a spiral",None,Z,(43,-43,0),(2,0,0))
        self.joints[-1]["track"]=[dict(phase=p,value=v) for p,v in [(0,0),(80,0),(160,50),(260,50),(340,0),(360,0)]]
        boss=self.disc("Switch boss",43,-43,125.5,134.5,3,RED)
        blade=self.poly(None,[(43,-44),(43,-42),(13,-28),(13,-30)],128.5,134,RED)
        self.join(boss,[blade],"Weld vane")
        self.cut(boss,[self.disc(None,43,-43,124,136,1.9)],"Ream bearing")
        self.joint=None
        self.disc("Switch pin",43,-43,115,137,1.5,RED)
        self.disc("Switch knob",43,-43,135,138,4,BLUE,1.5)
        self.disc("Button",43,-43,138,141,3,RED)


    def counter(self,carrier):
        self.layer("Index",Y,52)
        self.face("Index ground",14.6,16,44,BLACK,18)
        face=self.face("Pocket count",16,17.5,43,CREAM,19)
        # Seven separate strokes leave the centres of zeros and eights attached.
        cutters=[]
        for j,a in enumerate(angles(16,pi/2)):
            cutters.append(self.port(a,23,1.9 if j%4==0 else 1.1,15,18))
            segments=[(0,4,3.1,1.4),(2.5,2,1.4,2.4),(2.5,-2,1.4,2.4),
                      (0,-4,3.1,1.4),(-2.5,-2,1.4,2.4),(-2.5,2,1.4,2.4),(0,0,3.1,1.4)]
            # Local x is clockwise looking from the rear.
            cx,cz=CX+34*cos(a),CZ+34*sin(a)
            for i,v in enumerate(str(j)):
                for letter in ["abcdef","bc","abged","abgcd","fgbc","afgcd",
                               "afgecd","abc","abcdefg","abfgcd"][int(v)]:
                    u,h,w,d=segments[ord(letter)-97]
                    u+=8.2*(i-(len(str(j))-1)/2)
                    x,z=cx-u*sin(a)+h*cos(a),cz+u*cos(a)+h*sin(a)
                    cutters.append(self.poly(None,[(x+v*sin(a)+f*cos(a),z-v*cos(a)+f*sin(a))
                                      for v,f in [(-w/2,-d/2),(w/2,-d/2),(w/2,d/2),(-w/2,d/2)]],15,18,axis=Y))
        for i in range(0,len(cutters),28):
            self.cut(face,cutters[i:i+28],"Index strokes "+str(i//28+1))
        self.joint=carrier
        hand=self.poly("Pocket hand",[(CX+x,CZ+z) for x,z in
                          [(-8,-8),(8,-8),(8,6),(3,16),(1,26),(-1,26),(-3,16),(-8,6)]],18.2,21,RED,Y)
        self.cut(hand,[self.face(None,18,22,6.1)],"Key the index")

    def gate(self):
        self.layer("Bascule",Y,62)
        # Hinged barrier on the shared return. Both piers follow the rising ramp.
        for j,y in enumerate((24,60),1):
            h=lambda x: 44+21*(x+47)/121
            support=self.poly("Gate pier "+str(j),[(3,h(3)),(13,h(13)),(13,64),(11,67),(5,67),(3,64)],
                              y,y+2,BLUE,Y)
            self.cut(support,[self.face(None,y-1,y+3,2.35,x=8,z=62)],"Hinge bearing "+str(j))
        self.drive("Tip gate",None,Y,(8,0,62),(1,0,0))
        self.joints[-1]["track"]=[dict(phase=p,value=v) for p,v in
                                 [(0,0),(12,-85),(75,-85),(95,0),(210,0),(230,-85),(315,-85),(340,0),(360,0)]]
        self.face("Gate pin",21,70,2,GOLD,x=8,z=62)
        self.face("Gate stop",21,23.4,3.5,RED,2,x=8,z=62)
        vane=self.pad("Tip gate",8,54.6,28,58,6,20.8,2,RED,Y)
        self.cut(vane,[self.face(None,27,59,2,x=8,z=62)],"Mortise the gate")
        lever=self.pad("Key",8,68,62.6,66.6,8,21,3.8,CREAM,Y)
        self.cut(lever,[self.face(None,62,67,2,x=8,z=62)],"Key bearing")
        self.face("Handle",66.6,71,3,COPPER,x=8,z=74)

    def plaque(self):
        self.layer("Marque",FRONT,45)
        p=self.pad("Cascata",CX,-62.8,9,11.5,128,17,5,GOLD)
        # Stencil lettering on the maker's plaque leaves the blue deck visible.
        letters={
          "C":[(5,5),(-3,5),(-5,3),(-5,-3),(-3,-5),(5,-5),(5,-3),(-2,-3),(-3,-2),(-3,2),(-2,3),(5,3)],
          "A":[(-5,-5),(-1,5),(1,5),(5,-5),(2.5,-5),(.9,0),(-.9,0),(-2.5,-5)],
          "S":[(5,5),(-3,5),(-5,3),(-5,1),(-3,-1),(3,-1),(3,-3),(-5,-3),(-5,-5),
               (3,-5),(5,-3),(5,-1),(3,1),(-3,1),(-3,3),(5,3)],
          "T":[(-5,5),(-5,3),(-1,3),(-1,-5),(1,-5),(1,3),(5,3),(5,5)]}
        cuts=[self.poly(None,[(CX+14*(j-3)+x,-62.8+y) for x,y in letters[letter]],8,12)
              for j,letter in enumerate("CASCATA")]
        cuts.extend(self.disc(None,CX+s*56,-62.8,8,12,2.6) for s in (-1,1))
        self.cut(p,cuts,"Engrave Cascata")

    def views(self):
        rig=Nautilus.views(self)[0]["pose"]["studio"]
        rig.update(gradientStart="#080E18",gradientEnd="#304864",gradientAngle=42,
                   occlusionRadiusMM=6,lightRotation=-15,exposure=.58,rimIntensity=136,
                   softboxShape="tall",softboxSize=137,showsGroundShadow=True)
        def shot(n,p,h,yaw,tilt,**settings):
            return dict(id=uid("view "+n),name=n,pose=dict(center=p,radius=h*2.5,scale=1/(2.5*1.14),
                      yaw=radians(yaw),pitch=radians(tilt),projection="perspective",studio={**rig,**settings}))
        return [shot("Cascata",[0,0,78],122,-59,23,exposure=.38,lightRotation=13,
                     rayTracing=True,reflectionDepth=1,softboxLift=17,keyFilter="#FFF2E3",fillFilter="#B0DFFF"),
                shot("Planetarium",[CX,-12,CZ],58,-65,12),
                shot("Passage",[50,-24,110],63,-34,31),
                shot("Index",[CX,17,CZ],52,96,9),
                shot("Race",[0,0,90],131,-52,46),
                shot("Exploded",[0,0,75],189,-56,26,explodedPercent=100)]

    def build(self):
        self.decks()
        self.cheek(True)
        self.cheek(False)
        self.mechanism()
        self.cascade()
        self.tower()
        self.viaduct()
        self.east()
        self.gate()
        self.plaque()
        # Exclude temporary Boolean cutters from the exploded and moving groups.
        active={f["outputs"][0]["bodyId"] for f in self.features if f["outputs"]} - {
            i["bodyId"] for f in self.features if f["type"]=="boolean" for i in f["inputs"] if i["role"]=="tool"}
        for joint in self.joints:
            joint["bodies"]=[i for i in joint["bodies"] if i in active]
        groups=[dict(name=n,id=uid(n+" group"),bodyIds=[i for i in bodies if i in active],
                     direction=self.shifts[n][0],distance=self.shifts[n][1]) for n,bodies in self.groups.items()]
        for f in self.features:
            if f["type"]=="spurGear":
                f["parameters"]["toothThinning"]=.24
        data=self.package()
        data["explodedView"]=dict(groups=groups)
        return data


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory",type=Path)
    args=parser.parse_args()
    dest=args.directory/MODEL
    dest.mkdir(parents=True)
    (dest/"manifest.json").write_text(json.dumps(Cascata().build(),separators=(",",":"),sort_keys=True)+"\n")
