#!/usr/bin/env python3
"""Generate editable Toymaker display studies. Each kit has a separate document namespace."""
import argparse
import json
from math import sin, cos, atan2, pi, radians, hypot
from pathlib import Path

from printable import Build, X, Y, Z, angles, uid
from nautilus import Nautilus

NAMES = dict(enumerate(["Freddie the Frog", "Bella Butterfly", "Dino Walk", "Peekaboo Bunny",
                        "Ellie Elephant", "Little Locomotive", "Ocean Adventure", "Grandpa’s Carousel"], 308))
SLUG = {n: name.lower().replace("’","").replace(" ","-") for n,name in NAMES.items()}


def enamel(code, metal=.09, roughness=.34):
    return dict(hex="#"+code, metallic=metal, roughness=roughness)


TEAL, RED, SUN, MILK, JADE, INK, MINT, CORAL, PINK, SKY, BLUE, LIME, WHITE, ORANGE, PLUM = map(
    enamel, ["113E49","EA3E4D","FFB524","FFF1C9","19B78E","161634","86F3C7","FF7155","FF93AD",
             "34CFE6","2366B4","ADDD38","FFFAF0","FF891E","77366A"])
GOLD = enamel("F9B942",.69,.26)
FRONT = (0,-1,0)


def point(x,z,r,theta,y):
    return x+r*cos(theta),y,z+r*sin(theta)


