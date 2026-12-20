#!/usr/bin/env python3
"""Build Leonardo and its replaceable wheel spindle from native, editable MacCad features."""
import argparse
import json
from math import sin, cos, pi, radians
from pathlib import Path
from uuid import UUID

import nautilus
from nautilus import Nautilus, uid, angles, add, X, Y, Z, O, steel, gold, black, chrome, red, silver
from maccad_mcp import DocSession, temp_client

ROOT = "289 Leonardo Precision Tool Grinder.maccad"
SOURCE = "291 Leonardo Wheel Spindle.maccad"
GREEN = dict(hex="#116253", metallic=.52, roughness=.3, texture="metallicFlake")
EDGE = dict(hex="#27957B", metallic=.46, roughness=.26, texture="metallicFlake")
BASE = dict(hex="#0C3034", metallic=.58, roughness=.32)
BRASS = dict(hex="#EBB961", metallic=.85, roughness=.25, texture="polished")
AMBER = dict(hex="#E27B19", metallic=.46, roughness=.26)
STONE = dict(hex="#E1D8BB", metallic=.08, roughness=.73)
RUBY = "garnetMetallic"
FRONT, LEFT = (0,-1,0), (-1,0,0)
NS = UUID("702eaeac-6fcc-4ec5-82a1-64e2deac0091")
SPINDLE = UUID("72cac76a-17e9-434e-8874-aee8f1bef856")
CENTER = (25,0,408)
WORK = (0,-86,294)


def profile(axis, a):
    c, s = cos(a), sin(a)
    if abs(axis[0]): return (0,c,s)
    if abs(axis[1]): return (c,0,s)
    return (c,s,0)


def write(folder, name, data):
    package = folder / name
    package.mkdir()
    (package / "manifest.json").write_text(json.dumps(data, ensure_ascii=False, separators=(",",":")) + "\n")
    return package


