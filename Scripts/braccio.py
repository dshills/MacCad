#!/usr/bin/env python3
"""Generate editable Machine Loads lessons. Write only new packages."""
import argparse
import json
from math import cos, sin, pi, atan2, hypot
from pathlib import Path

from cardano import (Mechanism, X, Y, Z, angles, steel, chrome, silver, rubber, black,
                     ORANGE, INK, JADE, WHITE, RED, MINT, carbon, alloy, graphite, glass, gold)

TITLES={377:"Lampo Desk Lamp",378:"Corto Desktop Jib",379:"Vela Monitor Arm",
        380:"Albero Balance Crank",381:"Terna Robot Arm",382:"Braccio"}
AL=dict(name="Aluminum",density=2700,youngMPa=69000,yieldMPa=276)
CF=dict(name="Carbon tube · axial",density=1550,youngMPa=110000,yieldMPa=550)
FE=dict(name="Steel",density=7850,youngMPa=200000,yieldMPa=250)
LIME=dict(hex="#C5E43C",metallic=.26,roughness=.32)


def axis(start=0,end=0,**kw):
    return dict(start=start,end=end,**kw)


def beam(span,w,h,wall,limit):
    return dict(lengthMM=span,widthMM=w,heightMM=h,wallMM=wall,maxDeflectionMM=limit,direction=X)


