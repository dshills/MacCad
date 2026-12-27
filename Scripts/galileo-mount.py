#!/usr/bin/env python3
"""Generate 383 Galileo as native editable features on a new path."""
from pathlib import Path
from math import cos, sin, pi, atan2
import json, sys
from nautilus import X,Y,Z,uid,angles,add,steel,chrome,gold,black,silver
from braccio import Machine, axis, AL, FE, WHITE, carbon, alloy, glass, graphite, rubber
from maccad_mcp import param
from printable import oblong

MODEL = "383 Galileo Observatory Mount.maccad"
R,N=(0,.8,.6),(0,-.6,.8)
P=(0,0,326)
D=add(P,R,196)
T=add(D,X,240)
ICE=dict(hex="#43E1FC",metallic=.28,roughness=.16)
BLUE,RUBY='cobaltMetallic','rossoMetallic'
OPTIC=dict(hex="#0B4662",metallic=.76,roughness=.085,texture='polished')
TILT=-atan2(.8,.6)
OPTIONS={'Expedition':(84,78,126,52),'Deep sky':(118,110,150,130),
         'Meridian':(132,102,164,96),'Survey':(94,72,136,36)}

class Galileo(Machine):
    def turn(self,base,direction,rows):
        for name,lo,hi,r,c,*inside in rows:
            self.ring(name,lo,hi,r,c,inside[0] if inside else 0,direction,base)

    def screws(self,base,direction,at,radius,n,size,offset=0):
        u,v=(X,N) if direction==R else (Y,Z) if direction==X else (X,Y)
        for a in angles(n,offset):
            o=add(add(base,u,radius*cos(a)),v,radius*sin(a))
            self.ring("Cap screw",at,at+size*.66,size,steel,axis=direction,base=o)
            self.ring("Hex recess",at+size*.66,at+size*.68,size*.5,black,axis=direction,base=o,
                      profile="polygon",polygon=[[size*.52*cos(q),size*.52*sin(q)] for q in angles(6)])

    def track(self,name,parent,direction,center,travel,slide=False):
        idx=self.drive(name,parent,direction,center,(0,0,0),slide=slide)
        return idx

    def wheel(self,name,o,direction,teeth,at,worm=False):
        self.gear(name,teeth,2,32 if worm else 14,10 if worm else 64,add(o,direction,at),
                  steel if worm else gold,(0,pi/2,0) if direction==X else (TILT,0,0))
        if worm:
            self.features[-2]['parameters']['wormStarts']=1
        self.finish()

    def foundation(self):
        self.stage("Observatory pier")
        base=self.pad("Observatory base",0,0,0,22,260,230,18,alloy)
        self.make("GAL-01")
        cuts=[self.disc(None,0,0,-1,23,36)]
        self.diameter('pilot_diameter',72)
        for x in [-106,106]:
            for y in [-91,91]:
                cuts.append(self.disc(None,x,y,-1,23,5.5))
                self.disc('Leveling foot',x,y,-12,0,19,rubber,5.5)
                self.disc('Mounting washer',x,y,22,24,12,steel,5.5)
                self.socket(x,y,24,8)
        self.cut(base,cuts,'Pilot register and four Ø11 mounting holes')
        self.disc('Lower flange',0,0,22,34,102,black,42)
        self.screws((0,0,0),Z,34,93,10,4.6)
        self.disc('Pier barrel',0,0,34,180,74,WHITE,56)
        self.diameter('pier_diameter',148)
        for label,z,h,r,c,b in [('Index band',180,4,86,RUBY,44),('Azimuth turntable',184,15,101,black,41),
                                 ('Scale ring',199,3,102,silver,41),('Fork seat',202,15,112,alloy,41)]:
            self.disc(label,0,0,z,z+h,r,c,b)
        for i,a in enumerate(angles(48)):
            if i%12 in (4,8): continue
            self.pad('Azimuth graduation',109*cos(a),109*sin(a),217,217.35,6 if i%4==0 else 3,1,.4,black,a=a)
        self.stage('Pier controls',78,Y)
        self.pad('Controller enclosure',0,108,82,114,113,93,10,graphite,Y)
        self.pad('Control bracket',0,90,34,61.5,42,15,3,black)
        self.pad('Anodized surround',0,108,114,117,112,92,10,RUBY,Y)
        self.pad('Front plate',0,108,117,119,107,87,8,black,Y)
        self.pad('Telemetry window',-11,126,119,120,66,26,3,OPTIC,Y)
        for i in range(12):
            self.pad('Tracking signal',-35+4*i,126,120,120.4,2,4+(i%6)*2,.6,ICE,Y)
        for x in (-31,0,31):
            self.disc('Connector',x,88,119,125,11,chrome,7,Y)
            self.disc('Insert',x,88,119,124,7,graphite,0,Y)
            for a in angles(5):
                self.disc('Contact',x+4*cos(a),88+4*sin(a),124,125,.85,gold,0,Y)
        for z,c in [(116,ICE),(127,RUBY),(138,ICE)]:
            self.disc('Status',36,z,119,120,3,c,0,Y)
        for x in (-46,46):
            for z in (72,144):
                self.socket(x,z,119,3,Y,1)
        self.stage("Latitude cradle",75)
        for side in (-1,1):
            u,v=sorted((side*80,side*95))
            bracket=self.poly('Latitude cheek',[(-60,217),(57,217),(40,326),(25,355),(0,365),(-28,354),(-40,325)],u,v,WHITE,X)
            cuts=[self.disc(None,0,326,u-1,v+1,12,axis=X),
                  self.pad(None,0,258,u-1,v+1,53,54,14,axis=X)]
            self.cut(bracket,cuts,'Lighten web and ream pivot')
            self.disc('Pivot shoulder',0,326,*sorted((side*72,side*80)),20,steel,0,X)
            for lo,hi,r,c in [(95,99,33,black),(99,102,29,RUBY),(102,106,21,alloy),(106,113,15,black)]:
                self.disc('Latitude lock',0,326,*sorted((side*lo,side*hi)),r,c,0,X)
        self.turn(P,R,[('Polar housing',-78,44,72,WHITE,34),('Rear seal',-86,-78,67,black,34),
                       ('Polar scope bezel',-98,-86,46,alloy,28),('Reticle',-93,-86,28,OPTIC),
                       ('Front race',44,51,73,black,33),('Anodized lip',51,55,74,RUBY,33)])
        self.screws(P,R,55,60,10,4.1)

    def transmission(self):
        self.stage('Right ascension drive',85,N)
        u=add(add(P,R,80),N,72.8)
        self.turn(u,X,[('Worm block',-40,-17,12,black,5),('Worm block',17,34,12,black,5),
                       ('RA encoder',34,45,18,RUBY),('RA encoder cap',45,48,16,alloy)])
        for side in [-28,28]:
            self.ring('Drive pedestal',55,68,5,black,axis=R,base=add(add(P,X,side),N,72.8))
        self.turn(u,X,[('RA pilot',-45,-40,16,chrome),('Motor rim',-51,-45,23,RUBY),
                       ('Servo',-83,-51,24,black),('Motor cap',-90,-83,24,alloy),
                       ('Encoder ring',-94,-90,22,graphite),('Tachometer',-95,-94,12,ICE)])
        for a in angles(20):
            self.ring('Cooling fin',-81,-53,1.4,graphite,axis=X,
                      base=add(add(u,Y,25.4*cos(a)),Z,25.4*sin(a)))
        self.track('RA worm',None,X,u,-60*8)
        self.wheel('Polar worm',u,X,12,-16,True)
        self.ring('Polar worm shaft',-40,34,5,chrome,axis=X,base=u)
        self.stage('Polar train',115,R)
        ra=self.track('Right ascension',None,R,P,8)
        self.wheel('RA wheel · 60T',P,R,60,73)
        self.turn(P,R,[('Hollow polar spindle',-78,127,32,steel,24),('Preload collar',56,73,46,black,32),
                       ('Clutch drum',87,100,53,black,32),('Clutch ring',100,108,55,RUBY,32),
                       ('Polar flange',108,127,54,alloy,32),('Polar neck',127,140,34,black)])
        self.screws(P,R,127,49,8,3.9)
        self.stage('Declination stage',100,X)
        self.turn(D,X,[('Declination housing',-75,64,56,WHITE,33),('Bearing seal',64,70,56,black,33),
                       ('Retaining ring',70,74,54,RUBY,33),('Axle collar',-83,-75,54,black,33)])
        self.screws(D,X,74,46,10,3)
        w=add(add(D,X,99),N,72.8)
        self.turn(w,R,[('Dec motor',-80,-39,21,black),('Dec index',-83,-80,21,RUBY),
                       ('Encoder',-91,-83,19,alloy),('Worm bush',-39,-17,12,graphite,5),
                       ('Worm bush',17,34,12,graphite,5),('Dec end cap',34,39,15,RUBY)])
        for a in angles(14):
            self.ring('Motor rib',-76,-43,1.4,alloy,axis=R,base=add(add(w,X,22.4*cos(a)),N,22.4*sin(a)))
        self.track('Declination worm',ra,R,w,60*16)
        self.wheel('Declination worm screw',w,R,12,-16,True)
        self.ring('Dec worm shaft',-39,34,5,chrome,axis=R,base=w)
        self.stage("Telescope saddle",125,X)
        self.dec=self.track('Declination',ra,X,D,16)
        self.wheel('Declination wheel · 60T',D,X,60,92)
        self.turn(D,X,[('Dec spindle',-100,123,32,steel,19),('Dec clutch',75,92,40,black,32),
                       ('Axial lock',106,123,45,RUBY,32),('Saddle hub',123,137,50,black),
                       ('Weight socket',-115,-100,30,black,14),('Safety nut',-122,-115,27,RUBY,14),
                       ('Balance shaft',-385,-100,14,chrome),('End stop',-395,-385,22,black),
                       ('Safety cap',-398,-395,18,RUBY)])
        self.screws(D,X,137,42,2,3.5,atan2(.8,-.6))

    def optics(self):
        self.stage('Optical bench',208,X)
        self.ring('Dovetail',137,162,1,black,axis=X,base=D,
                  profile='polygon',polygon=oblong(268,64,6),up=R)
        for t in (-100,100):
            self.ring('Saddle rail',162,170,1,alloy,axis=X,base=add(D,R,t),
                      profile='polygon',polygon=oblong(22,54,4),up=R)
            self.ring('Split clamp',t-11,t+11,69,alloy,62,R,T)
            self.ring('Clamp stripe',t-4,t+4,70,RUBY,69,R,T)
        self.turn(T,R,[('Optical tube',-174,172,62,WHITE,57),
                       ('Aperture cell',172,184,67,black,56),('Objective bezel',184,190,69,RUBY,56),
                       ('Objective seat',190,202,71,graphite,56),('Optical black',193,194,56,black),
                       ('Retention thread',202,205,71,chrome,56)])
        self.ring('Objective',194,200,48,OPTIC,axis=R,base=T)
        self.diameter('objective_diameter',96)
        self.ring('Dew shield',205,277,71,carbon,66,R,T)
        key='shield_length'
        self.gauges[key]=72
        for coord in (1,2):
            self.features[-2].setdefault('expressions',[]).append(dict(
                field=dict(stationCoordinate={'_0':2,'_1':coord}),
                formula=dict(lengthUnit='mm',parameterBindings={key:uid(key)},
                             text=f'{add(T,R,205)[coord]} mm + {key} * {R[coord]}')))
        self.turn(T,R,[('Focuser flange',-183,-174,65,black,30),('Rotator',-191,-183,63,RUBY,30),
                       ('Focuser',-203,-191,55,graphite,30),('Drawtube',-240,-203,30,chrome,22),
                       ('Field stop',-248,-240,32,black,22),('Visual back',-252,-248,32,RUBY,22),
                       ('Eyepiece',-279,-252,26,black,17),('Eyecup',-288,-279,27,rubber,17),
                       ('Eye lens',-280,-275,17,OPTIC)])
        self.screws(T,R,-205.72,47,10,4,pi/10)
        for a in angles(48):
            self.ring('Grip flute',-277,-256,1.1,graphite,axis=R,
                      base=add(add(T,X,27.1*cos(a)),N,27.1*sin(a)))
        knob=add(T,R,-226)
        
        for sign in (-1,1):
            for low,high,r,c in [(30,40,5,steel),(40,44,19,RUBY),(44,63,19,black),(63,66,18,alloy),(66,69,11,graphite)]:
                self.ring('Focus knob',*sorted((sign*low,sign*high)),r,c,axis=X,base=knob)
            for a in angles(22):
                self.ring('Focus knurl',*sorted((sign*45,sign*62)),1.6,graphite,axis=X,
                          base=add(add(knob,R,20.6*cos(a)),N,20.6*sin(a)))
        F=add(T,N,104)
        for t in (-100,0):
            self.ring('Finder shoe',70 if t else 62,83,10,black,axis=N,base=add(T,R,t))
            self.ring('Finder clamp',t-7,t+7,21,black,17,R,F)
        self.turn(F,R,[('Finder tube',-139,48,17,WHITE,14),('Finder lens mount',48,53,19,RUBY,14),
                       ('Finder glass',48,52,14,OPTIC),('Finder shade',53,76,19,black,17),
                       ('Finder ocular',-184,-139,14,graphite,9),('Finder eyecup',-189,-184,16,rubber,9)])
        self.stage('Balance carriage',170,(-1,0,0))
        self.track('Balance',self.dec,X,D,30,True)
        counter=self.disc('Counterweight',D[1],D[2],-330,-246,56,steel,axis=X)
        self.diameter('ballast_diameter',112)
        self.cut(counter,[self.disc(None,D[1],D[2],-331,-245,14.2,axis=X)],'Bore sliding carriage')
        self.turn(D,X,[('Knurled brake',-343,-330,40,black,14.2),('Brake index',-346,-343,37,RUBY,14.2),
                       ('Inner lock',-246,-236,40,black,14.2),('Witness ring',-236,-232,37,RUBY,14.2)])
        self.screws(D,X,-232,30,6,3.4)

    def assemble(self):
        self.foundation()
        self.transmission()
        self.optics()
        center=(0,116,345)
        self.view('Galileo',center,378,114,18,exposure=.63,rimIntensity=185)
        self.view('Assembly',center,640,52,24,explodedPercent=100)
        self.view('Polar train',P,238,-51,22,exposure=.57)
        self.view('Optics',T,404,-32,20,exposure=.56)
        model=self.machine(6,[])
        rig=model['compoundMotion']
        # Scripts/galileo-motor.py derives the effective RA inertia with the
        # worm coupled. The 30:1 gearhead and 60:1 worm give 0.2° per turn.
        motor=dict(resistance=6,inductance=.012,ke=.08,inertia=.000012,drag=.00005,load=.00015)
        feedback=dict(mode='position',target=8,limitV=12,kp=18,ki=0,kd=.6)
        ra=dict(joint=1,lower=-12,upper=12,inertia=.978334010575827,damping=.3,
                travel=.2,volts=12,motor=motor,control=feedback)
        rig['experience']=dict(seconds=6,axes=[ra],followers=[dict(joint=0,driver=1,gain=-60)])
        rig['dynamics']=dict(seconds=6,axes=[axis(0,v) for v in (-480,8,960,16,30)],fallback=AL,
            footprint=dict(center=(0,0,-12),widthMM=212,depthMM=182,marginMM=5),
            search=dict(drive=1,slide=4,lowMM=-36,highMM=55,steps=21))
        model['workshop']=dict(title='Galileo · observatory pier',envelopeMM=[720,580,720],
            maxMassGrams=42000,requiredTools=['Mill','Lathe'],profile=dict(name='Observatory',tools=['Mill','Lathe']))
        keys=('ballast_diameter','objective_diameter','pier_diameter','shield_length')
        model['configurations']=[dict(name=name,id=uid('config '+name),overrides=[
            dict(parameterId=uid(k),parameterName=k,bindings={},formula=param(k,v)['formula'])
            for k,v in zip(keys,values)]) for name,values in OPTIONS.items()]
        return model


if __name__=='__main__':
    model=Galileo(383).assemble()
    path=Path(sys.argv[1])/MODEL
    path.mkdir(parents=True)
    (path/'manifest.json').write_text(json.dumps(model,ensure_ascii=False))
