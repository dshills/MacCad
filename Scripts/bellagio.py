#!/usr/bin/env python3
"""The cases fit around editable Mechanical Score stock from verify-bellagio.py."""
import argparse
import json
from math import cos, sin, radians, pi
from pathlib import Path
from toymaker import Toy, enamel, X, Y, Z, angles, uid
from nautilus import Nautilus

NAMES={334:"Campanella",336:"Orfeo II",337:"Bellagio"}
GOLD,BRASS,STEEL,SILVER="polishedGold","turnedBrass","turnedSteel","hairlineSilver"
IVORY,BLUE,BLACK,WOOD="ceramicIvory","midnightGlaze","anodizedBlack","pianoWalnut"
GREEN,GILT="emeraldGlaze","engineTurnedGold"
ROSE=enamel("AD1437",.45,.17)
JADE=enamel("0CA490",.56,.22)
INK=enamel("101F39",.37,.26)
HONEY=enamel("F1AD43",.67,.21)
PEARL=enamel("FDF1D0",.13,.23)
CRIMSON=enamel("74162B",.39,.24)


class Instrument(Toy):
    def __init__(self,n,stock):
        super().__init__(n)
        self.features=stock["features"]
        self.bodies=stock["bodies"]
        self.joints=stock["compoundMotion"]["joints"]
        self.score=stock["compoundMotion"]["mechanicalScore"]
        self.notes=self.score["program"]["pitches"]
        self.r=len(self.notes)*9+5
        self.grand=n==337
        self.case=GREEN if self.grand else CRIMSON if n==334 else BLUE
        self.accent=JADE if self.grand else ROSE
        self.group="Frame"
        self.bodies[0]["appearance"]=GILT
        for j,key in enumerate(self.notes):
            if self.grand:
                self.bodies[3+j*2]["appearance"]=BLACK if key%12 in (1,3,6,8,10) else IVORY
        for i,b in enumerate(b for b in self.bodies if b["id"] in self.score["balls"]):
            b["appearance"]=[ROSE,"polishedChrome",GOLD,"cobaltMetallic",IVORY,JADE][i%6]

    def face(self,name,x,z,y,k,r,c,inner=0):
        self.disc(name,x,z,y,k,r,c,inner,Y)

    def gem(self,x,y,z,r,c):
        self.face("Setting",x,z,y-.8,y,r,GOLD)
        self.egg("Jewel",x,y-.8,z,r*.78,r*.55,r*.78,c)

    def col(self,x,y,h,r=12):
        for z,k,w,c in [(21,25,r*1.34,INK),(25,28,r*1.27,GOLD),(28,36,r*1.05,self.case),
                       (36,39,r,BRASS),(39,h-13,r*.82,self.case),(h-13,h-10,r,BRASS),
                       (h-10,h-3,r*1.08,INK),(h-3,h,r*1.2,GOLD)]:
            self.disc("Tuscan column",x,y,z,k,w,c)
        for a in angles(8):
            self.disc("Fluting",x+r*.82*cos(a),y+r*.82*sin(a),39,h-13,r*.065,HONEY)

    def base(self):
        w=565 if self.grand else self.r*2+104
        d=269 if self.grand else 239
        for x in (-w/2+23,w/2-23):
            for y in (-d/2+10,d/2-34):
                self.disc("Shoe",x,y,0,4,13,BLACK)
                self.disc("Shoe ferrule",x,y,4,6,14,GOLD)
                self.disc("Countersink",x,y,21,22,8,GILT)
                self.disc("Screw",x,y,22,23,5,STEEL)
                self.pad("Slot",x,y,23,23.1,7,1,.35,BLACK,a=.6)
        for z,k,s,c in [(6,10,0,WOOD),(10,11,-2,GOLD),(11,16,0,WOOD),(16,18,4,self.case),
                        (18,19,7,HONEY),(19,21,11,WOOD),(21,21.7,56,BRASS),(21.7,22,60,INK)]:
            self.pad("Piano case",0,-12,z,k,w-s,d-s,16,c)
        for s in (-1,1):
            self.col(s*(self.r+9),0,139,11)
            self.col(s*(self.r+9),70,61,10)
            self.face("Bearing strap",s*(self.r+9),145,-12,12,11,self.case)
            self.gem(s*(self.r+9),-12,145,7,self.accent)
        self.joint=0
        self.disc("Drum arbor",0,148,-self.r-32,self.r+32,6,STEEL,axis=X)
        for s in (-1,1):
            for u,v,r,c in [(0,3,28,self.case),(3,4,26,GOLD),(4,5,23,BLUE),(5,7,13,BRASS),
                            (17,21,24,BRASS),(21,22,21,self.case),(22,24,9,GOLD)]:
                self.disc("Crown race",0,148,*sorted((s*(self.r+u),s*(self.r+v))),r,c,6,X)
            for a in angles(10):
                self.disc("Stud",16*cos(a),148+16*sin(a),*sorted((s*(self.r+22),s*(self.r+24))),2,GOLD,axis=X)
        for i in range(len(self.notes)+1):
            x=-self.r+5+18*i
            self.disc("Track separator",0,148,x-.45,x+.45,27.65,BRASS,27,X)
        self.joint=None

    def arch(self,x,z,y,r,inner,c,span=pi):
        def point(rad,t):
            return (x+rad*cos(t),z+rad*sin(t))
        arc=[i*span/31 for i in range(32)]
        self.poly("Vault",[point(r,t) for t in arc]+[point(inner,t) for t in reversed(arc)],y,y+3,c,Y)

    def rosette(self,x,z,y,r,spokes=12,marbles=False):
        for d,k,c in [(1,.94,GOLD),(.94,.78,self.case),(.78,.745,BRASS),(.39,.32,BRASS),(.32,.09,BLUE)]:
            self.face("Openwork",x,z,y,y+4,d*r,c,k*r)
        for i,a in enumerate(angles(spokes)):
            def loc(s,v=0):
                return (x+r*(s*cos(a)-v*sin(a)),z+r*(s*sin(a)+v*cos(a)))
            self.poly("Sun ray",[loc(s,v) for s,v in [(.36,0),(.52,-.072),(.76,0),(.52,.072)]],y+.4,y+3.6,GILT,Y)
            if marbles:
                u,v=loc(.858)
                self.face("Catch",u,v,y-1,y,.113*r,BRASS,.085*r)
                self.egg("Carousel pearl",u,y-1,v,4,4,4,[ROSE,IVORY,JADE,GOLD][i%4])
            else:
                self.gem(loc(.855)[0],y,loc(.855)[1],.06*r,ROSE if i%2 else JADE)
        self.face("Hub",x,z,y-2,y+4,.235*r,GOLD)
        self.gem(x,y-2,z,.17*r,self.accent)

    def crown(self,y,z,r):
        for k,w,c in [(1,3,GOLD),(.96,10,self.case),(.83,2,BRASS)]:
            self.arch(0,z,y,r*k,r*k-w,c)
        for a in angles(36):
            if 0<a<pi:
                self.gem(.9*r*cos(a),y,z+.9*r*sin(a),2.9,ROSE if a<pi/2 else IVORY)
        for s in (-1,1):
            self.col(s*(r-6),y+5,z,8)
        self.face("Sun",0,z+9,y+5,y+7,.68*r,BLUE)
        self.stick("Spar",(-r+6,y+6,z-5),(r-6,y+6,z-5),3,BRASS)
        self.drive("Pendulum rose",None,Y,(0,y,z+9),(1,0,0))
        self.rosette(0,z+9,y-2,.66*r,12)
        self.joint=None
        self.egg("Finial",0,y+2,z+r+6,6,6,10,self.accent)

    def carousel(self):
        self.group="Conservatory"
        self.crown(96,207,77)
        for s in (-1,1):
            x=s*231
            for u in (-33,33):
                self.col(x+u,31,201,12)
                self.disc("Lantern",x+u,31,201,211,7,BRASS)
                self.egg("Acorn",x+u,31,217,8,8,11,JADE)
            self.arch(x,199,27,34,29,GOLD)
            self.arch(x,199,27,29,23,BLUE)
            self.arch(x,199,27,21,18,BRASS)
            self.stick("Tie",(x,30,173),(x,30,219),2,BRASS)
            self.gem(x,26,199,13,ROSE)
            self.stick("Brace",(x-33,31,189),(x+33,31,189),3,GOLD)
            self.pad("Pedestal",x,24,22,32,94,69,11,self.case)
            self.pad("Wheel bearer",x,26,32,123,19,19,4,BLUE)
            self.face("Axle",x,119,-68,44,7,STEEL)
            self.drive("Pearl elevator",None,Y,(x,0,119),(s*2,0,0))
            self.rosette(x,119,-74,50,20,True)
            self.joint=None
            self.col(x,-58,102,12)
            self.face("Bearing",x,119,-66,-50,18,BRASS,7)
            self.col(x,-108,57,8)
            self.gem(x,-116,49,5,self.accent)
            self.egg("Acorn",x,-108,65,7,7,11,ROSE)
            for f in range(3):
                self.stick("Rake",(s*71,97,204-13*f),(x-s*33,31,195-13*f),1.35,GOLD)
        self.group="Return"
        path=[(-88,77),(-97,63),(-97,42),(-85,34),(68,34),(79,46),
              (79,189),(69,199),(-29,199),(-39,189),(-39,153)]
        for i in range(len(self.notes)):
            x=-self.r+14+i*18
            for dx in (-3.4,3.4):
                for (y,z),(v,w) in zip(path,path[1:]):
                    self.stick("Guide",(x+dx,y,z),(x+dx,v,w),.87,BRASS if i%2 else SILVER)
            self.disc("Hopper lip",x,-42,178,181,6.4,GOLD,4.9)
            self.disc("Hopper",x,-42,181,185,6.25,BLUE,4.9)
            self.disc("Hopper lip",x,-42,185,186,6.4,GOLD,4.9)
            self.stick("Lift back",(x,88,43),(x,88,191),1.9,self.case)
            self.joint=1
            self.disc("Conveyor wheel",70,45,x-5,x+5,7,BLUE,5,X)
            self.joint=None
        for y,z in [(-36,173),(62,195),(91,68),(91,160),(-78,71),(-58,71),(-96,48)]:
            self.disc("Cross rail",y,z,-195,195,2.25,BRASS,axis=X)
        for s in (-1,1):
            for y in (-77,92):
                self.col(s*185,y,199 if y>0 else 77,8)
            self.stick("Stringer",(s*185,92,194),(s*185,-36,174),3,self.case)
        self.pad("Rail",0,42,-117,-109,452,29,8,BLUE,axis=Y)
        for z in (28,55):
            self.disc("Piping",-117,z,-225,225,1.55,GOLD,axis=X)
        for j in range(-13,14):
            x=j*16
            self.poly("Inlay",[(x-7,42),(x,34),(x+7,42),(x,50)],-118,-117,GOLD if j%2 else self.case,Y)
            if not j%2:self.gem(x,-118,42,3,IVORY)

    def recital(self):
        hammer=self.number==334
        self.crown(59,129,63)
        for s in (-1,1):
            self.col(s*(self.r+12),-86,110 if hammer else 148,10)
        if hammer:
            self.disc("Hammer rail",-32,111,-95,95,3,STEEL,axis=X)
            self.disc("Trigger rail",-32,148,-75,75,1.8,BRASS,axis=X)
            for j,key in enumerate(self.notes):
                x=-self.r+14+j*18
                self.disc("Trip lever",x,-32,111,148,1.3,BRASS)
                self.disc("Yoke",x,-66,22,48,3,BRASS)
                self.disc("Seat",x,-66,22,25,7,BLUE)
                self.egg("Foot",x,-66,25,5,5,4,self.case)
            for s in (-1,1):
                self.stick("Brace",(s*89,-87,106),(s*89,-32,111),4,GOLD)
        else:
            self.pad("Resonance box",0,-64,22,131,162,45,5,WOOD)
            self.pad("Resonance box",0,-64,131,137,167,52,7,self.case)
            self.pad("Moulding",0,-64,137,138,167,52,7,BRASS)
            for i in range(len(self.notes)):
                x,y,z=self.features[6+i*4]["parameters"]["path"]["_0"]["stations"][0]["point"]
                self.pad("Comb bed",x,(y-43)/2,138,146.5,12,-43-y,3,BRASS)
                self.disc("Comb screw",x,y+3,148,150,2.8,GOLD)
                self.pad("Slot",x,y+3,150,150.1,4,1,.35,BLACK,a=.6)
            self.drive("Rose",None,Y,(0,-90,78),(-1,0,0))
            self.rosette(0,78,-93,46,14)
            self.joint=None
            for x in (-60,60):
                for z in (44,78,112):
                    self.gem(x,-87,z,7,JADE)
        for s in (-1,1):
            x=s*(self.r+12)
            self.egg("Crown",x,-86,117 if hammer else 155,8,8,10,self.accent)

    def views(self):
        rig=Nautilus.views(self)[0]["pose"]["studio"]
        rig.update(gradientStart="#090E18",gradientEnd="#354858",gradientAngle=36,occlusionRadiusMM=7,
                   softboxShape="tall",lightRotation=-27,softboxSize=144,exposure=.24,rimIntensity=167,showsGroundShadow=True)
        def shot(n,p,h,yaw,tilt,**settings):
            return dict(id=uid("view "+n),name=n,pose=dict(center=p,radius=h*3,scale=1/(3*1.14),
                yaw=radians(yaw),pitch=radians(tilt),projection="perspective",studio={**rig,**settings}))
        if self.grand:
            return [shot("Bellagio",[0,0,118],224,-72,21),shot("Cylinder",[35,-12,136],76,-124,8),
                    shot("Cascade",[-10,4,180],124,-53,32),shot("Ivories",[-42,-66,94],65,-67,18),
                    shot("Carousel",[226,-68,119],68,-56,5)]
        return [shot(NAMES[self.number],[0,-12,77],167,-59,22 if self.number==334 else 30),
                shot("Movement",[0,-40,133],82,-109,14 if self.number==334 else 49)]

    def build(self):
        self.base()
        if self.grand:self.carousel()
        else:self.recital()
        model=self.package()
        model["compoundMotion"]["mechanicalScore"]=self.score
        return model


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stock",type=Path)
    parser.add_argument("out",type=Path)
    args=parser.parse_args()
    for n,name in NAMES.items():
        stock=json.loads((args.stock/f"{n}.maccad"/"manifest.json").read_text())
        model=Instrument(n,stock).build()
        dest=args.out/f"{n} {name}.maccad"
        dest.mkdir(parents=True)
        (dest/"manifest.json").write_text(json.dumps(model))
        print(n,len(model["bodies"]),"bodies")
