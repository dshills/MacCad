#!/usr/bin/env python3
"""Build Portofino as editable MacCad surfaces, rails, turned fittings and motion groups."""
from math import cos, sin, pi, radians
from uuid import UUID,uuid5
from pathlib import Path
import argparse,json
from nautilus import Nautilus, angles, add, X,Y,Z, gold, steel, black, rubber, dark

NS = UUID("084dc4ea-c3a2-4439-988b-020a4957a4b8")
WOOD, VARNISH, BRONZE = "mahogany","marineVarnish","brushedBronze"
IVORY, SEAT, CHROME = "ceramicIvory","stitchedLeather","polishedChrome"
BLUE, RED, GLASS = "cobaltMetallic","garnetMetallic","glass"
AQUA = dict(hex="#00888D",metallic=.44,roughness=.26,texture="metallicFlake")
BEAM=540
BANDS=[(-720,-496, [198,212,223,234]),(-496,-74,[234,254.72,263,266]),
       (-74,370,[266,269,274,259]),(370,1080,[259,235,178,15])]

def coord(y):
    return dict(text=f"beam * {y/BEAM:.14g}",lengthUnit="mm")

def drive_y(points):
    return [dict(field=dict(stationCoordinate={"_0":i+1,"_1":1}),formula=coord(p[1]))
            for i,p in enumerate(points) if p[1]]

def station(k,u):
    a,b,w=BANDS[k]
    x=a+(b-a)*u/3
    z=100+.000046*(x+106)**2
    return x,w[u],z

