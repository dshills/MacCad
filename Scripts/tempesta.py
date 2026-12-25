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
RED = dict(hex="#E41022",metallic=.46,roughness=.255,texture="metallicFlake")
CF, TIRE = "carbonTwill", "slickRubber"
GRAPHITE = dict(hex="#32333A",metallic=.77,roughness=.34,texture="anodized")
RIM = dict(hex="#A68453",metallic=.80,roughness=.32,texture="anodized")
ALLOY = dict(hex="#999C9E",metallic=.78,roughness=.355)
IVORY = dict(hex="#FCF9EE",metallic=.21,roughness=.28)
SCARLET = dict(hex="#FF3027",metallic=.24,roughness=.26)
MG, TI, MILLED = GRAPHITE,"brushedTitanium","milledAluminum"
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

    def compound_mark(self,c,front,s):
        # Project the race-compound mark onto the same elliptical section as
        # the revolved slick. The molded artwork rotates with the wheel.
        h,w = (70,60) if front else (90,100)
        def mark(name,angle,lo,hi,inner,outer,paint):
            def point(u,r):
                y = w*(1-((r-235)/h)**2)**.5
                return polar(c,r,angle+s*(u-.22*(r-246))/247,s*(y+1.25))
            self.skin(name,[[point(lo+(hi-lo)*i/5,r) for r in [inner,(inner+outer)/2,outer]]
                            for i in range(6)],paint,.48)
        for angle in (radians(3),radians(183)):
            for a,b,i,j in [(-17,-2,253,257),(-17,-2,244,248),(-17,-2,235,239),
                            (-17,-13,247,254),(-6,-2,238,245),(6,11,235,257),(2,7,252,256)]:
                mark("S1",angle,a,b,i,j,IVORY)
            for k in range(3):
                a = -30-8*k
                mark("Compound index",angle,a,a+5,235,257,SCARLET if not k else IVORY)
            mark("Mold line",angle,18,96,246,249,SCARLET)
            mark("Mold line",angle,-106,-57,246,249,IVORY)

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
        rim("rim well",-w,w,215,203,RIM)
        rim("carrier",-57,57,50,22,RIM)
        for s in (-1,1):
            self.compound_mark(c,front,s)
            rim("rolled lip",s*(w-6),s*(w+4),224,204,RIM)
            rim("pinstripe",s*(w+4),s*(w+5),222,218,INK)
            rim("bead",s*(w+4),s*(w+5),216,214,GOLD)
            rim("bearing",s*57,s*60,36,21,steel)
            rim("seal",s*60,s*61,31,21,black)
            # Turned sealing ribs on the rubber, with a machined outer rim.
            rim("rim edge",s*(w+4),s*(w+5),224,222,ALLOY)
            for r in (229,234):
                rim("sidewall rib",s*(w+1),s*(w+6),r,r-2,TIRE)
        for a in angles(7,.14):
            def fan(label,coords,d):
                pts = [polar(c,r,a+b) for r,b in coords]
                self.plate(side+" "+label,[(x,z) for x,y,z in pts], -d,d,RIM)
            fan("forged root",[(41,-.29),(40,.32),(71,.26),(112,.23),(123,.10),(90,.03)],19)
            fan("trailing spoke",[(87,.035),(115,.174),(160,.045),(208,-.026),(208,-.12),(150,-.002)],12)
            fan("leading spoke",[(91,.13),(96,.25),(149,.315),(208,.45),(208,.342),(146,.24)],12)
            for s in (-1,1):
                self.tube("Spoke fillet",polar(c,58,a+.06,17*s),polar(c,118,a+.15,12*s),9,RIM)
        self.tube("Valve stem",polar(c,206,-.15),polar(c,186,-.15,-24),9,black)
        self.tube("Valve cap",polar(c,186,-.15,-24),polar(c,182,-.15,-29),11,RED)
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
        self.ring(side+" floating disc",face-3,face+3,r,ALLOY,inner,Y,c)
        for a in angles(18 if front else 12):
            for k in range(3):
                p = polar(c,r-7-k*11,a+.045*k,face)
                self.ring("Cooling drill",-5,5,3.8,steel,axis=Y,base=p)
        for start in range(target+1,len(self.bodies),30):
            self.join(target,*range(start,min(start+30,len(self.bodies))),op="cut")
        self.ring("Disc spider",face-3,face+3,inner,MG,inner-18,Y,c)
        self.ring("Carrier flange",s*60,face+3*s,57,black,30,Y,c)
        for a in angles(10 if front else 8):
            self.tube("Spider arm",polar(c,49,a,face),polar(c,inner-11,a+.20,face),16,GRAPHITE)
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
            self.tube("Bar end ring",add(end,(-8,14*s,-2)),add(end,(-10,18*s,-2)),36,RED)
            self.tube("Bar bobbin",add(end,(-10,18*s,-2)),add(end,(-13,25*s,-2)),31,black)
            self.loft("Lever guard",[add(end,v) for v in [(-10,19*s,-2),(42,36*s,-4),
                       (91,34*s,-10),(116,13*s,-9),(133,-42*s,-8)]],14,GRAPHITE)
            self.tube("Guard end",add(end,(133,-42*s,-8)),add(end,(137,-54*s,-8)),15,RED)
            self.tube("Master cylinder",add(bar,(-21,0,0)),add(bar,(43,0,0)),39,black)
            self.loft("Adjustable lever",[add(bar,v) for v in [(34,0,0),(62,s*26,3),(36,s*84,-8),
                                                            (8,s*144,-22),(14,s*153,-23)]],14,TI)
            self.ring("Lever fulcrum",0,25,10,RED,axis=Z,base=add(bar,(41,0,0)))
            self.section("Fork sliders",X,196,self.fork)
            for a,b,r,f in [(-13,105,28,MG),(95,108,30,black),(107,388,21,chrome),(110,121,23,steel)]:
                self.tube("Stanchion",leg(s,a),leg(s,b),2*r,f)
            self.ring("Axle counterbore",s*138,s*142,32,ALLOY,20,Y,FRONT)
            self.ring("Axle collar",s*142,s*144,27,black,20,Y,FRONT)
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
            self.flank(s,"Fender skirt",[((652,80,585),(608,90,541)),((731,80,603),(620,96,478)),
                       ((867,80,574),(717,98,497)),((917,80,535),(854,90,509)),
                       ((976,80,444),(946,83,449))],RED,6)
            self.stripe(s,"Fender reveal",.08,.96,(.40,.97),(.48,.87),CF,5)
            self.stripe(s,"Fender point",.16,.81,(.38,.63),(.38,.46),IVORY,6)
            self.socket("Fender bolt",(675,94*s,558),s,6,GRAPHITE)
            self.flank(s,"Fork guard",[((641,117,506),(588,127,502)),((681,128,462),(615,145,464)),
                       ((699,138,374),(669,151,344)),((731,128,314),(680,147,325))],CF,7)
            self.socket("Slider mount",leg(s,64,37*s),s,6,ALLOY)
            self.socket("Slider anchor",leg(s,123,32*s),s,6,ALLOY)
            self.stripe(s,"Guard stripe",.14,.92,(.79,.85),(.82,.88),IVORY)
            self.tube("Mudguard stay",leg(s,97),(575,80*s,598),24,CF,profile="rectangle",height=9,up=X)
        self.ring("Front spindle",-139,139,20,steel,13,Y,FRONT)
        for i,(a,b) in enumerate([(26,104),(104,164)]):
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
                      (-124,499),(-87,412),(-220,359),(-493,329),(-740,288)],y-20,y+20,ALLOY)
            face = y+s*20
            self.plate("Swingarm relief",[(-680,332),(-554,375),(-387,469),(-283,489),(-164,465),
                      (-245,399),(-495,355)],face,face+2*s,GRAPHITE)
            self.plate("Forging rib",[(-658,333),(-446,375),(-259,410),(-171,475),(-243,386),
                       (-468,355)],face+s*2,face+s*5,ALLOY)
            rail = [(-744,350),(-565,389),(-433,469),(-319,504),(-136,483)]
            self.flank(s,"Arm crown",[((x,abs(y)+17,z),(x,abs(y)-8,z+18))
                       for x,z in rail],ALLOY,7,3)
            self.plate("Pivot recess",[(-399,399),(-361,439),(-262,462),(-205,456),
                        (-247,424),(-336,399)],face+s*5,face+s*7,black)
            self.plate("Pivot bevel",[(-392,398),(-268,422),(-209,455),(-244,420),
                       (-336,394)],face+s*7,face+s*9,ALLOY)
            self.rect("Axle adjuster",(-718,325),112,50,13,face,face+s*5,black)
            self.socket("Rear lock",(-720,face+s*5,325),s,21,TI)
            self.ring("Lock collar",face+s*6,face+s*9,26,ALLOY,21,Y,REAR)
            self.socket("Swingarm plug",(-114,188*s,443),s,27,MG)
            self.socket("Pivot lock",(-114,205*s,443),s,16,chrome)
            self.tube("Hugger bracket",(-504,y,395),(-428,s*106,550),17,MG)
            self.tube("Shock bridge",(-336,y,457),(-315,0,450),35,MG)
        for theta in (-.27,-.64):
            lock = polar(REAR,97,theta,-122)
            self.ring("Rear piston",0,-8,22,RUBY,axis=Y,base=lock)
            self.socket("Pad lock",add(lock,Y,-8),-1,7,ALLOY)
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
        top = [(-338,94,813,19),(-257,137,829,46),(-164,185,899,85),(-36,210,936,98),
               (101,214,934,96),(218,171,896,73),(288,112,873,29)]
        self.crown("Tank crown",top,RED,"tank_rise")
        bottom = [(-339,76,787),(-249,128,749),(-178,161,723),(-52,173,725),
                  (91,190,767),(192,180,809),(285,100,823)]
        for s in (-1,1):
            self.flank(s,"Sculpted knee recess",list(zip([p[:3] for p in top],bottom)),RED,9)
            self.stripe(s,"Tank scallop",.05,.82,(.25,.95),(.91,.97),CF)
            self.stripe(s,"Tank insignia",.332,.486,(.04,.19),(.12,.21),IVORY,5)
            self.stripe(s,"Tank insignia",.359,.428,(.21,.52),(.22,.30),IVORY,5)
            self.flank(s,"Tank seal",[(p,add(p,Z,-14)) for p in bottom],CF,1)
        self.section("Filler",Z,475)
        start = len(self.features)
        self.tube("Charge port",(13,0,981),(13,0,1015),109,INK)
        for h,d,r,f in [(1012,15,62,black),(1027,3,57,TI),(1030,3,44,MG),(1033,4,32,black)]:
            self.ring("Charge hatch",h,h+d,r,f,axis=Z,base=(13,0,0))
        self.bolts("Hatch screw",1030,50,6,3.3,base=(13,0,0),washers=False)
        self.rect("Charge latch",(13,0),40,17,5,1037,1039,TI,True)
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
        self.crown("Tail deck",[(-951,48,994,10),(-869,92,980,23),(-715,126,920,41),
                               (-596,143,876,35),(-542,142,839,11)],RED)
        self.crown("Suede saddle",[(-620,143,866,18),(-543,161,808,29),(-440,166,795,25),
                   (-349,128,798,26),(-269,108,828,30)],"blackLeather",depth=4)
        for s in (-1,1):
            line = [(-951,48,994),(-869,92,980),(-715,126,920),(-596,143,876),(-542,142,839)]
            under = [(-948,49,963),(-850,101,911),(-751,117,839),(-578,144,746),(-481,139,730)]
            self.flank(s,"Tail blade",list(zip(line,under)),RED,10)
            self.stripe(s,"Tail flash",.06,.93,(.19,.24),(.06,.70),IVORY)
            self.stripe(s,"Tail reveal",.21,.95,(.53,.65),(.73,.92),INK)
            self.stripe(s,"Tail keyline",.11,.89,(.42,.45),(.95,.98),SCARLET)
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
        self.crown("Nose bridge",[(717,126,912,68),(823,139,896,30),(909,105,856,20),(953,39,830,8)],RED)
        self.skin("Nose inlet",[[(x-abs(y)*.09,y,z) for y in (-47,0,47)]
                    for x,z in [(907,772),(936,782),(947,808),(950,835)]],INK)
        self.skin("Inlet splitter",[[(x,y,z-abs(y)*.18) for y in (-53,0,53)]
                    for x,z in [(919,788),(942,790),(957,808)]],CF)
        for z in (806,814,822):
            self.tube("Inlet grille",(943,-39,z),(943,39,z),3,GRAPHITE)
        self.crown("Ram air collector",[(566,180,742,21),(675,195,718,41),(871,123,778,48),(940,47,814,15)],INK)
        for s in (-1,1):
            lip = [(314,184,1012),(439,187,979),(590,178,955),(727,151,912),(839,93,880)]
            self.loft("Canopy bead",[(x,y*s,z) for x,y,z in lip],8,black)
            self.flank(s,"Cowl shoulder",list(zip(lip,[(404,211,955),(484,232,926),(651,238,876),
                      (766,211,865),(924,70,853)])),RED,12)
            brow = [(400,232,957),(512,282,926),(681,271,841),(855,168,805),(948,35,834)]
            upper = [(365,196,1006),(520,241,958),(674,226,914),(858,135,884),(952,33,849)]
            self.flank(s,"Brow",list(zip(upper,brow)),RED,7)
            self.stripe(s,"Brow blade",.31,.93,(.87,.91),(.25,.58),IVORY,5)
            low = [(399,229,927),(544,271,808),(694,264,773),(856,161,758),(932,36,794)]
            self.flank(s,"Projector visor",list(zip(brow,low)),INK,5)
            self.stripe(s,"Running light",.18,.92,(.06,.12),(.035,.33),ICE,5)
            self.stripe(s,"Lower lens",.42,.83,(.89,.925),(.49,.55),GRAPHITE,5)
            for j in range(4):
                u = .46+j*.054
                self.stripe(s,"Projector",u,u+.032,(.47,.71),(.45,.67),ALLOY,5)
            self.flank(s,"Lower beak",list(zip(low,[(357,216,705),(536,235,688),
                   (703,201,682),(828,122,707),(928,35,785)])),RED,14)
            self.stripe(s,"Beak return",.14,.86,(.88,.995),(.55,.98),CF)
            self.flank(s,"Downforce vane",[((515,244,784),(498,320,741)),((623,245,754),(634,341,739)),
                          ((729,206,730),(733,314,750)),((803,157,746),(785,201,772))],CF,4,8)
            self.flank(s,"End fence",[((498,320,741),(491,321,709)),((634,341,739),(614,335,684)),
                          ((733,314,750),(712,279,711)),((785,201,772),(778,195,758))],GRAPHITE,0,4)
            self.stripe(s,"Wing tip",.09,.76,(.08,.15),(.12,.25),RED)
            for x,y,z in [(447,199,983),(553,202,958),(654,191,927)]:
                self.socket("Screen nut",(x,s*y,z),s,6,TI)

    def fairing(self):
        for s in (-1,1):
            self.section("Left fairing" if s<0 else "Right fairing",(0,s,0),465)
            # The cut line follows the sill, turns up beside the radiator and
            # runs back to the headstock. Adjacent skins share control rails.
            top = [(-155,192,759),(16,231,791),(190,249,881),(326,267,948),
                   (410,267,963),(543,261,895)]
            fold = [(-30,234,507),(89,239,533),(235,265,597),(385,259,659),
                    (476,256,691),(560,248,731)]
            self.flank(s,"Coaming",[(a,(x,y-92,z-24)) for a in top for x,y,z in [a]],CF,-4)
            self.flank(s,"Shoulder return",[((-155,192,759),(-199,174,740)),((-97,212,622),(-148,184,651)),
                          ((-30,234,507),(-87,199,541))],RUBY,7)
            self.flank(s,"Intake shoulder",list(zip(top,fold)),RED,37)
            self.stripe(s,"Shoulder shadow",.04,.741,(.38,.399),(.076,.892),INK,3)
            self.stripe(s,"Race shield",.03,.722,(.36,.38),(.076,.836),IVORY,5)
            self.stripe(s,"Race keyline",.095,.717,(.53,.55),(.90,.94),SCARLET,6)
            self.stripe(s,"Tricolor",.747,.766,(.17,.805),(.175,.797),"emeraldGlaze",5)
            self.stripe(s,"Tricolor",.768,.787,(.175,.797),(.18,.789),IVORY,5)
            self.stripe(s,"Tricolor",.789,.808,(.18,.789),(.185,.781),SCARLET,5)
            self.stripe(s,"Fastener",.105,.116,(.762,.804),(.762,.804),ALLOY,5)
            self.stripe(s,"Fastener",.651,.669,(.941,.973),(.941,.973),ALLOY,5)
            self.stripe(s,"Intake lip",.06,.68,(.92,.98),(.95,.98),RUBY)
            # The 49 reads forward on both sides. Each bar is a swept surface.
            for digit,anchor in zip(("4","9") if s<0 else ("9","4"),(.347,.49)):
                strokes = [(0,0,.245,.6),(.715,0,1,1),(.18,.4,.83,.60)]
                if digit == "9":
                    strokes += [(.14,0,.85,.20),(.04,.8,.82,1)]
                for i,(l,t,r,b) in enumerate(strokes):
                    if s>0: l,r = 1-r,1-l
                    self.stripe(s,f"Race {digit} stroke {i+1}",anchor+l*.128,anchor+r*.128,
                                (.205+t*.316,.205+b*.316),(.195+t*.316,.195+b*.316),INK,offset=8,slant=.236)
            # Deep, tapering cooling slot, with rolled rims and inset vanes.
            scoop = [(-126,212,295),(13,239,377),(196,258,443),(353,267,535),
                     (449,256,595),(537,243,655)]
            self.flank(s,"Radiator exit",list(zip(fold,scoop)),GRAPHITE,-7,1.5)
            for k in range(3):
                x,z = 95*k,42*k
                lip = [(x+25,239+10*k,529+z),(x+46,251+9*k,479+z),(x+69,249+7*k,414+z),
                       (x+131,243+10*k,376+z)]
                self.flank(s,"Extractor",[(a,(i+31,y-15,j+8)) for a in lip for i,y,j in [a]],CF,18,2)
                self.stripe(s,"Extractor edge",.07,.96,(.01,.11),(.01,.16),ALLOY)
            edge = [(-248,174,203),(-122,211,231),(95,245,300),(277,254,390),
                    (385,237,487),(477,222,533)]
            self.flank(s,"Side blade",list(zip(scoop,edge)),RED,26)
            self.stripe(s,"Speed sweep",.075,.95,(.88,.91),(.035,.44),IVORY)
            self.stripe(s,"Blade shadow",.27,.91,(.84,.86),(.46,.53),RUBY)
            self.stripe(s,"Blade crest",.13,.89,(.04,.095),(.04,.08),SCARLET)
            base = [(-251,154,185),(-130,193,143),(78,219,123),(248,223,134),
                    (347,217,196),(397,189,311)]
            self.flank(s,"Keel",list(zip(edge,base)),CF,10)
            self.stripe(s,"Keel paint",.04,.97,(.015,.222),(.015,.245),RED)
            self.stripe(s,"Keel inlay",.135,.92,(.045,.072),(.058,.18),IVORY,6.5)
            self.stripe(s,"Keel keyline",.12,.91,(.82,.89),(.88,.91),SCARLET)
            self.wordmark(s)
            self.flank(s,"Chin",list(zip(base,[(-253,74,181),(-130,106,138),(75,111,117),
                      (247,107,131),(347,103,189),(370,98,256)])),GRAPHITE,0)
            self.flank(s,"Turn in",[((537,243,655),(472,177,660)),((477,222,533),(421,171,529)),
                           ((397,189,311),(380,160,321))],RED,5)
            self.flank(s,"Leading shroud",[((559,254,719),(535,205,716)),((494,249,615),(451,192,607)),
                         ((441,228,534),(405,187,509)),((414,221,410),(389,175,423)),
                         ((395,196,316),(389,167,319)),((368,205,232),(352,175,221))],RED,8)
            for x,y,z in [(-28,235,651),(371,271,714),(333,265,472),(87,258,351),(-132,211,246)]:
                self.socket("Quarter turn",(x,y*s,z),s,5,TI)
        self.section(BODY,(0,0,-1),225)
        self.skin("Cooling duct sill",[[(x,-w,z),(x+8,0,z+bow),(x,w,z)] for x,w,z,bow in
                   [(381,170,433,-13),(391,188,361,-36),(384,165,260,-40),(362,106,209,-11)]],CF)
        self.skin("Undertray",[[(x,-w,z),(x,0,z-4),(x,w,z)] for x,w,z in
                   [(-253,74,181),(-130,106,138),(75,111,117),(247,107,131),(347,103,189),(370,98,256)]],CF)

    def wordmark(self,s):
        # Strokes on the carbon keel use its own UVs so the lettering follows
        # the swept line without mirroring the text on the opposite panel.
        bars = [(0,0,1,.2),(0,.41,1,.59),(0,.8,1,1),(0,0,.215,1),
                (.785,0,1,1),(.39,0,.61,1),(0,0,.215,.5),(.785,0,1,.5),
                (.785,.5,1,1),(.392,0,.608,.62)]
        strokes = dict(T=[0,5], E=[0,1,2,3], M=[0,3,4,9], P=[0,1,3,7],
                       S=[0,1,2,6,8], A=[0,1,3,4])
        for n,char in enumerate("TEMPESTA"):
            anchor = .32 + (n if s<0 else 7-n)*.058
            for j in strokes[char]:
                l,t,r,b = bars[j]
                if s>0: l,r=1-r,1-l
                def band(v): return .415+.238*v
                self.stripe(s, f"Keel {char} {j}",anchor+l*.046,anchor+r*.046,
                            (band(t),band(b)),(band(t),band(b)),IVORY,4.5,.061)

    def stripe(self,s,name,u0,u1,v0,v1,finish,offset=3.9,slant=0):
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
        count = 4 if u1-u0 < .05 else 12
        for i in range(count+3):
            # Greville stations for a cubic open knot vector.
            t = sum(min(count,max(0,i-j)) for j in range(3))/(3*count)
            u = u0+t*(u1-u0)
            def at(v):
                edge = curve([curve(row,v if s<0 else 1-v) for row in self.last_flank],u+slant*(.41-v))
                return add(edge,Y,s*offset)
            low,high = (a+t*(b-a) for a,b in zip(v0,v1))
            # Reconstruct the quadratic control point for a trimmed interval.
            # A point sampled in the middle would pull broad decals into the panel.
            a,mid,b = [at(v) for v in [low,(low+high)/2,high]]
            row = [a,tuple(2*m-(x+y)*.5 for x,m,y in zip(a,mid,b)),b]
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
            self.flank(s,"Splitter",[((-245,139,180),(-229,137,169)),((-62,173,128),(-51,177,114)),
                          ((167,177,126),(163,184,109)),((325,174,169),(329,178,155))],CF,2,6)
            self.flank(s,"Duct wall",[((537,243,655),(392,162,701)),((477,222,533),(390,162,541)),
                       ((397,189,311),(385,151,340))],CF,-9,3)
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
            self.section(FRAME)
            self.plate("Rearset carrier",[(-334,405),(-312,461),(-218,482),(-167,448),(-215,410),(-276,395)],
                       s*207,s*222,GRAPHITE)
            self.plate("Rearset insert",[(-316,412),(-302,450),(-219,467),(-199,446),(-234,420)],
                       s*222,s*226,ALLOY)
            for x,z in [(-298,429),(-241,448),(-212,444)]:
                self.socket("Rearset fastener",(x,226*s,z),s,7,black)
            self.ring("Axle washer",s*223,s*232,31,ALLOY,17,Y,PIVOT)
            self.socket("Pivot hex",(-114,230*s,443),s,18,GRAPHITE)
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
            self.ring("Heel stop",s*262,s*270,15,ALLOY,axis=Y,base=(-107,0,351))
            for t in range(4):
                self.ring("Footpeg step",s*(257+9*t),s*(260+9*t),17,GRAPHITE,13,Y,(-281,0,426))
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
        studio.update(exposure=.08,lightRotation=-18,occlusionRadiusMM=82,gradientStart="#090F1A",
                      shadowQuality="fine",shadowSoftness=44,
                      gradientEnd="#48515D",gradientAngle=8,keyFilter="#FFF3ED",softboxSize=136, rimIntensity=130)
        def view(name,p,h,a,b,**opts):
            return dict(id=uid("view "+name),name=name,pose=dict(center=p,radius=1200,scale=h/(1200*1.14),
                        yaw=radians(a),pitch=radians(b),projection="perspective",studio={**studio,**opts}))
        return [view("Tempesta",[48,0,514],725,-59,10,lightRotation=-46,exposure=.37,
                     environmentRotation=26,softboxShape="tall",softboxSize=158,softboxLift=22,
                     keyIntensity=152,fillIntensity=96,rimIntensity=173,gradientStart="#070910",
                     gradientEnd="#4A5568",gradientAngle=-7),
                view("Apex",[102,0,493],704,-43,10,lightRig="rim",lightRotation=-22,exposure=.52,
                     environmentRotation=138,softboxShape="tall",softboxLift=18,rimIntensity=151,
                     keyIntensity=134,gradientStart="#0B0D12",gradientEnd="#555967"),
                view("Paddock",[36,0,515],716,-63,11,lightRotation=-44,exposure=.28,
                     softboxSize=171,softboxLift=19,softboxShape="tall",keyIntensity=158,fillIntensity=110,
                     environmentRotation=20,rimIntensity=200,gradientStart="#0B101A",gradientEnd="#6C8299"),
                view("Nightfall",[48,0,517],753,-60,17,lightRotation=-61,environmentRotation=109,
                     softboxLift=-9,keyIntensity=147,rimIntensity=145,exposure=.35,gradientAngle=-10,
                     gradientStart="#020203",gradientEnd="#303237"),
                view("Nose",[620,0,730],468,-21,14,lightRotation=22),
                view("Cockpit",[50,0,820],481,-132,39,lightRotation=-7),
                view("Crown",[-25,0,950],275,-118,32,zebraStripes=True),
                view("Service",[0,0,518],710,-67,12,exposure=.48,fillIntensity=84),
                view("Profile",[0,0,550],710,-90,2,lightRotation=-45,fillIntensity=99,exposure=.31),
                view("Belt drive",[-48,0,510],732,124,16,exposure=.26,fillIntensity=74),
                view("Caliper",[720,-40,327],348,-68,13,exposure=.35,fillIntensity=92),
                view("Bodywork",[0,0,646],1050,-62,25,explodedPercent=80,exposure=.31,fillIntensity=83)]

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
