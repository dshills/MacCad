#!/usr/bin/env python3
"""Build the three instrument cases around stock produced by the Writing Machine MCP tool."""
import argparse
import json
from math import pi, sin, cos, radians
from pathlib import Path
from toymaker import Toy, enamel, X, Y, Z, angles, uid
from nautilus import Nautilus

NAMES = {322:"Stella Constellation Plotter",323:"Calligrafia",324:"Scrivano"}
BRASS, GILT, EBONY, IVORY, METAL, WOOD = "turnedBrass","polishedGold","anodizedBlack","ceramicIvory","turnedSteel","walnut"
GOLD=enamel("F1AF45",.72,.24)
PALE=enamel("FFDA84",.69,.26)
RUBY=enamel("BF1740",.38,.18)
INK=enamel("071A31",.35,.22)
LEAF=enamel("188D85",.5,.2)
SAPPHIRE=enamel("234BA9",.56,.21)
VELLUM=enamel("FFE7B3",.03,.58)


class Desk(Toy):
    def __init__(self,n,stock):
        super().__init__(n)
        self.color={322:SAPPHIRE,323:RUBY,324:LEAF}[n]
        self.joints=stock["compoundMotion"]["joints"]
        self.bank=stock["compoundMotion"]["writingBank"]
        self.features=stock["features"]
        self.bodies=stock["bodies"]
        # Move the X slide off the page, extending the pen carrier to meet it.
        for i in (18,20):
            for entity in self.features[i]["parameters"]["entities"]:
                for p in ("start","end"):
                    if p in entity and entity[p][0]>0:
                        entity[p][0]+=30
        self.group="Frame"
        self.bodies[-1]["appearance"]=INK if n==322 else WOOD
        self.bodies[-2]["appearance"]=IVORY
        self.bodies[4]["appearance"]=self.color
        self.bodies[2]["appearance"]="wornSteel"
        self.bodies[7]["appearance"]=GOLD

    def annulus(self,name,x,y,z,outer,inner,depth,c):
        self.disc(name,x,y,z,z+depth,outer,c,inner)

    def jewel(self,x,y,z,r,c=RUBY):
        self.disc("Collet",x,y,z,z+.8,r,GOLD)
        self.egg("Cabochon",x,y,z+.88,r*.75,r*.75,r*.49,c)

    def star(self,x,y,z,r,color):
        v=[(x+s*cos(a),y+s*sin(a)) for i,a in enumerate(angles(8)) for s in [r if i%2==0 else .26*r]]
        self.poly("Star",v,z,z+.28,color)

    def desk(self):
        self.pad("Plinth",0,-34,-5,0,190,242,13,EBONY)
        self.pad("Ormolu edging",0,-34,0,1.4,192,244,13,GOLD)
        self.pad("Lower case",0,-34,1.4,4,190,242,12,self.color)
        for i in [-1,1]:
            self.pad("Long molding",91*i,-34,4,14,6,230,2,BRASS)
            self.pad("Long accent",87*i,-34,15,15.6,1.2,221,.45,GOLD)
            self.pad("Side band",89*i,-34,5,13,4,226,1.7,EBONY)
            self.pad("Desk molding",0,-34+117*i,4,14,180,5,2.2,BRASS)
            for j in [-1,1]:
                x,y=85*i,-34+111*j
                self.disc("Foot",x,y,-11,-5,8,EBONY)
                self.disc("Foot collar",x,y,-9,-7.5,8.2,GOLD)
                self.diameter("foot_diameter",16.4)
                self.disc("Corner boss",x,y,3,16,8,BRASS)
                self.disc("Corner enamel",x,y,16,16.6,6,self.color)
                self.star(x,y,16.6,5.2,PALE)
                self.jewel(x,y,16.9,2,INK)
        self.pad("Writing mat",0,-102,15,15.6,120,78,7,"leather")
        for i in [-1,1]:
            self.pad("Paper edge",0,-102+34*i,15.65,16,107,1,.4,GOLD)
            for j in [-1,1]:
                self.star(48*i,-102+28*j,16,2.6,self.color)
                self.jewel(56*i,-102+34*j,15.8,1.8)
            self.pad("Margin",49*i,-102,16,16.1,.38,46,.16,self.color)
            self.pad("Rule",0,-102+28*i,16,16.1,87,.42,.19,BRASS)
        # Faceted ink bottles
        for i,c in [(-1,SAPPHIRE),(1,RUBY)]:
            x,y=72*i,-120
            for z,t,r,a in [(15,17,12,GOLD),(17,19,11,EBONY),(19,29,10,c),(29,31,9,BRASS),(31,35,6,c),(35,37,7,GOLD),(37,39,6,INK)]:
                self.poly("Ink reservoir",[(x+r*cos(q),y+r*sin(q)) for q in angles(10)],z,t,a)
            self.egg("Glass stopper",x,y,40,5.4,5.4,6,c)
            self.jewel(x,y,45.5,2,PALE)

    def rotor(self):
        self.joint=0
        for z,inner,outer,c in [(16,3,10,EBONY),(27,3,12,BRASS),(32,3,9,EBONY),
                                (42,3,11,GOLD),(49,3,8,EBONY),(57,3,10,BRASS),(63,3,7,EBONY)]:
            self.annulus("Shaft collar",0,0,z,outer,inner,4,c)
        for r,w,c in [(36,.8,GOLD),(34.5,.35,PALE),(28,.6,GOLD),(17,.4,GOLD),(13,.6,GOLD)]:
            self.annulus("Engine turning",0,0,57,r,r-w,.26,c)
        for i,t in enumerate(angles(12)):
            x,y=23*cos(t),23*sin(t)
            self.disc("Enamel inset",x,y,57,57.4,4.6,INK)
            self.annulus("Rose bezel",x,y,57.4,4.5,3.95,.23,BRASS)
            self.star(x,y,57.4,3.55,GOLD)
            self.jewel(31*cos(t),31*sin(t),57,1.45,RUBY if i%2 else IVORY)
        for i,t in enumerate(angles(60)):
            self.pad("Index",38*cos(t),38*sin(t),57,57.3,2.7 if i%5==0 else 1.4,.55,.21,PALE,a=t)
        for z,t,r,c in [(71,72,5,GOLD),(72,74,4,INK),(74,75,3,GOLD)]:
            self.disc("Cap",0,0,z,t,r,c)
        self.jewel(0,0,75,2.8)
        self.pad("Crank enamel",14,0,71,71.7,17,3.1,1.3,self.color)
        self.egg("Crank knob",30,0,82,5,5,9,EBONY)
        for z in (74,85):
            self.disc("Handle ring",30,0,z,z+1,4.9,BRASS)
        self.jewel(30,0,90,2.8,self.color)
        self.joint=None
        self.annulus("Chapter ring",0,0,15,56,50,1.8,BRASS)
        self.annulus("Chapter enamel",0,0,16.8,55,51,.4,INK)
        for i,t in enumerate(angles(72)):
            self.pad("Graduation",53*cos(t),53*sin(t),17.2,17.5,3 if i%6==0 else 1.35,.53,.18,GOLD,a=t)
        for i,(u,v) in enumerate([(1,0),(0,1),(-1,0)]):
            x,y,z=60*u,60*v,23+15*i
            for h,k,r,c in [(15,18,7,BRASS),(18,z-3,5,EBONY),(z-3,z-1,6,GOLD)]:
                self.disc("Follower pier",x,y,h,k,r,c)
            for s in [-1,1]:
                self.disc("Guide pin",x+4*v*s,y+4*u*s,z-1,z+4,1.7,METAL)
            self.disc("Bridge",x,y,z+4,z+6,6,BRASS)
            self.jewel(x,y,z+6,3,self.color)
            self.joint=i+1
            self.jewel(70*u,70*v,z+3,2,RUBY)
            self.joint=None

    def pillars(self):
        for s in [-1,1]:
            x,y=s*68,-60
            for z,t,r,c in [(15,18,9,BRASS),(18,20,8,EBONY),(20,22,7,GOLD),
                            (22,50,4,BRASS),(50,53,6,EBONY),(53,55,7,GOLD),(55,63,5.7,self.color),(63,65,6,BRASS)]:
                self.disc("Gantry",x,y,z,t,r,c)
            for h in (25,27,45,47):
                self.disc("Fillet",x,y,h,h+.9,4.8,PALE)
            self.jewel(x,y,65,4.5)
            self.pad("Pillar socket",s*66,45,15,18,28,32,6,BRASS)
            self.disc("Capstan",s*66,45,18,28,10,EBONY)
            self.gear("Winder",26,1.32,4,5,(s*66,45,28),GOLD)
            self.features[-2]["parameters"]["toothThinning"]=.20
            self.annulus("Winder crest",s*66,45,32,13,11,.7,self.color)
            for t in angles(7):
                self.disc("Enamel cell",s*66+8*cos(t),45+8*sin(t),32,32.36,2,INK)
            self.jewel(s*66,45,32,4,self.color)
        for z in (54,60):
            self.disc("Gantry rail",-60,z,-68,68,1.55,METAL,axis=X)
        self.joint=4
        self.pad("Carriage bearing",43,-60,50,64,17,10,2.4,BRASS)
        self.disc("Runner",43,58,-140,-65,2.2,METAL,axis=Y)
        self.jewel(43,-60,64,4,RUBY)
        self.joint=5
        self.pad("Nut",42,-102,44,51,12,13,1.5,BRASS)
        self.joint=6
        for z,t,r,c in [(24,26,2.2,GOLD),(26,27,2.65,self.color),(34,35,2.7,GOLD),
                        (38,39,2.7,BRASS),(57,78,3,self.color),(78,80,3.25,GILT),(80,86,2.6,EBONY)]:
            self.disc("Fountain pen",0,-102,z,t,r,c)
        self.ring("Nib",18.3,25,0.38,GOLD,base=(0,-102,0),endScale=5)
        self.egg("Iridium tip",0,-102,18.25,.4,.4,.25,EBONY)
        for i in range(4):
            self.disc("Vermeil band",0,-102,69+2*i,69.55+2*i,3.25,PALE)
        self.joint=None

    def feather(self):
        self.joint=6
        def spine(t):
            return (-2-34*t-9*t*t,-102+10*t,84+76*t-8*t*t)
        def point(t,s):
            x,y,z=spine(t)
            w=12*(max(0,sin(t*pi))**.66)
            return (x+s*w,y+1.5*s*w/10,z+.65*s*w)
        self.loft("Plume rachis",[spine(t/10) for t in range(11)],1.65,PALE,endScale=.16)
        self.stick("Ferrule",(0,-102,82),spine(.08),1.45,BRASS)
        for s in [-1,1]:
            for i in range(41):
                t=.06+i*.021
                factor=1.0 if i not in (7,13,29,34) else .57
                c=GOLD if i in (3,12,26,38) else [LEAF,enamel("154866",.55,.25),enamel("197F84",.39,.24)][i%3]
                self.loft("Feather barb",[spine(t),point(t+.066,s*.58*factor),point(t+.098,s*factor)],2.25,c,endScale=.48)
        self.joint=None

    def hand(self):
        # Cuff, armored palm and four curled brass fingers around the nib.
        self.joint=6
        self.disc("Sleeve post",43,-86,51,77,3.5,METAL)
        self.annulus("Sleeve bearing",43,-86,54,5,3.6,11,BRASS)
        self.egg("Palm",27,-96,66,17,10,11,GOLD,56)
        self.egg("Back of hand",28,-91,71,14,9,9,self.color,55)
        wrist=(46,-84,79)
        self.stick("Wrist",(34,-92,70),wrist,7,EBONY)
        self.egg("Universal",*wrist,10,10,10,BRASS)
        self.disc("Wrist axle",46,79,-95,-73,5,METAL,axis=Y)
        self.disc("Wrist rosette",46,79,-96,-95,7,self.color,axis=Y)
        self.disc("Wrist screw",46,79,-97,-96,3,PALE,axis=Y)
        self.loft("Guilloche cuff",[(47,-81,80),(53,-76,84),(61,-68,90)],22,INK,endScale=1.35)
        for i in range(6):
            p=(48+i*2.3,-80+i*2.13,81+i*1.65)
            q=(p[0]+.8,p[1]+.75,p[2]+.57)
            self.stick("Sleeve braid",p,q,12+i*.68,PALE if i in (0,1,5) else self.color)
        self.egg("End plate",62,-67,91,13,14,13,self.color)
        self.jewel(62,-67,103,6.2)
        for i in range(4):
            a=(22+i*4,-101-i*1.5,71-i*4.4)
            b=(9+i*3.5,-107-i*1.6,70-i*4.1)
            c=(-2+i*4.6,-108-i*1.4,61-i*3.5)
            e=(-4+i*5.5,-103-i*2.5,53-i*2.4)
            self.drive("Finger "+str(i+1),6,Y,a)
            self.joints[-1]["liftLever"]=-1.6-i*.25
            for p,q in zip([a,b,c],[b,c,e]):
                self.stick("Phalanx",p,q,2.45,BRASS)
                self.egg("Knuckle",*p,3.1,3.1,3.1,PALE)
                self.disc("Knuckle screw",p[0],p[2],p[1]-3.4,p[1]-2.8,1.25,EBONY,axis=Y)
            self.egg("Fingertip",*e,2.6,2.6,3.3,GOLD)
        self.joint=6
        self.stick("Thumb",(19,-92,66),(4,-94,58),3.75,BRASS)
        self.egg("Thumb hinge",4,-94,58,4,4,4,PALE)
        self.stick("Thumb tip",(4,-94,58),(1,-98,52),3.2,GOLD)
        self.joint=None

    def stars(self):
        for i,a in enumerate(angles(24)):
            self.star(66*cos(a),66*sin(a),15.5,2+(i%3==0),GOLD)
        self.joint=6
        self.disc("Astrolabe",0,-102,86,90,9,BRASS)
        self.egg("Celestial sphere",0,-102,97,10,10,10,SAPPHIRE)
        self.annulus("Equator",0,-102,96.5,10.6,9.9,1.4,GOLD)
        self.disc("Meridian",0,97,-102.5,-101.5,15,GOLD,13.7,axis=Y)
        self.joint=None

    def views(self):
        rig=Nautilus.views(self)[0]["pose"]["studio"]
        rig.update(gradientStart="#100E1D",gradientEnd="#2E485E",gradientAngle=36,occlusionRadiusMM=5,
                   softboxShape="tall",lightRotation=-27,softboxSize=137,exposure=.28,rimIntensity=185,showsGroundShadow=True)
        def shot(n,p,h,yaw,tilt,**settings):
            return dict(id=uid("view "+n),name=n,pose=dict(center=p,radius=h*3,scale=1/(3*1.14),
                yaw=radians(yaw),pitch=radians(tilt),projection="perspective",studio={**rig,**settings}))
        return [shot(NAMES[self.number].split()[0],[0,-36,40 if self.number!=322 else 26],131 if self.number!=322 else 119,-67,26),
                shot("Cartridge",[0,0,43],83,-45,35),
                shot("Signature",[0,-102,17],47,-95,51),
                shot("Nibs",[0,-95,49],69,-114,17),
                shot("Plan",[0,-34,31],155,-90,88),
                shot("Layers",[0,-37,67],202,-118,28,explodedPercent=100)]

    def build(self):
        self.desk()
        self.rotor()
        self.pillars()
        if self.number==324:
            self.hand()
            self.feather()
        elif self.number==322:self.stars()
        else:self.feather()
        model=self.package()
        model["compoundMotion"]["writingBank"]=self.bank
        model["explodedView"]=dict(groups=[dict(name=j["name"],id=uid("explode"+str(i)),bodyIds=j["bodies"],
              direction=([0,0,1] if i==0 or i>3 else j["axis"]),distance=[50,43,40,43,14,27,48][min(i,6)])
              for i,j in enumerate(self.joints)])
        return model


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stock",type=Path)
    parser.add_argument("out",type=Path)
    args=parser.parse_args()
    for n,name in NAMES.items():
        stock=json.loads((args.stock/f"{n}.maccad"/"manifest.json").read_text())
        model=Desk(n,stock).build()
        dest=args.out/f"{n} {name}.maccad"
        dest.mkdir(parents=True)
        (dest/"manifest.json").write_text(json.dumps(model))
        print(n,len(model["bodies"]),"bodies")
