#!/usr/bin/env python3
"""Build a Universal Dividing Head. Use MacCad itself to drill the four circles in a disposable blank."""
import argparse
import json
from math import sin, cos, pi, radians, tau, atan
from pathlib import Path
from uuid import UUID

import nautilus
from nautilus import Nautilus, uid, angles, X, Y, Z, O, gold, silver, steel, chrome, black, bronze, red
from maccad_mcp import DocSession, temp_client

NS = UUID("0283916e-f55e-4b42-a4d0-86957098f824")
paint = dict(hex="#106056", metallic=.46, roughness=.32, texture="metallicFlake")
lip = dict(hex="#22927D", metallic=.48, roughness=.27, texture="metallicFlake")
dark = dict(hex="#0A2227", metallic=.52, roughness=.34)
gilt = dict(hex="#EDAD45", metallic=.8, roughness=.23, texture="polished")
enamel = "garnetMetallic"
front, left = (0,-1,0), (-1,0,0)
H, W = (0,0,164), (0,0,108)
CIRCLES = [(27,32), (33,42), (37,53), (39,64)]


def radial(origin, r, a):
    return (origin[0]+r*sin(a), 0, origin[2]+r*cos(a))


def write(out, model):
    out.mkdir()
    (out/"manifest.json").write_text(json.dumps(model, sort_keys=True, ensure_ascii=False, separators=(",", ":"))+"\n")


def perforate(executable, cache):
    # Drill against the exact turned blank. Native hole features retain face keys for later regeneration.
    n = Nautilus()
    n.ring("Index plate",-123,-114,72,steel,13,Y,W)
    blank = dict(schemaVersion=1, writtenWithOCCT="8.0.2", documentId=uid("blank"), displayLengthUnit="mm",
                 revision=1, bodies=n.bodies, features=n.features, payloads=[], sketchVisibility={})
    with temp_client(executable, name="indexplate", isolate_home=True) as (client, root):
        path = root/"Plate.maccad"
        write(path, blank)
        with DocSession.open(client, path, compact=True) as s:
            assert not s.opened["rebuildIssues"], s.opened
            for count, r in CIRCLES:
                face = s.call("get_topology", body=n.bodies[0]["id"], kind="face", space="authored", expectedCount=1,
                              filter=dict(surface="plane",nearPointMM=[0,-123,108], withinMM=.001))["items"][0]["selector"]
                s.run("hole", name=f"Circle · {count} divisions", diameter=4, depth=dict(type="throughAll"),
                      placement=dict(type="face", face=face, origin="faceCentroid",
                                     pitchCircle=dict(diameter=2*r, seedAngleDegrees=90)),
                      pattern=dict(type="circular",count=count,center=[0,0],sweepDegrees=360))
                print("Drilled", count, flush=True)
            s.save()
            data=json.loads((path/"manifest.json").read_bytes())
            cache.write_text(json.dumps(data["features"][2:]))


