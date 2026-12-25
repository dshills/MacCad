#!/usr/bin/env python3
"""Build Tempesta from native MacCad features. X forward, Y across the axles, Z up, in mm."""
import argparse
import hashlib
import json
from math import atan2, cos, dist, pi, radians, sin, tau
from pathlib import Path
from uuid import UUID

import nautilus
from nautilus import Nautilus, uid, add, angles, X, Y, Z, O, steel, black, rubber, chrome
from argento import Argento
from falco_pro import Pro
from portofino import Runabout

MODEL = "366 Tempesta.maccad"
NS = UUID("3549b68a-a877-4215-8efc-a523fa6a8468")
FRONT, REAR = (720,0,305), (-720,0,325)
PIVOT = (-114,0,443)
RAKE = (-sin(radians(24)),0,cos(radians(24)))
UPPER = add(add(FRONT,RAKE,710),X,-38)
RED, CF, TIRE = "rossoMetallic","carbonTwill","slickRubber"
MG, TI, MILLED = "forgedMagnesium","brushedTitanium","milledAluminum"
GOLD = dict(hex="#EBA637",metallic=.84,roughness=.23,texture="anodized")
ICE = dict(hex="#CCF7FF",metallic=.13,roughness=.12)
INK = dict(hex="#090C11",metallic=.31,roughness=.29)
RUBY = dict(hex="#920518",metallic=.61,roughness=.21,texture="metallicFlake")
ORANGE = dict(hex="#E75815",metallic=.23,roughness=.36)
FRAME, BODY, DRIVE, TAIL = "Deltabox", "Aerodynamic shell", "Traction unit", "Seat unit"
PARAMS = {"tank_rise": 0, "screen_lift": 0}


def polar(c,r,a,y=0):
    return add(c,(r*cos(a),y,r*sin(a)))


