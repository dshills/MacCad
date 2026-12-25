#!/usr/bin/env python3
"""Generate the two self-contained Carrello studies using editable native features."""
import argparse
import json
from math import cos, sin, pi, tan
from pathlib import Path
from officina import Shop, X, Y, Z, rubber, steel, black, silver, gold, chrome, red, angles
from maccad_mcp import EXAMPLES
from nautilus import uid

ORANGE = dict(hex="#F76717",metallic=.52,roughness=.25)
INK = dict(hex="#263446",metallic=.65,roughness=.32)
MINT = dict(hex="#40FFE0",metallic=.16,roughness=.19)
BLUE = "cobaltMetallic"
MOTOR = dict(resistance=8,inductance=.01,ke=.02,inertia=1e-6,drag=.00001,load=0)
TITLES = {369:"Corsa Impact Bench",370:"Carrello"}


class Rail(Shop):
    def caps(self,xs,ys,z,r=1.8):
        for x in xs:
            for y in ys:
                self.disc("Captive screw",x,y,z,z+1.2,r*1.45,steel)
                self.disc("Hex socket",x,y,z+1.2,z+1.26,r*.76,black)

    def support(self,length,z):
        self.stage("Rail",0)
        for s in [-1,1]:
            self.disc("Rail tube",s*28,z,-length,length,9,black,6,X)
            self.disc("Bearing track",s*28,z+6,-length,length,4,chrome,0,X)
            x=s*(length+9)
            self.pad("End bridge",x,0,z-15,z+14,18,100,6,INK)
            self.pad("Trim",x,0,z+14,z+16,16,96,5,ORANGE)
            self.pad("Bridge cap",x,0,z+16,z+19,16,96,5,black)
            self.caps([x],[-37,37],z+19)
            for k in [-1,1]:
                self.disc("Isolator foot",x,k*33,z-27,z-15,11,rubber)
                self.disc("Foot collar",x,k*33,z-19,z-16,11.2,silver)
                self.disc("Socket cover",k*28,z,x*s+9,x*s+11,8,steel,0,X) if s>0 else self.disc("Plug",k*28,z,x-11,x-9,8,steel,0,X)
        self.pad("Backbone",0,0,z-14,z-9,2*length,64,3,INK)
        for k in [-1,1]:
            self.pad("Lateral edge",0,34*k,z-14,z-10,2*length,4,1,black)

    def carrier(self,x,z,width,finish):
        for k in [-1,1]:
            self.disc("Linear sleeve",k*28,z,x-width/2,x+width/2,14,steel,10.1,X)
            for s in [-1,1]:
                side=x+s*width/2
                self.disc("Seal",k*28,z,side-1,side+1,14.4,ORANGE,10.2,X)
        self.pad("Carriage",x,0,z+14,z+21,width,94,8,finish)
        self.caps([x-width/2+7,x+width/2-7],[-36,36],z+21)

    def impact(self):
        self.support(234,30)
        for i,x in enumerate([-66,66]):
            self.stage(["Drive","Follower"][i],55+i*22)
            self.drive(self.group,None,X,ratios=(.2,0,0),slide=True)
            self.carrier(x,30,60,ORANGE if i==0 else BLUE)
            self.pad("Mass",x,0,51,90,50,74,8,INK)
            for j in range(4):
                self.pad("Cooling fin",x,0,55+8*j,58+8*j,52,76,9,silver)
            self.disc("Load ring",x,0,90,98,18,ORANGE if i==0 else BLUE,6)
            self.disc("Bumper",0,66,-36,-32,10,rubber,0,X) if i==0 else self.disc("Bumper",0,66,32,36,10,rubber,0,X)
        self.view("Corsa",(0,0,45),166,-66,24)
        self.view("Rail",(0,0,45),161,-90,6)
        m=self.model()
        m["compoundMotion"]["experience"]=dict(seconds=2,axes=[
            dict(joint=0,lower=-80,upper=130,inertia=.5,speed=90),
            dict(joint=1,lower=-72,upper=120,inertia=.5)],
            contacts=[dict(left=0,right=1,gapMM=64,bounce=1)])
        return m

    def deck(self):
        self.support(380,-121)
        for y in (-11,11):
            self.pad("Timing belt",0,y,-121,-115,720,2,0.4,rubber)
        for x in (-360,360):
            self.disc("Axle",x,0,-130,-105,4,steel)
            self.disc("Timing pulley",x,0,-122,-114,10,steel,4)
            self.disc("Retainer",x,0,-114,-111,11.5,ORANGE,4)
            self.disc("Pulley cap",x,0,-110,-105,6,chrome)
            self.pad("Optical end stop",x,-28,-111,-100,11,14,1.5,black)
            self.pad("Switch LED",x,-28,-100,-99,5,4,1,MINT)
        for i in range(-35,36):
            self.pad("Rail graduation",10*i,-17,-130,-129,.65,5 if i%5 else 8,.2,silver)
        self.pad("Lead socket",-376,43,-112,-102,14,12,3,black)
        self.disc("Socket collar",-376,43,-102,-99,5,ORANGE,2)
        self.stage("Drive unit",60,(-1,0,0))
        self.pad("Gearbox",-364,0,-146,-132,46,48,6,steel)
        self.pad("Motor pod",-402,0,-145,-88,54,64,7,black)
        for j in range(8):
            self.pad("Heat sink",-402,0,-135+5*j,-133+5*j,56,67,6,INK)
        self.pad("Motor cap",-402,0,-88,-85,53,62,7,ORANGE)
        self.pad("Controller",-402,0,-85,-79,51,60,6,INK)
        self.caps([-421,-383],[-23,23],-79)
        for k in range(3):
            self.disc("Power indicator",-402+8*k,15,-79,-78,1.8,MINT)
        self.disc("Drive trim",-402,-6,-79,-74,13,steel)
        self.disc("Drive trim",-402,-6,-74,-69,12,black)
        self.pad("Index",-402,-14,-69,-68.8,1.3,6,.3,ORANGE)
        self.stage("Removable pack",75,(1,0,0))
        self.pad("Battery shoe",403,0,-137,-124,60,64,6,steel)
        self.pad("Battery",415,0,-124,-78,64,66,8,rubber)
        self.pad("Charge rail",415,0,-79,-76,59,61,7,INK)
        for i in range(5):
            self.pad("Charge segment",400+i*7,-18,-76,-75.5,4,6,.5,MINT if i<4 else black)
        for k in [-1,1]:
            self.pad("Battery latch",417,k*34,-113,-93,27,4,1.5,ORANGE)
        self.stage("Remote",95,(0,-1,0))
        self.pad("Pendant",248,-140,-148,-124,156,80,11,rubber)
        self.pad("Pendant bezel",248,-140,-124,-121,154,78,11,silver)
        self.pad("Pendant face",248,-140,-121,-119,151,75,10,INK)
        self.caps([179,317],[-167,-113],-119,1.2)
        self.pad("Screen",220,-130,-119,-118,69,30,4,black)
        for j,h in enumerate([3,5,9,14,16,13,9,8,6,4,3,2,3,6,8,7,3]):
            self.pad("Signal",192+3.5*j,-140+h/2,-118,-117.7,1.75,h,.3,MINT)
        for j in range(4):
            self.disc("Key",196+j*17,-158,-119,-117,7,black)
            self.disc("Keycap",196+j*17,-158,-117,-114,5.6,red if not j else steel)
        self.disc("Jog bezel",288,-140,-119,-116,25,ORANGE)
        self.disc("Jog wheel",288,-140,-116,-102,22,black)
        for a in angles(48):
            self.disc("Jog flute",288+21.9*cos(a),-140+21.9*sin(a),-115,-103,.6,steel)
        self.disc("Jog surface",288,-140,-102,-101,20,INK)
        self.disc("Finger rest",297,-140,-101,-100,6,rubber)

    def head(self):
        self.stage("Sled",40)
        self.drive("Travel",None,X,ratios=(1,0,0),slide=True)
        self.carrier(0,-121,114,black)
        self.disc("Carriage socket",-45,43,-100,-96,4,steel,2)
        self.pad("Belt clamp",0,11,-115,-107,26,8,2,ORANGE)
        for z,top,r,c in [(-100,-95,45,silver),(-95,-89,43,black),(-89,-86,44,ORANGE),(-86,-83,43,steel)]:
            self.disc("Pan drive",0,0,z,top,r,c)
        self.stage("Pan yoke",82)
        self.drive("Pan",0,Z,ratios=(0,1,0))
        self.disc("Pan ring",0,0,-83,-76,45,black)
        for a in angles(60):
            self.disc("Azimuth graduation",44*cos(a),44*sin(a),-76,-75.6,.53,ORANGE if round(a*30/pi)%5==0 else steel)
        self.pad("Crosshead",0,0,-76,-61,192,53,8,INK)
        for s in [-1,1]:
            x=88*s
            self.pad("Yoke",x,0,-61,35,14,52,5,black)
            self.disc("Yoke crown",0,32,x-7,x+7,26,black,0,X)
            self.pad("Stripe",x,-26,-53,28,7,1,.4,ORANGE)
            self.disc("Journal",0,32,x-10,x+10,22,steel,0,X)
            self.disc("Bearing",0,32,x-11,x+11,18,ORANGE,0,X)
            t=99*s
            self.disc("Bearing cap",0,32,t-4,t+4,16,INK,0,X)
            for a in angles(6):
                self.disc("Cap bolt",12*cos(a),32+12*sin(a),t-5,t+5,1.7,chrome,0,X)
        self.stage("Tilt cradle",120)
        self.drive("Tilt",1,X,pivot=(0,0,32),ratios=(0,0,1))
        self.pad("Camera tray",0,0,-22,-14,156,48,5,black)
        for x in [-75,75]:
            self.pad("Cradle",x,0,-14,42,5,36,2,steel)
            self.disc("Trunnion",0,32,x-4,x+4,11,black,0,X)
        self.pad("Quick release",0,0,-14,-7,102,43,4,ORANGE)
        self.pad("Dovetail",0,0,-7,0,95,38,4,INK)
        self.pad("Clamp",41,-23,-15,-4,26,7,3,steel)
        self.disc("Lock",41,-10,-35,-26,6,black,0,Y)
        self.disc("Focus motor",43,32,-35,-3,12,INK,0,Y)
        self.disc("Motor band",43,32,-15,-12,12.2,ORANGE,0,Y)
        self.disc("Motor shaft",43,32,-42,-35,3,steel,0,Y)

    def camera(self):
        a=json.loads((EXAMPLES/"296 Argento Rangefinder.maccad"/"manifest.json").read_text())
        focus,cell=[a["compoundMotion"]["joints"][i]["bodies"] for i in [8,9]]
        other=set(focus+cell)
        self.joints[2]['bodies'] += [b["id"] for b in a["bodies"] if b["id"] not in other]
        self.drive("Focus",2,Y,pivot=(2,0,32))
        self.joints[3]['bodies'] += focus
        self.drive("Helicoid",2,Y,slide=True)
        self.joints[4]['bodies'] += cell
        self.drive("Focus pinion",2,Y,pivot=(43,0,32))
        self.disc("Focus roller",43,32,-39,-34,13.4,rubber,3,Y)
        self.disc("Flange",43,32,-40,-39,11,ORANGE,3,Y)
        self.disc("Hub",43,32,-41,-40,7,steel,3,Y)
        self.disc("Drive pin",48,32,-42,-41,1,black,0,Y)
        self.joint=None
        self.stage("Target",0)
        self.pad("Stage",0,-885,-148,-137,355,156,16,INK)
        self.pad("Target stand",0,-901,-137,32,32,16,5,black)
        self.pad("Target foot",0,-901,-137,-124,125,68,10,steel)
        self.caps([-48,48],[-921,-881],-124,3)
        self.pad("Plinth inlay",0,-810,-145,-141,324,8,2,ORANGE)
        for x in [-160,160]:
            self.pad("Marker",x,-929,-137,151,12,24,4,black)
            self.pad("Strip light",x,-915,-119,134,6,5,2,MINT)
            for z in [-93,-43,7,57,107]:
                self.pad("Scale",x,z,-913,-909,12,2,.6,steel,Y)
        self.disc("Axle housing",0,32,-927,-891,28,black,8,Y)
        self.disc("Arbor",0,32,-933,-853,8,gold,0,Y)
        self.stage("Index wheel",46,(0,1,0))
        self.drive("Index wheel",None,Y,pivot=(0,0,32))
        for rad,inner,y,c in [(126,124,-870,chrome),(123,121,-870,black),(110,105,-869,ORANGE),
                              (103,99,-870,silver),(38,34,-868,chrome),(32,20,-864,INK),
                              (20,13,-861,steel),(13,8.2,-857,black)]:
            self.disc("Raised bezel",0,32,-873,y,rad,c,inner,Y)
        for j,t in enumerate(angles(60)):
            radius=115 if j%5 else 114
            self.pad("Index",radius*cos(t),32+radius*sin(t),-873,-870,6 if j%5 else 10,1.4,.5,
                     silver if j%5 else ORANGE,Y,t)
        for t in angles(6):
            self.disc("Hub bolt",26*cos(t),32+26*sin(t),-864,-859,3.7,chrome,0,Y)
            self.disc("Socket",26*cos(t),32+26*sin(t),-859,-858,1.9,black,0,Y)
        for r,inner,c in [(128,112,INK),(112,108,ORANGE),(108,98,steel),(38,20,ORANGE),(20,8,black)]:
            self.disc("Flywheel",0,32,-890,-873,r,c,inner,Y)
        for t in angles(10):
            self.pad("Spoke",68*cos(t),32+68*sin(t),-886,-877,64,14,2,INK,Y,t)
            self.pad("Spoke rib",68*cos(t),32+68*sin(t),-877,-873,59,4,1,steel,Y,t)
            self.disc("Balance pin",91*cos(t),32+91*sin(t),-873,-868,5.7,ORANGE,0,Y)
            self.disc("Pin cap",91*cos(t),32+91*sin(t),-868,-865,3,black,0,Y)
        self.poly("Witness pointer",[(-10,63),(-6,116),(0,142),(6,116),(10,63)],-867,-861,ORANGE,Y)
        self.disc("Witness dot",0,116,-861,-859,3.8,MINT,0,Y)
        self.joint=None
        self.view("Carrello",(20,-18,-40),286,-55,20,exposure=.46)
        self.view("Head",(0,0,-4),154,-62,17,exposure=.45)
        self.view("Console",(316,-77,-115),162,-56,45)
        self.view("Station",(0,-390,-35),510,-27,34)
        self.view("Lens",(2,-873,32),tan(pi/10)*780,90,0,focalLengthMM=37)
        self.view("Service",(0,0,50),339,-56,22,explodedPercent=100)
        m=self.model()
        m['explodedView']['groups'].insert(0,dict(id=uid('Argento'),name='Argento',direction=Z,distance=230,bodyIds=[b['id'] for b in a['bodies']]))
        for key in ['bodies','features','parameters']:
            m[key].extend(a[key])
        m["parameterIdentities"].update(a["parameterIdentities"])
        m["components"]=a["components"]
        m['compoundMotion']['experience']=dict(seconds=12,cameraJoint=2,axes=[
            dict(joint=0,lower=-300,upper=300,start=-296,inertia=3,travel=.65,volts=12,motor=MOTOR,damping=2,sensor=292),
            dict(joint=1,lower=-30,upper=30,start=18.7,inertia=.026,travel=.046,volts=-10.7,motor=MOTOR,sensor=-18.7),
            dict(joint=2,lower=-12,upper=12,start=0,inertia=.007,travel=.045,volts=3,motor=MOTOR),
            dict(joint=3,lower=0,upper=76,start=0,inertia=.00012,travel=.2,volts=6,motor=MOTOR),
            dict(joint=6,lower=-720,upper=1440,inertia=.019,speed=78,damping=.0012)],
            cues=[dict(joint=2,time=3,volts=-3),dict(joint=3,time=8,volts=0),dict(joint=2,time=9,volts=3)],
            followers=[dict(joint=4,driver=3,gain=-1/12),dict(joint=5,driver=3,gain=-2.06)],
            lead=dict(joint=0,anchor=[-376,43,-112],tip=[-45,43,-100],lengthMM=660))
        return m


def generate(n):
    r=Rail(n)
    if n==369:
        return r.impact()
    r.deck()
    r.head()
    return r.camera()


if __name__=="__main__":
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument("number",type=int,choices=TITLES)
    cli.add_argument("path",type=Path)
    args=cli.parse_args()
    package=generate(args.number)
    args.path.mkdir(parents=True)
    (args.path/"manifest.json").write_text(json.dumps(package,ensure_ascii=False,separators=(",",":"))+"\n")
    print(args.number,len(package['features']),len(package['bodies']))