class Machine(Nautilus):
    def box(self, name, x,y,z, w,d,h, color, bevel=0):
        if not bevel:
            self.loft(name, [(x,y,z),(x,y,z+h)], w, color, profile="rectangle", height=d, up=X)
            return
        poly = []
        for i,(a,b) in enumerate([(1,1),(-1,1),(-1,-1),(1,-1)]):
            for j in range(5):
                t = (i+j/4)*pi/2
                poly.append([a*(w/2-bevel)+bevel*cos(t), b*(d/2-bevel)+bevel*sin(t)])
        self.loft(name, [(x,y,z),(x,y,z+h)], w, color, profile="polygon", polygon=poly, up=X)

    def lathe(self, name, axis, base, sections):
        for i, (a,b,r,c,*bore) in enumerate(sections):
            self.ring(f"{name} {i+1}", a,b,r,c, bore[0] if bore else 0, axis,base)

    def fasten(self, name, center, axis, size=4):
        for i,(a,b,r,c) in enumerate([(0,.23,1.15,black),(.23,1,.91,chrome),(1,1.04,.5,black)]):
            self.ring(f"{name} {i+1}",a*size,b*size,r*size,c,axis=axis,base=center,
                      profile="polygon",polygon=[[size*r*cos(t),size*r*sin(t)] for t in angles(6)] if i==2 else
                      [[size*r*cos(t),size*r*sin(t)] for t in angles(16)])

    def screws(self, label, p, axis, radius, count, size):
        for j,t in enumerate(angles(count,pi/count)):
            self.fasten(f"{label} {j+1} ·",add(p,profile(axis,t),radius),axis,size)

    def dial(self, label, p, axis, radius, count, start=0, span=360, depth=7):
        self.ring(label+" scale", -depth,0,radius,BRASS,radius-8,axis,p)
        self.ring(label+" bezel",0,.8,radius,chrome,radius-1,axis,p)
        for j in range(count):
            t = radians(start+span*j/count)
            v = profile(axis,t)
            length = 6 if j%10==0 else 4.7 if j%5==0 else 2.9
            self.loft(f"{label} · {j}",[add(add(p,axis,.3),v,radius-1-length),add(add(p,axis,.3),v,radius-1.1)],
                      .47 if j%5==0 else .29, RUBY if not j else black, profile="rectangle",height=.25,up=axis)

    def wheel(self, name, center, axis, r=47, divisions=60):
        self.lathe(name+" spindle",axis,center,[(0,5,23,BASE),(5,10,20,silver),(10,25,13,steel),
                    (25,38,12,chrome),(38,45,10,black),(45,48,9,gold),(48,49,6,chrome)])
        self.dial(name,add(center,axis,17),axis,21,divisions)
        self.ring(name+" rim",25,38,r,black,r-8,axis,center)
        self.ring(name+" inlay",38,39,r-1,chrome,r-3,axis,center)
        hub = add(center,axis,31)
        for j,t in enumerate(angles(5,.42)):
            v = profile(axis,t)
            self.loft(f"{name} · web {j+1}",[add(hub,v,12),add(hub,v,r-8.35)],8,steel)
        grip = add(center,profile(axis,.42),r-5)
        self.lathe(name+" crank",axis,grip,[(39,44,6,BRASS),(44,52,4,chrome),(52,82,7,black),
                                          (82,85,6,BRASS),(85,86,4,RUBY)])
        for j in range(6):
            self.ring(f"{name} grip {j}",54+4*j,55+4*j,7.35,BASE,7,axis,grip)

    def frame(self):
        self.group = "Cast bed"
        for x in [-242,242]:
            for y in [-142,142]:
                self.lathe(f"Foot {x} {y}",Z,(x,y,0),[(0,9,29,"rubber"),(9,18,27,steel),(18,23,24,BRASS)])
        for z,w,d,h,b,c in [(23,598,388,13,27,BASE),(36,594,384,4,26,EDGE),(40,578,366,7,22,black),
                            (47,574,360,68,23,GREEN),(115,586,370,9,20,EDGE),(124,590,374,6,20,steel)]:
            self.box(f"Bed {z}",0,0,z,w,d,h,c,b)
        for x in (-226,226):
            self.box("Vent register",x,-182,58,95,4,45,BASE,1)
            for j in range(10):
                self.box(f"Louvre {x} {j}",x+8*j-36,-185,64,4,2,33,black)
            for dx in (-43,43):
                for z in (64,97): self.fasten("Register screw",(x+dx,-184,z),FRONT,2)
        self.box("Control bezel",0,-184,53,228,8,57,BASE,3)
        self.box("Switch plate",0,-190,57,222,4,49,black,1)
        for x,c in [(-97,RUBY),(-72,EDGE),(97,AMBER),(72,greenLamp)]:
            self.lathe("Switch",FRONT,(x,-192,81),[(0,3,11,steel),(3,5,9,black),(5,12,7,c)])
        for x in [-30,30]:
            self.box("Readout",x,-193,69,56,2,24,BASE)
            for k,n in enumerate([0,8,2,6,3]):
                for seg,(u,v,w,h) in enumerate([(0,8,7,1),(4,4,1,7),(4,-4,1,7),(0,-8,7,1),(-4,-4,1,7),(-4,4,1,7),(0,0,7,1)]):
                    if str(seg) in ["012345","","01643","01236","","","023456","","0123456"][n]:
                        self.box("Display segment",x-22+11*k+u,-194.4,81+v-h/2,w,.8,h,greenLamp)
        for x in [-104,104]:
            for z in [61,102]: self.fasten("Fascia screw",(x,-192,z),FRONT,2)
        for x in [-210,210]:
            self.box("Cross slide runway",x,-78,130,54,182,14,BASE,6)
            self.box("Ground way",x,-78,144,47,182,6,chrome)
        self.drive("Cross-feed dial", None, FRONT, (-146,-180,83), (0,0,1))
        self.wheel("Cross feed",(-146,-180,83),FRONT,37)

    def table(self):
        self.group = "Cross saddle"
        self.cross = self.drive("Cross feed",None,Y,O,(0,0,-.05),slide=True)
        self.box("Cross saddle",0,-86,150,572,149,21,GREEN,10)
        self.box("Lower way",0,-86,171,569,148,4,black)
        for y in (-129,-43):
            self.loft("Dovetail", [(-284,y,175),(284,y,175)],32,chrome,profile="polygon",
                      polygon=[[-16,0],[16,0],[12,9],[-12,9]],up=Y)
        self.group = "Traverse"
        self.travel = self.drive("Table traverse",self.cross,X,O,(0,.2,0),slide=True)
        self.box("Travel",0,-86,184,682,149,18,steel,6)
        for j in range(4):
            self.box(f"T land {j}",0,-146+40*j,202,680,30,8,chrome,2)
        self.box("Linear scale",0,-161,186,640,1,14,black)
        for j in range(251):
            self.box(f"Graduation {j}",-312.5+j*2.5,-161.8,187,.48 if j%5==0 else .24,.6,
                     12 if j%10==0 else 8 if j%5==0 else 4, BRASS if j%10==0 else silver)
        for x in (-270,-46,176,270):
            self.box("Travel stop",x,-168.3,179,24,12,23,BASE,3)
            self.fasten("Limit clamp",(x,-174.3,190),FRONT,5)
        for x in [-310,310]:
            for y in [-146,-106,-66,-26]:
                self.fasten("T-slot plug",(x,y,210),Z)
        self.joint = self.drive("Hand traverse",self.travel,X,(341,-86,191),(0,1,0))
        self.wheel("Traverse",(341,-86,191),X,54,90)


    def work(self):
        self.group = "Swivel workhead"
        self.joint = self.travel
        self.ring("Swivel plate",210,222,68,BASE,axis=Z,base=(-210,-86,0))
        self.dial("Swivel",(-210,-86,229),Z,68,120)
        self.ring("Workhead shoe",222,233,59,GREEN,axis=Z,base=(-210,-86,0))
        self.box("Workhead riser",-210,-86,233,114,82,9,GREEN,7)
        self.lathe("Workhead",X,WORK,[(-276,-267,45,steel,22),(-267,-155,49,GREEN,22),
                                      (-155,-146,44,BRASS,22),(-146,-139,36,black,22)])
        self.screws("Workhead flange",(-146,-86,294),X,40,10,3.3)
        for j in range(6):
            self.ring(f"Stiffener {j}",-255+j*16,-251+j*16,52,EDGE,49,X,WORK)
        self.box("Oil cup",-206,-86,346,24,14,7,BASE,4)
        self.ring("Grease nipple",353,362,5,BRASS,base=(-206,-86,0))
        self.lathe("Tilt clamp",FRONT,(-217,-138,294),[(0,6,22,BASE),(6,12,19,gold),(12,19,13,steel)])
        self.fasten("Lock",(-217,-157,294),FRONT,8)
        self.group = "Helical indexing"
        self.joint = self.drive("Helical lead",self.travel,X,WORK,(0,125/186*.2,0))
        self.lathe("Head mandrel",X,WORK,[(-324,-276,13,chrome),(-276,-139,21,steel),(-139,-127,29,chrome),
                             (-127,-123,28,BRASS),(-123,-98,22,black),(-98,-91,19,steel)])
        self.ring("Dividing disk",-298,-290,57,BASE,13,X,WORK)
        self.dial("Index",(-283,-86,294),X,56,90)
        for j,t in enumerate(angles(36)):
            self.ring(f"Detent {j}",-299,-298,2.3,black,axis=X,base=add(WORK,profile(X,t),46))
        self.lathe("Index clamp",X,WORK,[(-321,-306,18,black,13),(-306,-298,23,gold,13)])
        for j,t in enumerate(angles(24)):
            self.ring(f"Collet knurl {j}",-120,-102,1.55,steel,axis=X,base=add(WORK,profile(X,t),23.55))
        self.ring("Cutter arbor",-91,171,10,steel,axis=X,base=WORK)
        for j,a in enumerate(angles(6)):
            contour = [[r*cos(a+t),r*sin(a+t)] for t,r in [(0,11.3),(.19,16),(.51,16),(.77,11.3)]]
            self.loft(f"Helical land {j}",[(-66,-86,294),(120,-86,294)],32,chrome,
                      profile="polygon",polygon=contour,up=Y,twist=125)
        self.group = "Tailstock"
        self.joint = self.travel
        self.box("Tail sole",238,-86,210,117,123,12,BASE,6)
        self.box("Tail casting",238,-86,222,103,92,26,GREEN,8)
        self.box("Tail web",238,-86,248,68,50,15,GREEN,8)
        self.lathe("Live center",X,WORK,[(171,183,12,chrome),(183,193,18,black),(193,284,31,GREEN),
                        (284,291,27,gold),(291,312,14,steel)])
        self.screws("Quill retainer",(291,-86,294),X,22,8,3)
        self.wheel("Quill",(312,-86,294),X,38,50)
        self.ring("Lock boss",325,337,10,BRASS,base=(247,-86,0))
        self.loft("Lock lever",[(247,-86,340),(261,-123,355)],6,chrome)
        self.loft("Lock knob",[(261.3,-123.8,355.3),(266,-136,361)],13,RUBY)
        for x in [196,280]:
            for y in [-119,-53]:
                self.fasten("Clamp",(x,y,248),Z,6)

    def column(self):
        self.group = "Elevating column"
        self.joint = None
        self.box("Column plinth",25,97,130,202,147,22,BASE,18)
        self.box("Plate",25,97,152,192,138,7,BRASS,16)
        self.box("Column",25,97,159,156,88,183,GREEN,18)
        self.box("Window",25,50,188,83,6,140,BASE,1)
        for x in (-29,79):
            self.ring("Slide rod",159,342,9,chrome,base=(x,35,0))
            for z in [159,329]: self.ring("Bushing",z,z+13,12,BRASS,9,base=(x,35,0))
        self.ring("Z feed screw",159,342,7,steel,base=(25,30,0))
        for j in range(39):
            self.ring(f"Z lead crest {j}",170+j*4,172+j*4,9,silver,7,base=(25,30,0))
        self.box("Wheelhead saddle",25,96,342,162,154,5,EDGE,8)
        for x in [-46,96]:
            for y in [35,94,151]: self.fasten("Shoe fixing",(x,y,347),Z,5)
        self.wheel("Elevation",(103,91,240),X,44,60)
        self.group = "Wheel motor"
        self.lathe("Drive",Y,CENTER,[(15,21,59,BASE,36),(21,27,60,BRASS,36),(27,178,56,GREEN,36),
                                  (178,185,57,BASE,36),(185,196,53,steel),(196,199,47,black)])
        for j,t in enumerate(angles(30)):
            self.loft(f"Cooling rib {j}",[add(add(CENTER,Y,28),profile(Y,t),58.51),
                                         add(add(CENTER,Y,176),profile(Y,t),58.51)],5,EDGE)
        for r in range(9,45,5): self.ring(f"Fan screen {r}",199,201,r,steel,r-1.2,Y,CENTER)
        self.screws("Motor rear",(25,196,408),Y,50,12,2.5)
        self.box("Junction box",25,101,469,81,73,25,BASE,7)
        self.box("Terminal cover",25,101,494,82,74,5,GREEN,7)
        for x in [-8,58]:
            for y in [73,129]: self.fasten("Cover",(x,y,499),Z,3)
        self.group = "Wheel shield"
        for i,(s,e,r,b,c) in enumerate([(-100,-97,108,78,AMBER),(-97,-43,108,103,BASE),
                                          (-43,-37,108,45.5,GREEN),(-101,-100,108,103,gold),
                                          (-101,-100,84,81,BASE)]):
            ts = [radians(-21+242*j/29) for j in range(30)]
            arc = [[R*cos(t),-R*sin(t)] for R,steps in [(r,ts),(b,reversed(ts))] for t in steps]
            self.ring(f"Shield {i}",s,e,r,c,axis=Y,base=CENTER,profile="polygon",polygon=arc,up=X)
        for j in range(9):
            a = radians(-14+j*26)
            self.fasten(f"Guard cap {j}",add((25,-100,408),profile(Y,a),94),FRONT,4)
        self.lathe("Seal boss",Y,CENTER,[(-43,-37,45,steel,35),(-37,-26,48,BASE,35),(-26,15,44,GREEN,35)])
        self.screws("Cartridge clamp",(25,-43,408),FRONT,40,10,3)
        self.group = "Grinding wheel"
        self.joint = self.drive("Grinding spindle",None,Y,CENTER,(1,0,0))
        self.lathe("Vitrified wheel",Y,CENTER,[(-92,-59,94,STONE,32),(-93,-92,64,black,32),
                                                (-94,-93,61,RUBY,32),(-96,-94,47,steel,32),
                                                (-99,-96,41,chrome,16),(-103,-99,30,black,16)])
        self.ring("Wheel sleeve",-96,-59,32,steel,16,Y,CENTER)
        self.ring("Wheel arbor",-105,-43,16,steel,axis=Y,base=CENTER)
        self.screws("Wheel fixing",(25,-103,408),FRONT,23,6,4)
        self.fasten("Spindle nut",(25,-105,408),FRONT,13)
        for j,t in enumerate(angles(18)):
            self.ring(f"Balance weight {j}",-95,-94,2.1,BRASS,axis=Y,base=add(CENTER,profile(Y,t),54))

    def dresser(self):
        self.joint = None
        self.group = "Diamond dresser"
        self.box("Stand foot",-198,92,130,102,117,14,BASE,8)
        for x in [-239,-157]:
            for y in [48,136]: self.fasten("Foot bolt",(x,y,144),Z,4)
        self.lathe("Dresser stand",Z,(-198,92,0),[(144,155,42,steel),(155,241,30,GREEN),
                    (241,249,32,gold),(249,360,18,chrome),(360,387,27,GREEN),(387,392,24,black)])
        self.wheel("Dresser",(-198,92,392),Z,42,60)
        self.loft("Diamond arm",[(-162,92,373),(-139,-70,373)],17,steel)
        self.lathe("Dresser micrometer",X,(0,-70,373),[(-130,-101,14,BASE),(-101,-92,13,BRASS),
                                                    (-92,-83,6,chrome),(-83,-80,4,STONE)])
        self.group = "Flexible coolant"
        self.lathe("Valve",Z,(212,136,0),[(130,139,18,black),(139,145,14,gold),(145,176,9,BASE)])
        self.lathe("Standpipe",Z,(212,136,0),[(176,332,7,chrome),(332,343,12,BRASS),(343,350,9,black)])
        for j in range(10):
            self.ring(f"Ferrule {j}",177+j*15,180+j*15,8,black,7,Z,(212,136,0))
        path = [(212,136,350.8),(212,136,392),(174,107,477),(147,15,492),
                (162,-83,402),(141,-115,344),(99,-109,327),(80,-104,322)]
        self.loft("Braided coolant hose",path,14,BASE,endScale=.69)
        self.loft("Nozzle",[(79,-104,322),(60,-101,319)],17,AMBER,endScale=.5)

    def views(self):
        studio = super().views()[0]["pose"]["studio"]
        studio.update(gradientStart="#061319",gradientEnd="#506874",exposure=.38,lightRotation=25,
                      environmentRotation=37,shadowSoftness=82,softboxSize=118)
        def view(name, center, half, yaw, pitch, **kw):
            return dict(id=uid(name),name=name,pose=dict(center=center,radius=600,scale=half/(600*1.14),
                    yaw=radians(yaw),pitch=radians(pitch),projection="perspective",studio={**studio,**kw}))
        return [view("Officina",[14,0,222],353,-54,18),view("Operator",[7,0,240],319,-91,10),
                view("Dresser",[-71,-45,340],184,-127,17),view("Tool point",[8,-61,302],93,-61,9),
                view("Service",[9,3,258],470,-58,29,explodedPercent=86)]

    def assemble(self):
        self.frame()
        self.table()
        self.work()
        self.column()
        self.dresser()
        self.explode = {"Cast bed":(Z,0.1),"Cross saddle":(Z,30),"Traverse":(FRONT,103),
                        "Swivel workhead":(LEFT,174),"Helical indexing":(LEFT,318),"Tailstock":(X,164),
                        "Elevating column":(Y,125),"Wheel motor":(Y,293),"Wheel shield":(Z,199),
                        "Grinding wheel":(FRONT,265),"Diamond dresser":(LEFT,226),"Flexible coolant":(X,160)}
        m = self.package()
        m["documentId"] = str(NS)
        return m