class Runabout(Nautilus):
    def surface(self,name,net,depth,finish,scale=True):
        poles=[pt for row in net for pt in row]
        cage=dict(degreeU=min(len(net)-1,3),degreeV=min(len(net[0])-1,3),columns=len(net),poles=poles)
        fid=self.feature(name,"spatial",dict(surface={"_0":dict(cage=cage,depth=depth)}),finish)
        if scale:self.features[-1]["expressions"]=drive_y(poles)
        return fid

    def rail(self,name,pts,d,color=CHROME,scale=False,**kw):
        self.loft(name,pts,d,color,**kw)
        if scale:self.features[-2]["expressions"]=drive_y(pts)

    def deck(self):
        self.group="Deck"
        crown=[]
        for x,w,rise in [(414,31,0),(470,43,17),(540,43,24),(607,39,23),(689,31,13),(745,21,0)]:
            z=114+.000046*(x+106)**2
            crown.append([(x,w*v,z+(1-v*v)*rise) for v in [-1,-.5,0,.5,1]])
        self.surface("Foredeck crown",crown,3.2,VARNISH)
        for s in [-1,1]:
            self.rail("Crown bead",[row[0 if s<0 else -1] for row in crown],4,CHROME,True)
        for k in range(4):
            stations=[station(k,i) for i in range(4)]
            self.group="Hull"
            for s in [-1,1]:
                # Shared section control points at the keel, chine and gunwale.
                def strake(name,section,depth,color):
                    rows=[]
                    for x,w,z in stations:
                        row=[(x,y*s,h) for y,h in section(w,z)]
                        rows.append(row[::-1] if s>0 else row)
                    self.surface(name,rows,depth,color)
                strake("Midnight hull",lambda w,z:[(0,z-192*w/270),(w*.73,z-157*w/270),(w*.935,z-110*w/270)],3,dark)
                strake("Boot stripe",lambda w,z:[(.935*w,z-110*w/270),(.95*w,z-101*w/270)],2,IVORY)
                strake("Topsides",lambda w,z:[(.95*w,z-101*w/270),(1.02*w,z-64*w/270),(w,z)],1.25 if k==3 else 3.5,WOOD)
                strake("Gold sheer",lambda w,z:[(w*1.003,z-12*w/270),(w*1.003,z-6*w/270)],1,gold)
                strake("Rub rail",lambda w,z:[(w*1.004,z-3),(w*1.009,z+3)],2,CHROME)
            self.group="Deck"
            def plank(name,a,b,c,t=5,offset=0):
                net=[]
                for x,w,z in stations:
                    vs=[a,(a+b)/2,b]
                    net.append([(x,v*w,z+12*(1-v*v)+offset) for v in vs])
                self.surface(name,net,t,c)
            for side in [-1,1]:
                a,b=sorted([side*.82,side])
                plank("Cover board",a,b,WOOD,7)
                a,b=sorted([side*.805,side*.82])
                plank("Maple border",a,b,IVORY)
                if k in (1,2):continue
                for j in range(9):
                    lo,hi=sorted([side*j*.805/9,side*(j+1)*.805/9])
                    plank("Bookmatched deck",lo,hi-.006,VARNISH if j%3 else WOOD,4)
                    plank("Holly inlay",hi-.006,hi,IVORY,3)
            if k in (0,3):
                plank("King plank",-.037,.037,WOOD,3,2)
                plank("Bright spine",-.006,.006,CHROME,1,3)
        self.group="Hull"
        x,w,z=station(0,0)
        for side in [-1,1]:
            lower=[(0,z-192*w/270),(.73*w,z-157*w/270),(.935*w,z-110*w/270)]
            net=[[(x,side*y,h),(x,side*y,37),(x,side*y,z+8*(1-(y/w)**2))] for y,h in lower]
            self.surface("Transom",net if side<0 else net[::-1],5,WOOD)
            trim=[(x-2,side*w*.935,z-110*w/270),(x-2,side*w*1.02,z-64*w/270),(x-2,side*w,z)]
            self.surface("Transom cheek",[[p,(p[0],side*w*.93,p[2])] for p in trim],4,CHROME)
            self.rail("Stern rail",[(x-6,side*y,h) for y,h in lower],7,CHROME,True)
        self.rail("Stem",[(1080,0,144),(1083,0,171)],28,CHROME)
        for x in [-565,-460,-320,-185,-66,72,240,340,490,640]:
            i,j,a=next(b for b in BANDS if b[0]<=x<=b[1])
            t=(x-i)/(j-i)
            w=sum(c*v*t**k*(1-t)**(3-k) for k,(c,v) in enumerate(zip([1,3,3,1],a)))
            top=100+.000046*(x+106)**2
            base=top-w*.51
            self.group="Frames"
            self.rail("Cockpit floor beam",[(x,-w*.78,base+37),(x,w*.78,base+37)],11,WOOD,True,profile="rectangle",height=16,up=Z)
            for s in (-1,1):
                self.rail("Steam bent rib",[(x,0,base),(x,s*w*.7,base+.14*w),(x,s*w*.90,top-.22*w),(x,s*w*.955,top-10)],9,WOOD,True)
        self.group="Cockpit"
        for y in range(-184,185,23):
            self.rail("Sole",[(-63,y,16),(360,y,16)],7,VARNISH,True,profile="rectangle",height=22,up=Z)
        for x in [-496,-74,370]:
            self.rail("Bulkhead",[(x,-205,68),(x,205,68)],100,WOOD,True,profile="rectangle",up=Z,height=12)
            self.rail("Coaming cap",[(x,-210,117),(x,0,122),(x,210,117)],9,CHROME,True)

    def interior(self):
        self.group="Cockpit"
        for y in [-108,108]:
            for j in range(-3,4):
                c=y+25*j
                self.rail("Pleated bolster",[(-31,c,47),(118,c,47)],42,SEAT,profile="ellipse",height=24.8,up=Y)
                self.rail("Bucket back",[(-19,c,54),(-34,c,122),(-48,c,168-abs(j)*2)],36,SEAT,profile="ellipse",height=24.85,up=Y)
            for s in (-1,1):
                c=y+s*89
                self.rail("Teal piping",[(117,c,54),(0,c,55),(-29,c,80),(-49,c,169)],5,AQUA)
            self.rail("Crest",[(-49,y-88,161),(-50,y,169),(-49,y+88,161)],6,AQUA)
            self.rail("Seat base",[(-26,y,35),(121,y,35)],25,AQUA,profile="rectangle",height=178,up=Z)
        self.rail("Instrument panel",[(302,-210,92),(302,210,92)],77,WOOD,True,profile="rectangle",height=18,up=Z)
        for i,y in enumerate([-161,-104,-49,16,64,111,157]):
            r=23 if i==1 else 15
            o=(290,y,96)
            self.ring("Bezel",-5,5,r+3,CHROME,axis=X,base=o)
            self.ring("Dial",-6,-5,r,black if i%2 else IVORY,axis=X,base=o)
            for a in angles(12):
                self.ring("Hour marker",-7,-6,.94,gold,axis=X,base=(290,y+.84*r*cos(a),96+.84*r*sin(a)))
            self.rail("Needle",[(282,y,96),(282,y+.69*r*cos(i),96+.69*r*sin(i))],1.6,RED)
        self.group="Helm"
        self.drive("Steering",None,X,(219,-103,122),(0,1,0))
        self.ring("Wheel rim",-5,5,63,VARNISH,54,X,(218,-103,122))
        self.ring("Chrome fillet",-6,-5,61,CHROME,59,X,(218,-103,122))
        self.ring("Column",-9,76,10,CHROME,axis=X,base=(218,-103,122))
        for a in angles(3,pi/2):
            self.rail("Steering spoke",[(218,-103,122),(218,-103+57*cos(a),122+57*sin(a))],8,CHROME)
        self.ring("Horn",-11,-7,16,gold,axis=X,base=(218,-103,122))
        self.ring("Enamel badge",-12,-11,11,AQUA,axis=X,base=(218,-103,122))
        self.joint=None
        self.group="Windshield"
        for s in [-1,1]:
            net=[]
            for x,y,h in [(250,216,50),(340,203,93),(391,173,103),(392,0,106)]:
                net.append([(x,s*y,119),(x-23,y*s*.952,119+h*.67),(x-52,y*s*.93,119+h)])
            self.surface("Wraparound glass",net,2.4,GLASS)
            for edge in (0,-1):
                self.surface("Windscreen trim",[[p[edge],add(p[edge],Z,6)] for p in net],4,CHROME)
            self.rail("Windshield end",net[0],7,CHROME,True)
        self.rail("Center mullion",net[-1],8,CHROME,True)

    def engine(self):
        self.group="V12"
        self.rail("Alloy crankcase",[(-456,0,68),(-117,0,68)],127,steel,profile="rectangle",height=95,up=Z)
        for s in (-1,1):
            self.rail("Cam box",[(-451,s*86,125),(-112,s*86,125)],56,RED,profile="rectangle",height=72,up=Z)
            for j in (-21,-7,7,21):
                self.rail("Polished fin",[(-442,s*86+j,154),(-119,s*86+j,154)],4,CHROME)
            self.rail("Exhaust collector",[(-718,s*160,44),(-446,s*160,75),(-150,s*160,75)],29,steel)
            self.ring("Exhaust tip",-741,-711,19,CHROME,13,X,(0,s*160,44))
            self.ring("Exhaust throat",-728,-721,13,rubber,axis=X,base=(0,s*160,44))
            for j in range(6):
                x=-421+j*55
                v=(0,.21*s,1)
                p=(x,s*27,109)
                self.rail("Weber stack",[p,add(p,v,69)],29,CHROME,wall=2,endScale=1.37,
                          controls=[dict(fraction=t,scale=k,twistDegrees=0) for t,k in [(.24,.92),(.65,.90),(.88,1.06)]])
                self.ring("Intake shadow",51,52,14,black,axis=v,base=p)
                self.ring("Bell mouth",68,72,21,gold,17,v,p)
                self.rail("Header",[(x,s*115,131),(x-3,s*144,143),(x-10,s*167,120),(x-18,s*160,75)],15,CHROME)
                for y in (60,112):
                    self.ring("Head stud",152,157,3.4,gold,base=(x,s*y,0))
        self.group="Shaft"
        self.drive("Crankshaft",None,X,(-280,0,20),(2,0,0))
        self.ring("Crank",-481,-96,14,CHROME,axis=X,base=(0,0,20))
        self.ring("Flywheel",-482,-464,53,BRONZE,axis=X,base=(0,0,20))
        self.ring("Crank gear",-465,-456,26,steel,axis=X,base=(0,0,20))
        self.joint=None
        self.group="Propeller"
        p=(-790,0,-63)
        axis=(1,0,.237)
        self.drive("Propeller",None,axis,p,(1,0,0))
        self.ring("Tailshaft",-11,350,9,steel,axis=axis,base=p)
        self.ring("Bronze hub",-29,37,21,BRONZE,axis=axis,base=p)
        self.ring("Acorn nut",-43,-27,8,gold,axis=axis,base=p,endScale=2)
        for t in angles(3):
            v=(-.237*sin(t),cos(t),sin(t))
            self.rail("Scimitar blade",[add(p,v,13),add(p,v,99)],23,BRONZE,profile="ellipse",height=8,up=add(Y,Z,0) if abs(v[1])<.5 else Z,
                      controls=[dict(fraction=a,scale=b,heightScale=c,twistDegrees=w,offset=[u,0]) for a,b,c,w,u in
                                [(.2,1.65,.9,-9,-2),(.55,2.45,.7,-19,-6),(.83,2,.58,-34,-13),(.96,1.1,.3,-40,-20)]],
                      endScale=.14,endHeightScale=.1,endOffset=[-24,0],twist=-44)
        self.group="Rudder"
        self.drive("Rudder",None,Z,(-862,0,0),(0,-.24,0))
        self.ring("Pintle",-130,21,6,CHROME,base=(-862,0,0))
        self.rail("Rudder foil",[(-877,0,-25),(-879,0,-149)],78,BRONZE,profile="ellipse",height=8,up=X,endScale=.7)
        self.joint=None
        self.group="Hull"
        self.rail("Rudder support",[(-717,0,24),(-862,0,17)],15,CHROME)

    def brightwork(self):
        self.group="Fittings"
        for s in [-1,1]:
            for x,y,z in [(-614,153,113),(429,218,118),(872,105,154)]:
                p=(x,y*s,z)
                self.ring("Cleat plinth",0,5,15,CHROME,base=p)
                self.ring("Cleat post",5,19,5,gold,base=p)
                self.rail("Mooring horn",[add(p,(-25,0,22)),add(p,Z,17),add(p,(25,0,22))],7,CHROME)
            self.rail("Navigation light",[(795,s*38,150),(852,s*38,158)],22,RED if s>0 else AQUA,
                      profile="ellipse",height=15,up=Z,endScale=.4)
            for x in [-674,-555]:
                for j in range(5):
                    self.rail("Air scoop",[(x+j*9-18,s*58,125),(x+j*9-18,s*125,121)],6,CHROME)
        self.ring("Fuel filler",117,128,25,CHROME,base=(-602,0,0))
        self.ring("Cap",128,134,19,black,base=(-602,0,0))
        self.rail("Cap handle",[(-618,0,136),(-586,0,136)],5,CHROME)
        self.rail("Jackstaff",[(-698,0,119),(-748,0,282)],6,CHROME)
        self.ring("Finial",279,286,5,gold,base=(-748,0,0))
        for j,c in enumerate((AQUA,IVORY,RED)):
            net=[]
            for t in [j/3,(j+.5)/3,(j+1)/3]:
                net.append([(-746-104*t+18*v,13*sin(5*t+v),274-60*v-19*t) for v in [0,.5,1]])
            self.surface("Ensign",net,.9,c,False)
        self.group="Cockpit"
        for s in [-1,1]:
            params=dict(seed="cube",center=[-50,s*108,175],size=[47,150,36],divisions=2,sharpness=.5,
                        operations=[dict(kind="bulge",axis="y",amount=.15)])
            self.feature("Sculpted headrest","spatial",dict(sculpt={"_0":params}),SEAT)

    def views(self):
        studio=super().views()[0]["pose"]["studio"]
        studio.update(exposure=.18,lightRotation=-40,occlusionRadiusMM=19,gradientStart="#021220",
                      gradientEnd="#296578",keyFilter="#FFE6CD",softboxSize=130)
        def view(name,p,h,a,b,**opts):
            return dict(id=str(uuid5(NS,name)),name=name,pose=dict(center=p,radius=1100,scale=h/(1100*1.14),
                  yaw=radians(a),pitch=radians(b),projection="perspective",studio={**studio,**opts}))
        return [view("Portofino",[177,0,57],571,-53,26),
                view("Riviera",[-5,0,24],625,-128,32),
                view("V12",[-290,0,121],221,-110,48,lightRotation=25),
                view("Pilot",[202,-12,104],199,-151,31),
                view("Transom",[-747,0,-19],210,-135,3),
                view("Deck",[56,0,50],610,-90,83),
                view("Boatyard",[48,0,160],820,-55,21,explodedPercent=90)]

    def construct(self):
        self.deck()
        self.interior()
        self.engine()
        self.brightwork()
        self.explode={"Cockpit":(Z,165),"Deck":(Z,433),"Hull":((0,0,-1),201),"Windshield":(Z,510),
                      "V12":(Z,262),"Frames":(Z,15),"Fittings":(Z,575),"Helm":(Z,330),
                      "Rudder":((-1,0,0),260),"Shaft":(Z,105),"Propeller":((-1,0,0),176)}
        m=self.package()
        m["documentId"]=str(NS)
        m["parameters"]=[dict(name="beam",kind="length",formula=dict(text="540 mm",lengthUnit="mm"))]
        def remap(v):
            if isinstance(v,list):return [remap(x) for x in v]
            if isinstance(v,dict):return {k:remap(x) for k,x in v.items()}
            if isinstance(v,str) and len(v)>=36:
                try:return v[:-36]+str(uuid5(NS,str(UUID(v[-36:]))))
                except ValueError:pass
            return v
        return remap(m)

if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output",type=Path)
    out=parser.parse_args().output
    model=Runabout().construct()
    out.mkdir()
    (out/"manifest.json").write_text(json.dumps(model,ensure_ascii=False,separators=(",",":"),sort_keys=True)+"\n")
    print(len(model['bodies']),"bodies")
