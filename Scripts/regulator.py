#!/usr/bin/env python3
"""Build an editable astronomical regulator with a brass movement and a walnut longcase."""
from math import pi, sin, cos, radians, tau
from pathlib import Path
from uuid import UUID
import json
import sys
import nautilus
from nautilus import (Nautilus, X, Y, Z, uid, angles, gold, amber, bronze, steel, silver, chrome,
                      copper, black, red, dark)

NS = UUID("f9cf9812-304d-4bba-8949-aa76cb653d1b")
ivory, ruby, wood, patina = "pearlWhite", "garnetMetallic", "walnut", "agedBrass"
lapis = dict(hex="#07244C", metallic=.52, roughness=.23, texture="metallicFlake")
turquoise = dict(hex="#087B83", metallic=.68, roughness=.25, texture="polished")
gilt = dict(hex="#FFD170", metallic=.74, roughness=.235, texture="polished")
blued = dict(hex="#0F4EAB", metallic=.7, roughness=.22, texture="polished")
front = (0,-1,0)


def radial(a, r, origin=(0,0), across=0):
    x, z = origin
    return x+r*sin(a)+across*cos(a), z+r*cos(a)-across*sin(a)


class Regulator(Nautilus):
    def disk(self, name, center, y, r, color, inner=0, d=2, **kw):
        self.ring(name,y,y+d,r,color,inner,Y,(center[0],0,center[1]),**kw)

    def rod(self,name,p,q,y,w,color,**opts):
        self.loft(name,[(p[0],y,p[1]),(q[0],y,q[1])],w,color,**opts)

    def box(self,name,x,y,z,w,d,h,c):
        self.loft(name,[(x,y,z),(x,y,z+h)],w,c,profile="rectangle",height=d,up=X)

    def mount(self,name,p,ratio=0,swing=None,indicator=None):
        self.drive(name,None,Y,(p[0],0,p[1]),(ratio,0,0))
        if swing:self.joints[-1]["swing"]=swing
        if indicator:self.joints[-1]["indicator"]=indicator

    def gem(self, name, p, y, r):
        self.disk(name+" setting",p,y,r,gold,d=3)
        self.disk(name+" jewel",p,y-2,r*.57,ruby,d=2,endScale=1.25)

    def scales(self,name,p,r,n,y,period=5,length=7):
        for i,a in enumerate(angles(n)):
            major=i%period==0
            self.rod(f"{name} {i+1}",radial(a,r,p),radial(a,r-length*(1.48 if major else 1),p),
                     y,length*(.37 if major else .19),gilt if major else ivory)

    def numerals(self):
        for i,text in enumerate("XII I II III IV V VI VII VIII IX X XI".split()):
            a=tau*i/12
            width=sum(7 if ch=="I" else 17 for ch in text)
            u=-width/2
            for j,ch in enumerate(text):
                w=7 if ch=="I" else 17
                c=u+w/2
                strokes={"I":[(0,0)],"V":[(-7,0),(7,0)],"X":[(-7,7),(7,-7)]}[ch]
                for k,(start,end) in enumerate(strokes):
                    self.rod(f"Roman {text} · {j+1}.{k+1}",radial(a,220,across=c+start),
                             radial(a,195,across=c+end),-88,3.6 if k==0 else 2.2,gilt)
                u+=w

    def chapter(self):
        self.group="Chapter"
        for title,y,r,inner,c,d in [
            ("Engine turned bezel",-73,271,250,bronze,40),("Outer fillet",-80,268,262,gilt,7),
            ("Ebony bead",-78,261,256,black,5),("Gold lip",-82,255,250,gold,9),
            ("Midnight enamel",-85,250,183,lapis,15),("Outer hairline",-86,247,245,gilt,1),
            ("Minute hairline",-86,226,225,bronze,1),("Inner hairline",-86,190,188,gilt,1),
            ("Pierced inner band",-87,184,179,gold,17),("Rehaut",-82,179,176,turquoise,12)]:
            self.disk(title,(0,0),y,r,c,inner,d=d)
        for i,r in enumerate([172,162,128]):
            self.disk(f"Celestial orbit {i+1}",(0,0),40,r,gold,r-1.3,d=2)
        for i,a in enumerate(angles(48)):
            p=radial(a,167)
            self.disk(f"Zodiac pearl {i+1}",p,38,1.8 if i%4 else 3.6,gilt,d=4)
        for i,a in enumerate(angles(12,pi/12)):
            for j,b in enumerate((a,a+pi/2)):
                p=radial(a,149)
                self.rod(f"Meridian star {i+1}.{j}",radial(b,-7+j*3,p),radial(b,7-j*3,p),39,2,gilt)
        self.scales("Minute",(0,0),242,60,-87,length=10)
        self.numerals()
        for i,a in enumerate(angles(12,pi/12)):
            self.gem(f"Bezel {i+1}",radial(a,258),-81,5)
            self.disk(f"Half hour {i+1}",radial(a,207),-87,2.3,gold)
        for i,a in enumerate(angles(60)):
            self.disk(f"Pearl {i+1}",radial(a,264.8),-82,2.3,gilt)

    def hand(self,name,p,y,a,length,w,c):
        self.rod(name+" stem",radial(a,-length*.18,p),radial(a,length*.74,p),y,w,c)
        self.rod(name+" lancet",radial(a,length*.73,p),radial(a,length,p),y,w*1.5,c,endScale=.08)
        if length>80:
            self.disk(name+" eye",radial(a,length*.68,p),y-w*.55,w*1.6,c,w*.81,d=w*1.1)
            self.disk(name+" counterpoise",radial(a,-length*.19,p),y-w*.54,w*1.2,c,d=w*1.08)
            self.rod(name+" inlay",radial(a,18,p),radial(a,length*.56,p),y-w*.48,w*.24,gilt)
        self.disk(name+" sleeve",p,y-w*.65,w*1.75,gold,d=w*1.3)

    def registers(self):
        self.group="Calendar"
        for name,p,r,count,indicator in [
            ("Perpetual date",(-110,-24),47,31,"day"),("Month",(110,-24),47,12,"month"),
            ("Equation of time",(0,-115),46,72,"equation"),("Four year",(0,-56),18,4,"leap")]:
            self.disk(name+" cup",p,-78,r,gold,d=10)
            self.disk(name+" enamel",p,-80,r-3,lapis,d=2)
            self.disk(name+" track",p,-81,r*.64,gilt,r*.61,d=1)
            if indicator=="equation":
                for k in range(-16,17):
                    a=radians(k*5)
                    self.rod(f"Solar correction {k:+}",radial(a,40,p),radial(a,32 if k%4==0 else 36,p),
                             -81,1.7 if k%4==0 else 1.1,gilt if k<=0 else ivory)
                for k in (-1,1):
                    self.rod(f"Rate sign {k}",(k*23-4,-127),(k*23+4,-127),-81,2,gilt)
                self.rod("Fast",(23,-131),(23,-123),-81,2,gilt)
            else:
                self.scales(name,p,r-5,count,-81,3 if count==12 else 5,length=r*.12)
            self.disk(name+" index",radial(0,r-4,p),-84,2.3,ruby,d=3)
            self.mount(name,p,indicator=indicator)
            self.hand(name,p,-85,0,r*.81,r*.076,ivory)
            self.gem(name,p,-90,r*.132)
            self.joint=None
        moon=(0,105)
        self.disk("Lunation bezel",moon,-72,61,bronze,d=12)
        self.disk("Lapis sky",moon,-76,58,lapis,d=4)
        self.disk("Ecliptic",moon,-78,39,gold,38,d=2)
        self.scales("Lunar age",moon,55,30,-78,length=5)
        for i,a in enumerate(angles(15)):
            p=radial(a,26+(i*13)%21,moon)
            for j,b in enumerate((0,pi/2)):
                self.rod(f"Star {i+1}.{j}",radial(b,-3+j,p),radial(b,3-j,p),-78,1.3,gilt)
        for i,a in enumerate(angles(16)):
            self.rod(f"Sunburst {i+1}",radial(a,13,moon),radial(a,23-i%2*5,moon),-81,3,gold,endScale=.11)
        self.disk("Sol",moon,-86,12,amber,d=8,endScale=1.27)
        self.mount("Synodic month",moon,indicator="moon")
        self.disk("Luna",radial(0,38,moon),-83,10,ivory,d=4)
        self.disk("Lunar shadow",radial(0,38,moon,4),-84,8,blued,d=1)
        self.joint=None
        self.group="Hands"
        for name,y,deg,length,w,c,gain in [("Hour",-102,-55,142,10,gilt,1/4320),
                                            ("Minute",-117,60,223,7,silver,1/360),
                                            ("Sweep",-128,158,238,2.6,red,1/6)]:
            self.mount(name,(0,0),gain)
            if name=="Sweep": self.joints[-1]["stepDegrees"]=6
            self.hand(name,(0,0),y,radians(deg),length,w,c)
        self.joint=None
        self.gem("Cannon pinion",(0,0),-135,13)

    def train(self):
        self.group="Going train"
        # Consecutive pitch distances are 90, 60 and 48 mm. A minute arbor
        # drives the sweep through a 5 x 4 x 3 compound train.
        def wheel(name,p,y,n,m,c,phase=0):
            self.gear(name,n,m,5,8,(p[0],y,p[1]),c,(pi/2,0,0),phase)
            params=self.features[-2]["parameters"]
            params["toothThinning"]=.12
            params["pressureAngleRadians"]=radians(25)
            if n>=30:
                params["spokes"]=dict(count=6,width=3.5,innerDiameter=22,
                                      outerDiameter=(n-2.5)*m-7,cornerRadius=1.3,angle=phase)
        for i,(p,y,ratio,n,m,c) in enumerate([
            ((0,0),14,1/360,60,2.5,gold), ((90,0),3,-5/360,48,2,bronze),
            ((90,60),-8,20/360,36,2,gold), ((42,60),-19,-1/6,30,2,silver),
            ((-89,47),9,-.05,54,2.5,bronze), ((-106,-51),-3,.1,40,2,gold),
            ((-40,-100),-15,-.125,44,2.5,gold), ((50,-97),-4,.2,40,2.25,bronze),
            ((0,114),26,.066,48,2,gold), ((-24,14),35,-.03,58,3.6,patina)]):
            label=f"Arbor {i+1}"
            self.mount(label,p,ratio)
            if i<4: self.joints[-1]["stepDegrees"]=abs(ratio)*36
            wheel(label+" wheel",p,y,n,m,c)
            if i in (1,2,3):
                wheel(label+" pinion",p,y+11,12,2.5 if i==1 else 2,steel,pi/12)
            self.disk(label+" spindle",p,-49,4,steel,d=113)
            self.disk(label+" boss",p,y-8,9,gilt,4,d=3)
            self.disk(label+" collet",p,y-10,6.5,steel,4,d=2)
            self.joint=None
            self.disk(label+" pivot",p,-47,11,bronze,d=6)
            self.gem(label,p,-50,7)
        for i,(a,b) in enumerate([((-150,95),(-89,47)),((-89,47),(0,0)),((0,0),(90,0)),
                                   ((90,0),(172,31)),((90,0),(90,60)),((90,60),(123,132)),
                                   ((-106,-51),(-40,-100)),((-40,-100),(-49,-176)),
                                   ((50,-97),(130,-126)),((-24,14),(-106,-51))]):
            self.rod(f"Bridge {i+1}",a,b,-38,12,bronze)
            self.rod(f"Bridge {i+1} lining",a,b,-44,2.5,gilt)
        self.mount("Gravity escapement anchor",(42,113),-5,swing=5)
        for i,s in enumerate((-1,1)):
            self.rod(f"Gravity arm {i+1}",(42,113),(42+s*36,83),-31,6,gilt)
            self.rod(f"Ruby pallet {i+1}",(42+s*36,83),(42+s*26,71),-31,5,ruby)
        self.gem("Anchor",(42,113),-37,8)
        self.joint=None

    def pendulum(self):
        self.group="Pendulum"
        self.mount("Gridiron suspension",(0,-160),5,swing=4)
        start=len(self.features)
        z=-1140
        for i,x in enumerate(range(-40,41,10)):
            self.rod(f"Gridiron {i+1}",(x,-215),(x,z+42),0,6,gold if i%2 else chrome)
        for i,h in enumerate((-213,-254,-490,-815,z+85)):
            self.rod(f"Gridiron clamp {i+1}",(-50,h),(50,h),-3,13,bronze)
        self.rod("Suspension",(0,-160),(0,-213),0,14,steel)
        for i,(r,y,d,c) in enumerate([(135,-27,54,bronze),(131,-32,5,gilt),(125,-39,7,gold),
                                       (117,-43,4,lapis),(108,-47,4,gold),(94,-51,4,bronze),
                                       (86,-54,3,gilt),(39,-58,4,turquoise),(28,-63,5,gold)]):
            self.disk(f"Bob {i+1}",(0,z),y,r,c,d=d)
        self.gem("Bob",(0,z),-66,17)
        for i,a in enumerate(angles(24)):
            self.rod(f"Compass rose {i+1}",radial(a,41,(0,z)),radial(a,82-i%2*14,(0,z)),-56,5,gold,endScale=.1)
        self.ring("Regulator screw",z-179,z-135,6,steel)
        self.ring("Rating nut",z-166,z-147,22,"knurledBrass")
        for feature in self.features[start:]:
            path=feature["parameters"].get("path")
            if not path: continue
            for index,point in enumerate(path["_0"]["stations"]):
                h=point["point"][2]
                if h<-950:
                    expr=f"{h-z-160:.6f} mm - pendulum_drop"
                    feature.setdefault("expressions",[]).append(dict(
                        field=dict(stationCoordinate={"_0":index+1,"_1":2}),
                        formula=dict(text=expr,lengthUnit="mm")))
        self.joint=None
        self.group="Weights"
        for i,(x,h) in enumerate([(-155,-809),(155,-655)]):
            self.drive(f"Barrel {i+1}",None,Z,ratios=(-.00001,0,0),slide=True)
            for j,(offset,r,d,c) in enumerate([(0,37,258,gold),(9,39,9,bronze),(19,39,3,steel),
                       (239,39,8,bronze),(233,39,3,steel),(258,23,15,patina),(-12,23,12,bronze)]):
                self.ring(f"Weight {i+1}.{j+1}",h+offset,h+offset+d,r,c,base=(x,10,0))
            self.disk(f"Sheave {i+1}",(x,h+296),-3,25,bronze,d=26)
            self.gem(f"Sheave {i+1}",(x,h+296),-6,11)
            self.joint=None
            for side in (-1,1):
                self.ring(f"Cord {i+1}.{side}",h+296,-201,1.6,patina,base=(x+side*24,10,0))

    def casework(self):
        self.group="Walnut case"
        self.box("Bookmatched back",0,101,-1460,426,37,1230,wood)
        self.box("Velvet",0,79,-1394,408,7,1120,dark)
        for h,w,d,t,c in [(-1550,611,402,33,wood),(-1517,590,380,8,gold),(-1509,570,360,65,wood),
                          (-1444,564,350,6,bronze),(-1438,540,335,32,wood),(-1406,505,309,6,gold),
                          (-335,515,309,11,gold),(-324,580,336,34,wood),(-290,666,360,10,bronze),
                          (-280,690,380,15,wood),(-265,650,354,7,gilt)]:
            self.box(f"Cornice {h}",0,0,h,w,d,t,c)
        for side in (-1,1):
            for x,z,h,r in [(side*226,-1400,1065,20),(side*307,-258,502,26)]:
                p=(x,-103,0)
                self.ring(f"Column {x}",z,z+h,r,wood,base=p)
                for j,a in enumerate(angles(12)):
                    self.ring(f"Flute {x}.{j}",z+43,z+h-43,1.8,gilt,base=(x+r*sin(a),-103+r*cos(a),0))
                for j,(off,k,t,c) in enumerate([(0,1.5,11,bronze),(11,1.3,14,gold),(25,1.12,15,black),
                                                (40,1.19,3,gold),(h-43,1.18,4,gold),(h-39,1.17,16,black),
                                                (h-23,1.36,13,bronze),(h-10,1.5,10,gilt)]):
                    self.ring(f"Capital {x}.{j}",z+off,z+off+t,r*k,c,base=p)
            self.box(f"Return {side}",side*225,32,-1400,34,205,1065,wood)
            self.box(f"Sidelight {side}",side*200,-84,-1393,9,9,1050,bronze)
            self.box(f"Spandrel {side}",side*275,42,-258,107,183,500,wood)
        self.disk("Arch",(0,0),49,320,wood,d=89)
        self.disk("Rear plate",(0,0),42,259,dark,d=7)
        for i,(r,t,y,c) in enumerate([(309,12,-43,wood),(296,4,-44,gold),(288,13,-46,wood),(274,3,-49,patina)]):
            self.disk(f"Archivolt {i}",(0,0),y,r,c,r-t,d=50-y)
        for i,(x,h) in enumerate([(-307,244),(307,244),(0,319)]):
            for j,(offset,r,d,k,c) in enumerate([(0,29,14,1,wood),(14,28,6,1,gold),(20,22,17,.48,bronze),
                                                  (37,11,23,2.3,gilt),(60,25,31,.25,gold),(91,6,15,.05,gilt)]):
                self.ring(f"Finial {i}.{j}",h+offset,h+offset+d,r,c,base=(x,-103 if x else 60,0),endScale=k)
        for k in range(-6,7):
            a=radians(k*1.5)
            self.rod(f"Beat scale {k}",radial(a,1194,(0,-160)),radial(a,1194+(24 if k%2==0 else 12),(0,-160)),74,3,gilt)
        self.group="Glazing"
        self.box("Crystal door",0,-102,-1396,391,4,1056,"glass")

    def views(self):
        studio=super().views()[0]["pose"]["studio"]
        studio.update(gradientStart="#030919",gradientEnd="#264A53",exposure=.43,lightRotation=20,showsGroundShadow=False)
        def view(name,z,half,yaw,pitch=0,y=-40,**kw):
            return dict(id=uid(name),name=name,pose=dict(center=[0,y,z],radius=1100,scale=half/(1100*1.14),
                        yaw=radians(yaw),pitch=radians(pitch),projection="perspective",studio={**studio,**kw}))
        return [view("Celestial",0,252,-65,13),view("Regulator",-564,1080,-69,3),view("Dial",54,399,-90),
                view("Escapement",40,142,-111,-10),view("Gridiron",-1090,253,-70,9),
                view("Orrery",15,460,-22,21,-330,explodedPercent=100)]

    def construct(self):
        self.casework()
        self.pendulum()
        self.train()
        self.chapter()
        self.registers()
        self.explode={"Walnut case":(Y,80),"Glazing":(front,200),"Going train":(front,145),"Chapter":(front,330),
                      "Calendar":(front,550),"Hands":(front,745),"Weights":(Y,30),"Pendulum":(front,75)}
        m=self.package()
        name="pendulum_drop"
        m["documentId"]=str(NS)
        m["parameterIdentities"]={name:uid(name)}
        m["parameters"]=[dict(name=name,kind="length",formula=dict(text="980 mm",lengthUnit="mm"))]
        m["configurations"]=[]
        for label,drop,finish in [("Observatory",980,"turnedBrass"),("Marine",900,"turnedAluminum")]:
            options=[dict(kind="finish",target=b["id"],value=finish) for b in self.bodies
                     if b["name"] in ("Bob 3","Bob 5","Gold lip","Arbor 1 wheel","Arbor 3 wheel","Arbor 6 wheel","Arbor 7 wheel")]
            m["configurations"].append(dict(id=uid(label),name=label,options=options,overrides=[
                dict(bindings={},formula=dict(text=f"{drop} mm",lengthUnit="mm"),
                     parameterId=uid(name),parameterName=name)]))
        return m


if __name__=="__main__":
    nautilus.NAMESPACE=NS
    out=Path(sys.argv[1])
    model=Regulator().construct()
    out.mkdir()
    (out/"manifest.json").write_text(json.dumps(model,sort_keys=True,ensure_ascii=False,separators=(",",":"))+"\n")
    print(len(model["bodies"]), "bodies", len(model["features"]), "features")
