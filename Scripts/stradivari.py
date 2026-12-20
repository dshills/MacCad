#!/usr/bin/env python3
"""Build the Stradivari automatic changer from editable MacCad features."""
from importlib import import_module
from math import cos, sin, pi, radians
from pathlib import Path
from uuid import UUID
import argparse

import nautilus
from nautilus import Nautilus, uid, add, angles, vector, O, X, Y, Z, black, steel, chrome, silver, gold, copper

g = import_module("precision-grinder")
MODEL = "292 Stradivari Automatic Tool Changer.maccad"
NS = UUID("1c048548-7f9a-4232-a95e-fb328bbc8357")
MAG, PIVOT, HEAD = (-210,65,0), (155,65,0), (285,65,0)
RUBY = dict(hex="#AC172D", metallic=.56, roughness=.25, texture="metallicFlake")
INK = dict(hex="#142332", metallic=.59, roughness=.28)
WINE = dict(hex="#531120", metallic=.4, roughness=.33)
HONEY = g.BRASS
LIGHT = dict(hex="#6EF0EE",metallic=.27,roughness=.18)
WHITE = "pearlWhite"
DOWN, LEFT, FRONT = (0,0,-1), (-1,0,0), (0,-1,0)


class Changer(g.Machine):
    def track(self, label, pivot, keys, parent=None, slide=True):
        axis = self.drive(label, parent, Z, pivot, (1,0,0), slide)
        self.joints[axis]["track"] = [dict(phase=k, value=v) for k,v in keys]
        return axis

    def gauge(self, **formulas):
        self.features[-1]["expressions"] = [dict(field={key:{}},formula=dict(text=text,lengthUnit="mm"))
                                             for key,text in formulas.items()]

    def foundation(self):
        self.group = "Cast bed"
        for z,w,d,h,c in [(6,990,696,16,black),(22,1000,706,32,INK),(54,996,702,4,HONEY),
                           (58,982,688,12,WINE),(70,968,674,5,steel)]:
            self.box("Dovetail bed", -53,65,z,w,d,h,c,42)
        for x in (-480,375):
            for y in (-195,325):
                self.lathe("Isolation mount",Z,(x,y,0),[(-12,0,34,black),(0,6,29,chrome)])
        for i in range(14):
            self.box("Coolant return", -53,-208+i*42,75,885,13,1,INK,5)
        for x in (-493,387):
            for y in (-241,371):
                self.fasten("Bed stud",(x,y,75),Z,11)
        for y in (-288,418):
            self.loft("Bed inlay",[(-472,y,39),(377,y,39)],6,HONEY)
        self.box("Signature",157,-291,25,240,6,25,black,2)
        for i in range(9):
            self.box("Stave",67+i*10,-295,31,5,2,14,HONEY,0)
        for i,c in enumerate([LIGHT,HONEY,RUBY]):
            self.ring("Annunciator",0,2,6,c,axis=FRONT,base=(207+i*22,-294,37))

    def bridge(self):
        self.group = "Gantry"
        for x in (117,328):
            self.box("Gantry foot",x,309,75,138,170,48,INK,18)
            for dx in (-51,51):
                for y in (244,374):
                    self.fasten("Column hold down",(x+dx,y,123),Z,8)
            self.box("Cast upright",x,309,123,102,119,503,RUBY,16)
            for dx in (-29,29):
                self.box("Ground way",x+dx,246,131,19,7,418,chrome,3)
                for j in range(8):
                    self.fasten("Way screw",(x+dx,242.5,157+j*51),FRONT,4)
            self.box("Column spine",x,248,134,26,3,411,INK)
        for z,h,c in [(558,10,black),(568,52,RUBY),(620,6,HONEY),(626,12,INK)]:
            self.box("Ram crosshead",221,238,z,338,189,h,c,16)
        for p,r in [(PIVOT,43),(HEAD,72)]:
            self.box("Motor saddle",p[0],(144+p[1]+r)/2,570,2*r,144-p[1]-r,46,RUBY)
            self.screws("Saddle", (p[0],221,638), Z,r*.8,6,6)
        for i in range(8):
            self.box("Oil passage",225,306-i*8,638,106,4,2,steel,1)

    def holder(self, p, number):
        kind = number % 5
        name = f"T{number:02} " + ["face mill","end mill","drill","reamer","spot drill"][kind]
        accent = [RUBY, LIGHT, HONEY, WHITE, copper][kind]
        self.lathe(name,Z,p,[(329,344,14,black),(344,348,14,accent),(348,358,16,chrome),
                             (358,364,23,steel),(364,378,15,black),(378,385,23,steel),
                             (385,388,22,HONEY),(388,396,23,chrome),(396,399,18,black)])
        self.gauge(diameter="gauge - 2 mm")
        self.ring(name+" · 7 in 24 taper",399,453,19,steel,base=p,endScale=(19-54*7/48)/19)
        self.gauge(diameter="gauge")
        self.lathe(name+" · retention",Z,p,[(453,460,6,black),(460,466,9,chrome)])
        if kind == 0:
            self.lathe(name+" · arbor",Z,p,[(308,329,10,chrome),(295,308,24,INK),(291,295,14,HONEY)])
            for j,a in enumerate(angles(6)):
                q = add(p,vector(a),20)
                self.ring(f"{name} · insert {j+1}",288,295,4.4,HONEY,base=q,profile="polygon",
                          polygon=[[4.4*cos(t),4.4*sin(t)] for t in angles(4,a+.25)])
        else:
            rad = [0,9,6,8,7][kind]
            z = [0,288,291,287,299][kind]
            self.ring(name+" · shank",313,329,rad,chrome,base=p)
            n = [0,4,2,6,2][kind]
            profile = [[scale*rad*cos(t+offset/n),scale*rad*sin(t+offset/n)]
                       for t in angles(n) for scale,offset in [(1,0),(.94,.95),(.55,2.7),(.57,4.6)]]
            self.ring(name+" · flutes",z,313,rad,HONEY if kind in [1,4] else steel,base=p,
                      profile="polygon",polygon=profile,twist=[0,92,148,12,44][kind])
            if kind in [2,4]:
                self.ring(name+" · point",z-6,z,rad*.032,steel,base=p,endScale=31.25)

    def transfer(self):
        self.group = "Exchange arm"
        lift = self.track("Withdraw 200 mm", PIVOT, [(0,0),(20,0),(60,-200),(120,-200),(160,0),
                    (200,0),(240,-200),(300,-200),(340,0),(360,0)])
        self.ring("Transfer quill",385,648,17,chrome,base=PIVOT)
        self.swing = self.track("Exchange and return", PIVOT,
                    [(0,0),(60,0),(120,180),(240,180),(300,360),(360,360)], lift, False)
        self.lathe("Arm boss",Z,PIVOT,[(342,348,18,chrome),(348,351,28,black),(351,362,31,HONEY),
                    (362,380,34,INK),(380,385,27,RUBY)])
        self.screws("Arm boss",(155,65,342),DOWN,13,6,3)
        for sign in (-1,1):
            self.box("Exchange beam",155+sign*70,65,365,80,30,12,RUBY,4)
            self.box("Spine",155+sign*70,65,377,76,12,2,HONEY,3)
            q = add(PIVOT,X,sign*130)
            self.ring("Gripper",365,377,24,INK,15.3,base=q)
            self.ring("Gripper pads",364,365,22,HONEY,15.3,base=q)
        self.group = "Spindle tool"
        self.holder(HEAD,0)
        self.joint = None
        self.group = "Arm drive"
        self.lathe("Cam drive",Z,PIVOT,[(405,416,35,HONEY,18),(416,551,38,steel,18),
                  (551,560,44,black,18),(560,622,46,RUBY,18),(622,629,45,HONEY,18),
                  (629,676,42,INK,18),(676,682,43,chrome),(682,694,35,black)])
        self.screws("Servo lid",(155,65,694),Z,27,8,4)
        for i in range(6):
            self.ring("Ram seal",423+i*21,427+i*21,40,black,38,base=PIVOT)

    def turret(self):
        self.group = "Magazine support"
        self.lathe("Column",Z,MAG,[(75,97,112,INK),(97,107,92,HONEY),(107,138,83,black),
                   (138,330,72,RUBY),(330,344,78,steel),(344,382,76,INK),(382,404,83,HONEY)])
        self.screws("Plinth",add(MAG,Z,97),Z,100,12,6)
        for a in angles(12):
            self.ring("Fluted column",144,324,4,chrome,base=add(MAG,vector(a),73))
        self.group = "Index carousel"
        rotor = self.drive("Station · 24 positions",None,Z,MAG,(0,1,0))
        self.joints[rotor]["stepDegrees"] = 15
        self.lathe("Indexer",Z,MAG,[(404,432,81,steel),(432,445,87,INK),(445,452,81,HONEY),
                   (452,478,70,RUBY),(478,482,69,chrome),(482,486,64,black),
                   (486,493,42,steel),(493,495,37,HONEY),(495,499,28,INK),
                   (499,501,17,LIGHT),(501,505,11,chrome)])
        self.screws("Crown",add(MAG,Z,486),Z,54,12,4)
        self.dial("Datum",add(MAG,Z,451),Z,101,72,depth=5)
        self.lathe("Station track",Z,MAG,[(409,427,209,INK,180),(427,432,210,RUBY,180),
                   (432,435,209,chrome,205),(432,435,184,HONEY,180),(435,437,183,black,181)])
        for a in angles(12):
            q = vector(a)
            self.loft("Rib", [add(add(MAG,q,k),Z,420) for k in (79,181)],25,RUBY,"rectangle",height=22,up=Z)
            self.loft("Polished rib", [add(add(MAG,q,k),Z,433) for k in (87,178)],7,HONEY,"rectangle",height=2,up=Z)
        for i,a in enumerate(angles(24)):
            self.group = "Index carousel"
            self.joint = rotor
            p = add(MAG,vector(a),235)
            q = add(MAG,vector(a),195)
            self.ring("Pocket bridge",412,425,10,steel,base=add(MAG,vector(a),207))
            self.ring(f"Socket {i+1}",403,430,27,RUBY if i%4==0 else steel,20,base=p)
            self.gauge(amount="26 mm - gauge / 2")
            self.ring("Pocket liner",430,434,26,black,20,base=p)
            self.gauge(amount="25 mm - gauge / 2")
            self.ring("Pocket register",434,436,25,HONEY,23,base=p)
            self.fasten(f"Bridge bolt {i+1}",add(q,Z,432),Z,5)
            self.ring("Station mark",432,434,2.6,LIGHT if i==0 else HONEY,base=add(q,vector(a+pi/2),12))
            self.group = "Tool library"
            self.drive(f"Pocket {i+1:02}",rotor,Z,p)
            self.joints[-1]["pickup"] = dict(station=i,transfer=self.swing)
            self.holder(p,i+1)
        self.joint = rotor
        self.group = "Index carousel"
        self.gear("Ring wheel",60,5,9,166,add(MAG,Z,391),gold)
        self.group = "Index motor"
        drive = add(MAG,Y,200)
        self.drive("Servo pinion",None,Z,drive,(0,-60/20,0))
        self.joints[-1]["stepDegrees"] = 45
        self.gear("Index servo",20,5,9,18,add(drive,Z,391),chrome,phase=pi/20)
        self.ring("Servo output",359,401,9,steel,base=drive)
        self.joint = None
        self.lathe("Servo",Z,drive,[(75,94,49,black),(94,266,32,steel),(266,350,39,INK),
                                  (350,355,39,HONEY),(355,359,35,RUBY)])
        self.group = "Safety screen"
        for z,h,r,c in [(94,12,294,INK),(106,4,293,HONEY),(110,357,291,"acrylic"),
                         (467,5,293,HONEY),(472,11,294,RUBY)]:
            self.sector("Wrap guard",z,z+h,r,287,c,base=MAG,arc=(29,227))
        for a in [29,90,159,227]:
            self.ring("Guard stanchion",75,487,9,steel,base=add(MAG,vector(radians(a)),292))

    def spindle(self):
        self.group = "Motor spindle"
        self.lathe("Electrospindle",Z,HEAD,[(400,412,55,chrome,36),(412,419,62,INK,36),
            (419,423,62,HONEY,36),(423,485,59,steel,49),(485,493,64,RUBY,48),
            (493,559,58,INK,48),(559,568,68,HONEY,49),(568,634,70,RUBY,49),
            (634,645,66,steel,48),(645,656,61,black,38),(656,660,60,HONEY,38)])
        self.screws("Nose studs",add(HEAD,Z,400),DOWN,47,12,4)
        for i in range(8):
            self.ring("Cooling fin",497+8*i,501+8*i,67,steel,58,base=HEAD)
        self.ring("Taper receiver",400,454,35,steel,19.2,base=HEAD)
        self.gauge(amount="34.8 mm - gauge / 2")
        self.lathe("Rotor",Z,HEAD,[(454,485,35,steel,12),(485,558,34,copper,18),
                                   (558,645,35,steel,18),(645,659,31,steel,17)])
        for i,(z,sign) in enumerate([(423,1),(455,-1),(568,1),(600,-1)]):
            self.group = "Duplex bearings"
            self.lathe(f"Angular contact {i+1}",Z,HEAD,[(z,z+30,38,chrome,35),
                       (z,z+30,49,steel,46),(z,z+6,46,HONEY,38),(z+24,z+30,46,HONEY,38)])
            for j,a in enumerate(angles(14)):
                q = add(add(HEAD,vector(a),42),Z,z+15)
                direction = add(Z,vector(a),sign*.27)
                self.loft(f"Roller {i+1}.{j+1}", [add(q,direction,k) for k in (-5,5)],5,chrome)
        self.group = "Motor spindle"
        self.lathe("Stator",Z,HEAD,[(493,559,48,steel,44),(493,559,44,copper,37)])
        for i in range(28):
            self.ring("Belleville spring",492+i*5,495+i*5,16,steel if i%2 else black,10,base=HEAD,
                      endScale=.86 if i%2 else 1.1)
        self.lathe("Pneumatic release",Z,HEAD,[(660,669,56,RUBY,26),(669,717,52,INK,45),
                   (717,726,56,RUBY),(726,730,46,chrome),(730,736,33,black),(736,746,17,HONEY),
                   (746,755,13,chrome)])
        self.screws("Air cap",add(HEAD,Z,726),Z,50,8,4)
        for a in angles(8):
            self.ring("Tie rod",669,717,3,chrome,base=add(HEAD,vector(a),53))
        self.group = "Drawbar"
        self.track("Release and reclamp",HEAD,[(0,0),(15,-7),(160,-7),(175,0),(185,0),
                                               (200,-7),(340,-7),(355,0),(360,0)])
        self.lathe("Drawbar",Z,HEAD,[(458,466,11,black,9.2),(466,679,8,chrome),
                                    (679,686,43,steel),(686,692,44,black),(692,701,43,HONEY)])
        self.joint = None


    def views(self):
        studio = Nautilus.views(self)[0]["pose"]["studio"]
        studio.update(gradientStart="#070F1B",gradientEnd="#4A637C",exposure=.34,lightRotation=46,
                      environmentRotation=28,shadowSoftness=82,softboxSize=118)
        def view(name, center, half, yaw, pitch, **kw):
            return dict(id=uid(name), name=name, pose=dict(center=center, radius=820, scale=half/(820*1.14),
                    yaw=radians(yaw), pitch=radians(pitch), projection="perspective", studio={**studio,**kw}))
        return [view("Stradivari",[-55,68,244],535,-66,24),
                view("Exchange",[131,66,354],224,-95,12,lightRotation=23),
                view("Twenty four",[-202,68,422],327,-65,56),
                view("Power drawbar",[274,74,548],259,-54,17),
                view("Service",[-13,65,377],735,-60,29,explodedPercent=95)]

    def assemble(self):
        nautilus.NAMESPACE = NS
        self.foundation()
        self.bridge()
        self.transfer()
        self.turret()
        self.spindle()
        self.explode = {"Cast bed":(DOWN,80),"Gantry":(Y,195),"Exchange arm":(FRONT,253),
            "Spindle tool":(DOWN,211),"Arm drive":(Z,225),"Magazine support":(DOWN,69),
            "Index carousel":(Z,194),"Tool library":(Z,404),"Index motor":(Y,120),
            "Safety screen":(LEFT,193),"Motor spindle":(X,205),"Duplex bearings":(FRONT,219),"Drawbar":(Z,323)}
        m = self.package()
        # Define the supported holder family on the spindle tool and check a pocket independently.
        taper = next(b["id"] for b in self.bodies if b["name"].startswith("T00 ") and b["name"].endswith("taper"))
        magazine = next(b["id"] for b in self.bodies if b["name"].startswith("T01 ") and b["name"].endswith("taper"))
        m["designRequirements"] = dict(version=1,bindings={},checks=[
            dict(name=name, bodyIDs=[body], constraints=[dict(metric="widthMM",minimum=36.99999,maximum=40.00001)])
            for name,body in [("Spindle gauge 37 to 40",taper),("Magazine gauge 37 to 40",magazine)]])
        m.update(documentId=str(NS),parameterIdentities={"gauge":uid("gauge")},
                 parameters=[dict(name="gauge",kind="length",formula=dict(text="38 mm",lengthUnit="mm"))])
        return m


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder",type=Path)
    args = parser.parse_args()
    args.folder.mkdir(exist_ok=True)
    m = Changer().assemble()
    print(len(m["bodies"]),len(m["features"]),g.write(args.folder, MODEL, m))
