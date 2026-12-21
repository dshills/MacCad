#!/usr/bin/env python3
"""Generate Breguet, a skeleton table clock with a five-globe orrery and lunar satellite."""
from math import cos, sin, radians, tau, pi, sqrt
from pathlib import Path
from uuid import UUID
import argparse
import json

import nautilus
from nautilus import X, Y, Z, angles, uid, gold, black, steel, chrome, bronze, copper
from regulator import Regulator, radial, gilt, lapis, blued, ruby, turquoise, wood, front

MODEL = "295 Breguet Astronomical Clock.maccad"
NS = UUID("d93aa5e4-d021-4269-b8b1-fc90f88075f0")
ivory, soleil, flute = "ceramicIvory", "polishedGold", "knurledBrass"
midnight = dict(hex="#081330", metallic=.26, roughness=.23, texture="polished")
ink = dict(hex="#081024", metallic=.22, roughness=.26)
wine = dict(hex="#9B113D", metallic=.48, roughness=.19, texture="polished")
blue = "cobaltMetallic"
dial = (0,165)
cage = (0,115)
luna = (0,215)


class Breguet(Regulator):
    def fixed(self, group):
        self.group, self.joint = group, None

    def globe(self, name, x, y, z, r, color):
        h = .993
        controls = [dict(fraction=(t/h+1)/2, scale=sqrt((1-t*t)/(1-h*h)), twistDegrees=0)
                    for t in (-.96,-.86,-.70,-.50,-.26,0,.26,.50,.70,.86,.96)]
        self.ring(name, z-r*h, z+r*h, r*sqrt(1-h*h), color, base=(x,y,0), controls=controls)

    def jewel(self, name, p, y, r, color=ruby):
        self.disk(name+" chaton", p, y-1.0, r, gold, d=1)
        self.disk(name+" shadow", p, y-1.35, .74*r, midnight, d=.35)
        self.disk(name+" cabochon", p, y-2.4, .48*r, color, d=1.05, endScale=1.36)

    def case(self):
        self.fixed("Walnut plinth")
        for j,a in enumerate(angles(4,pi/4),1):
            p=(130*cos(a),130*sin(a),0)
            for i,(z,h,r,c) in enumerate([(0,2,14,black),(2,4,15,gold),(6,6,11,wood),(12,3,16,bronze)]):
                self.ring(f"Foot {j} · {i+1}",z,z+h,r,c,base=p)
        for i,(z,h,r,c) in enumerate([(15,3,155,bronze),(18,6,163,wood),(24,3,164,soleil),(27,4,161,black),
                                      (31,13,158,wood),(44,2,159,gold),(46,3,152,wood),(49,2,150,midnight)]):
            self.ring(f"Plinth step {i+1}", z,z+h,r,c)
        self.ring("Plinth stringing",51,52,147,gilt,144)
        self.ring("Plinth reveal",51,51.7,136,gold,135)
        self.ring("Plinth mirror",51,52,109,midnight)
        self.ring("Compass rose",52,52.4,106,gold,105)
        for i,a in enumerate(angles(24)):
            for k,t in enumerate((a, a+pi/2)):
                x,y=120*cos(a),120*sin(a)
                w=9 if not k and i%3==0 else 5
                self.loft(f"Plinth star {i+1}.{k+1}",[(x+s*cos(t),y+s*sin(t),51.3) for s in (-w,w)],
                          1.5 if i%3==0 else .9,gilt)
        self.fixed("Colonnade")
        for j,(x,y) in enumerate([(x,y) for x in (-121,121) for y in (-58,58)],1):
            p=(x,y,0)
            for i,(z,t,r,c) in enumerate([(52,58,16,bronze),(58,61,17,gilt),(61,69,13,flute),
                                          (69,72,14,soleil),(72,77,11,black),(77,80,12,gilt),
                                          (80,250,8.4,bronze),(250,254,12,gilt),(254,259,11,black),
                                          (259,262,14,soleil),(262,269,13,flute),(269,273,17,gilt),
                                          (273,278,16,bronze)]):
                self.ring(f"Column {j} · {i+1}",z,t,r,c,base=p)
            for k,a in enumerate(angles(14),1):
                self.ring(f"Column {j} · rib {k}",80,250,1.3,gold,base=(x+9*cos(a),y+9*sin(a),0))
            for z in (83,247):
                self.ring(f"Column {j} · collar {z}",z-1,z+1,10.6,soleil,8.5,base=p)
        self.fixed("Crystal")
        # A curved rear crystal leaves the front open for setting, winding and inspection.
        self.sector("Rear crystal",52,278,143,141.5,"glass",arc=(-15,195))
        for i,a in enumerate((-15,195)):
            self.ring(f"Crystal stile {i+1}",52,278,2.2,gold,base=(142*cos(radians(a)),142*sin(radians(a)),0))
        self.fixed("Crown")
        for i,(z,t,r,c) in enumerate([(278,281,149,bronze),(281,283,153,soleil),(283,289,151,wood),
                                      (289,294,154,wood),(294,296,155,gilt),(296,300,148,midnight)]):
            self.ring(f"Cornice {i+1}",z,t,r,c,12)
        for i,r in enumerate([146,133,129,107,81,56,34]):
            self.ring(f"Orbit {i+1}",300,301,r,gold,r-(2 if not i else .65))
        for i,a in enumerate(angles(60)):
            self.loft(f"Ecliptic {i+1}",[(r*cos(a),r*sin(a),301) for r in (134 if i%5==0 else 139,144)],
                      2 if i%5==0 else 1,gilt if i%5==0 else ivory)
        for i,a in enumerate(angles(12,pi/12)):
            self.ring(f"Meridian {i+1}",300,301.3,2.45,ruby,base=(139*cos(a),139*sin(a),0))
            for k in range(4):
                t=a+k*pi/2
                x,y=118*cos(a),118*sin(a)
                radius=8 if not k%2 else 4
                self.loft(f"Wind rose {i+1}.{k+1}",[(x,y,301),(x+radius*cos(t),y+radius*sin(t),301)],
                          2.1,gilt,endScale=.08)

    def chapter(self):
        self.fixed("Enamel chapter")
        for i,(y,r,inner,c,d) in enumerate([
                (-50,110,99,bronze,19),(-54,109,106,gilt,4),(-53,106,103,midnight,3),(-56,103,101,gold,6),
                (-56,101,79,ivory,7),(-57,79,76,soleil,9),(-55,76,73,lapis,7),
                (-57,73,72,gold,9),(-56.5,99,98.4,bronze,.5),(-56.5,93,92.5,bronze,.5),
                (-56.5,81,80.5,bronze,.5)]):
            self.disk(f"Chapter ring {i+1}",dial,y,r,c,inner,d=d)
        for i,a in enumerate(angles(60)):
            self.rod(f"Minute {i+1}",radial(a,98,dial),radial(a,93.4 if i%5==0 else 95,dial),
                     -56.3,1.45 if i%5==0 else .70,ink)
            self.disk(f"Bezel pearl {i+1}",radial(a,104.5,dial),-54.2,1,gilt,d=1.2,endScale=1.2)
        for i,s in enumerate(("XII","I","II","III","IIII","V","VI","VII","VIII","IX","X","XI")):
            a=i*pi/6
            self.jewel("Hour "+s,radial(a+pi/12,104.5,dial),-54,2.8)
            u=-sum(3.5 if c=="I" else 7.5 for c in s)/2
            def mark(x,z):
                return radial(a,86.8+z,dial,x+u)
            for j,c in enumerate(s):
                w=3.5 if c=="I" else 7.5
                strokes={"I":[(1.75,1.75)],"V":[(.8,3.75),(6.7,3.75)],"X":[(.7,6.8),(6.8,.7)]}[c]
                for k,(start,end) in enumerate(strokes):
                    self.rod(f"Roman {s} · {j+1}.{k+1}",mark(start,4.65),mark(end,-4.65),-56.4,1.56 if not k else .8,ink)
                for t in (-1,1):
                    self.rod(f"Serif {s} · {j+1}.{t}",mark(.25,t*4.45),mark(w-.25,t*4.45),-56.4,.55,ink)
                u+=w
        for i,a in enumerate(angles(4,pi/4)):
            self.rod(f"Case pillar {i+1}",radial(a,101,dial),radial(a,113,dial),-39,8,gold)
        self.fixed("Hands")
        for name,y,angle,length,w,ratio in [("Hour",-63,-55,71,3.9,1/720),("Minute",-67,60,96,2.9,1/60)]:
            self.mount(name,dial,ratio)
            a=radians(angle)
            eye=radial(a,length*.75,dial)
            self.rod(name+" shaft",radial(a,-12,dial),radial(a,length*.75-1.8*w,dial),y,w,blue)
            self.rod(name+" inlay",radial(a,9,dial),radial(a,length*.75-2*w,dial),y-.48*w,.67,gilt)
            self.disk(name+" moon",eye,y-w/2,w*2,blue,w*1.15,d=w)
            self.rod(name+" lancet",radial(a,length*.75+1.8*w,dial),radial(a,length,dial),y,w,blue,endScale=.07)
            self.disk(name+" socket",dial,y-2,6,blue,d=4)
            self.disk(name+" ferrule",eye,y-w/2-.1,w*1.29,gilt,w*1.15,d=.33)
        self.jewel("Hand arbor",dial,-69,5)
        self.joint=None

    def wheel(self,name,p,y,n,m,color,phase=0,bore=4.4):
        self.gear(name,n,m,3.6,bore,(p[0],y,p[1]),color,(pi/2,0,0),phase)
        feature=self.features[-2]
        params=feature["parameters"]
        params.update(toothThinning=.08,pressureAngleRadians=radians(25))
        if n>=36:
            params["spokes"]=dict(count=5,width=2,innerDiameter=14,outerDiameter=(n-2.5)*m-5,
                                  cornerRadius=.7,angle=phase)
            feature["expressions"]=[dict(field=dict(gearSpokeCount={}),formula=dict(
                lengthUnit="mm",parameterBindings={"wheel_spokes":uid("wheel_spokes")},text="wheel_spokes"))]
        return feature

    def train(self):
        self.fixed("Going train")
        # Four parallel shafts in XZ. Pitches of 45, 50 and 45 mm give a
        # 5 × 4 × 3 train from the minute arbor to the one-minute carriage.
        for i,(p,y,n,m,ratio) in enumerate([
                (dial,18,60,1.25,1/60), ((45,165),8,48,5/3,-1/12),
                ((45,115),-2,36,1.25,1/3), (cage,-12,30,1,1)]):
            name=("Centre","Third","Fourth","Carriage")[i]
            self.mount(name,p,ratio)
            self.wheel(name+" wheel",p,y,n,m,gold if i%2==0 else bronze)
            if i:
                self.wheel(name+" pinion",p,y+10,12,(1.25,5/3,1.25)[i-1],steel,pi/12 if i<3 else 0)
            self.disk(name+" arbor",p,(-67 if i==0 else -40),2.2,chrome,d=(115 if i==0 else 88))
            self.disk(name+" hub",p,y-5,5.7,gilt,2.2,d=1.4)
            self.disk(name+" collet",p,y-6.3,4,steel,2.2,d=1.3)
            if i==0:
                self.wheel("Centre return",p,-3,12,1.5,chrome,pi/12)
        # A 12-tooth idler restores clockwise rotation. Its 30 + 15 mm
        # centres span exactly the fourth arbor to carriage separation.
        self.mount("Reverser",(15,115),-1)
        self.wheel("Reversing pinion",(15,115),-2,12,1.25,steel,pi/12)
        self.disk("Idler pin",(15,115),-6,2.2,chrome,d=52)
        self.fixed("Motion work")
        self.mount("Intermediate",(-45,165),-1/240)
        self.wheel("Reduction wheel",(-45,165),-3,48,1.5,gold)
        self.wheel("Hour pinion",(-45,165),-21,16,45/32,chrome,pi/16)
        self.disk("Intermediate arbor",(-45,165),-41,2.2,chrome,d=90)
        self.mount("Hour sleeve",dial,1/720)
        self.wheel("Hour wheel",dial,-21,48,45/32,bronze,bore=7)
        self.disk("Hollow hour cannon",dial,-62,3.5,gold,2.3,d=41)
        self.fixed("Barrel")
        winding=(-45,115)
        # A display arbor turns the spring and barrel as a unit.
        self.mount("Winder",winding,-1/2)
        self.wheel("Ratchet",winding,-12,60,1,gold,pi/60)
        self.disk("Winding shaft",winding,-41,2.2,chrome,d=90)
        self.disk("Spring drum",winding,-31,22.3,bronze,20,d=14)
        self.disk("Drum rim",winding,-32,22.5,gilt,20,d=1)
        self.disk("Mainspring post",winding,-32,4,gold,2.2,d=15)
        for i in range(5):
            points=[]
            for j in range(21):
                t=i+j/20
                x,z=radial(tau*t,4.5+2.95*t,winding)
                points.append((x,-27,z))
            self.loft(f"Spring turn {i+1}",points,1.34,chrome)
        self.disk("Key boss",winding,-45,6,gilt,d=5)
        self.disk("Key hub",winding,-47,4,blue,d=2)
        for s in (-1,1):
            self.disk(f"Winding bow {s}",(winding[0]+s*8,winding[1]),-44,5.2,gold,3.5,d=3)
        self.fixed("Bridges")
        for i,p in enumerate(((-45,115),(-45,165),dial,(45,165),(45,115),cage)):
            for j,y in enumerate((-36,43)):
                self.disk(f"Bearing {i+1}.{j+1}",p,y,6.8,bronze,3.65 if p==dial and not j else 2.25,d=3)
                if i in (0,2,5) and not j:continue
                self.jewel(f"Pivot {i+1}.{j+1}",p,y if not j else 48,5.2,blue if i%2 else ruby)
        for i,(a,b) in enumerate([((-45,115),(-75,138)),((-45,165),(-75,192)),(dial,(-45,165)),
                                  (dial,(45,165)),((45,165),(75,192)),((45,115),(75,138)),(cage,(0,83))]):
            for j,y in enumerate((-35,44)):
                self.rod(f"Bridge {i+1}.{j+1}",a,b,y,5.4,bronze)
                self.rod(f"Stripe {i+1}.{j+1}",a,b,y-2.5,1,gilt)
        self.disk("Movement frame",dial,42,101,gold,74,d=5)
        self.disk("Rear plate",dial,47,104,lapis,72,d=4)
        for i,a in enumerate(angles(8,pi/8)):
            p=radial(a,91,dial)
            self.disk(f"Spacer {i+1}",p,-31,4,gold,d=73)
            self.disk(f"Nut {i+1}",p,51,7,flute,d=4)
            self.disk(f"Head {i+1}",p,55,4,blue,d=2)
        for x in (-1,1):
            for y in (-36,46):
                self.rod(f"Dial pedestal {x} · {y}",(x*31,52),(x*31,71),y,14,gold)
                self.rod(f"Dial hanger {x} · {y}",(x*31,259),(x*31,278),y,14,gold)

    def escapement(self):
        self.fixed("Tourbillon")
        self.disk("Tourbillon bezel",cage,-58,29,gold,26,d=10)
        self.disk("Seconds chapter",cage,-59,28.8,midnight,24,d=2)
        for i,a in enumerate(angles(60)):
            self.rod(f"Second {i+1}",radial(a,28,cage),radial(a,25 if not i%5 else 26.5,cage),
                     -59,.98 if not i%5 else .57,ivory)
        self.disk("Seconds fillet",cage,-59.35,24.5,gilt,23.8,d=3)
        carrier=self.drive("Flying carriage",None,Y,(0,0,115),(1,0,0))
        self.disk("Carriage rim",cage,-43,22,gold,20,d=4)
        self.disk("Carriage axle",cage,-55,2.2,chrome,d=15)
        for i,a in enumerate(angles(3)):
            p=radial(a,21,cage)
            self.rod(f"Carriage arm {i+1}",p,cage,-41,3,bronze)
            self.disk(f"Carriage pillar {i+1}",p,-55,1.6,chrome,d=12)
            self.rod(f"Lyre bridge {i+1}",p,cage,-55,2.4,gilt)
            self.jewel(f"Carriage jewel {i+1}",p,-56,2.4,blue)
        self.jewel("Escapement",cage,-56.5,4)
        self.rod("Second pointer",(0,135),(0,142),-60,1.8,wine,endScale=.18)
        self.disk("Pointer stem",(0,136),-60,1.1,ruby,d=2)
        self.drive("Balance",carrier,Y,(0,0,115),(6,0,0))
        self.joints[-1]["swing"]=112
        self.disk("Balance wheel",cage,-52,18,copper,16,d=4)
        self.disk("Balance hub",cage,-52,4,chrome,2.2,d=4)
        for i,a in enumerate(angles(10)):
            p=radial(a,17,cage)
            self.disk(f"Timing screw {i+1}",p,-53,1.1,gilt,d=1)
            if not i%5:self.rod(f"Balance spoke {i+1}",p,radial(a,4,cage),-50,2.8,gold)
        self.joint=carrier
        for i in range(3):
            points=[]
            for j in range(21):
                t=i+j/20
                x,z=radial(tau*t,3+4*t,cage)
                points.append((x,-46,z))
            self.loft(f"Hairspring {i+1}",points,.83,blued)
        self.joint=None

    def moon(self):
        self.fixed("Moon phase")
        self.disk("Lunar bezel",luna,-54,22.5,gold,20,d=9)
        self.disk("Moon surround",luna,-55,21.6,bronze,19.5,d=1)
        self.drive("Lunation",None,Y,(0,0,luna[1]),(1/8,1,0))
        self.disk("Night sky",luna,-54,19.4,midnight,d=3)
        for i,s in enumerate((-1,1)):
            self.disk(f"Moon {i+1}",(0,luna[1]+10*s),-55,7.7,ivory,d=1)
            for k,a in enumerate(angles(6)):
                x,z=radial(a*.25+.92,16.7 if k%2==0 else 13.5,luna)
                self.disk(f"Star {i+1}.{k+1}",(x*s,luna[1]+s*(z-luna[1])),-55,.75,gilt,d=1)
        for i,a in enumerate(angles(10)):
            self.disk(f"Star pin {i+1}",radial(a,18.3,luna),-55,.6,ivory,d=1)
        self.joint=None
        # Two semicircular scallops hide the lunar disks as they rotate.
        for s in (-1,1):
            p=(s*9.8,luna[1])
            self.disk(f"Horizon {s}",p,-56,9.8,blued,d=1)
            self.disk(f"Horizon bead {s}",p,-56.4,9.8,gilt,9.25,d=.4)
        self.disk("Moon mask",luna,-56,19.6,lapis,d=1,profile="polygon",up=X,
                  polygon=[(19.6*cos(i*pi/30),19.6*sin(i*pi/30)) for i in range(31)])
        self.disk("Lunar pin",luna,-57,1.8,gilt,d=1.5)
        for i,a in enumerate(angles(11,pi/2)):
            a=pi/2+(a-pi/2)*.5
            self.rod(f"Phase graduation {i+1}",radial(a,14.5,luna),radial(a,18,luna),-56.25,.68,ivory)
        self.disk("Lunar pivot",luna,-51,3.2,chrome,d=94)
        for i,s in enumerate((-1,1)):
            self.rod(f"Moon bridge {i+1}",luna,(s*39,235),-42,3.7,gold)

    def orrery(self):
        self.fixed("Orrery")
        start=len(self.features)
        self.ring("Sun staff",276,373,4,chrome)
        for i,(z,t,r,c) in enumerate([(300,304,27,bronze),(304,308,23,flute),(308,311,20,gilt),
                                      (311,314,18,midnight),(348,351,12,gilt),(351,355,10,flute)]):
            self.ring(f"Sun boss {i+1}",z,t,r,c,4)
        self.globe("Sun",0,0,374,21,soleil)
        self.ring("Solar equator",373,375,21.7,gold,20)
        self.ring("Solar cap",394,397,5,bronze)
        self.globe("Crown jewel",0,0,398,3,ruby)
        for i,(name,r,angle,size,c,ratio) in enumerate([
                ("Mars",133,22,7,wine,.532),("Earth",97,158,11,blue,1),("Venus",62,-28,9,turquoise,1.626),
                ("Mercury",38,236,6,"turnedAluminum",4.15)]):
            z=316+i*8
            top=372-i*6
            a=radians(angle)
            x,y=r*cos(a),r*sin(a)
            self.drive(name,None,Z,ratios=(ratio/4,0,ratio))
            self.ring(name+" cannon",z-2.5,z+2.5,16-i*1.35,gold,4)
            self.ring(name+" band",z-1,z+1,16.4-i*1.35,lapis,16-i*1.35)
            self.loft(name+" arm",[(11*cos(a),11*sin(a),z),(x,y,z)],5,bronze)
            self.ring(name+" ring",z-.7,z+.7,r,gilt,r-1.4)
            for k,(p,q,s,finish) in enumerate([(z-4,z+4,5,gold),(z+4,top-size,2,chrome),(top-size-4,top-size,4,gold)]):
                self.ring(f"{name} post {k+1}",p,q,s,finish,base=(x,y,0))
            self.globe(name,x,y,top,size,c)
            self.ring(name+" equator",top-.45,top+.45,size+.3,gilt,size-.3,base=(x,y,0))
            self.ring(name+" pole",top+size-.3,top+size+1.5,2,gilt,base=(x,y,0))
            if name=="Earth":
                self.drive("Satellite",self.joint,Z,(x,y,0),(2.72,0,0))
                self.ring("Lunar orbit",top-16,top-15,20,gilt,19,base=(x,y,0))
                self.loft("Lunar carrier",[(x,y,top-15.5),(x-20,y,top-15.5)],1.5,gilt)
                self.ring("Lunar spindle",top-16,top,1,gold,base=(x-20,y,0))
                self.globe("Satellite",x-20,y,top,4,ivory)
        self.joint=None

        # Lift the four planetary displays and the Sun together. Each
        # post grows from its own arm, so the carrier planes stay fixed.
        for feature in self.features[start:]:
            path=feature["parameters"].get("path")
            if not path:
                continue
            for i,station in enumerate(path["_0"]["stations"]):
                z=station["point"][2]
                name=feature["name"].split(" · ")[0]
                if (name.startswith("Sun boss") or name.endswith(("arm","band","ring","cannon")) or
                    (name.endswith("post 1")) or (i==0 and (name.endswith("post 2") or name=="Sun staff"))):
                    continue
                feature.setdefault("expressions",[]).append(dict(
                    field=dict(stationCoordinate={"_0":i+1,"_1":2}),
                    formula=dict(text=f"{z-74:.9f} mm + sky_height",lengthUnit="mm",
                                 parameterBindings={"sky_height":uid("sky_height")})))

    def views(self):
        studio=super().views()[0]["pose"]["studio"]
        studio.update(gradientStart="#060A15",gradientEnd="#263B52",exposure=.55,
                      showsGroundShadow=True,lightRotation=25,occlusionRadiusMM=6)
        def shot(name,center,h,yaw,pitch,**options):
            return dict(name=name,id=uid(name),pose=dict(center=center,radius=350,scale=h/(350*1.14),
                        yaw=radians(yaw),pitch=radians(pitch),projection="perspective",studio={**studio,**options}))
        return [shot("Breguet",[0,0,189],246,-74,9),
                shot("Chapter",[0,-46,165],128,-90,0),
                shot("Tourbillon",[0,-50,115],36,-78,11),
                shot("Orrery",[0,0,324],124,-71,32),
                shot("Mainspring",[-31,-34,135],58,-116,11),
                shot("Rear train",[0,26,165],119,105,6),
                shot("Atelier",[0,-36,231],415,-49,19,explodedPercent=100)]

    def construct(self):
        self.case()
        self.chapter()
        self.train()
        self.escapement()
        self.moon()
        self.orrery()
        self.explode={"Walnut plinth":((0,0,-1),107),"Crystal":(Y,178),"Colonnade":(Y,80),"Crown":(Z,76),
                      "Hands":(front,301),"Moon phase":(front,190),"Tourbillon":(front,190),
                      "Enamel chapter":(front,237),"Bridges":(Y,40),"Motion work":(Y,113),
                      "Orrery":(Z,173),"Going train":(front,50),"Barrel":(front,111)}
        model=self.package()
        def cid(group):
            return uid("component · "+group)
        model["components"]=[dict(id=cid(k),name=k) for k in ["Root"]+list(self.groups)]
        owners={bid:cid(name) for name,ids in self.groups.items() for bid in ids}
        for i,f in enumerate(self.features):
            if f["outputs"]:
                owner=owners[f["outputs"][0]["bodyId"]]
                f["componentId"]=owner
                if i and not self.features[i-1]["outputs"]:
                    self.features[i-1]["componentId"]=owner
        model.update(documentId=str(NS),parameterIdentities={k:uid(k) for k in ("wheel_spokes","sky_height")},
                     parameters=[dict(name="wheel_spokes",kind="number",formula=dict(text="5",lengthUnit="mm")),
                                 dict(name="sky_height",kind="length",formula=dict(text="74 mm",lengthUnit="mm"))])
        model["configurations"]=[]
        for label,count,height,finish in (("Versailles",5,74,wood),("Observatoire",7,96,"mahogany")):
            options=[dict(kind="finish",target=b["id"],value=finish) for b in self.bodies if b["appearance"]==wood]
            overrides=[dict(parameterId=uid(k),parameterName=k,bindings={},formula=dict(text=v,lengthUnit="mm"))
                       for k,v in (("wheel_spokes",str(count)),("sky_height",f"{height} mm"))]
            model["configurations"].append(dict(id=uid(label),name=label,overrides=overrides,options=options))
        return model


if __name__=="__main__":
    arg=argparse.ArgumentParser(description=__doc__)
    arg.add_argument("output",type=Path)
    out=arg.parse_args().output
    nautilus.NAMESPACE=NS
    model=Breguet().construct()
    out.mkdir()
    (out/"manifest.json").write_text(json.dumps(model,ensure_ascii=False,separators=(",",":"),sort_keys=True)+"\n")
    print(len(model["bodies"]), "bodies",len(model["features"]),"features")