class Head(Nautilus):
    def box(self,name,x,y,z,w,d,h,color,bevel=0):
        if not bevel:
            self.loft(name,[(x,y,z),(x,y,z+h)],w,color,profile="rectangle",height=d,up=X)
            return
        a,b=w/2,d/2
        poly=[]
        for i,(dx,dy) in enumerate([(1,1),(-1,1),(-1,-1),(1,-1)]):
            for j in range(6):
                t=pi*(i+j/5)/2
                poly.append([dx*(a-bevel)+bevel*cos(t),dy*(b-bevel)+bevel*sin(t)])
        self.loft(name,[(x,y,z),(x,y,z+h)],w,color,profile="polygon",polygon=poly,up=X)

    def radial(self,name,origin,a,start,end,y,w,color,depth=None):
        p,q=radial(origin,start,a),radial(origin,end,a)
        self.loft(name,[(p[0],y,p[2]),(q[0],y,q[2])],w,color,
                  **(dict(profile="rectangle",height=depth,up=Y) if depth else {}))

    def bolt(self,name,x,y,z,r,axis=Z):
        p=(x,y,z)
        self.ring(name+" · washer",0,1.4,1.35*r,black,axis=axis,base=p)
        for h,k,size,col in [(1.4,r+1,r,chrome),(r+1,r+1.15,.52*r,black)]:
            self.ring(name+(" · hex" if col==chrome else " · socket"),h,k,size,col,axis=axis,base=p,
                      profile="polygon",polygon=[[size*cos(a),size*sin(a)] for a in angles(6)])

    def plate(self, cuts):
        self.group="Divisions"
        self.ring("Index plate",-123,-114,72,steel,13,Y,W)
        self.features.extend(cuts)
        for i,(r,col,d) in enumerate([(72,gold,1.8),(69,black,.65),(58,gilt,.48),(48,gilt,.48),(37,gilt,.48),
                                      (26,black,1),(22,bronze,4)]):
            self.ring(f"Circle boundary {i}",-123.4,-123,r,col,r-d,Y,W)
        for i,a in enumerate(angles(78)):
            self.radial(f"Outer graduation {i}",W,a,66.6 if i%2==0 else 67.9,68.8,-123.14,.32,black)
        self.ring("Plate back",-114,-110,69,dark,13,Y,W)
        self.ring("Drum seat",-110,-92,25,chrome,13,Y,W)
        self.ring("Index spindle bush",-124,-83,13,gold,9,Y,W)
        for i,a in enumerate((0,3*tau/37)):
            self.radial(f"Sector arm {i+1}",W,a,13,59,-125.8,4,gold,4.1)
            self.radial(f"Sector inlay {i+1}",W,a,19,54,-127.9,.55,dark)
            p=radial(W,60,a)
            self.ring(f"Sector tip {i+1}",-128,-123.7,3.6,gilt,axis=Y,base=p)
        self.ring("Sector lock",-129,-124,16,gold,9,Y,W)
        self.ring("Sector lock race",-129.5,-129,14,black,12.8,Y,W)
        # The crank pin is parked on the 37-hole circle, leaving the sectors visible.
        self.group="Crank"
        self.drive("Crank · forty turns",self.tilt,Y,W,(40,0,0))
        a=-tau*6/37
        self.radial("Slotted crank",W,a,-16,64,-137,9,bronze,13)
        self.radial("Adjuster channel",W,a,18,60,-141.6,1,black,6)
        p=radial(W,53,a)
        for i,(y,end,r,c) in enumerate([(-133,-115,1.86,chrome),(-144,-141,10,steel),(-157,-144,7,gilt),
                                        (-192,-157,8,black),(-195,-192,7,gold),(-200,-195,5.5,enamel)]):
            self.ring(f"Plunger {i}",y,end,r,c,axis=Y,base=p)
        for j in range(7):
            self.ring(f"Handle grip {j}",-188+j*4,-186+j*4,8.36,dark,8,Y,p)
        fid=self.feature("Pin return spring","helicalCoil",dict(hand="right",meanDiameter=5.6,phase=0,
                         pitch=1.4,turns=5,wireDiameter=.8),silver)
        bid=self.bodies[-1]["id"]
        self.features[-1]["outputs"][0]["provenanceKey"]="helical-coil/"+fid
        self.feature("Spring · mount","transform",dict(translation=[p[0],-132.5,p[2]],rotation=[-pi/2,0,0]))
        self.features[-1].update(inputs=[dict(bodyId=bid,featureId=fid,kind="body",role="target")],
                                 outputs=[dict(bodyId=bid,disposition="update",provenanceKey="target/"+bid)])
        self.ring("Crank boss",-145,-130,13,gilt,9,Y,W)
        self.ring("Input journal",-146,-19,9,steel,axis=Y,base=W)
        self.bolt("Crank lock",0,-146,108,6,front)
        self.group="Worm"
        self.gear("Single start worm",16,2,38,12,(0,-19,108),chrome,(-pi/2,0,0))
        self.features[-2]["parameters"].update(wormStarts=1)
        self.ring("Worm arbor",-19,72,6,steel,axis=Y,base=W)
        self.joint=self.tilt

    def frame(self):
        self.group="Saddle"
        self.joint=None
        for i,(z,w,d,h,c,r) in enumerate([(0,232,200,5,steel,17),(5,232,200,12,paint,17),
                                          (17,228,196,3,lip,16),(20,195,174,8,paint,19),(28,172,157,4,dark,19)]):
            self.box(f"Cast base {i}",0,0,z,w,d,h,c,r)
        for x in (-101,101):
            for y in (-78,78):
                self.bolt(f"Hold down {x}.{y}",x,y,20,9)
        for side in (-1,1):
            y=side*71
            self.box(f"Pedestal {side}",0,y,32,153,31,36,paint,8)
            self.box(f"Break line {side}",0,y,67,151,30,3,lip,8)
            poly=[[-74,-95],[74,-95],[70,6]]+[[70*cos(t),70*sin(t)] for t in [pi*i/35 for i in range(1,36)]]
            self.ring(f"Trunnion casting {side}",-13,13,70,paint,axis=front,base=(0,y,164),
                      profile="polygon",polygon=poly,up=X)
            self.ring(f"Pivot collar {side}",84,87,70,lip,axis=(0,side,0),base=H)
            self.ring(f"Pivot seat {side}",87,89,68,dark,axis=(0,side,0),base=H)
        self.ring("Tilt dial",-92,-89,66,gold,47,Y,H)
        for j in range(-46,47):
            a=radians(j*2)
            self.radial(f"Trunnion graduation {j+46}",H,a,54 if j%5==0 else 60,65,-92.2,.7 if j%5==0 else .4,black)
        for j in range(-4,5):
            p=radial(H,51,radians(j*20))
            self.ring(f"Angle marker {j+4}",-92.3,-92,1.65,enamel if j==0 else black,axis=Y,base=p)
        for x in (-59,59):
            self.bolt(f"Clamp {x}",x,-92,164,6,front)

    def gearbox(self):
        self.group="Trunnion"
        self.joint=self.tilt
        self.ring("Tilt pilot",-92,-89,46,paint,axis=Y,base=H)
        self.ring("Vernier rim",-93,-92,45,lip,41,Y,H)
        self.radial("Zero pointer",H,0,37,54,-94,3,enamel,4)
        self.ring("Bearing housing",-73,-12,54,paint,31,X,H)
        self.ring("Nose housing",12,76,54,paint,31,X,H)
        for i,(x,w,r,c,bore) in enumerate([(-79,6,56,lip,28),(-83,4,52,black,28),(-89,6,50,steel,25),
                (-92,3,39,bronze,25),(-95,3,32,black,22),(76,7,56,lip,27),(83,3,54,black,27),
                (86,7,51,steel,26),(93,3,42,chrome,26),(96,3,34,gold,24)]):
            self.ring(f"Stepped bearing seat {i}",x,x+w,r,c,bore,X,H)
        self.bolts("Bearing cap",93,46,10,3.5,X,H)
        for x in (-66,-50,-34,27,43,59):
            self.ring(f"Cooling rib {x}",x,x+4,57,lip,54,X,H)
        for j,x in enumerate((-46,44)):
            for k,(z,t,r,c) in enumerate([(218,5,11,paint),(223,3,8,bronze),(226,3,6,black),(229,6,7,gold),(235,3,5,chrome)]):
                self.ring(f"Oiler {j}.{k}",z,z+t,r,c,base=(x,0,0))
        self.ring("Worm case",-83,-21,23,paint,9,Y,W)
        self.ring("Worm outboard",21,56,23,paint,6,Y,W)
        self.ring("Tilt shaft",57,108,23,steel,axis=Y,base=H)
        self.ring("Tilt clamp",108,117,31,gold,axis=Y,base=H)
        self.ring("Lock stud",117,125,14,black,axis=Y,base=H)
        self.ring("T handle",-57,57,4,chrome,axis=X,base=(0,121,164))
        for side in (-1,1):
            self.ring(f"Ball grip {side}",-8,8,8,enamel,axis=X,base=(side*57,121,164))


    def spindle(self):
        self.group="Spindle"
        self.output=self.drive("Work spindle",self.tilt,X,H,(1,0,0))
        self.gear("Forty tooth wheel",40,2,18,44,(-9,0,164),gold,(0,pi/2,0))
        self.features[-2]["parameters"].update(helixAngle=atan(1/16))
        self.ring("Hollow spindle",-124,104,22,chrome,12,X,H)
        self.features[-2]["expressions"]=[dict(field=dict(stationCoordinate={"_0":1,"_1":0}),
                                              formula=dict(text="-100 mm - drawbar_extension",lengthUnit="mm"))]
        for i,(a,b,r,c,bore) in enumerate([(-118,-110,26,black,22),(-110,-99,30,gold,22),(-99,-95,26,steel,22),
                (-91,-34,25,chrome,22),(-34,-12,31,steel,22),(12,38,31,steel,22),(38,96,26,chrome,22),
                (96,104,24,steel,22),(104,111,38,black,12),(111,118,57,steel,12)]):
            self.ring(f"Spindle journal {i}",a,b,r,c,bore,X,H)
        self.group="Scroll chuck"
        for i,(a,b,r,c,bore) in enumerate([(118,122,60,black,14),(122,155,62,steel,14),
                 (155,160,62,chrome,14),(160,161,57,black,55),(160,161,48,dark,47),
                 (160,161,34,chrome,32),(160,161,23,dark,21)]):
            self.ring(f"Scroll drum {i}",a,b,r,c,bore,X,H)
        self.bolts("Face socket",160,51,6,3.4,X,H,pi/6)
        for j,a in enumerate(angles(3,pi/2)):
            direction=(0,cos(a),sin(a))
            up=(0,-sin(a),cos(a))
            def pt(x,t):
                return (x,t*cos(a),164+t*sin(a))
            for k,(x,length,lo,hi,c) in enumerate([(161,9,12,61,dark),(170,5,13,59,chrome),
                                    (175,6,13,47,steel),(181,6,13,34,chrome),(187,6,13,22,steel)]):
                self.loft(f"Chuck jaw {j+1} · step {k}",[pt(x,(hi+lo)/2),pt(x+length,(hi+lo)/2)],14,c,
                          profile="rectangle",height=hi-lo,up=up)
            for k in range(8):
                self.loft(f"Grip {j}.{k}",[pt(171+3*k,12.7),pt(172+3*k,12.7)],12,black,
                          profile="rectangle",height=.7,up=up)
            self.ring(f"Scroll key collar {j}",61,63,9,chrome,axis=direction,base=(139,0,164))
            self.ring(f"Scroll key square {j}",63,63.2,6,black,axis=direction,base=(139,0,164),
                      profile="rectangle",height=8,up=X)
        self.group="Specimen"
        self.ring("Work arbor",145,235,12.35,chrome,4,X,H)
        self.ring("Driving collar",193,199,18,black,12.35,X,H)
        self.gear("Sample cut · 37 teeth",37,2,19,24.7,(199,0,164),gilt,(0,pi/2,0))
        self.ring("Blank hub",218,225,22,bronze,12.35,X,H)
        self.ring("Center seat",225,235,16,steel,12.35,X,H)
        self.ring("Witness line",218,218.35,31,bronze,30,X,H)
        self.bolts("Work dog",218,26,3,2.6,X,H)
        self.group="Change train"
        for j,(x,z,n,c,ratio) in enumerate([(-109,164,30,gold,1),(-109,114,20,steel,-1.5),(-109,70,24,bronze,1.25)]):
            self.drive(f"Change gear {j+1}",self.tilt,X,(0,0,z),(ratio,0,0))
            self.gear(f"Differential gear {n}T",n,2,8,44 if j==0 else 12,(x,0,z),c,(0,pi/2,0),phase=pi/n if j==1 else 0)
            if j:
                self.ring(f"Stud {j}",-116,-87,6,chrome,axis=X,base=(0,0,z))
                self.bolt(f"Stud nut {j}",-116,0,z,7,left)
        self.joint=self.tilt
        self.box("Change quadrant",-94,0,56,13,26,98,paint,5)

    def tailstock(self):
        self.group="Tailstock"
        self.joint=None
        for i,(z,w,d,h,k) in enumerate([(0,121,179,5,steel),(5,121,179,14,paint),(19,117,175,4,lip),(23,100,132,9,paint)]):
            self.box(f"Tail sole {i}",351,0,z,w,d,h,k,11)
        for y in (-73,73):
            self.bolt(f"Tail bolt {y}",350,y,23,8)
        self.slide=self.drive("Tailstock · quill feed",None,X,O,(0,0,-.5),slide=True)
        self.ring("Live center",-262,-230,18,chrome,axis=left,base=H,endScale=.025)
        for i,(x,y,r,k) in enumerate([(262,269,22,steel),(269,272,22,black),(272,290,22,gold),
                                      (290,297,21,black),(297,397,17,chrome)]):
            self.ring(f"Tail center seat {i}",x,y,r,k,axis=X,base=H)
        self.joint=None
        for i,(x,w,d,b,h) in enumerate([(350,70,105,32,14),(352,61,76,46,79),(351,58,65,125,22)]):
            self.box(f"Tail support {i}",x,0,b,w,d,h,paint,10)
        for y in (-35,35):
            self.loft(f"Tail rib {y}",[(323,y,39),(342,y/2,144)],18,lip,profile="rectangle",height=9,up=Y)
        for i,(a,b,r,k) in enumerate([(308,318,26,gold),(318,323,33,lip),(323,386,31,paint),(386,390,33,lip),
                                      (390,394,29,black),(394,400,26,steel)]):
            self.ring(f"Quill casting {i}",a,b,r,k,17,X,H)
        self.ring("Tail lock",-44,-28,10,steel,axis=Y,base=(352,0,164))
        self.loft("Lock arm",[(352,-44,164),(371,-44,224)],6,chrome)
        self.ring("Lock grip",216,236,7,enamel,base=(371,-44,0),endScale=.8)
        self.drive("Handwheel",None,X,H,(0,0,90))
        self.ring("Advance screw",374,437,7,steel,axis=X,base=H)
        self.ring("Feed boss",406,433,14,gold,7,X,H)
        self.ring("Feed handwheel",413,425,47,black,39,X,H)
        self.ring("Feed trim",425,426,45,chrome,43,X,H)
        for i,a in enumerate(angles(5)):
            self.loft(f"Handwheel spoke {i}",[(420,12*cos(a),164+12*sin(a)),(420,40*cos(a),164+40*sin(a))],7,steel)
        self.ring("Feed handle",426,455,5,chrome,axis=X,base=(0,43,164))
        self.ring("Feed grip",434,464,7,enamel,5,X,(0,43,164))

    def tooling(self):
        self.group="Attachments"
        self.joint=None
        base=(198,18,0)
        self.ring("Slotted faceplate · hub",0,18,26,steel,14,base=base)
        self.ring("Faceplate rim",18,28,64,steel,59,base=base)
        self.ring("Faceplate boss",18,28,27,chrome,14,base=base)
        self.ring("Faceplate register",28,31,24,gold,14,base=base)
        for j,a in enumerate(angles(8)):
            span=tau/16
            self.sector(f"Faceplate land {j}",18,28,59,27,steel,base=base,
                        arc=((a+.06)*180/pi,(a+2*span-.06)*180/pi))
        self.bolts("Faceplate dog screw",28,51,4,3.1,Z,base,pi/8)
        p=(199,-72,0)
        self.ring("Collet shank",0,26,15,steel,8,base=p)
        self.ring("Collet seat",26,31,17,black,8,base=p)
        for i in range(8):
            self.sector(f"Collet finger {i+1}",31,47,18,8,chrome,base=p,arc=(i*45+1,i*45+44))
        q=(254,-64,0)
        self.ring("Drive dog",0,16,21,bronze,12.5,base=q)
        self.box("Driving tang",254,-28,0,10,36,16,bronze,2)
        self.bolt("Dog clamp",233,-64,8,5,left)

    def views(self):
        studio=super().views()[0]["pose"]["studio"]
        studio.update(gradientStart="#071319", gradientEnd="#35505D", exposure=.34,
                      environmentRotation=18,lightRotation=26,shadowSoftness=80,softboxSize=130)
        def view(name,center,half,yaw,pitch,**kw):
            return dict(id=uid(name),name=name,pose=dict(center=center,radius=480,scale=half/(480*1.14),
                        yaw=radians(yaw),pitch=radians(pitch),projection="perspective",studio={**studio,**kw}))
        return [view("Between centers",[167,-25,113],208,-59,18),view("Diviseur",[24,-32,118],175,-51,22),
                view("Thirty seven",[0,-106,121],127,-90,3),view("Three jaws",[126,-15,161],98,-22,19),
                view("Change gears",[-51,-15,130],149,-143,21),view("Attachments",[215,-24,16],102,-68,58),view("Service",[178,-36,146],288,-49,27,explodedPercent=90)]

    def construct(self, cuts):
        self.tilt=self.drive("Trunnion · tilt",None,Y,H,(0,-1,0))
        self.plate(cuts)
        self.frame()
        self.gearbox()
        self.spindle()
        self.tailstock()
        self.tooling()
        self.explode={"Saddle":((0,0,-1),71),"Divisions":(front,99),"Crank":(front,179),"Trunnion":(Z,94),
                      "Worm":(front,36),"Spindle":(X,37),"Scroll chuck":(X,112),"Change train":(left,89),"Tailstock":(X,222),"Specimen":(X,164),"Attachments":(front,118)}
        model=self.package()
        model["documentId"]=str(NS)
        name="drawbar_extension"
        model["parameterIdentities"]={name:uid(name)}
        model["parameters"]=[dict(name=name,kind="length",formula=dict(text="24 mm",lengthUnit="mm"))]
        model["configurations"]=[]
        for label,length,finish in [("Toolroom",24,"turnedBrass"),("Long drawbar",44,"turnedAluminum")]:
            options=[dict(kind="finish",target=b["id"],value=finish) for b in self.bodies
                     if b["name"] in ("Scroll drum 1","Crank boss","Sector lock","Tilt dial","Plunger 2")]
            model["configurations"].append(dict(id=uid(label),name=label,options=options,overrides=[
                dict(bindings={},formula=dict(text=f"{length} mm",lengthUnit="mm"),
                     parameterId=uid(name),parameterName=name)]))
        return model


if __name__ == "__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable")
    parser.add_argument("output", type=Path)
    parser.add_argument("--cuts",type=Path)
    args=parser.parse_args()
    nautilus.NAMESPACE=NS
    cache=args.cuts or args.output.with_suffix(".plate.json")
    if not cache.exists():
        perforate(args.executable,cache)
    model=Head().construct(json.loads(cache.read_bytes()))
    write(args.output,model)
    print(len(model["bodies"]),"bodies",len(model["features"]),"features",flush=True)