class Tempesta(Nautilus):
    rect = Argento.rect
    join = Pro.join

    def __init__(self):
        super().__init__()
        nautilus.NAMESPACE = NS
        self.consumed = set()
        self.explode = {}
        self.sketches = {}

    def feature(self,*args,**kwargs):
        fid = super().feature(*args,**kwargs)
        self.features[-1]["componentId"] = uid("component "+self.group)
        return fid

    def section(self,name,direction=Z,travel=1,joint=None):
        self.group,self.joint = name,joint
        self.explode[name] = (direction,travel)

    def skin(self,name,rows,finish,depth=2):
        return Runabout.surface(self,name,rows,depth,finish,False)

    def tube(self,name,start,end,dia,color,**kw):
        self.loft(name,[start,end],dia,color,**kw)

    def plate(self,name,xz,y0,y1,color):
        self.ring(name,min(y0,y1),max(y0,y1),1,color,axis=Y,profile="polygon",up=X,
                  polygon=[(x,-z) for x,z in xz])

    def socket(self,name,p,s,r=6,finish=steel):
        self.ring(name,0,s*r*.62,r,finish,axis=Y,base=p)
        self.ring(name+" drive",s*r*.62,s*r*.66,r*.55,INK,axis=Y,base=p,up=X,
                  profile="polygon",polygon=[(r*.55*cos(a),r*.55*sin(a)) for a in angles(6)])

    def tyre(self,name,c,wide):
        # Closed casing section around the bead seats, revolved about the axle.
        w,h = (100,325) if wide else (60,305)
        profile = [(215,-w*.82),(226,-w*.85),(232,-w*.86)]
        profile += [(235+(h-235)*cos(t),w*sin(t)) for t in
                    [pi*(i/32-.5) for i in range(33)]]
        profile += [(232,w*.86),(226,w*.85),(215,w*.82),(215,w*.76),
                    (242,w*.84),(267,w*.76),(h-19,w*.43),(h-10,0),
                    (h-19,-w*.43),(267,-w*.76),(242,-w*.84),(215,-w*.76)]
        ids = [uid(f"{name} edge {i}") for i in range(len(profile))]
        entities = [dict(id=k,kind="line",start=p,end=profile[(i+1)%len(ids)],construction=False)
                    for i,(p,k) in enumerate(zip(profile,ids))]
        constraints = [dict(id=uid(k+" join"),kind="coincident",
                       refs=[dict(entityId=k,role="end"),dict(entityId=ids[(i+1)%len(ids)],role="start")])
                       for i,k in enumerate(ids)]
        frame = dict(origin=O,xDirection=X,yDirection=Y)
        sketch = self.feature(name+" section","sketch",dict(frame=frame,entities=entities,constraints=constraints))
        self.features[-1]["inputs"] = [dict(kind="datum",plane="XY",role="support")]
        self.sketches[sketch] = False
        turn = self.feature(name,"revolve",dict(mode="newBody",axis="sketchY",angle=tau),TIRE)
        body = self.bodies[-1]["id"]
        self.features[-1]["inputs"] = [dict(kind="feature",role="profile",featureId=sketch)]
        self.features[-1]["outputs"][0]["provenanceKey"] = "profile/"+hashlib.sha256(",".join(sorted(ids)).encode()).hexdigest()
        self.feature(name+" seat","transform",dict(rotation=O,translation=c))
        self.features[-1].update(inputs=[dict(kind="body",role="target",bodyId=body,featureId=turn)],
                                 outputs=[dict(bodyId=body,disposition="update",provenanceKey="target/"+body)])

    def wheel(self,front,parent):
        c = FRONT if front else REAR
        side = "Front" if front else "Rear"
        w = 49 if front else 81
        name = side+" wheel"
        self.section(name,X if front else (-1,0,0),360)
        self.drive(name,parent,Y,c,(1 if front else 305/325,0,0))
        self.tyre(side+" slick",c,not front)
        def rim(n,a,b,r,t,finish):
            self.ring(side+" "+n,a,b,r,finish,t,Y,c)
        rim("rim well",-w,w,215,203,MG)
        rim("carrier",-57,57,50,22,MG)
        for s in (-1,1):
            rim("rolled lip",s*(w-6),s*(w+4),224,204,MG)
            rim("pinstripe",s*(w+4),s*(w+5),219,214,RED)
            rim("bead",s*(w+4),s*(w+5),211,209,TI)
            rim("bearing",s*57,s*60,36,21,steel)
            rim("seal",s*60,s*61,31,21,black)
        for a in angles(5,.14):
            def fan(label,coords,d):
                pts = [polar(c,r,a+b) for r,b in coords]
                self.plate(side+" "+label,[(x,z) for x,y,z in pts],-d,d,MG)
            fan("forged root",[(42,-.36),(42,.43),(119,.25),(130,.05),(110,-.01)],17)
            fan("trailing spoke",[(92,.02),(117,.13),(210,-.07),(210,-.16),(149,-.02)],12)
            fan("leading spoke",[(91,.15),(99,.31),(210,.57),(210,.45),(141,.24)],12)
        for s in ([-1,1] if front else [-1]):
            self.rotor(side,c,s,front)
        if not front:
            rim("belt flange",111,118,135,110,black)
            rim("toothed pulley",118,144,131,109,TI)
            rim("belt retainer",144,148,135,110,MG)
            rim("pulley hub",61,144,46,22,TI)
            for a in angles(7):
                self.tube("Pulley web",polar(c,40,a,134),polar(c,117,a+.25,134),22,MG)
                self.socket("Pulley bolt",polar(c,37,a,144),1)
        self.joint = None

    def rotor(self,side,c,s,front):
        y,r = (76,165) if front else (101,115)
        inner = r-38
        face = s*y
        # Through-drilled rings and separate bobbins rotate with the wheel.
        target = len(self.bodies)
        self.ring(side+" floating disc",face-3,face+3,r,steel,inner,Y,c)
        for a in angles(18 if front else 12):
            for k in range(3):
                p = polar(c,r-7-k*11,a+.045*k,face)
                self.ring("Cooling drill",-5,5,3.8,steel,axis=Y,base=p)
        for start in range(target+1,len(self.bodies),30):
            self.join(target,*range(start,min(start+30,len(self.bodies))),op="cut")
        self.ring("Disc spider",face-3,face+3,inner,MG,inner-18,Y,c)
        self.ring("Carrier flange",s*60,face+3*s,57,black,30,Y,c)
        for a in angles(10 if front else 8):
            self.tube("Spider arm",polar(c,49,a,face),polar(c,inner-11,a+.20,face),13,MG)
            p = polar(c,inner-4,a+.2,face)
            self.ring("Drive bobbin",-5,5,9,GOLD,4,Y,p)
            self.socket("Hub bolt",polar(c,45,a,face+s*3),s,5,TI)

    def chassis(self):
        self.section("Steering head",Z,170)
        self.steer = self.drive("Steering",None,RAKE,UPPER,(0,1,0))
        self.section("Fork sliders",X,196)
        self.fork = self.drive("Fork compression",self.steer,RAKE,FRONT,(1,0,0),True)
        self.joints[-1]["track"] = [dict(phase=a,value=v) for a,v in [(0,0),(90,48),(205,0),(360,0)]]
        self.section("Swingarm",(-1,0,0),150)
        self.arm = self.drive("Swingarm",None,Y,PIVOT,(1,0,0))
        self.joints[-1]["track"] = [dict(phase=a,value=v) for a,v in [(0,0),(145,4.5),(270,0),(360,0)]]
        self.wheel(True,self.fork)
        self.wheel(False,self.arm)

    def fork_assembly(self):
        self.section("Steering head",Z,170,self.steer)
        def leg(s,t,d=0):
            return add(add(FRONT,(0,110*s,0)),RAKE,t) if not d else add(leg(s,t),Y,d)
        for t in (480,711):
            self.tube("Triple clamp",leg(-1,t),leg(1,t),108,MG,profile="rectangle",height=29,up=X)
            for s in (-1,1):
                self.tube("Yoke pinch",leg(s,t-16),leg(s,t+16),76,MG)
        self.section(FRAME)
        self.tube("Steering tube",UPPER,add(UPPER,RAKE,-195),101,TI)
        for s in (-1,1):
            self.section("Steering head",Z,170,self.steer)
            for a,b,r,f in [(280,454,29,GOLD),(454,682,30,GOLD),(682,735,29,GOLD),
                            (735,747,27,TI),(747,754,21,"anodizedBlue"),(754,759,9,GOLD),
                            (275,289,32,MG),(289,295,32,GOLD),(269,275,27,black)]:
                self.tube("Fork sleeve",leg(s,a),leg(s,b),2*r,f)
            self.tube("Clip-on",leg(s,711),add(leg(s,711),(-103,s*245,19)),25,TI)
            bar = add(leg(s,711),(-53,s*126,13))
            end = add(bar,(-60,s*132,6))
            self.tube("Grip",bar,end,33,rubber)
            for t in (0,.045,.33,.38,.74,.79,.96):
                self.tube("Grip rib",add(bar,(-60,s*132,6),t),add(bar,(-60,s*132,6),t+.03),36,INK)
            self.tube("Bar end",end,add(end,(-8,14*s,-2)),36,MG)
            self.tube("Master cylinder",add(bar,(-21,0,0)),add(bar,(43,0,0)),39,black)
            self.loft("Adjustable lever",[add(bar,v) for v in [(34,0,0),(62,s*26,3),(36,s*84,-8),
                                                            (8,s*144,-22),(14,s*153,-23)]],14,TI)
            self.ring("Lever fulcrum",0,25,10,RED,axis=Z,base=add(bar,(41,0,0)))
            self.section("Fork sliders",X,196,self.fork)
            for a,b,r,f in [(-13,105,28,MG),(95,108,30,black),(107,388,21,chrome),(110,121,23,steel)]:
                self.tube("Stanchion",leg(s,a),leg(s,b),2*r,f)
            self.ring("Axle clamp",s*91,s*139,35,MG,20,Y,FRONT)
            self.socket("Axle nut",leg(s,0,29*s),s,20,TI)
            # Radial calipers straddle the swept band, tangential to the disc.
            for pad in (64,88):
                self.plate("Radial caliper",[(540,320),(535,369),(554,417),(602,461),
                          (639,463),(653,438),(624,401),(595,355),(585,318)],
                          s*(pad-8),s*(pad+8),RUBY)
            for a in (2.39,2.63,2.86):
                p = polar(FRONT,164,a,s*95)
                self.ring("Piston cylinder",0,16*s,23,RED,axis=Y,base=p)
                self.socket("Caliper screw",add(p,Y,s*16),s,8,chrome)
            for t,q in [(20,(560,s*104,347)),(93,(602,s*104,435))]:
                self.tube("Radial mount",leg(s,t),q,29,MG)
                self.socket("Caliper fixing",q,s,10)
            self.tube("Mudguard stay",leg(s,97),(575,80*s,598),24,CF,profile="rectangle",height=9,up=X)
        self.ring("Front spindle",-139,139,20,steel,13,Y,FRONT)
        for i,(a,b) in enumerate([(26,87),(87,164)]):
            rows = []
            for j in range(7):
                angle = radians(a+(b-a)*j/6)
                rows.append([polar(FRONT,329-37*v*v,angle,v*79) for v in [-1,-.94,-.68,0,.68,.94,1]])
            self.skin("Front hugger",rows,CF if i else RED,3)

    def rear_assembly(self):
        self.section("Swingarm",(-1,0,0),150,self.arm)
        self.ring("Swingarm pivot",-186,186,55,MG,23,Y,PIVOT)
        self.ring("Rear spindle",-186,186,21,steel,14,Y,REAR)
        for s in (-1,1):
            y = -142 if s < 0 else 169
            self.plate("Box swingarm",[(-773,309),(-745,361),(-590,398),(-408,500),(-300,520),
                      (-124,499),(-87,412),(-220,359),(-493,329),(-740,288)],y-20,y+20,TI)
            face = y+s*20
            self.plate("Swingarm relief",[(-680,332),(-554,375),(-387,469),(-283,489),(-164,465),
                      (-245,399),(-495,355)],face,face+2*s,MG)
            self.plate("Forging rib",[(-658,333),(-446,375),(-259,410),(-171,475),(-243,386),
                       (-468,355)],face+s*2,face+s*5,TI)
            self.rect("Axle adjuster",(-718,325),112,50,13,face,face+s*5,black)
            self.socket("Rear lock",(-720,face+s*5,325),s,21,TI)
            self.socket("Swingarm plug",(-114,188*s,443),s,27,MG)
            self.socket("Pivot lock",(-114,205*s,443),s,16,chrome)
            self.tube("Hugger bracket",(-504,y,395),(-428,s*106,550),17,MG)
            self.tube("Shock bridge",(-336,y,457),(-315,0,450),35,MG)
        self.plate("Rear caliper",[(-667,240),(-616,254),(-585,314),(-594,344),(-648,335),(-682,270)],-125,-96,RED)
        self.skin("Rear hugger",[[polar(REAR,358-47*v*v,radians(a),v*112) for v in (-1,-.89,-.5,.5,.89,1)]
                                for a in (12,29,46,63,80,94)],CF,3)
        self.section(FRAME)
        self.ring("Pivot shaft",-190,190,23,steel,axis=Y,base=PIVOT)
        for s in (-1,1):
            y = s*172
            self.plate("Main spar",[(-211,455),(-149,371),(-45,407),(63,668),(412,815),
                       (401,930),(-51,807),(-152,671)],y,y+s*25,MG)
            self.plate("Brushed flank",[(-173,487),(-115,497),(-39,707),(287,847),
                       (-49,773),(-110,676)],y+s*25,y+s*27,TI)
            self.tube("Headstock brace",(388,s*40,881),(292,y,830),63,MG)
            for x,z in [(-104,617),(-67,734),(13,778),(195,829),(-167,485)]:
                self.socket("Frame screw",(x,y+27*s,z),s,9)
            for x,z in [(-305,774),(-750,853)]:
                self.tube("Tail rail",(-73,y,662),(x,79*s,z),36,MG)
                self.tube("Seat support",(-155,y,520),(x,79*s,z),25,TI)
            self.plate("Rearset",[(-103,502),(-254,414),(-306,416),(-308,439),(-196,484),(-180,521)],s*199,s*215,TI)
            self.ring("Footpeg",s*215,s*302,16,"knurledSteel",7,Y,(-281,0,426))
            self.tube("Pedal",(-265,s*227,402),(-107,s*232,351),15,TI)
            self.ring("Toe piece",s*230,s*280,11,rubber,axis=Y,base=(-107,0,351))
        self.shock()

    def shock(self):
        # Sample the inclination and length of the damper between chassis and moving clevis.
        top,lower = (-143,0,749),(-315,0,450)
        dx,dz = lower[0]-PIVOT[0],lower[2]-PIVOT[2]
        positions = []
        for phase,degrees in [(0,0),(145,4.5),(270,0),(360,0)]:
            a = radians(degrees)
            u,v = PIVOT[0]+dx*cos(a)+dz*sin(a)-top[0],PIVOT[2]+dz*cos(a)-dx*sin(a)-top[2]
            positions.append((phase,atan2(u,v),dist((0,0),(u,v))))
        length = positions[0][2]
        axis = [(b-a)/length for a,b in zip(top,lower)]
        self.section("Monoshock",Z,305)
        pivot = self.drive("Damper pivot",None,Y,top,(1,0,0))
        self.joints[-1]["track"] = [dict(phase=t,value=(a-positions[0][1])*180/pi) for t,a,_ in positions]
        def rod(n,a,b,r,f):
            self.tube(n,add(top,axis,a),add(top,axis,b),2*r,f)
        rod("Shock body",10,175,32,GOLD)
        rod("Compression collar",24,51,54,black)
        self.ring("Shock eye",-35,35,23,MG,10,Y,top)
        for j in range(9):
            self.drive("Spring turn "+str(j+1),pivot,axis,top,(1,0,0),True)
            self.joints[-1]["track"] = [dict(phase=t,value=(l-length)*(j+.5)/9) for t,_,l in positions]
            self.ring("Spring turn",53+j*26,66+j*26,51,GOLD,36,axis,top)
        self.drive("Shock piston",pivot,axis,top,(1,0,0),True)
        self.joints[-1]["track"] = [dict(phase=t,value=l-length) for t,_,l in positions]
        rod("Damper rod",175,length-10,16,chrome)
        rod("Damper stop",281,300,53,MG)
        self.ring("Lower eye",-33,33,23,TI,10,Y,lower)

    def power(self):
        self.section(DRIVE,(0,0,-1),305)
        self.rect("Accumulator core",(174,535),371,506,37,-139,139,INK)
        for s in (-1,1):
            for i in range(4):
                x,z = 184,346+i*124
                self.rect("Cell module "+str(i+1),(x,z),350,118,12,s*139,s*162,MG)
                for j in range(11):
                    self.rect("Cell rib",(x-149+j*30,z),15,93,4,s*162,s*166,TI)
                for k in (-1,1):
                    self.socket("Cell lock",(x+159*k,s*162,z-39),s,6)
            for z in (290,410,535,657,780):
                self.tube("Cooling loop",(4,s*149,z),(350,s*149,z),9,steel)
        self.ring("Axial motor",-172,107,148,MG,axis=Y,base=(-77,0,351))
        for s in (-1,1):
            for t,r,i,f in [(172,151,112,TI),(178,123,90,MG),(184,88,42,black),(190,49,16,GOLD)]:
                if s>0: t-=89
                self.ring("Motor shoulder",s*t,s*(t+6),r,f,i,Y,(-77,0,351))
            for a in angles(14):
                self.socket("Case bolt",polar((-77,0,351),136,a,-178 if s<0 else 89),s,6,black)
        self.rect("Liquid radiator",(362,580),55,321,11,-166,166,black)
        for i in range(21):
            self.tube("Radiator vane",(387,-165,442+i*14),(387,165,442+i*14),7,TI)
        self.loft("DC link",[(222,-171,728),(147,-204,664),(47,-188,603),(-73,-150,501)],22,ORANGE)
        self.loft("DC return",[(254,-171,728),(170,-202,640),(51,-195,576),(-44,-150,497)],22,ORANGE)

    def crown(self,name,stations,finish,key=None,depth=3):
        # Transverse sections run from left rim to right rim. Lift only the inner crown.
        rows = []
        shape = [(-1,0),(-.98,.55),(-.77,.99),(0,1),(.77,.99),(.98,.55),(1,0)]
        for x,w,z,rise in stations:
            rows.append([(x,w*s,z+rise*v) for s,v in shape])
        self.skin(name,rows,finish,depth)
        if key:
            expressions = []
            for i,row in enumerate(rows):
                for j,(x,y,z) in enumerate(row):
                    strength = (1-abs(shape[j][0]))*sin(pi*i/(len(rows)-1))
                    if strength>.001:
                        expressions.append(dict(field=dict(stationCoordinate={"_0":1+i*7+j,"_1":2}),
                            formula=dict(text=f"{z:.6f} mm + {key} * {strength:.7f}",lengthUnit="mm")))
            self.features[-1]["expressions"] = expressions

    def flank(self,s,name,pairs,finish,bulge=0,depth=3):
        # Pairs list the shared longitudinal boundaries. Add a convex intermediate control rail.
        rows = []
        for a,b in pairs:
            mid = [(u+v)/2 for u,v in zip(a,b)]
            mid[1] += bulge
            row = [(x,s*y,z) for x,y,z in [a,mid,b]]
            rows.append(row if s<0 else row[::-1])
        self.skin(name,rows,finish,depth)
        self.last_flank = rows

    def tank(self):
        self.section("Tank cover",Z,410)
        top = [(-332,84,821,17),(-279,132,844,55),(-187,202,882,142),(-64,219,925,152),
               (75,211,935,139),(205,179,897,85),(270,100,879,34)]
        self.crown("Tank crown",top,RED,"tank_rise")
        bottom = [(-335,75,798),(-250,135,771),(-172,162,744),(-52,177,738),
                  (91,189,768),(192,180,820),(276,87,841)]
        for s in (-1,1):
            self.flank(s,"Sculpted knee recess",list(zip([p[:3] for p in top],bottom)),RUBY,-21)
            self.flank(s,"Tank seal",[(p,add(p,Z,-14)) for p in bottom],CF,1)
        self.section("Filler",Z,475)
        start = len(self.features)
        for h,d,r,f in [(1057,9,62,black),(1066,3,57,TI),(1069,3,44,MG),(1072,4,32,black)]:
            self.ring("Charge hatch",h,h+d,r,f,axis=Z,base=(-17,0,0))
        self.bolts("Hatch screw",1069,50,6,3.3,base=(-17,0,0),washers=False)
        self.rect("Charge latch",(-17,0),40,17,5,1076,1078,TI,True)
        # Keep the rigid insert seated as the crown moves. Approximate local
        # lift by the uniform cubic basis at midspan in each direction.
        lift = ((4+2*.23)/6)*((4+2*sin(pi/3))/6)
        for feature in self.features[start:]:
            path = feature["parameters"].get("path")
            if path:
                feature["expressions"] = [
                    dict(field=dict(stationCoordinate={"_0":i,"_1":2}),
                         formula=dict(text=f"{station['point'][2]:.6f} mm + tank_rise * {lift:.7f}",lengthUnit="mm"))
                    for i,station in enumerate(path["_0"]["stations"],1)]

    def saddle(self):
        self.section(TAIL,(-1,0,0),290)
        self.crown("Tail deck",[(-946,62,986,16),(-863,104,952,60),(-719,131,913,67),
                               (-591,147,857,56),(-553,148,836,16)],RED)
        self.crown("Suede saddle",[(-620,143,866,18),(-543,161,808,29),(-440,166,795,25),
                   (-349,128,798,26),(-269,108,828,30)],"blackLeather",depth=4)
        for s in (-1,1):
            line = [(-946,62,986),(-863,104,952),(-719,131,913),(-591,147,857),(-553,148,836)]
            under = [(-945,60,965),(-863,100,896),(-751,117,826),(-573,137,748),(-485,127,733)]
            self.flank(s,"Tail blade",list(zip(line,under)),RED,20)
            self.stripe(s,"Tail flash",.16,.74,(.39,.51),(.28,.78),"pearlWhite")
            self.flank(s,"Rear diffuser",[(a,(x,0,z-26)) for a in under for x,y,z in [a]],CF,5)
            self.flank(s,"Seat pan",[((-608,153,854),(-661,134,768)),((-534,166,792),(-477,148,703)),
                ((-379,175,774),(-343,155,681)),((-274,145,823),(-179,162,703))],CF)
            self.flank(s,"Tail spar",[((-681,157,785),(-667,155,759)),((-497,182,758),(-485,177,711)),
                        ((-361,180,762),(-263,160,677)),((-265,156,810),(-120,178,702))],RED,8)
        self.skin("Rear lens",[[(-946,y,985-abs(y)*.13),(-943,y,952-abs(y)*.07)] for y in [-65,0,65]],RUBY)
        for z in (973,963):
            self.loft("Stop light",[(-949,y,z-abs(y)*.13) for y in (-55,-28,0,28,55)],6,
                      dict(hex="#FF1A19",metallic=.18,roughness=.18))

    def nose(self):
        self.section("Wind tunnel",X,360)
        # Flush dark canopy and the duct between the two headlamp brows.
        self.crown("Smoked screen",[(314,184,1012,122),(439,187,979,149),
                   (590,178,955,112),(727,151,912,65),(839,93,880,16)],
                   dict(hex="#14243C",metallic=.63,roughness=.12,opacity=.68),"screen_lift",2)
        self.crown("Nose bridge",[(730,111,912,72),(822,134,899,42),(911,92,869,13),(951,42,843,7)],RED)
        self.crown("Ram air collector",[(566,180,742,21),(675,195,718,41),(871,123,778,48),(940,47,814,15)],INK)
        for s in (-1,1):
            lip = [(314,184,1012),(439,187,979),(590,178,955),(727,151,912),(839,93,880)]
            self.loft("Canopy bead",[(x,y*s,z) for x,y,z in lip],8,black)
            self.flank(s,"Cowl shoulder",list(zip(lip,[(404,211,955),(484,232,926),(651,238,876),
                      (766,211,865),(924,70,853)])),RED,12)
            brow = [(400,232,957),(512,282,905),(681,271,838),(855,168,835),(948,35,840)]
            upper = [(365,196,1006),(520,241,958),(674,226,914),(858,135,884),(952,33,849)]
            self.flank(s,"Brow",list(zip(upper,brow)),RED,7)
            low = [(399,229,914),(545,277,816),(700,266,766),(842,168,787),(932,36,810)]
            self.flank(s,"Projector visor",list(zip(brow,low)),INK,4)
            self.flank(s,"Matrix light",[((574,281,863),(583,281,853)),((693,269,830),(696,268,809)),
                  ((827,193,831),(833,188,814)),((918,80,833),(913,84,830))],ICE,9,2)
            self.flank(s,"Lower beak",list(zip(low,[(357,216,705),(536,235,688),
                   (703,201,699),(828,122,750),(928,35,801)])),RED,14)
            for z in (0,-42):
                self.flank(s,"Downforce vane",[((515,244,784+z),(498,308,757+z)),
                    ((623,245,776+z),(634,331,764+z)),((729,206,768+z),(733,300,758+z)),
                    ((800,157,776+z),(769,203,757+z))],CF,4,6)
            for x,y,z in [(447,199,983),(553,202,958),(654,191,927)]:
                self.socket("Screen nut",(x,s*y,z),s,6,TI)

    def fairing(self):
        for s in (-1,1):
            self.section("Left fairing" if s<0 else "Right fairing",(0,s,0),465)
            top = [(-69,206,786),(130,258,824),(328,251,937),(403,235,974),(552,285,865)]
            fold = [(61,234,607),(213,250,608),(386,276,665),(447,267,688),(564,252,697)]
            self.flank(s,"Intake shoulder",list(zip(top,fold)),RED,24)
            self.stripe(s,"Intake flash",.05,.75,(.12,.145),(.04,.56),"pearlWhite")
            self.stripe(s,"Race green",.754,.785,(.04,.56),(.05,.53),"emeraldGlaze")
            self.stripe(s,"Race black",.788,.805,(.05,.53),(.06,.52),INK)
            self.stripe(s,"Intake pinstripe",.09,.70,(.23,.25),(.60,.62),INK)
            # Competition numbers follow the crown of the side fairing.
            for digit,anchor in zip(("4","9") if s<0 else ("9","4"),(.475,.593)):
                strokes = [(0,0,.19,.57),(.79,0,1,1),(.16,.42,.82,.57)]
                if digit == "9":
                    strokes += [(.15,0,.85,.15),(.14,.85,.81,1)]
                for i,(l,t,r,b) in enumerate(strokes):
                    if s>0: l,r = 1-r,1-l
                    self.stripe(s,f"Race {digit} stroke {i+1}",anchor+l*.101,anchor+r*.101,
                                (.13+t*.264,.13+b*.264),(.13+t*.264,.13+b*.264),INK,offset=6.5)
            self.flank(s,"Leading shroud",[((552,285,865),(566,243,705)),((567,277,755),(490,235,604)),
                ((489,263,581),(400,202,417)),((414,252,357),(352,194,278)),
                ((346,205,206),(325,159,184))],RED,5)
            self.flank(s,"Radiator exit",list(zip(fold,[(-40,202,494),(113,224,471),(274,213,487),
                     (387,218,527),(510,228,607)])),INK,-32)
            for k in range(3):
                x,z = 118*k,36*k
                self.flank(s,"Extractor",[((x,232,561+z),(x+37,236,557+z)),
                          ((x+83,240,579+z),(x+92,246,528+z)),
                          ((x+153,248,584+z),(x+143,246,488+z))],CF,14)
            self.flank(s,"Side blade",[((-217,183,235),(-242,167,196)),((40,223,446),(-124,227,288)),
                       ((213,243,524),(186,260,307)),((404,262,610),(322,252,382)),
                       ((504,271,700),(388,241,408))],RED,17)
            self.flank(s,"Keel",[((-261,138,229),(-256,124,198)),((-139,200,203),(-130,154,135)),
                       ((107,252,381),(169,194,121)),((306,263,455),(296,175,151)),
                       ((416,253,498),(377,157,265))],RUBY,18)
            self.stripe(s,"Sill flash",.16,.91,(.82,.88),(.07,.30),"pearlWhite")
            self.flank(s,"Chin",[((-263,140,232),(-260,73,198)),((-132,202,209),(-109,108,126)),
                       ((122,244,201),(149,118,115)),((295,216,226),(292,101,152)),
                       ((373,183,270),(364,102,213))],CF,7)
            for x,y,z in [(46,254,667),(406,279,722),(364,257,406),(187,259,299),(-146,209,221)]:
                self.socket("Quarter turn",(x,y*s,z),s,6,TI)
        self.section(BODY,(0,0,-1),225)
        self.skin("Cooling duct sill",[[(x,-w,z),(x+8,0,z+bow),(x,w,z)] for x,w,z,bow in
                   [(381,170,433,-13),(391,188,361,-36),(384,165,260,-40),(362,106,209,-11)]],CF)
        self.skin("Undertray",[[(x,-w,z),(x,0,z-4),(x,w,z)] for x,w,z in
                   [(-267,73,195),(-109,108,122),(149,118,110),(292,101,147),(364,102,207)]],CF)

    def stripe(self,s,name,u0,u1,v0,v1,finish,offset=3.9):
        """Offset a narrow inlay on the last flank in normalized surface coordinates."""
        def curve(controls,t):
            n = len(controls)
            p = min(n-1,3)
            knots = [0]*p + [i/(n-p) for i in range(n-p+1)] + [1]*p
            k = min(n-1,p+int(t*(n-p)))
            pts = list(controls[k-p:k+1])
            for r in range(1,p+1):
                for j in range(p,r-1,-1):
                    a = j+k-p
                    ratio = (t-knots[a])/(knots[a+1+p-r]-knots[a])
                    pts[j] = [x+(y-x)*ratio for x,y in zip(pts[j-1],pts[j])]
            return pts[p]
        rows = []
        for i in range(15):
            # Greville stations for a cubic open knot vector.
            t = sum(min(12,max(0,i-j)) for j in range(3))/36
            u = u0+t*(u1-u0)
            def at(v):
                edge = curve([curve(row,v if s<0 else 1-v) for row in self.last_flank],u)
                return add(edge,Y,s*offset)
            low,high = (a+t*(b-a) for a,b in zip(v0,v1))
            row = [at(v) for v in [low,(low+high)/2,high]]
            rows.append(row if s<0 else row[::-1])
        self.skin(name,rows,finish,.85)

    def systems(self):
        self.section("Synchronous drive",Y,327,self.arm)
        # The small pulley runs concentric with the swingarm pivot.
        for a,b,r,f in [(111,116,64,MG),(116,145,59,TI),(145,148,64,black)]:
            self.ring("Reduction output",a,b,r,f,24,Y,PIVOT)
        phi = atan2(PIVOT[2]-REAR[2],PIVOT[0]-REAR[0])
        from math import acos
        half = acos((132-60)/dist(PIVOT,REAR))
        for sign in (-1,1):
            a = phi+half*sign
            p,q = polar(REAR,134,a,131), polar(PIVOT,62,a,131)
            self.tube("Belt back",p,q,25,INK,profile="rectangle",height=5,up=Y)
            run = [(q[k]-p[k])/46 for k in range(3)]
            for j in range(46):
                x,y,z = add(add(p,run,j+.5),(cos(a),0,sin(a)),-5)
                self.ring("Belt tooth",-12,12,3,rubber,axis=Y,base=(x,y,z))
        for base,r,start,span in [(PIVOT,62,phi-half,2*half),(REAR,134,phi+half,tau-2*half)]:
            arc = [polar(base,r,start+span*i/16,131) for i in range(17)]
            self.loft("Belt wrap",arc,25,INK,profile="rectangle",height=5,up=Y)
        self.section("Brake hydraulics",X,218,self.fork)
        for s in (-1,1):
            name = "Front brake hose" if s < 0 else "Return hose"
            pts = [(590,115*s,429),(579,148*s,512),(532,149*s,592),(486,142*s,741)]
            path = dict(smooth=False,closed=False,stations=[dict(point=p,**({"bendRadius":48} if i in (1,2) else {}))
                                                       for i,p in enumerate(pts)])
            source = self.feature(name+" route","spatial",{"path":{"_0":path}})
            stock = dict(minBendRadiusMM=40,endStraightMM=24,minStraightMM=15,slackMM=25,incrementMM=5,stockMM=420)
            params = dict(profile="pipe",width=10,height=4,wall=1.4,railCount=0,endScale=1,twist=0,
                          ruled=False,lineStock=stock)
            self.feature(name,"spatial",{"loft":{"_0":params}},TI,source)
            for i,j in [(0,1),(-1,-2)]:
                step = [(b-a)/dist(pts[i],pts[j]) for a,b in zip(pts[i],pts[j])]
                self.tube("Crimp",pts[i],add(pts[i],step,20),17,GOLD)
                self.tube("Ferrule",add(pts[i],step,20),add(pts[i],step,27),13,RED)
        self.section("Instruments",Z,240,self.steer)
        self.tube("Dash riser",UPPER,(435,0,990),26,black)
        for x,r,f in [(445,9,INK),(437,6,TI),(434,5,black)]:
            self.tube("Dashboard",(x,0,991),(x-9,0,999),187 if x==445 else 175,
                      f,profile="rectangle",height=99 if x==445 else 88,up=Y)
        for i in range(18):
            y = i*8-68
            self.tube("Shift LED",(456,y,1022),(458,y,1026),6,ICE if i<11 else GOLD if i<15 else RED)
        self.section("Tail structure",(-1,0,0),405)
        self.tube("Rear light bridge",(-745,-93,850),(-745,93,850),21,MG)
        self.rect("Controller",(-682,0),163,135,13,824,852,black,True)
        for s in (-1,1):
            self.section("Swingarm",(-1,0,0),150,self.arm)
            self.tube("Fender cross brace",(-428,s*106,550),(-426,s*83,474),16,TI)
            self.section(FRAME)
            self.plate("Heel plate",[(-286,448),(-277,500),(-183,583),(-166,568),(-185,483)],
                       s*212,s*218,CF)
            for x,z in [(-266,476),(-198,508)]:
                self.socket("Heel stud",(x,218*s,z),s,5,TI)
            self.section("Left fairing" if s<0 else "Right fairing",(0,s,0),465)
            self.flank(s,"Splitter",[((-254,139,183),(-229,137,169)),((-62,173,128),(-51,177,114)),
                          ((167,177,126),(163,184,109)),((325,174,169),(329,178,155))],CF,2,6)
            self.flank(s,"Wheel liner",[((368,169,239),(351,23,233)),((411,226,397),(387,66,364)),
                          ((474,226,577),(399,135,464)),((554,229,705),(478,154,675))],CF,12)
            self.flank(s,"Intake duct",[((-37,198,466),(29,205,375)),((35,202,507),(133,214,393)),
                          ((205,228,551),(243,222,481)),((395,225,626),(377,234,541))],CF,-19)

    def details(self):
        for s in (-1,1):
            self.section("Swingarm",(-1,0,0),150,self.arm)
            y = -167 if s<0 else 194
            self.plate("Axle slot",[(-758,303),(-609,333),(-637,363),(-757,344)],y,y+2*s,black)
            for j in range(8):
                x = -689+j*7
                self.tube("Tension scale",(x,y+s*3,333),(x,y+s*3,342+(j%4==0)*7),2,chrome)
            for x,z in [(-754,324),(-625,344),(-349,458),(-241,441)]:
                self.socket("Adjuster screw",(x,y+3*s,z),s,5)
            self.section("Steering head",Z,170,self.steer)
            self.ring("Fluid pot",0,43,25,"frostedGlass",axis=Z,base=(312,s*186,989))
            self.ring("Reservoir cap",43,51,27,MG,axis=Z,base=(312,s*186,989))
            self.tube("Reservoir lug",(312,s*186,989),(354,s*142,964),14,black)
            for y in (182,210):
                self.ring("Switch",0,19,9,RED if y==210 else black,axis=Z,base=(336,s*y,975))
            self.section("Fork sliders",X,196,self.fork)
            for i in range(5):
                self.tube("Pad fin",(549+i*7,-110 if s<0 else 110,344+i*12),
                          (570+i*7,s*110,332+i*12),4,TI)
            self.section(FRAME)
            self.tube("Seat cross brace",(-305,s*79,774),(-535,s*79,810),24,MG)
            self.ring("Pivot trim",s*214,s*215,33,MILLED,29,Y,PIVOT)
            self.ring("Bearing cap",s*216,s*222,22,black,10,Y,PIVOT)
            self.socket("Cap nut",(-114,s*221,443),s,11,GOLD)
            self.section("Wind tunnel",X,360)
            self.loft("Visor gasket",[(x,s*y,z) for x,y,z in [(315,184,1012),(315,167,1090),
                      (315,116,1126),(315,0,1133)]],5,INK)
            self.section(DRIVE,(0,0,-1),305)
            for a in angles(18):
                self.tube("Motor vane",polar((-77,0,351),71,a,(-190 if s<0 else 96)),
                          polar((-77,0,351),117,a+.15,(-190 if s<0 else 96)),5,MG)
        self.section("Filler",Z,475)
        self.tube("Charge port",(-17,0,1015),(-17,0,1059),109,INK)

    def layout(self,m):
        # A single bank joint carries the whole motorcycle without double-posing child parts.
        moving = {k for joint in self.joints for k in joint['bodies']}
        bank = [b['id'] for b in self.bodies if b['id'] not in moving and b['id'] not in self.consumed]
        for joint in self.joints:
            joint['parent'] = 0 if joint['parent'] is None else joint['parent']+1
        self.joints.insert(0,dict(name="Chassis lean",axis=X,pivot=O,ratios=(0,0,1),linear=False,bodies=bank))
        panels = {BODY,"Left fairing","Right fairing","Wind tunnel","Tank cover","Filler",TAIL}
        # Group independent component histories so taking off a cover reuses the chassis.
        panelsByID = {uid("component "+n) for n in panels}
        lower = {uid("component "+n) for n in (BODY,"Left fairing","Right fairing")}
        self.features.sort(key=lambda f: 2 if f["componentId"] in lower else int(f["componentId"] in panelsByID))
        m["configurations"] = []
        for name,hidden in [("Track",set()),("Powertrain",panels),("Pit lane",{"Left fairing","Right fairing",BODY})]:
            m["configurations"].append(dict(name=name,id=uid("config "+name),
                overrides=[dict(parameterId=uid(k),parameterName=k,bindings={},formula=p["formula"])
                           for k,p in zip(PARAMS,m["parameters"])],
                options=[dict(kind="component",target=uid("component "+n),value="off" if n in hidden else "on")
                         for n in self.groups if n in panels]))

    def views(self):
        studio = super().views()[0]["pose"]["studio"]
        studio.update(exposure=.08,lightRotation=-18,occlusionRadiusMM=30,gradientStart="#090F1A",
                      gradientEnd="#526479",keyFilter="#FFF0DB",softboxSize=130, rimIntensity=130)
        def view(name,p,h,a,b,**opts):
            return dict(id=uid("view "+name),name=name,pose=dict(center=p,radius=1200,scale=h/(1200*1.14),
                        yaw=radians(a),pitch=radians(b),projection="perspective",studio={**studio,**opts}))
        return [view("Tempesta",[52,0,520],725,-57,12,exposure=.31,lightRotation=-12),
                view("Apex",[98,0,487],714,-42,15,lightRotation=31,exposure=.34,gradientEnd="#546477"),
                view("Paddock",[36,0,515],716,-63,11,lightRotation=-44,exposure=.28,
                     softboxSize=171,softboxLift=19,softboxShape="tall",keyIntensity=158,fillIntensity=110,
                     environmentRotation=20,rimIntensity=200,gradientStart="#0B101A",gradientEnd="#6C8299"),
                view("Nose",[620,0,730],468,-21,14,lightRotation=22),
                view("Cockpit",[50,0,820],481,-132,39,lightRotation=-7),
                view("Crown",[-25,0,950],275,-118,32,zebraStripes=True),
                view("Service",[0,0,518],710,-67,12,exposure=.42),
                view("Profile",[0,0,550],710,-90,2),
                view("Belt drive",[-50,0,520],733,124,17),
                view("Caliper",[720,-40,327],348,-68,13),
                view("Bodywork",[0,0,646],1050,-62,25,explodedPercent=80)]

    def construct(self):
        self.chassis()
        self.fork_assembly()
        self.rear_assembly()
        self.power()
        self.tank()
        self.saddle()
        self.nose()
        self.fairing()
        self.systems()
        self.details()
        for ids in [*self.groups.values(),*[j["bodies"] for j in self.joints]]:
            ids[:] = [k for k in ids if k not in self.consumed]
        self.explode = {k:v for k,v in self.explode.items() if k in self.groups}
        m = self.package()
        m.update(documentId=str(NS),sketchVisibility=self.sketches,
                 components=[dict(id=uid("component "+k),name=k) for k in ["Root",*self.groups]],
                 parameterIdentities={k:uid(k) for k in PARAMS},
                 parameters=[dict(name=k,kind="length",formula=dict(text=f"{v} mm",lengthUnit="mm")) for k,v in PARAMS.items()])
        self.layout(m)
        return m


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output",type=Path)
    out=parser.parse_args().output
    model=Tempesta().construct()
    out.mkdir()
    (out/"manifest.json").write_text(json.dumps(model,ensure_ascii=False,separators=(",",":"),sort_keys=True)+"\n")
    print(len(model["bodies"]),"bodies",len(model["features"]),"features")