greenLamp = dict(hex="#79EEC0",metallic=.2,roughness=.24)


def cartridge():
    nautilus.NAMESPACE = SPINDLE
    body = Machine()
    body.ring("Ground spindle",-43,184,14,chrome,6,Y)
    body.ring("Outer sleeve",-43,184,34,GREEN,30,Y)
    body.ring("Inner spacer",0,138,19,steel,14,Y)
    body.ring("Outer spacer",0,138,30,steel,26,Y)
    for label,sign,origin in [("Front",-1,0),("Rear",1,138)]:
        for title,a,b,r,inner,c in [("inner race",0,18,18,14,chrome),("cage",0,18,24,18,gold),
                                   ("outer race",0,18,30,24,steel),("bush",18,34,30,14,BASE),
                                   ("seal",34,40,30,14,black),("end ring",40,43,30,14,BRASS)]:
            start,end = sorted([origin+sign*a,origin+sign*b])
            body.ring(label+" "+title,start,end,r,c,inner,Y)
            if a == 18 or b == 18:
                idx = 1 if (a == 18) == (sign == 1) else 2
                body.features[-2]["expressions"] = [dict(field=dict(stationCoordinate={"_0":idx,"_1":1}),
                    formula=dict(text=("138 mm + " if sign==1 else "-")+"bearing_width",lengthUnit="mm"))]
    groups = []
    for i, (name, picks, distance) in enumerate([("Housing",[1],107), ("Rear pack",range(10,16),110),
                      ("Front pack",range(4,10),-100),("Shaft",[0],-107)]):
        groups.append(dict(id=uid(name),name=name,distance=abs(distance),direction=[Z,Y,FRONT,(0,0,-1)][i],
                           bodyIds=[body.bodies[j]["id"] for j in picks]))
    name = "bearing_width"
    views = body.views()[:1]
    views[0]["pose"].update(center=[0,70,0],radius=165,scale=.59,yaw=-.61,pitch=.46)
    views[0]["name"] = "Duplex"
    views.append(dict(id=uid("Race stack"),name="Race stack",pose={**views[0]["pose"],
                     "center":[0,69,0],"scale":1.08,"yaw":-.29,"studio":{**views[0]["pose"]["studio"],"explodedPercent":88}}))
    return dict(schemaVersion=1,writtenWithOCCT="8.0.2",documentId=str(SPINDLE),displayLengthUnit="mm",revision=1,
                bodies=body.bodies,features=body.features,payloads=[],sketchVisibility={},savedCameraViews=views,explodedView=dict(groups=groups),
                parameterIdentities={name:uid(name)},parameters=[dict(name=name,kind="length",formula=dict(text="18 mm",lengthUnit="mm"))])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    parser.add_argument("--app")
    args = parser.parse_args()
    args.folder.mkdir(exist_ok=True)
    nautilus.NAMESPACE = NS
    model = Machine().assemble()
    print("Grinder",len(model["bodies"]),"bodies",len(model["features"]),"features")
    main = write(args.folder, ROOT, model)
    spindle = write(args.folder,SOURCE,cartridge())
    if args.app:
        with temp_client(args.app,name="grinder",isolate_home=True) as (client,root):
            with DocSession.open(client,spindle,compact=True) as child, DocSession.open(client,main,compact=True) as doc:
                for design in [child,doc]:
                    assert not design.opened["rebuildIssues"], str(design.opened["rebuildIssues"])[:400]
                doc.run("edit_assembly_link",action="insert",name="Wheel cartridge",
                        source=dict(document=child.id,revision=child.revision),translationMM=list(CENTER))
                layout = doc.call("assembly_drawing",action="status")["layout"]
                layout.update(title="Leonardo • Precision Tool Grinder",number="LPG-01",organization="MacCad",
                              stationMM=-86,additionalSections=[dict(id="C",axis="x",stationMM=25,fraction=.5),
                                                                dict(id="E",axis="z",stationMM=294,fraction=.5)])
                doc.edit("assembly_drawing", action="save", layout=layout)
                doc.save()
                print("Linked spindle",doc.revision,flush=True)