class Machine(Mechanism):
    def feature(self,*args,**kwargs):
        n=len(self.bodies)
        fid=super().feature(*args,**kwargs)
        if len(self.bodies)>n:
            b=self.bodies[-1]
            c=b['appearance']
            b['densityKgM3']=next((d for a,d in [(steel,7850),(chrome,7850),(gold,8500),(rubber,1150),
                (carbon,1550),(glass,2450),(graphite,1450),(black,1400)] if c==a),2700)
        return fid

    def finish_study(self,center,half,seconds,rows,stance,*,origin=(0,0,-6),margin=5,yaw=-67,pitch=23,**kw):
        self.view(TITLES[self.number].split()[0],center,half,yaw,pitch,exposure=.73,rimIntensity=186)
        self.view('Assembly',center,half*1.45,yaw,pitch,explodedPercent=100)
        self.view('Elevation',center,half*1.08,-90,3,exposure=.53)
        self.view('Support',center,half*1.12,-90,86)
        model=self.machine(seconds,[])
        rig=model['compoundMotion']
        del rig['experience']
        assert len(rows)==len(rig['joints'])
        rig['dynamics']=dict(seconds=seconds,axes=rows,fallback=AL,
            footprint=dict(center=origin,widthMM=stance[0],depthMM=stance[1],marginMM=margin),**kw)
        return model

    def bar(self,name,x,z,u,v,y,depth,width,finish,bore=0):
        a=atan2(v-z,u-x)
        bar=self.pad(name,(x+u)/2,(z+v)/2,y,y+depth,hypot(v-z,u-x)+width,width,width*.49,finish,Y,a)
        if bore:
            self.cut(bar,[self.disc(None,k,l,y-1,y+depth+1,bore,axis=Y) for k,l in [(x,z),(u,v)]],"Ream pivot pair")
        return bar

    def trunnion(self,x,z,r,width,finish=ORANGE):
        self.disc("Hardened shaft",x,z,-width,width,r*.38,steel,0,Y)
        for side in [-1,1]:
            for a,b,rad,c in [(0,.18,1,graphite),(.18,.25,.94,finish),(.25,.38,.83,alloy),(.38,.42,.54,black)]:
                self.disc("Bearing cap",x,z,*sorted((side*(width+a*r),side*(width+b*r))),rad*r,c,0,Y)
            self.socket(x,z,side*(width+.42*r),r*.26,Y,side)

    def lampo(self):
        self.footplate(150,128,10)
        self.disc("Base insert",0,0,10,20,58,steel)
        self.disc("Trim",0,0,20,22,58,gold)
        self.disc("Stem",0,0,22,173,12,JADE,9)
        self.stage("Fork",30)
        for y in [-19,13]:
            self.bar("Lug",0,157,0,200,y,6,24,JADE)
        self.disc("Yoke socket",0,0,150,170,17,JADE,12)
        self.trunnion(0,200,13,19,gold)
        self.stage("Arm",32,Y)
        self.drive("Tilt",None,Y,(0,0,200),(1,0,0))
        self.disc("Arm bush",0,200,-12,12,11,alloy,5,Y)
        for y in (-10,10):
            self.disc("Balance rod",y,200,-167,214,4,chrome,0,X)
        self.stage("Shade",34,X)
        self.pad("Lamp carrier",209,0,181,207,20,34,6,JADE)
        self.disc("Light head",209,0,159,181,19,gold)
        self.loft("Spun reflector",[(209,0,106),(209,0,163)],120,JADE,wall=2,endScale=.32)
        self.disc("Reflector rim",209,0,104,107,61,gold,58)
        self.disc("Diffuser",209,0,106,110,57,WHITE)
        self.stage("Trim weight",65,(-1,0,0))
        self.drive("Trim",0,X,(-100,0,200),slide=True)
        weight=self.disc("Ballast",0,200,-118,-82,24,steel,0,X)
        self.diameter("ballast_diameter",48)
        self.cut(weight,[self.disc(None,y,200,-119,-81,4.2,axis=X) for y in (-10,10)],"Drill slide for both rods")
        self.disc("Lock screw",-100,0,224,232,6,gold)
        return self.finish_study((29,0,122),219,2.4,[axis(-12,16,maxEffort=.65),axis(material=FE)],(124,102),
            search=dict(drive=0,slide=1,lowMM=-42,highMM=55,steps=23))

    def corto(self):
        self.footplate(210,156)
        self.stage("Pivot",22)
        self.disc("Turntable",0,0,8,24,62,steel)
        self.disc("Pivot socket",0,0,24,29,48,ORANGE)
        for y in [-31,23]:
            self.bar("Stand",0,45,0,175,y,8,44,INK,6)
        self.trunnion(0,175,20,31)
        self.stage("Boom",55,Y)
        self.drive("Lift",None,Y,(0,0,175),(1,0,0))
        for y in (-15,15):
            self.disc("Carbon tube",y,175,-202,315,7,carbon,5,X)
        self.pad("Cross clamp",0,0,163,187,34,44,4,alloy)
        self.pad("Camera plate",290,0,182,189,62,54,7,ORANGE)
        self.pad("Pocket camera",290,0,189,230,60,38,6,graphite)
        for j,(r,c) in enumerate([(18,black),(17,alloy),(17,black),(16,ORANGE),(15,glass)]):
            self.disc("Lens",293,210,-25-j*6,-19-j*6,r,c,0,Y)
        self.stage("Carriage",48,(-1,0,0))
        self.drive("Counterweight",0,X,(-100,0,175),slide=True)
        block=self.pad("Carriage",-100,0,161,189,48,46,6,INK)
        self.cut(block,[self.disc(None,y,175,-125,-75,7.2,axis=X) for y in (-15,15)],"Running fit")
        self.pad("Carrier",-100,0,151,161,76,70,7,ORANGE)
        for i in range(3):
            self.pad("Weight",-100,0,143-i*8,151-i*8,70,64,6,steel)
        return self.finish_study((52,0,116),261,2,[axis(8,-22,maxEffort=1.2,maxBearingN=36),axis()],(184,130),
            search=dict(drive=0,slide=1,lowMM=-75,highMM=52,steps=17,ballastKg=[0,.25,.5],pivotOffsetsMM=[0,5,-5],pivotDirection=X))

    def vela(self):
        self.footplate(280,186,16)
        for y in [-80,80]:
            self.pad("Front skid",207,y,0,15,186,22,6,JADE)
            self.disc("Skid foot",284,y,-6,0,11,rubber)
            self.socket(284,y,15,4)
        self.stage("Mast",32)
        self.disc("Stem foot",0,0,16,25,51,JADE)
        self.disc("Column",0,0,25,325,22,alloy,18)
        self.disc("Collar",0,0,208,270,28,black,22)
        self.pad("Clevis",40,0,215,265,58,60,7,JADE)
        self.trunnion(64,240,25,30)
        self.stage("Spring arm",62,Y)
        self.drive("Shoulder",None,Y,(64,0,240),(1,0,0))
        for z in [222,258]:
            self.bar("Parallel link",64,z,351,z,-18,36,16,alloy)
        self.disc("Spring cartridge",0,240,86,240,10,graphite,0,X)
        self.disc("Spring rod",0,240,240,352,6,chrome,0,X)
        for i in range(12):
            self.disc("Preload scale",0,240,109+i*8,112+i*8,11,ORANGE if i==5 else JADE,10,X)
        self.trunnion(351,240,22,24)
        self.stage("Display",75,X)
        self.drive("Level",0,Y,(351,0,240),(-1,0,0))
        self.pad("VESA arm",369,0,214,266,42,40,7,black)
        self.pad("VESA plate",0,240,390,395,126,126,8,steel,X)
        for y in (-50,50):
            for z in (190,290): self.socket(y,z,390,6,X,-1)
        self.pad("Display shell",0,240,395,409,445,251,9,INK,X)
        for s in [-1,1]:
            for k in range(13):
                self.pad("Back vent",s*(96+k*8),303,393,395,4,54,1.8,black,X)
        self.pad("Rear badge",0,335,393,395,71,9,4,JADE,X)
        self.pad("Display glass",0,240,409,410,437,242,4,glass,X)
        self.pad("Standby",192,117,410,411,14,2,.8,MINT,X)
        return self.finish_study((184,0,193),357,3.5,[axis(8,-18,springRate=4,neutral=-172,maxEffort=8),
            axis(-8,18,material=dict(name="Display equivalent",density=1200,youngMPa=3000,yieldMPa=35))],(411,160),origin=(78.5,0,-6),yaw=-123)

    def albero(self):
        self.footplate(190,240)
        self.stage("Pillow blocks",35)
        for y in [-85,65]:
            block=self.pad("Pedestal",0,56,y,y+20,68,96,12,JADE,Y)
            self.cut(block,[self.disc(None,0,78,y-1,y+21,20,axis=Y)],"Seat bearing")
            self.disc("Bushing",0,78,y-1,y+21,20,gold,10,Y)
        self.stage("Crank",55,Y)
        self.drive("Shaft",None,Y,(0,0,78),(1,0,0))
        for y in [-36,20]:
            web=self.bar("Web",-30,78,36,78,y,16,33,alloy)
            self.cut(web,[self.pad(None,-25,78,y-1,y+17,34,14.3,7.1,axis=Y),
                          self.disc(None,36,78,y-1,y+17,7,axis=Y)],"Mill trim slot and pin bore")
        self.disc("Crankpin",36,78,-37,37,7,chrome,0,Y)
        for a,b in [(-108,-36),(36,108)]:
            self.disc("Journal",0,78,a,b,10,steel,0,Y)
        self.disc("Encoder",0,78,-109,-96,35,INK,10,Y)
        for a in angles(36):
            self.disc("Timing mark",29*cos(a),78+29*sin(a),-110,-109,1.3,ORANGE,0,Y)
        self.stage("Balance slug",34,(-1,0,0))
        self.drive("Radial trim",0,X,(-24,0,78),slide=True)
        self.disc("Weight pin",-24,78,-37,37,7,steel,0,Y)
        self.disc("Eccentric slug",-24,78,-19,19,11,steel,7,Y)
        return self.finish_study((0,0,62),148,.8,[axis(0,1440,material=FE,maxBearingN=35),axis(material=FE)],
            (164,214),search=dict(drive=0,slide=1,lowMM=-10,highMM=9,steps=20,minimizeBearing=True),yaw=-47,pitch=37)

    def terna(self):
        self.footplate(260,246,14)
        self.stage("Pedestal",40)
        self.disc("Foundation ring",0,0,14,78,86,INK,64)
        self.disc("Stator",0,0,78,85,85,ORANGE)
        self.stage("Turret",65)
        self.drive("Yaw",None,Z,(0,0,85),(1,0,0))
        self.disc("Azimuth drive",0,0,85,112,81,alloy)
        for y in [-51,37]:
            self.bar("Cheek",0,128,0,184,y,14,66,ORANGE)
        self.trunnion(0,184,35,51)
        self.stage("Upper link",62,(0,-1,0))
        self.drive("Shoulder",0,Y,(0,0,184),(0,1,0))
        self.bar("Box link",0,184,104,390,-34,68,59,WHITE)
        self.bar("Spine",0,184,104,390,-36,2,25,graphite)
        self.trunnion(104,390,34,39)
        self.stage("Tool link",67,X)
        self.drive("Elbow",1,Y,(104,0,390),(0,0,1))
        self.bar("Forearm",104,390,315,303,-26,52,54,ORANGE)
        self.bar("Identification strip",127,380,245,332,-27,1,16,black)
        self.disc("Wrist",315,0,240,287,35,INK)
        self.disc("Tool flange",315,0,230,240,33,steel)
        self.pad("Jaw slide",315,0,218,230,83,50,6,black)
        for x in [284,346]:
            self.pad("Jaw",x,0,170,218,12,35,3,graphite)
            self.pad("Finger",315+(x-315)*.84,0,170,186,12,34,3,JADE)
        return self.finish_study((116,0,193),303,2,[axis(-35,40,maxEffort=7),axis(0,19,maxEffort=19),
            axis(0,-36,maxEffort=7,payloadKg=1,payloadAt=(315,0,180))],(234,220),yaw=-52)

    def braccio(self):
        # Keep the native Cardano optical coordinates. The crane grows behind the camera.
        x,z=-1518,-151
        deck=-1151
        self.stage("Outriggers",0)
        self.pad("Dolly chassis",x,0,deck,deck+58,425,356,36,INK)
        self.pad("Bottom shield",x,0,deck-9,deck,401,326,24,alloy)
        for s in [-1,1]:
            for t in [-1,1]:
                xx=x+s*482; y=t*395
                a=atan2(y,xx-x)
                self.pad("Outrigger",x+s*312,t*256,deck+2,deck+54,523,78,13,alloy,Z,a)
                self.pad("Grip strip",x+s*312,t*256,deck+54,deck+57,442,36,9,graphite,Z,a)
                for n in range(3):
                    self.pad("Warning stripe",x+s*(337+21*n),t*(276+17*n),deck+57,deck+58,13,58,2,LIME,Z,a+.38)
                self.disc("Swivel fork",xx,y,deck-23,deck+2,49,graphite)
                self.disc("Lock collar",xx,y,deck-30,deck-23,46,ORANGE)
                for k in [-1,1]:
                    for rad,inside,c in [(73,49,rubber),(49,29,alloy),(29,14,black),(14,0,chrome)]:
                        self.disc("Dolly wheel",xx,deck-92,*sorted((y+k*26,y+k*60)),rad,c,inside,Y)
                    self.pad("Fork",xx,y+k*19,deck-110,deck-30,58,12,4,JADE)
                self.disc("Axle",xx,deck-92,y-62,y+62,12,steel,0,Y)
                for side in [-1,1]:
                    self.socket(xx,deck-92,y+side*62,11,Y,side)
                    for b in angles(6):
                        self.socket(xx+40*cos(b),deck-92+40*sin(b),y+side*60,5,Y,side)
                u,v=x+388*s,318*t
                self.disc("Jack boss",u,v,deck-44,deck+87,28,JADE,14)
                self.disc("Jack screw",u,v,deck-157,deck+127,14,steel)
                self.disc("Leveling foot",u,v,deck-165,deck-151,61,rubber)
                self.disc("Jack handle",u,v,deck+127,deck+139,45,black,32)
                for b in angles(3):
                    self.pad("Spoke",u+18*cos(b),v+18*sin(b),deck+127,deck+139,38,10,3,ORANGE,Z,b)
        self.stage("Column",135)
        for low,high,r,c,bore in [(58,85,162,alloy,96),(85,94,148,ORANGE,96),(94,137,145,INK,94),
            (137,582,114,graphite,104),(582,625,129,black,85),(625,634,123,ORANGE,85),
            (634,707,97,chrome,85),(707,748,142,INK,75),(748,761,139,steel,75)]:
            self.disc("Pedestal",x,0,deck+low,deck+high,r,c,bore)
        for a in angles(12):
            self.disc("Guide rib",x+114*cos(a),114*sin(a),deck+143,deck+576,6,alloy)
            self.socket(x+153*cos(a),153*sin(a),deck+85,7)
        self.pad("Power rack",x-163,0,deck+121,deck+435,105,232,14,black)
        for t in [-1,1]:
            self.pad("Battery pack",x-178,t*57,deck+146,deck+404,98,104,13,INK)
            for i in range(9):
                self.pad("Cooling vane",x-184,t*110,deck+158+24*i,deck+169+24*i,79,8,3,alloy)
        self.stage("Slew bearing",126)
        self.drive("Slew",None,Z,(x,0,deck+761),(0,1,0))
        for u,h,r,c in [(761,25,142,graphite),(786,6,147,LIME),(792,20,147,alloy)]:
            self.disc("Turntable",x,0,deck+u,deck+u+h,r,c,76)
        for i,a in enumerate(angles(72)):
            self.pad("Index mark",x+140*cos(a),140*sin(a),deck+812,deck+813,12 if i%6==0 else 6,2,.8,black,Z,a)
        for side in [-1,1]:
            cheek=self.pad("Trunnion fork",x,side*101,z-188,z+69,182,28,7,INK)
            self.cut(cheek,[self.disc(None,x,z,side*101-19,side*101+19,42,axis=Y)],"Seat tilt bearing")
            self.disc("Bearing",x,z,side*101-16,side*101+16,42,steel,30,Y)
            self.disc("Pivot",x,z,*sorted((side*72,side*117)),30,chrome,0,Y)
            self.motor(x,z,side*117,Y,83,76,side)
        self.pad("Controller",x,deck+416,-202,-112,170,207,19,INK,Y)
        self.pad("Status glass",x,deck+438,-208,-202,154,121,11,glass,Y)
        for i in range(14):
            h=20+23*(1+sin(i*.7))
            self.pad("Drive trace",x-62+9*i,deck+408+h/2,-210,-208,6,h,2,MINT if i<11 else ORANGE,Y)
        for i in range(4): self.disc("Preset",x-57+38*i,deck+352,-214,-202,12,RED if i==3 else alloy,0,Y)
        self.stage("Carbon boom",162)
        self.drive("Elevation",0,Y,(x,0,z),(1,0,0))
        self.pad("Pivot clamp",x,0,z-79,z+79,210,156,25,alloy)
        for side in [-1,1]:
            for k in [-1,1]:
                self.socket(x+side*78,52*k,z+79,9)
        for i in range(4):
            self.pad("Sight marker",x-54+i*36,0,z+79,z+82,17,76,5,LIME,Z,.22)
        for a,b,w,h,c in [(-1710,-555,146,126,carbon),(-568,-536,163,142,JADE),
                          (-629,-600,151,128,ORANGE),(-1407,-1372,157,133,alloy),(-1691,-1659,155,138,JADE)]:
            shell=self.pad("Outer tube",0,z,a,b,w,h,14,c,X)
            self.cut(shell,[self.pad(None,0,z,a-1,b+1,w-10,h-10,10,axis=X)],"Hollow section")
        for t in [-1,1]:
            self.pad("Safety stripe",-1008,t*73,z+31,z+39,691,2,.8,LIME)
            self.pad("Wear runner",-1008,t*73,z-41,z-32,691,2,.8,alloy)
            self.disc("Trim rail",t*45,z,-2638,-1659,21,carbon,16,X)
            self.disc("Rail stop",t*45,z,-2648,-2638,27,ORANGE,0,X)
        for i in range(8):
            self.pad("Chevron",-762+i*16,z,-76,-74,7,34,2,ORANGE,Y,-.38)
        for i in range(25):
            self.pad("Trim ruler",-2526+i*30,-45,z+20,z+22,3,22 if i%4==0 else 10,1,WHITE)
        self.loft("Signal loom",[(x+105,0,z+56),(x+148,0,z+113),(-1170,0,z+132),(-879,0,z+120),(-588,0,z+73)],13,black)
        for i in range(4): self.pad("Cable clip",x+244+i*174,0,z+63,z+134,13,22,5,graphite)
        self.stage("Telescoping section",315,X)
        self.drive("Reach",1,X,(-552,0,z),(0,0,1),slide=True)
        shell=self.pad("Inner tube",0,z,-994,-58,123,104,10,carbon,X)
        self.cut(shell,[self.pad(None,0,z,-995,-57,115,96,7,axis=X)],"Hollow inner tube")
        for side in [-1,1]:
            self.disc("Guide strip",side*57,z+42,-989,-59,4,chrome,0,X)
            self.pad("Tip fork",-38,side*60,z-46,z+47,149,18,7,alloy)
            self.disc("Level drive",2,z,*sorted((side*69,side*96)),42,ORANGE,0,Y)
            self.disc("Boss",2,z,*sorted((side*96,side*102)),33,black,0,Y)
            for a in angles(6):self.socket(2+25*cos(a),z+25*sin(a),side*102,4,Y,side)
        for i in range(37):
            self.pad("Reach scale",-505+i*10,z-31,-63,-61.5,2,20 if i%5==0 else 10,.8,WHITE,Y)
        self.stage("Level mount",89)
        self.drive("Horizon",2,Y,(2,0,z),(-1,0,0))
        self.disc("Wrist",2,z,-51,51,39,graphite,0,Y)
        self.disc("Top hat",2,0,z+32,-88,29,JADE)
        self.disc("Quick plate",2,0,-88,-78,37,alloy)
        self.motor(2,0,-48,Z,26,30,-1)
        tilt=self.remote_head(3)
        self.stage("Ballast carriage",185,(-1,0,0))
        self.drive("Ballast",1,X,(-1880,0,z),slide=True)
        carriage=self.pad("Rail clamp",-1880,0,z-43,z+43,154,167,16,JADE)
        self.cut(carriage,[self.disc(None,45*s,z,-1960,-1800,22,axis=X) for s in [-1,1]],"Travel bores")
        self.disc("Clamp screw",-1880,0,z+43,z+68,26,ORANGE)
        self.pad("Ballast shelf",-1880,0,z-65,z-43,220,255,13,alloy)
        for i in range(5):
            weight=self.pad("Stack plate",-1880,0,z-81-17*i,z-65-17*i,199,218,14,steel)
            self.cut(weight,[self.disc(None,-1880,0,z-87-17*i,z-64-17*i,27)],"Bolt clearance")
        for y in (-113,113): self.disc("Keeper",-1880,y,z-159,z-65,8,ORANGE)
        rows=[axis(-16,24,maxEffort=140),axis(7,-14,maxEffort=50,maxBearingN=950,maxPowerW=90),
              axis(0,275,material=CF,beam=beam(845,123,104,4,2)),axis(-7,14),axis(-9,14),
              axis(0,3),axis(1,-6,payloadKg=0,payloadAt=(2,0,32)),axis()]
        m=self.finish_study((-1270,0,-571),1130,5.5,rows,(776,636),origin=(x,0,deck-165),margin=110,
            yaw=-63,pitch=19,search=dict(slide=7,drive=1,lowMM=-600,highMM=0,steps=25,
            ballastKg=[0,2,4],pivotOffsetsMM=[0,-10,10],pivotDirection=X))
        self.view("Cardano head",(4,0,-55),198,-57,22,exposure=.7)
        self.view("Drives",(x,-38,-298),400,-58,26,exposure=.69)
        self.view("Ballast",(-1870,0,-201),328,-121,28,exposure=.62)
        self.include_argento(m,tilt)
        # The fixed dolly is the assembly datum and never travels in the exploded view.
        m["explodedView"]["groups"]=[g for g in m["explodedView"]["groups"] if g["name"]!="Outriggers"]
        for body in m['bodies']:
            body.setdefault('densityKgM3',1300)
        return m


def generate(number):
    return getattr(Machine(number),TITLES[number].split()[0].lower())()


if __name__=='__main__':
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument('output',type=Path)
    cli.add_argument('numbers',type=int,nargs='*')
    args=cli.parse_args()
    for n in args.numbers or TITLES:
        model=generate(n)
        path=args.output/f'{n} {TITLES[n]}.maccad'
        path.mkdir(parents=True)
        (path/'manifest.json').write_text(json.dumps(model,ensure_ascii=False,separators=(',',':'))+'\n')
        print(n,len(model['bodies']),len(model['features']))
