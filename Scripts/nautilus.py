#!/usr/bin/env python3
"""Build Nautilus from editable MacCad features. Usage: nautilus.py NEW-DIRECTORY.maccad"""
import argparse
from collections import defaultdict
import json
from math import cos, sin, radians, tau, pi, sqrt
from pathlib import Path
from uuid import UUID, uuid5

NAMESPACE = UUID("b017d27a-fca7-4793-bc40-6027d267f5a1")
X, Y, Z = (1, 0, 0), (0, 1, 0), (0, 0, 1)
O = (0, 0, 0)
navy = dict(hex="#134472", metallic=0.56, roughness=0.28, texture="metallicFlake")
dark = dict(hex="#081D37", metallic=0.5, roughness=0.32)
bronze = dict(hex="#D9933F", metallic=0.87, roughness=0.235, texture="polished")
amber = dict(hex="#F2AB36", metallic=0.53, roughness=0.23)
gold, silver, steel, rubber = "turnedBrass", "turnedAluminum", "groundSteel", "rubber"
copper, black, red, chrome = "copper", "anodizedBlack", "anodizedRed", "polishedSteel"


def uid(k):
    return str(uuid5(NAMESPACE, str(k)))


def add(p, v, k=1):
    return [round(a + k*b, 9) for a, b in zip(p, v)]


def vector(a, axis=Z):
    return (cos(a), sin(a), 0) if axis == Z else (0, cos(a), sin(a))


def angles(n, offset=0):
    return [offset + tau*i/n for i in range(n)]