class Toy(Build):
    def egg(self,name,x,y,z,rx,ry,rz,color,lean=0):
        """A variable elliptical loft between tiny polar flats. Lean is top tilt towards +X in degrees."""
        t = radians(lean)
        a = (sin(t),0,cos(t))
        up = (cos(t),0,-sin(t)) if rx >= ry else Y
        keys = [dict(fraction=(1-cos(q*pi/10))/2,scale=12*sin(q*pi/10),twistDegrees=0)
                for q in range(1,10)]
        self.ring(name,-rz,rz,max(rx,ry)/12,color,axis=a,base=(x,y,z),controls=keys,
                  profile="circle" if rx==ry else "ellipse",height=min(rx,ry)/6,up=up)
        return self.finish()

    def stick(self,name,a,b,r,color):
        self.loft(name,[a,b],2*r,color)
        return self.finish()

    def eye(self,name,x,y,z,r):
        self.egg(name,x,y,z,r,r*.73,r*1.08,INK)
        self.egg(name+" glint",x-r*.24,y-r*.65,z+r*.37,r*.27,r*.17,r*.28,WHITE)

    def wave(self,name,axis,pivot,amplitude,slide=False,parent=None,ratio=1):
        i=self.drive(name,parent,axis,pivot,(ratio,0,0),slide)
        self.joints[i]["swing"]=amplitude
        return i

    def views(self):
        center,half,yaw,pitch = self.shot
        rig=Nautilus.views(self)[0]["pose"]["studio"]
        rig.update(gradientStart="#07162B",gradientEnd="#376378",gradientAngle=36,
                   exposure=.24,lightRotation=-32,rimIntensity=152,
                   softboxShape="tall",softboxSize=115,occlusionRadiusMM=5)

        def shot(title,yaw,pitch):
            return dict(id=uid("shot "+title),name=title,pose=dict(center=center,radius=3*half,
                        scale=1/(3*1.14),yaw=radians(yaw),pitch=radians(pitch),projection="perspective",studio=rig))
        return [shot(NAMES[self.number],yaw,pitch),shot("Front row",-90,5),shot("Behind the scenes",65,25)]

    def base(self,r=48,c=TEAL):
        self.disc("Foot",0,0,0,3,r-3,INK)
        self.disc("Lower piping",0,0,3,4,r-.7,GOLD)
        self.disc("Drum",0,0,4,11,r,c)
        self.disc("Upper piping",0,0,11,12,r,GOLD)
        self.disc("Stage",0,0,12,14,r-1,MILK)
        for i,t in enumerate(angles(24)):
            q=(cos(t),sin(t))
            self.stick(f"Cabochon {i+1}",(q[0]*(r-.1),q[1]*(r-.1),7.5),
                       (q[0]*(r+.45),q[1]*(r+.45),7.5),1.35,GOLD if i%2 else MILK)

    def beam(self,name,p,q,y,width,c):
        x,z=p
        a,b=q
        return self.pad(name,(x+a)/2,(z+b)/2,y-1.6,y+1.6,hypot(b-z,a-x)+width,width,
                        width*.48,c,Y,atan2(b-z,a-x))

    def flower(self,x,y,z,r,c):
        for j,t in enumerate(angles(6)):
            self.egg(f"Petal {j+1}",x+.58*r*cos(t),y+.58*r*sin(t),z,r*.42,r*.42,r*.23,c)
        self.egg("Pollen",x,y,z+r*.17,r*.43,r*.43,r*.29,SUN)

    def frog(self):
        self.shot=((0,0,49),73,-69,13)
        self.base(51)
        self.disc("Pond",0,0,14,14.7,48,SKY)
        for x,y,r in [(-29,-17,10),(29,-17,11),(-21,23,13),(28,16,12)]:
            self.disc("Lily pad",x,y,14.7,15.4,r,JADE)
            self.flower(x,y,16.5,r*.77,PINK)
        self.pad("Heel block",0,19,14.7,23,24,11,4,TEAL)
        self.disc("Lower pin",0,20,-7,24,2.2,GOLD,axis=Y)
        self.diameter("pin_diameter",4.4)
        for j in (-1,1):
            self.egg("Foot",13*j,-6,18,10,7,3.4,LIME)
            for k in range(3):
                self.egg("Toe",(8+k*5)*j,-12,17,2.9,5,2.1,JADE)
        # Opposing toggle links. The upper pair cancel the knees' lateral travel.
        for j in (-1,1):
            lower=self.wave("Ankle "+str(j),FRONT,(0,0,20),24,ratio=j)
            self.beam("Shin",(0,20),(j*16,35),j*1.8,8,JADE)
            self.disc("Knee cap",j*16,35,-7,7,3.3,GOLD,axis=Y)
            upper=self.wave("Knee "+str(j),FRONT,(j*16,0,35),48,parent=lower,ratio=-j)
            self.beam("Thigh",(j*16,35),(0,50),j*5.1,8,LIME)
        self.wave("Balance",FRONT,(0,0,50),24,parent=upper)
        self.disc("Hip pin",0,50,-10,9,2.4,GOLD,axis=Y)
        self.egg("Tummy",0,0,53,17,13,13,LIME)
        self.egg("Bib",0,-9,52,12,5,10,MILK)
        self.egg("Head",0,-1,70,27,17,17,JADE)
        for j in (-1,1):
            self.egg("Eye socket",14*j,-4,82,10,11,10,JADE)
            self.egg("Sclera",14*j,-10,82,8,7,8,WHITE)
            self.eye("Look",13*j,-16,82,4.8)
            self.egg("Blush",17*j,-13.9,69,4,2.1,2.4,CORAL)
            self.egg("Nostril",j*3,-17.9,73,.86,.5,.93,TEAL)
            self.egg("Arm",18*j,-7,53,4,5,9,JADE,-j*22)
            self.egg("Palm",22*j,-9,45,5,4,4,LIME)
        self.loft("Grin",[(x,-17.4+.012*x*x,64+.035*x*x) for x in range(-9,10,3)],1.4,INK)
        self.ring("Coronet",85,92,6,GOLD,axis=Z,endScale=1.24)
        for t in angles(5):
            self.egg("Jewel",6*cos(t),6*sin(t),92,1.6,1.6,2.5,RED)


    def flower_drive(self,name,x,y,z,r,c):
        self.disc(name,x,z,y,y+3,r,TEAL,axis=Y)
        self.disc(name+" gilt",x,z,y-.4,y,r*.93,GOLD,axis=Y)
        self.disc(name+" center",x,z,y-.7,y-.4,r*.81,c,axis=Y)
        for t in angles(5):
            self.stick("Spoke",point(x,z,r*.2,t,y-.7),point(x,z,r*.77,t,y-.7),r*.084,MILK)
        self.disc(name+" hub",x,z,y-2,y,r*.31,INK,axis=Y)
        self.disc(name+" pin",x,z,y-2.5,y-2,r*.18,GOLD,axis=Y)

    def butterfly(self):
        self.shot=((0,0,44),68,-77,38)
        self.base(39)
        self.disc("Meadow",0,0,14,15,36,JADE)
        for a in angles(5):
            self.flower(25*cos(a),25*sin(a),16,9,MILK)
        self.pad("Hinge tower",0,0,15,45,13,21,5,TEAL)
        self.drive("Drive wheel",None,Y,(0,0,28),(1,0,0))
        self.flower_drive("Wheel",0,-14,28,10,RED)
        self.disc("Cam",0,28,-10.5,22,2.4,GOLD,axis=Y)
        self.joint=None
        for j in (-1,1):
            self.disc("Wing shaft",j*4,47,-20,20,2.2,GOLD,axis=Y)
            self.egg("Wing shoulder",j*4,0,47,3,20,4,TEAL)
            self.egg("Orb",j*4,-20,47,3,3,3,GOLD)
            self.egg("Orb",j*4,20,47,3,3,3,GOLD)
        for i in range(6):
            r=6.8-.63*i
            self.egg(f"Velvet {i+1}",0,i*6-10,52,r,6,r,SUN if i%2 else ORANGE)
        self.egg("Head",0,-19,55,10,9,9,INK)
        for j in (-1,1):
            self.egg("Eye white",j*5,-26,56,3.3,2.4,3.7,WHITE)
            self.eye("Smile",j*5,-27.8,56,2.3)
            self.loft("Feeler",[(j*u,v,w) for u,v,w in [(3,-19,62),(6,-22,69),(14,-26,73)]],1.5,GOLD)
            self.egg("Feeler pearl",14*j,-26,73,2.3,2.3,2.3,RED)
            # Paired teardrops with nested color panels and eye spots.
            self.wave("Flutter "+str(j),Y,(j*4,0,47),22,ratio=-j)
            for i,(cx,cy,rx,ry,c) in enumerate([(33,23,26,16,SKY),(44,-19,35,21,RED)]):
                def point_at(t,scale=1):
                    return (j*(cx+rx*scale*cos(t)),cy+ry*scale*sin(t)+(.28 if i==0 else -.32)*rx*scale*cos(t))
                for scale,z,v in [(1,45,INK),(.89,49,GOLD),(.84,49.4,c)]:
                    self.poly("Wing panel",[point_at(t,scale) for t in angles(48)],z,49 if z<49 else z+.4,v)
                for k,t in enumerate(angles(13)):
                    x,y=point_at(t,.73)
                    self.disc("Wing edging",x,y,49.8,50.5,1.3,MILK)
                self.stick("Wing root",(j*4,cy/2,47),(j*cx,cy,47),2.8,GOLD)
                for k,(r,tint) in enumerate([(11,INK),(9,MILK),(7,JADE if i else PLUM),(4.8,INK)]):
                    self.disc("Ocellus",j*(cx+4),cy,49.8+.4*k,50.2+.4*k,r,tint)
                    if k==3: self.diameter("pupil_diameter",9.6)
                self.egg("Sparkle",j*(cx+2),cy-1,51.4,1.4,1.4,.7,WHITE)
                self.egg("Wing petal",j*(cx-11),cy,50.1,3,6,1,SUN)

    def dino(self):
        self.shot=((5,0,51),79,-71,11)
        self.pad("Track",0,0,-5,0,155,66,22,TEAL)
        self.pad("Track trim",0,0,0,1,153,64,21,GOLD)
        self.pad("Trail",0,0,1,2,151,62,20,MILK)
        self.egg("Tummy",-6,0,49,44,19,23,JADE)
        self.egg("Chest",27,0,63,16,15,32,JADE,24)
        self.loft("Tail",[(-22,0,50),(-49,0,47),(-72,0,68)],28,JADE,endScale=.18)
        for i,(x,z,a) in enumerate([(-60,56,-32),(-50,58,-26),(-39,64,-15),(-26,71,-10),
                                    (-13,74,0),(0,75,5),(12,73,8),(23,79,13),(28,91,15)]):
            self.egg("Sail",x,0,z,6,4,9,ORANGE if i%2 else SUN,a)
        self.egg("Head",43,0,86,22,17,17,JADE)
        self.egg("Snout",55,0,80,15,16,10,MINT)
        for j in (-1,1):
            self.egg("Cheek",37,j*16,82,4,2,2.6,CORAL)
            self.egg("Eye",45,j*15,90,6,3.3,6.8,WHITE)
            self.egg("Pupil",46,j*17.2,90,4,2.2,4.6,INK)
            self.egg("Glint",47,j*19,92,1.35,1,1.35,WHITE)
            self.egg("Nostril",65,j*9.2,84,1.55,1.45,1.4,TEAL)
            self.loft("Laugh",[(x,j*y,z) for x,y,z in [(49,14.2,79),(56,15.4,77),(63,13,78)]],1.5,INK)
            for k in range(5):
                self.egg("Spot",-30+11*k,j*(15.2 if k>0 else 12.4),56+3*(k%2),3.5,3.1,3.4,LIME)
            self.pad("Chassis",-4,38,15*j-2,15*j+2,78,16,7,TEAL,Y)
            # Two serial parallelograms sharing their center crank. Six links
            # per side counting the chassis. The parallel bars stay level.
            for i,x in enumerate((-32,-4,24)):
                y=j*20
                axle=self.drive("Eccentric",None,Y,(x,0,38),(1,0,0))
                self.disc("Eccentric",x,38,y-2,y+2,11,SUN,axis=Y)
                self.disc("Bush",x,38,y-3,y+3,4,INK,axis=Y)
                self.disc("Axle",x,38,y-4,y+4,2.4,GOLD,axis=Y)
                self.disc("Crank pin",x,38+j*6,y-9,y+9,2.1,GOLD,axis=Y)
                if i!=1:
                    self.drive("Stay level",axle,Y,(x,0,38+j*6),(-1,0,0))
                    z=38+j*6
                    self.beam("Coupler",(x,z),(-4,z),j*(24 if i==0 else 27),7,RED)
                    self.beam("Leg",(x,z),(x,z-23),j*24,10,LIME)
                    self.pad("Boot",x+3,z-26,24*j-6,24*j+6,21,8,3,JADE,Y)
                    self.disc("Knee",x,z,24*j-5,24*j+5,4,INK,axis=Y)
                    self.diameter("knee_diameter",8)
            self.joint=None

    def bunny(self):
        self.shot=((0,0,65),92,-75,16)
        self.base(48)
        hat=self.disc("Top hat",0,0,14,54,34,PLUM,29)
        self.cut(hat,[self.disc(None,0,31,-35,-26,2,axis=Y)],"Bearing hole")
        self.disc("Trim",0,0,43,51,34.5,RED,34)
        self.disc("Brim",0,0,51,55,43,PLUM,29)
        self.disc("Brim gold",0,0,55,56,43,GOLD,29)
        self.disc("Hat lining",0,0,56,57,42,INK,29)
        for i,t in enumerate(angles(12)):
            self.stick("Hat dot",(34*cos(t),34*sin(t),47),(35*cos(t),35*sin(t),47),1.4,SUN)
        # Eccentric pin in a horizontal yoke. The follower has 25 mm of travel.
        self.drive("Eccentric cam",None,FRONT,(0,0,31),(1,0,0))
        self.disc("Cam",0,31,-13,-8,13.4,RED,axis=Y)
        self.disc("Pin",12.5,31,-8,5,1.5,GOLD,axis=Y)
        self.disc("Axis",0,31,-43,-13,1.5,GOLD,axis=Y)
        self.flower_drive("Star",0,-42,31,11,RED)
        self.disc("Handle",6,31,-54,-44,2.2,MILK,axis=Y)
        self.wave("Pop",Z,(0,0,0),12.5,True)
        slider=self.pad("Follower",0,31,-4,4,34,7,3,GOLD,Y)
        moving=self.joint
        self.joint=None
        self.cut(slider,[self.pad(None,0,31,-5,5,29,3.5,1.6,axis=Y)],"Pin slot")
        self.joint=moving
        self.disc("Stem",0,0,34.5,53,5,MINT)
        self.diameter("stem_diameter",10)
        self.egg("Fur",0,0,58,18,15,17,MILK)
        for j in (-1,1):
            self.egg("Ear",13*j,1,103,7,6,23,MILK,14*j)
            self.egg("Ear blush",13*j,-2,103,4.7,3.8,18,PINK,14*j)
        self.egg("Head",0,0,77,23,19,19,MILK)
        for j in (-1,1):
            self.eye("Look",9*j,-17,78,3.4)
            self.egg("Blush",14*j,-14.4,74,4,2,2,PINK)
            self.egg("Whisker pad",3.8*j,-17.8,72,5,3,4,WHITE)
            self.egg("Paw",17*j,-15,60,5,6,7,MILK)
            self.egg("Bow",7*j,-15,60,6.5,3,4,RED,j*33)
        self.egg("Nose",0,-20,75,2.5,2.1,1.8,RED)
        self.egg("Knot",0,-16,60,3.5,4,3.5,GOLD)

    def elephant(self):
        self.shot=((0,-9,60),81,-53,15)
        self.base(49)
        for j in (-1,1):
            for k in (-1,1):
                self.egg("Boot",16*j,13*k+3,28,10,11,17,BLUE)
                for dx in (-4,0,4):
                    self.egg("Toenail",16*j+dx,13*k-3,18,2,2,3,MILK)
        self.egg("Belly",0,10,48,29,30,26,SKY)
        self.egg("Chest",0,-9,46,22,11,19,MINT)
        self.egg("Head",0,-10,74,34,25,29,SKY)
        for j in (-1,1):
            self.wave("Ear "+str(j),Z,(24*j,-6,73),19,ratio=j)
            self.egg("Ear",34*j,-6,73,21,8,25,BLUE,19*j)
            self.egg("Inner ear",35*j,-10,73,16,6,20,PINK,19*j)
            self.joint=None
            self.eye("Look",15*j,-31,75,4)
            self.egg("Cheek",20*j,-29,68,5,2,3,PINK)
            self.loft("Tusk",[(j*16,-26,61),(j*20,-33,56),(j*21,-42,59)],7,MILK,endScale=.18)
        self.disc("Fez ribbon",0,-10,100,103,13,GOLD)
        self.ring("Fez",103,114,12,RED,base=(0,-10,0),endScale=.65)
        self.egg("Fez button",0,-10,114,3,3,2,GOLD)
        self.loft("Tassel",[(0,-10,115),(9,-10,113),(16,-10,105)],2.1,GOLD)
        self.egg("Silk",16,-10,103,2.5,2.5,4,SUN)
        self.disc("Medallion",0,48,-22,-19,8,GOLD,axis=Y)
        self.diameter("medallion_diameter",16)
        # Successive bends are relative to their parent. A half stroke
        # curls the end 60 degrees without separating any hinge centers.
        parent=None
        chain=[(-30,67),(-39,59),(-47,51),(-57,46),(-68,46),(-76,53)]
        for i,((y,z),(v,w)) in enumerate(zip(chain,chain[1:])):
            parent=self.wave("Curl "+str(i+1),(-1,0,0),(0,y,z),12,parent=parent)
            r=8-.72*i
            self.egg("Knuckle",0,y,z,r,r,r,SKY)
            self.stick("Trunk",(0,y,z),(0,v,w),r-.6,SKY if i%2 else BLUE)
            self.disc("Pin",y,z,-r-.3,r+.3,2.35,GOLD,axis=X)
        self.egg("Tip",0,-76,53,6.2,5.7,6.1,SKY)
        for j in (-1,1):
            self.egg("Nostril",j*2.5,-79,57,1.45,1.55,1.65,TEAL)

    def locomotive(self):
        self.shot=((3,0,45),77,-58,18)
        for j in range(-4,5):
            self.pad("Sleeper",16*j,0,-5,-2,10,61,2,TEAL)
        for j in (-1,1):
            self.pad("Rail",0,j*19,-2,0,154,5,1,GOLD)
        self.pad("Chassis",0,0,27,32,141,45,4,RED)
        self.pad("Running board",0,0,32,34,143,49,4,GOLD)
        self.disc("Boiler",0,53,-26,58,19,TEAL,axis=X)
        self.disc("Smokebox",0,53,58,62,18,INK,axis=X)
        for x in (-21,12,46,56):
            self.disc("Boiler band",0,53,x,x+2,19.8,GOLD,axis=X)
        for x,r,c in [(33,9,RED),(2,8,SUN)]:
            self.disc("Chimney",x,0,66,80,r,c)
            self.disc("Collar",x,0,78,81,r+1,GOLD)
            if x>10:
                self.ring("Stack",81,92,8,INK,base=(x,0,0),endScale=1.64)
                self.disc("Lip",x,0,92,95,14,RED,10)
            else:
                self.egg("Steam dome",x,0,81,r,r,r,SUN)
        self.pad("Cab",-43,0,34,73,39,42,4,RED)
        self.pad("Roof",-43,0,73,77,48,52,5,TEAL)
        self.pad("Roof piping",-43,0,77,78,46,50,5,GOLD)
        for j in (-1,1):
            self.disc("Brass bezel",-43,55,j*21-2,j*21+2,13,GOLD,axis=Y)
            self.disc("Window",-43,55,j*23-1,j*23+1,10,SKY,axis=Y)
            self.stick("Mullion",(-43,j*24,45),(-43,j*24,65),1.1,MILK)
            self.disc("Buffer",13*j,26,65,75,5,INK,axis=X)
        self.disc("Headlamp rim",0,53,62,65,10,GOLD,axis=X)
        self.disc("Headlamp",0,53,65,66,8,MILK,axis=X)
        self.diameter("lamp_diameter",16)
        for j in (-1,1):
            for i,x in enumerate([-46,-6,34]):
                y=j*19
                phase=j*6
                rotor=self.drive("Wheel",None,Y,(x,0,15),(1,0,0))
                self.disc("Tire",x,15,y-3,y+3,15,INK,axis=Y)
                self.disc("Wheel rim",x,15,y-3.6,y+3.6,13,GOLD,axis=Y)
                self.disc("Wheel",x,15,y-4,y+4,12,RED,axis=Y)
                for t in angles(8):
                    self.stick("Spoke",point(x,15,2,t,j*23),point(x,15,11,t,j*23),1,MILK)
                self.disc("Hub",x,15,y-4.65,y+4.65,4,TEAL,axis=Y)
                self.disc("Pin",x,15+phase,j*26-4,j*26+4,1.8,GOLD,axis=Y)
                if i==0:
                    self.drive("Coupling rod",rotor,Y,(x,0,15+phase),(-1,0,0))
                    self.beam("Rod",(x,15+phase),(34,15+phase),j*26,5,SKY)
            self.joint=None
            self.stick("Steam cylinder",(52,j*29,15),(70,j*29,15),6,TEAL)
            self.stick("End cap",(68,j*29,15),(72,j*29,15),6.4,GOLD)
            self.wave("Piston",X,(0,0,0),6,True,ratio=j)
            self.stick("Piston rod",(36,j*29,15),(60,j*29,15),1.6,GOLD)
            yoke=self.pad("Crosshead",34,15,j*29-1.3,j*29+1.3,8,21,3.8,RED,Y)
            self.joint=None
            self.cut(yoke,[self.pad(None,34,15,j*29-2,j*29+2,4,16.5,1.9,axis=Y)],"Crosshead slot")

    def ocean(self):
        self.shot=((0,0,45),68,-74,15)
        self.pad("Reef",0,0,0,5,155,61,16,TEAL)
        self.pad("Gilding",0,0,5,7,153,59,15,GOLD)
        self.pad("Plinth",0,0,7,10,152,58,15,MILK)
        for j,y in enumerate([-25,18]):
            top=[(x,32+3*j+4*cos(x*pi/18+j)) for x in range(-72,73,3)]
            self.poly("Wave",[(-72,10),(72,10)]+top[::-1],y,y+5,BLUE if j else SKY,Y)
            if not j:
                self.loft("Surf",[(x,y,z-.9) for x,z in top],2,MILK)
        self.drive("Crankshaft",None,X,(0,0,23),(1,0,0))
        self.disc("Drive",0,23,-74,78,2.5,GOLD,axis=X)
        self.disc("Flywheel",0,23,75,79,17,RED,axis=X)
        self.disc("Knob",10,23,79,86,3,SUN,axis=X)
        drive=self.joint
        for i,x in enumerate((-48,0,48)):
            c=[ORANGE,JADE,CORAL][i]
            phase=2*pi*i/3
            z=23+7*sin(phase)
            self.joint=drive
            self.disc("Crank peg",7*cos(phase),z,x-7,x+7,1.4,MILK,axis=X)
            self.disc("Eccentric",0,23,x-7,x-4,9,SUN,axis=X)
            slide=self.drive("Diver "+str(i+1),None,Z,(0,0,0),(1,0,0),True)
            self.joints[slide]["track"]=[dict(phase=t,value=0 if t in (0,360) else
                            7*(sin(phase+radians(t))-sin(phase))) for t in range(0,361,15)]
            yoke=self.pad("Yoke",0,z,x-2,x+2,22,7,3,GOLD,X)
            self.joint=None
            self.cut(yoke,[self.pad(None,0,z,x-3,x+3,18,4,1.8,axis=X)],"Sliding pin")
            self.joint=slide
            self.disc("Leaper",x,0,z+3.5,z+40,1.8,GOLD)
            h=z+40
            self.egg("Fish",x,0,h,18,9,13,c)
            self.egg("Fin",x,-8,h-1,5,2,5,MILK,-20)
            self.egg("Dorsal",x-4,0,h+10,5,3,6,SUN,-36)
            self.eye("Look",x+10,-6.8,h+3,3.1)
            self.egg("Lip",x+16,-2,h-3,2.2,3,2,RED)
            self.wave("Tailbeat",Z,(x-13,0,h),24,parent=slide,ratio=2)
            for j in (-1,1):
                self.egg("Fluke",x-20,0,h+4*j,5,3,9,c,-j*37)
        self.joint=None
        for x,y,z,r in [(-68,-10,35,8),(64,-10,32,6),(-23,10,32,9),(25,10,27,7)]:
            self.egg("Kelp",x,y,z,3,2,r*1.8,JADE,-15)
            self.egg("Kelp",x+4,y,z-1,3,2,r*1.3,LIME,18)
            self.stick("Root",(x,y,10),(x,y,z),1.4,JADE)
        for t in range(-60,61,15):
            self.disc("Porthole",t,20,-26,-25,5,GOLD,axis=Y)
            self.disc("Glass",t,20,-27,-26,4,TEAL,axis=Y)
            self.diameter("glass_diameter",8)

    def carousel(self):
        self.shot=((0,0,75),109,-71,11)
        self.base(66,PLUM)
        self.gear("Stationary ring",54,2,8,0,(0,0,15),TEAL,rim=6)
        self.drive("Sun",None,Z,ratios=(4,0,0))
        self.gear("Drive gear",18,2,8,8,(0,0,15),RED)
        carrier=self.drive("Carousel",None,Z,ratios=(1,0,0))
        for i,t in enumerate(angles(3)):
            x,y=36*cos(t),36*sin(t)
            self.joint=carrier
            self.disc("Planet pin",x,y,15,27,4.4,GOLD)
            self.drive(f"Planet {i+1}",carrier,Z,(x,y,0),(-3,0,0))
            self.gear("Planet gear",18,2,8,10,(x,y,15),SUN,phase=pi/18)
        self.joint=carrier
        self.disc("Platform",0,0,25,29,65,RED)
        self.disc("Balustrade",0,0,29,31,65,GOLD)
        self.disc("Parquet",0,0,31,32,64,MILK)
        self.disc("Center",0,0,32,109,15,TEAL)
        for h in (33,38,97,103):
            self.disc("Center band",0,0,h,h+3,17,GOLD)
        for i,t in enumerate(angles(12)):
            self.disc("Mirror post",14*cos(t),14*sin(t),41,97,2,GOLD)
        for i,t in enumerate(angles(6,-pi/2)):
            # Horse coordinates in a radial plane, nose along the tangent.
            def loc(u,v,h):
                return ((48+v)*cos(t)-u*sin(t),(48+v)*sin(t)+u*cos(t),h)
            def shape(name,u,v,h,r,y,z,c,lean=0):
                a=radians(lean)
                tilt=(-sin(a)*sin(t),sin(a)*cos(t),cos(a))
                major=(-cos(a)*sin(t),cos(a)*cos(t),-sin(a)) if r>=y else (cos(t),sin(t),0)
                keys=[dict(fraction=(1-cos(q*pi/8))/2,scale=10*sin(q*pi/8),twistDegrees=0)
                      for q in range(1,8)]
                self.ring(name,-z,z,max(r,y)/10,c,base=loc(u,v,h),axis=tilt,
                          profile="circle" if r==y else "ellipse",height=min(r,y)/5,up=major,controls=keys)
            self.joint=carrier
            x,y,_=loc(0,0,0)
            self.disc("Pole",x,y,32,110,1.7,GOLD)
            for z in (32,97):
                self.disc("Ferrule",x,y,z,z+6,3.4,RED)
                self.disc("Socket",x,y,z+2,z+4,3.7,GOLD)
            self.wave("Gallop "+str(i+1),Z,(0,0,0),9,True,carrier,2*(-1)**i)
            color=[MILK,SKY,PINK,SUN,MINT,CORAL][i]
            trim=[RED,PLUM,JADE,TEAL,BLUE,PLUM][i]
            shape("Pony",0,0,66,13,6,8,color)
            shape("Neck",9,0,73,5,5,10,color,20)
            shape("Mane",5,0,75,3,5,8,trim,19)
            shape("Head",13,0,80,6,5,6,color)
            shape("Muzzle",17,0,78,5,4,3.5,color)
            shape("Tail",-14,0,62,3,3,10,trim,30)
            shape("Saddle",0,0,69,6,6.6,6,trim)
            for j in (-1,1):
                shape("Eye",14,4.4*j,81,1.3,.85,1.6,INK)
                shape("Eye gleam",14.4,5*j,81.6,.4,.4,.4,WHITE)
                shape("Ear",10,2*j,85,1.8,1.5,4,color,-11)
                shape("Stud",0,j*6.5,69,1.5,.55,1.5,GOLD)
                for k in (-1,1):
                    u=k*13+j*3
                    self.stick("Leg",loc(k*7,j*3,64),loc(u,j*3,55),1.9,color)
                    shape("Hoof",u,j*3,55,2.6,2.3,2.5,TEAL)
        self.joint=carrier
        self.disc("Crown",0,0,104,113,68,PLUM)
        self.disc("Marquee",0,0,112,114,69,GOLD)
        self.disc("Cornice",0,0,103,105,68,GOLD)
        for i,t in enumerate(angles(24)):
            self.egg("Fringe",65*cos(t),65*sin(t),103,5,5,6,RED if i%2 else MILK)
            self.egg("Lamp",68*cos(t),68*sin(t),109,2,2,2,SUN)
        for i,t in enumerate(angles(12)):
            # Planar trapezoids keep each stripe flat and quick to regenerate.
            # The local Y axis points up the slope, towards the finial.
            mid=t+pi/12
            foot=69*cos(pi/12)
            length=hypot(63*cos(pi/12),26)
            z=63*cos(pi/12)/length
            a,b=69*sin(pi/12),6*sin(pi/12)
            self.ring("Awning",-.85,0,1,RED if i%2 else MILK,profile="polygon",
                      polygon=[(-a,0),(a,0),(b,length),(-b,length)],
                      base=(foot*cos(mid),foot*sin(mid),114),
                      up=(-sin(mid),cos(mid),0),axis=(26*cos(mid)/length,26*sin(mid)/length,z))
            self.stick("Rib",(69*cos(t),69*sin(t),114),(6*cos(t),6*sin(t),140),.8,GOLD)
        self.disc("Finial",0,0,139,143,8,GOLD)
        self.diameter("cap_diameter",16)
        self.egg("Beacon",0,0,148,6.5,6.5,8,TEAL)
        self.egg("Peak",0,0,156,3,3,3,GOLD)

METHODS = ["frog","butterfly","dino","bunny","elephant","locomotive","ocean","carousel"]


def filename(n):
    return f"{n} {NAMES[n]}.maccad"


def build(n):
    t=Toy(n)
    getattr(t,METHODS[n-308])()
    for i,body in enumerate(t.bodies,1):
        body["name"]=f"{i:03} · "+body["name"]
    return t.package()


def write(p,n):
    dest=p/filename(n)
    dest.mkdir(parents=True)
    (dest/"manifest.json").write_text(json.dumps(build(n),ensure_ascii=False))


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory",type=Path)
    parser.add_argument("--models",type=int,nargs="+",choices=NAMES,default=list(NAMES))
    args=parser.parse_args()
    for number in args.models:
        write(args.directory,number)