class Nautilus:
    def __init__(self):
        self.features, self.bodies = [], []
        self.groups = defaultdict(list)
        self.joints = []
        self.group = "Frame"
        self.joint = None

    def drive(self, name, parent, axis, pivot=O, ratios=(0, 0, 0), slide=False):
        self.joints.append(dict(name=name, parent=parent, axis=axis, pivot=pivot, ratios=ratios,
                                linear=slide, bodies=[]))
        self.joint = len(self.joints)-1
        return self.joint

    def feature(self, name, kind, params, color=None, source=None):
        fid = uid("feature" + str(len(self.features)))
        inputs = [] if source is None else [dict(kind="feature", role="source", featureId=source)]
        outputs = []
        if color:
            bid = uid("body" + str(len(self.bodies)))
            key = ("spur-gear/" if kind == "spurGear" else "spatial/") + fid
            outputs.append(dict(bodyId=bid, disposition="create", provenanceKey=key))
            self.bodies.append(dict(id=bid, name=name, visible=True, appearance=color))
            self.groups[self.group].append(bid)
            if self.joint is not None:
                self.joints[self.joint]["bodies"].append(bid)
        self.features.append(dict(enabled=True, id=fid, name=name, type=kind, parameters=params, inputs=inputs, outputs=outputs))
        return fid

    def loft(self, name, points, width, color, profile="circle", height=4, wall=0, **options):
        path = dict(smooth=len(points)>2, closed=False, stations=[dict(point=p) for p in points])
        spine = self.feature(name+" · axis", "spatial", {"path":{"_0":path}})
        params = dict(profile=profile, width=width, height=height, wall=wall, railCount=0, endScale=1, twist=0, ruled=False)
        params.update(options)
        self.feature(name, "spatial", {"loft":{"_0":params}}, color, spine)

    def ring(self, name, start, end, r, color, inner=0, axis=Z, base=O, **opts):
        self.loft(name, [add(base,axis,start),add(base,axis,end)],2*r,color,wall=(r-inner if inner else 0),**opts)

    def bolts(self, name, pos, radius, n, size, axis=Z, base=O, offset=0, color=steel, washers=True):
        for j,a in enumerate(angles(n,offset)):
            p = add(add(base,axis,pos),vector(a,axis),radius)
            title = f"{name} {j+1:02}"
            if washers:
                self.ring(title+" seat",0,0.24*size,1.32*size,black,axis=axis,base=p)
            self.ring(title,0.24*size if washers else 0,1.04*size,size,color,axis=axis,base=p,
                      profile="polygon",polygon=[[size*cos(q),size*sin(q)] for q in angles(6,a)])
            self.ring(title+" socket",1.04*size,1.055*size,0.42*size,black,axis=axis,base=p,
                      profile="polygon",polygon=[[0.42*size*cos(q),0.42*size*sin(q)] for q in angles(6,a)])

    def gear(self,name,teeth,module,width,bore,center,color,rotation=O,phase=0,mate=0,spiral=0,rim=0):
        params = dict(teeth=teeth, module=module, faceWidth=width, boreDiameter=bore, phase=phase, toothThinning=0.5)
        if rim:
            params["rimThickness"]=rim
        if mate:
            params.update(bevelMateTeeth=mate, helixAngle=radians(spiral))
        fid=self.feature(name,"spurGear",params,color)
        bid=self.bodies[-1]["id"]
        self.feature(name+" · mount","transform",dict(translation=center,rotation=rotation))
        self.features[-1].update(inputs=[dict(bodyId=bid,featureId=fid,kind="body",role="target")],
                                 outputs=[dict(bodyId=bid,disposition="update",provenanceKey="target/"+bid)])

    def screw(self, parent):
        self.group="Propeller"
        self.ring("Pitch barrel",165,245,54,bronze,26,X)
        self.ring("Shaft coupling",160,173,35,steel,20,X)
        for i,(x,r,c) in enumerate([(161,48,black),(165,54,gold),(169,55,steel),(237,55,gold),(241,55,black),(245,54,chrome)]):
            self.ring(f"Hub race {i+1}",x,x+3,r,c,35,X)
        self.ring("Spinner",248,306,52,bronze,axis=X,endScale=0.085,
                  controls=[dict(fraction=t,scale=s,twistDegrees=0) for t,s in [(0.23,.975),(.55,.84),(.78,.62),(.94,.34)]])
        self.ring("Propeller boss",305,309,6,black,axis=X)
        self.ring("Cathodic plug",309,311,4,steel,axis=X)
        self.bolts("Spinner bolt",248,49,12,2.6,X,color=gold)
        self.group="Hydraulics"
        self.drive("Crosshead",parent,X,ratios=(0,0,.37),slide=True)
        self.ring("Hydraulic pushrod",-82,205,6.7,chrome,axis=X)
        self.ring("Pitch yoke",194,214,25,gold,7,X)
        for i,a in enumerate(angles(5,0.27)):
            radial=vector(a,X)
            tangent=vector(a+pi/2,X)
            origin=(205,0,0)
            self.group=f"Blade {i+1}"
            self.drive(f"Trunnion {i+1}",parent,radial,origin,ratios=(0,0,1))
            for j,(u,v,r,c) in enumerate([(25,52,11,steel),(52,57,25,black),(57,60,24,chrome),(60,67,20,bronze),(67,69,19,gold)]):
                self.ring(f"Blade {i+1} seat {j+1}",u,v,r,c,axis=radial,base=origin)
            # Sections sweep aft and twist from the root into the rounded tip.
            # Vary thickness independently of chord to keep a full root.
            up=add([k*cos(.83) for k in tangent],X,sin(.83))
            stations=[(.08,1.56,.98,-3,-2,0),(.22,2.48,.89,-9,-9,2),(.43,3.46,.72,-17,-16,6),
                      (.65,4.04,.54,-23,-18,10),(.80,3.80,.39,-27,-13,14),(.92,2.73,.28,-30,-1,18),
                      (.98,1.51,.17,-31,9,22),(.996,.72,.09,-31.4,12,23)]
            controls=[dict(fraction=t,scale=s,heightScale=h,twistDegrees=w,offset=[dx,dy]) for t,s,h,w,dx,dy in stations]
            self.loft(f"Blade {i+1} · swept foil",[add(origin,radial,68),add(origin,radial,223)],43,bronze,
                      "ellipse",height=18,up=up,controls=controls,twist=-31.5,endScale=.18,endHeightScale=.05,endOffset=[13,23])
            for q in angles(6):
                p=add(add(origin,tangent,21*cos(q)),X,21*sin(q))
                self.ring(f"Root pin {i+1}",60,62,1.8,steel,axis=radial,base=p)

    def views(self):
        studio = dict(aperture=4,backdrop="customGradient",colorBounce=20,depthOfField=False,draftAnalysis=False,
                      draftAngle=3,draftDirection="+Z",environment="atelier",environmentIntensity=95,environmentRotation=50,
                      explodedPercent=0,exposure=0.57,fillFilter="#CEE5FF",fillIntensity=58,filmStrength=80,finish="original",
                      focalLengthMM=75,focusOffsetMM=0,framesForHD=True,gradientAngle=45,gradientEnd="#263E58",gradientStart="#020912",
                      keyFilter="#FFF5E0",keyIntensity=110,lightRig="gallery",lightRotation=-15,matchEnvironment=False,
                      occlusionRadiusMM=12,rayTracing=False,reflectionDepth=1,reflectionQuality="standard",reflectionShadows=False,
                      reflections=99,rimFilter="#FFFFFF",rimIntensity=146,shadowQuality="standard",shadowSoftness=73,
                      showsAmbientOcclusion=True,showsGroundShadow=True,showsModelEdges=False,softboxLift=0,softboxShape="strip",
                      softboxSize=108,transparentPNG=False,zebraAngle=0,zebraCount=16,zebraStripes=False)
        def view(name,center,half,yaw,elev,**options):
            return dict(id=uid("view " + name),name=name,pose=dict(center=center,radius=940,scale=half/(940*1.14),
                        yaw=radians(yaw),pitch=radians(elev),projection="perspective",studio={**studio,**options}))
        return [view("Nautilus",[44,0,179],475,-37,14),
                view("Cavitation",[141,0,1],282,-35,10,lightRotation=35),
                view("Trident",[205,0,0],265,-3,2,lightRotation=35),
                view("Sun gear",[0,0,392],193,-44,57,lightRotation=50,explodedPercent=100),
                view("Drydock",[44,0,223],731,-51,13,explodedPercent=78),
                view("Spiral pair",[-37,0,503],104,-52,19,lightRotation=28),
                view("Tailshaft",[22,0,26],140,-86,5,lightRotation=32)]

    def package(self):
        groups=[]
        for k,ids in self.groups.items():
            axis,length=self.explode.get(k,(X,90))
            groups.append(dict(name=k,id=uid(k+" group"),bodyIds=ids,direction=axis,distance=length))
        return dict(schemaVersion=1,writtenWithOCCT="8.0.2",documentId=uid("Nautilus"),displayLengthUnit="mm",revision=1,
                    bodies=self.bodies, features=self.features,payloads=[],sketchVisibility={},savedCameraViews=self.views(),
                    explodedView=dict(groups=groups),compoundMotion=dict(joints=self.joints))

    def sector(self,name,start,end,r,inner,color,axis=Z,base=O,arc=(-8,205)):
        ts=[radians(arc[0]+(arc[1]-arc[0])*i/29) for i in range(30)]
        points=[[R*cos(a),R*sin(a)] for R,aa in [(r,ts),(inner,reversed(ts))] for a in aa]
        self.ring(name,start,end,r,color,axis=axis,base=base,profile="polygon",polygon=points,up=X if axis==Z else Y)

    def transmission(self):
        self.group="Input"
        head=(0,0,505)
        self.drive("Input",None,X,head,(9.6,0,0))
        self.gear("Input pinion",24,4,19.2,32,(-64,0,505),steel,(0,pi/2,0),mate=32,spiral=20)
        self.ring("Input spindle",-266,-42,16,chrome,axis=X,base=head)
        self.ring("Pinion keeper",-44.8,-41,21,gold,16,X,head)
        self.ring("Input locknut",-42,-37,13,black,axis=X,base=head,profile="polygon",
                  polygon=[[13*cos(a),13*sin(a)] for a in angles(6)])
        self.ring("Locknut stud",-37,-36,7,steel,axis=X,base=head)
        for j,(x,w,r,c) in enumerate([(-254,8,26,black),(-246,13,57,navy),(-233,4,56,gold),
                                      (-229,32,32,steel),(-197,19,25,navy),(-90,26,23,gold)]):
            self.ring(f"Drive coupling {j+1}",x,x+w,r,c,16,X,head)
        self.bolts("Input dog",-229,45,10,6,X,head,color=chrome)
        self.group="Bell"
        self.joint=None
        for j,(x,w,r,c) in enumerate([(-179,12,44,black),(-167,9,61,navy),(-158,46,53,navy),
                                      (-112,4,54,gold),(-108,14,62,navy),(-94,4,41,steel)]):
            self.ring(f"Head bearing casing {j+1}",x,x+w,r,c,17,X,head)
        for a in angles(16):
            self.ring("Bearing flute",-158,-112,4,navy,axis=X,base=add(head,vector(a,X),53))
        self.bolts("Head stud",-94,52,12,4.8,X,head,color=steel)
        self.sector("Head casting",413,571,112,101,navy,arc=(3,146))
        self.sector("Crown cap",571,585,119,92,navy,arc=(3,146))
        self.sector("Crown accent",574,577,120,119,gold,arc=(3,146))
        for a in range(9,145,12):
            p=add(O,vector(radians(a)),111)
            self.ring("Bell rib",418,571,4.6,navy,base=p)
            self.ring("Cap screw",585,590,5,chrome,base=add(O,vector(radians(a)),105))
        self.ring("Gearbox deck",394,411,132,navy,25)
        self.ring("Upper lip",411,417,118,navy,35)
        self.ring("Upper flange",404,407,133,gold,129)
        self.ring("Oil dam",417,422,78,black,35)
        self.ring("Oil seal",422,427,39,steel,16)
        self.bolts("Upper deck bolt",411,125,24,4.6,offset=pi/24)
        self.group="Sun"
        self.drive("Vertical input",None,Z,ratios=(-7.2,0,0))
        self.gear("Upper spiral crown",32,4,14.4,32,(0,0,457),gold,phase=pi/32,mate=24,spiral=-20)
        self.ring("Quill",339,479,16,chrome)
        self.ring("Upper gear boss",431,457,30,steel,16)
        self.ring("Retainer",472,477,22,steel,16)
        self.bolts("Crown screw",471.4,29,8,3)
        self.gear("Sun wheel",20,4.5,28,32,(0,0,340),gold)
        self.group="Reduction"
        self.joint=None
        self.gear("Annulus",60,4.5,28,0,(0,0,340),steel,rim=12)
        self.ring("Stationary cage",324,380,158,navy,152.625)
        self.ring("Outer race",375,385,164,navy,140)
        self.ring("Annulus trim",370,374,159,gold,158)
        self.group="Bell"
        self.sector("Outer shoulder",385,394,145,34,navy)
        self.sector("Sight line",389,391,146,145,chrome)
        self.group="Reduction"
        self.bolts("Reduction fastener",385,154,24,5,color=gold)
        self.ring("Lower flange",307,324,164,navy,144)
        self.ring("Parting line",323,326,164,black,158)
        self.bolts("Lower flange fastener",326,161,24,3,offset=pi/24,washers=False)
        for a in angles(24):
            self.ring("Annulus rib",326,370,3.6,navy,base=add(O,vector(a),158))
        self.group="Carrier"
        carrier=self.drive("Carrier",None,Z,ratios=(-1.8,0,0))
        self.ring("Spider",316,335,115,steel,20)
        self.ring("Thrust plate",310,316,68,gold,20)
        self.ring("Carrier sleeve",295,339,20,steel,16)
        self.ring("Vertical output",50.4,337,16,chrome)
        for j,a in enumerate(angles(4)):
            p=add(O,vector(a),90)
            self.joint=carrier
            self.ring("Planet journal",335,373,10.5,chrome,base=p)
            self.ring("Planet cap",368,374,17,gold,10.5,base=p)
            self.ring("Planet screw",373,377,8,black,base=p)
            self.drive(f"Planet {j+1}",carrier,Z,p,(5.4,0,0))
            self.gear(f"Planet {j+1}",20,4.5,28,21,add(p,Z,340),chrome,phase=pi/20)
        self.joint=carrier
        self.gear("Lower pinion",20,4,21.6,32,(0,0,72),steel,(pi,0,0),mate=36,spiral=20)
        self.ring("Lower boss",72,94,25,gold,16)
        self.joint=None
        self.group="Reduction"
        self.ring("Steering stator",281,307,147,navy,70)
        self.ring("Stator base",271,281,153,black,69)
        self.ring("Stator land",276,279,154,steel,153)
        self.bolts("Stator bolt",307,132,20,6,color=chrome)
        for j,a in enumerate(angles(72)):
            self.ring(f"Azimuth index {j}",284,304 if j%6==0 else 293,1.6 if j%6==0 else 1,gold if j%6==0 else silver,base=add(O,vector(a),147))

    def pod(self):
        self.group="Tower"
        self.ring("Turntable",241,266,135,navy,38)
        self.ring("Azimuth thrust race",266,271,119,chrome,38)
        self.ring("Steering trim",246,251,136,gold,135)
        self.ring("Neck flange",229,241,102,navy,38)
        self.ring("Neck seal",226,229,95,black,38)
        self.bolts("Steering bolt",266,127,24,4,offset=pi/24,color=chrome,washers=False)
        self.sector("Column",92,226,72,54,navy)
        self.sector("Stanchion",96,224,76,70,navy,arc=(22,164))
        for a in range(5,196,15):
            self.ring("Column rib",91,225,4,navy,base=add(O,vector(radians(a)),72))
        for j,(z,w,r,c) in enumerate([(89,6,77,navy),(95,5,69,gold),(100,17,57,navy),(117,6,37,steel),
                                    (198,5,39,chrome),(203,9,59,navy),(212,4,65,amber),(216,10,82,navy)]):
            self.ring(f"Gland {j+1}",z,z+w,r,c,16)
        for j,x in enumerate([-77,-61,51]):
            y=-(78-abs(x)*.2)
            pts=[(x,y,241),(x,y,197),(x-6,y,162),(x-18,y,137),(x-22,y,89),(x-22,y+13,58),(x-22,y+25,28)]
            self.loft(f"Oil return {j+1}",pts,9,copper)
            for z,w,r,c in [(218,13,7,steel),(231,9,9,gold),(201,5,5.7,black)]:
                self.ring("Union",z,z+w,r,c,base=(x,y,0))
        self.group="Pod"
        self.ring("Tail cone",-203,-85,6,navy,axis=X,endScale=15,
                  controls=[dict(fraction=t,scale=s,twistDegrees=0) for t,s in [(.08,6),(.33,11.1),(.7,14.3)]])
        for j,(x,w,r,c) in enumerate([(-85,7,91,steel),(-78,4,92,black),(-74,13,97,navy)]):
            self.ring(f"Tail land {j}",x,x+w,r,c,8,X)
        self.sector("Lower casting",-61,53,91,81,navy,X,arc=(-88,65))
        self.ring("Lower split",53,61,97,navy,22,X)
        self.ring("Lip seal",61,65,82,gold,24,X)
        self.bolts("Pod screw",61,89,20,5,X,color=chrome)
        self.sector("Bearing cradle",65,155,58,40,navy,X,arc=(-88,65))
        self.ring("Aft casing",150,159,58,navy,26,X)
        self.ring("Aft seal",159,161,53,black,25,X)
        self.bolts("Aft cap",159,54,14,3,X,washers=False)
        self.loft("Skeg",[(-84,0,-200),(-39,0,-63)],53,navy,"ellipse",height=9,up=X,endScale=3.65,endHeightScale=4)
        self.loft("Skeg shoe",[(-85,0,-207),(-84,0,-200)],49,gold,"ellipse",height=8,up=X,endScale=1.08)
        self.group="Bearings"
        for j,x in enumerate([74,138]):
            for k,(r,inner) in enumerate([(25,20),(40,35)]):
                self.ring(f"Race {j+1}.{k+1}",x-9,x+9,r,chrome,inner,X)
            for a in angles(16):
                self.ring("Roller",x-6,x+6,4.9,gold,axis=X,base=add(O,vector(a,X),30))
            self.ring("Roller cage",x+6,x+7,34,steel,26,X)

    def construct(self):
        self.explode={"Propeller":(X,175),"Hydraulics":(X,60)}
        for i,a in enumerate(angles(5,.27)):
            self.explode[f"Blade {i+1}"]=(vector(a,X),145)
        self.explode.update(Input=((-1,0,0),260),Bell=(Z,360),Sun=(Z,184),Reduction=(Z,12),
                            Carrier=(Z,12),Tower=((0,1,0),145),Pod=((-1,0,0),165),Bearings=(X,67))
        self.transmission()
        steer=self.drive("Azimuth",None,Z,ratios=(0,1,0))
        self.pod()
        prop=self.drive("Output",steer,X,ratios=(1,20/36,0))
        self.group="Shaft"
        self.gear("Propeller crown",36,4,12,40,(40,0,0),gold,(0,-pi/2,0),pi/36,20,-20)
        self.ring("Hollow tailshaft",28,194,20,chrome,7,X)
        self.ring("Thrust collar",40,53,33,steel,20,X)
        self.ring("Spacer",83,129,23,steel,20,X)
        self.screw(prop)
        return self.package()


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output",type=Path)
    options=parser.parse_args()
    package=Nautilus().construct()
    options.output.mkdir()
    (options.output/"manifest.json").write_text(json.dumps(package,ensure_ascii=False,separators=(",",":"),sort_keys=True)+"\n")
    print(len(package['bodies']), "bodies")
