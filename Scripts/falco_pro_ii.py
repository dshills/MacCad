#!/usr/bin/env python3
"""Generate Falco Pro II from native part features. Pass a new .maccad directory."""
import argparse
from collections import Counter
import json
from math import atan2, cos, degrees, hypot, pi, radians, sin
from pathlib import Path
from uuid import UUID

import nautilus
from nautilus import Nautilus, X, Y, Z, O, add, angles, uid, black, steel, rubber, chrome, copper
from falco import carbon, alloy, ti, orange, graphite, ice, glass, iris, indigo, front, controls
from falco_pro import Pro, BRASS

NS = UUID('a5f1d0bb-e4ec-49b4-bc91-bef793ae554b')
MODEL = '357 Falco Pro II.maccad'
JADE = dict(hex='#007D88', metallic=.68, roughness=.21, texture='metallicFlake')
MIST = dict(hex='#BBD3D7', metallic=.66, roughness=.32, texture='brushed')
INK = dict(hex='#142337', metallic=.57, roughness=.34, texture='satin')
RED = dict(hex='#FE3B25', metallic=.16, roughness=.20, texture='enamel')
PARAMS = dict(pin_diameter=8, sleeve_bore=8.06, blade_radius=92, pack_width=38)


def outline(w, d, r):
    return [(sx*(w/2-r)+r*cos(a),sy*(d/2-r)+r*sin(a))
            for k,(sx,sy) in enumerate([(1,1),(-1,1),(-1,-1),(1,-1)])
            for a in [pi/2*(k+j/5) for j in range(6)]]


class Airframe(Pro):
    def __init__(self):
        nautilus.NAMESPACE=NS
        super().__init__()
        self.consumed = set()
        self.explode = {}
        self.labels = Counter()

    def section(self, name, direction=Z, distance=60, joint=None):
        self.group = name
        self.explode[name] = direction, distance
        self.joint = joint

    def feature(self, *args, **kwargs):
        fid = super().feature(*args, **kwargs)
        self.features[-1]['componentId'] = uid('component '+self.group)
        return fid

    def label(self, name):
        self.labels[name] += 1
        return name if self.labels[name] == 1 else f'{name} · {self.labels[name]}'

    def loft(self, name, *args, **opts):
        Nautilus.loft(self, self.label(name), *args, **opts)
        return len(self.bodies)-1

    def ring(self, *args, **opts):
        super().ring(*args, **opts)
        return len(self.bodies)-1

    def pad(self, name, x, y, z, w, d, h, r, c, a=0, scale=1):
        profile = dict(profile='polygon', polygon=outline(w,d,r)) if r else dict(profile='rectangle',height=d)
        return self.loft(name,[(x,y,z),(x,y,z+h)],w,c,up=(cos(a),sin(a),0),endScale=scale,**profile)

    def buy(self, code, label, material):
        self.bodies[-1]['procurement'] = dict(code=code,source='buy',group=self.bodies[-1]['name'],
                                              material=material,description=label)

    def screw(self, name, x, y, z, length):
        name = self.label(name)
        fid = self.feature(name,'socketHeadFastener',dict(size='m4',length=length),steel)
        self.features[-1]['outputs'][0]['provenanceKey']='socket-head-fastener/'+fid
        bid = self.bodies[-1]['id']
        self.feature(name+' · seat','transform',dict(translation=[x,y,z],rotation=O))
        self.features[-1].update(inputs=[dict(kind='body',role='target',bodyId=bid,featureId=fid)],
                                 outputs=[dict(bodyId=bid,disposition='update',provenanceKey='target/'+bid)])
        self.buy('SHCS-M4', f'M4 × {length} socket screw', 'Steel')

    def chassis(self):
        self.section('Flight cell',Z,4)
        # Tapered, stepped skins around a hollow carbon monocoque.
        perimeter=[(0,-90),(13,-89),(21,-86),(28,-80),(32,-70),(34,-54),(34,51),(30,68),
                   (22,82),(17,85)]
        shape=perimeter+[(-x,y) for x,y in reversed(perimeter[1:])]
        def skin(name, z, h, material, a, b):
            return self.loft(name,[(0,0,z),(0,0,z+h)],68,material,'polygon',up=X,
                             polygon=[(x*a,y*a) for x,y in shape],endScale=b/a)
        skin('Belly pan',-6,5,carbon,.92,1)
        skin('Chine',-1,1,orange,1,1)
        body=skin('Flight cell',0,20,JADE,1,1)
        bore=skin('Cell core',-1,22,black,.94,.94)
        self.join(body,bore,op='cut')
        slot=self.pad('Stereo aperture',0,-87,3,44,20,14,0,black)
        self.join(body,slot,op='cut')
        self.section('Stereo vision',front,38)
        self.loft('Stereo mask',[(0,-91,10),(0,-79,10)],44,INK,'polygon',up=X,
                  polygon=outline(44,14,3))
        for s in [-1,1]:
            q=(s*13,-91,10)
            self.ring('Stereo rim',0,1.2,5.7,MIST,5.1,front,q)
            self.ring('Stereo focus',0,1.6,5,black,3.9,front,q)
            self.ring('Stereo front element',0,1.45,3.85,indigo,2.15,front,q)
            self.ring('Stereo aperture stop',0,1.3,2.09,glass,axis=front,base=q)
        self.loft('Status lamp',[(0,-91,10),(0,-91.5,10)],8,ice,'polygon',up=X,
                  polygon=outline(8,1.7,.75))
        self.section('Avionics tray',Z,25)
        for x in [-24,24]:
            for y in [-56,56]:
                self.ring('Isolation mount',0,4,3.1,rubber,base=(x,y,0))
        self.pad('Power distribution',0,0,4,54,120,1.4,4,JADE)
        self.pad('IMU shield',0,0,5.4,21,33,3,2,ti)
        self.pad('Flight computer',0,-36,5.4,22,22,4,1.5,black)
        for x in [-19,19]:
            for y in [-38,38]:
                self.pad('ESC',x,y,5.4,11,20,3.5,1,graphite)
                for i in range(4):
                    self.pad('ESC fin',x-3.75+2.5*i,y,8.9,1.25,18,2,.55,MIST)
            for i in range(5):
                self.ring('Capacitor',5.4,12,2.8,INK,base=(x,-14+7*i,0))
                self.ring('Vent seal',12,12.4,2.5,steel,base=(x,-14+7*i,0))
        for x,c in [(-4,RED),(4,black)]:
            lead=self.loft('Battery feeder',[(x,29,4),(x,25,13),(x,11,14),(x,-11,14),(x,-31,14),(x,-41,22)],3.2,c)
            # Terminate the swept lead on the board and the power header planes.
            self.join(lead,self.pad('Board trim',x,29,0,10,18,5.4,0,black),
                      self.pad('Header trim',x,0,20,10,112,12,0,black),op='cut')
        self.section('Dorsal fairing',Z,48)
        skin('Split line',20,1.2,INK,1,1)
        skin('Clamshell',21.2,8.5,JADE,1,.90)
        for s in [-1,1]:
            self.pad('Battery rail',s*21.5,9,29.7,4,106,7.5,1.3,ti)
            self.pad('Runner insert',s*21.5,9,37.2,2.8,102,.65,1.2,orange)
            # Flush side radiators on the flat portion of the cell.
            for j in range(10):
                self.loft('Heat sink',[(s*34,-24+5*j,10),(s*37,-24+5*j,10)],2,graphite,
                          'polygon',up=Y,polygon=outline(2,14,.9),endScale=.8)
            self.pad('Nose chevron',s*13,-56,29.7,2.6,20,1,.8,orange,-s*.28)
            self.pad('Navigation lens',s*24,-37,29.7,1,14,.8,.42,RED if s<0 else ice)
            self.pad('Latch guide',s*20.7,65,29.7,2.5,5,9,1,ti)
        self.pad('Six pole header',0,-41,29.7,33,4,6,1.5,black)
        for i in range(6):
            self.ring('Blade contact',0,2.7,1.2,BRASS,axis=Y,base=(-12.5+5*i,-39,33))
        self.ring('GNSS radome',29.7,32.3,8.5,black,base=(0,-63,0),endScale=.92)
        self.ring('Acquisition ring',32.3,32.8,7.2,ice,6.6,base=(0,-63,0))
        self.ring('Ceramic patch',32.3,33,6.4,MIST,base=(0,-63,0))
        # Battery is a rigid slide-out cartridge. A small service gap to
        # every rail keeps the longitudinal removal corridor measurable.
        self.section('Battery cartridge',Y,182)
        self.pad('Battery case',0,12,30,38,96,13,0,INK)
        self.bind('profileWidth','pack_width','pack_width')
        self.pad('Battery lid',0,12,43,38,96,4,4,JADE,scale=.93)
        for j in range(9):
            self.pad('Traction rib',0,-26+j*4,47,28,1.6,.7,.7,carbon)
        self.ring('Power bezel',47,47.6,5.4,black,4.6,base=(0,25,0))
        self.ring('Wake',47,47.8,4.3,MIST,base=(0,25,0))
        for j in range(5):
            self.pad('Cell meter',-8+j*4,38,47,2.25,4,.55,.7,ice if j<4 else black)
        self.section('Pack latch',Z,104)
        self.pad('Latch bar',0,64,29.7,36,4,13,0,orange)
        self.pad('Release tab',0,64,42.7,18,4.6,2.5,1.1,black)
        for j in range(5):
            self.pad('Pull ridge',-6+j*3,64,45.2,1.2,3.3,.6,.5,MIST)
        for s in [-1,1]:
            self.section(('Port' if s<0 else 'Starboard')+' landing gear',(s,0,-1),54)
            for y in [-25,47]:
                self.pad('Strut shoe',s*23,y,-9,11,14,3,2,ti)
                self.loft('Carbon leg',[(s*36,y,-53),(s*36,y,-9)],7,carbon,'ellipse',
                          height=6,up=Y,endScale=1.3,endOffset=[0,13*s])
            self.pad('Ski',s*36,11,-63,10,100,6,4,INK)
            self.pad('Sole',s*36,11,-65,9.8,99,2,4,rubber)
            for y in [-25,47]:
                self.ring('Strut seat',-57,-53,4.4,orange,base=(s*36,y,0))

    def camera(self):
        center=(0,-67,-35)
        self.section('Gimbal bearing',(0,0,-1),39)
        self.ring('Pan bearing',-10,-6,12,ti,6,base=(0,-64,0))
        self.ring('Pan race',-11,-6,5.98,BRASS,3,base=(0,-64,0))
        yaw=self.drive('Pan',None,Z,(0,-64,-10),(0,0,.25))
        self.ring('Pan rotor',-12,-11,12,carbon,base=(0,-64,0))
        self.ring('Pan index',-13,-12,10,orange,base=(0,-64,0))
        self.pad('Trunnion',0,-64,-16,58,15,3,4,INK)
        for s in [-1,1]:
            self.pad('Yoke',s*26,-66,-42,5,16,26,2,JADE)
            self.ring('Pitch bearing',28.5,32,8,ti,axis=(s,0,0),base=center)
            self.ring('Pitch stator',32,32.8,7.2,black,axis=(s,0,0),base=center)
            self.ring('Pitch cap',32.8,33.4,5.5,orange,axis=(s,0,0),base=center)
            self.ring('Trunnion stud',33.4,34,2.4,steel,axis=(s,0,0),base=center,
                      profile='polygon',polygon=[(2.4*cos(a),2.4*sin(a)) for a in angles(6)],up=Y)
        self.section('Optical bench',front,75)
        self.drive('Camera pitch',yaw,X,center,(0,0,1))
        self.loft('Gimbal camera',[(0,-83,-35),(0,-51,-35)],40,graphite,'polygon',up=X,
                  polygon=outline(40,31,8))
        for s in [-1,1]:
            self.ring('Pitch spindle',20,23.5,5.5,steel,axis=(s,0,0),base=center)
        for start,end,r,bore,color,name in [
            (16,18,15.2,0,ti,'Lens seat'),(18,18.8,15.2,0,orange,'Filter index'),
            (18.8,25,14.8,0,black,'Focus drum'),(25,26.5,15,0,MIST,'Lens rim'),
            (26.5,29,14.8,12,graphite,'Hood'),(26.5,28.3,11.98,9.8,indigo,'Outer glass'),
            (26.5,28.5,9.78,7.8,iris,'Iris'),(26.5,28.6,7.76,4,glass,'Coated glass'),
            (26.5,28.7,3.96,0,black,'Entrance pupil')]:
            self.ring(name,start,end,r,color,bore,front,center)
        for t in angles(36):
            self.ring('Knurl',19,24.8,.55,INK,axis=front,base=add(center,(cos(t),0,sin(t)),15.36))
        for s in [-1,1]:
            self.ring('Rangefinder',16,17.3,2.2,black,axis=front,base=(s*15,-67,-26))
            self.ring('Optical port',17.3,17.8,1.5,ice,axis=front,base=(s*15,-67,-26))

    def module(self, s, f):
        side=('Port' if s<0 else 'Starboard')+(' fore' if f<0 else ' aft')
        p=(54*s,50*f,10)
        motor=(s*(148 if f<0 else 141),f*118,10)
        dx,dy=motor[0]-p[0],motor[1]-p[1]
        length=hypot(dx,dy)
        radial=(dx/length,dy/length,0)
        angle=atan2(dy,dx)
        fold=s*f*(82-degrees(atan2(abs(dy),abs(dx))))
        def disc(name,a,b,r,material,inner=0,base=p):
            return self.ring(side+' '+name,a,b,r,material,inner,base=base)
        def tube(name,a,b,r,material,inner=0):
            return self.ring(side+' '+name,a,b,r,material,inner,radial,p)

        self.section(side+' bracket',(s,0,0),32)
        for k,z in enumerate((-10,7)):
            ear=disc(('Lower' if k==0 else 'Upper')+' lug',z,z+3,10,ti)
            rail=self.pad(side+' beam',44*s,50*f,10+z,20,15,3,0,ti)
            self.join(ear,rail)
            self.join(ear,disc('pin bore',z-1,z+4,4.06,steel),op='cut')
        self.pad(side+' bridge',36*s,50*f,3,4,14,14,0,INK)
        self.section(side+' retaining set',Z,80)
        pin=disc('FP8 pin',-10,10,4,steel)
        self.bind('diameter','pin_diameter','pin_diameter')
        head=disc('cap',10,12,6,alloy)
        land=disc('land',-11,-9.9,3.8,steel)
        tip=disc('tip',-12,-10.9,4,steel)
        self.bind('diameter','pin_diameter','pin_diameter')
        self.join(pin,head,land)
        self.join(pin,tip)
        tool=self.ring(side+' Allen',10.6,13,1.8,black,base=p,profile='polygon',
                       polygon=[(1.73*cos(a),1.73*sin(a)) for a in angles(6)],up=X)
        self.join(pin,tool,op='cut')
        disc('pin marker',12,12.12,5,orange,4.3)
        clip=disc('RC8 clip',-10.85,-10.05,5.3,black,3.81)
        cut=self.loft(side+' clip gap',[add(p,Z,t) for t in (-11,-10)],12,black,'polygon',up=X,
                      polygon=[(0,0),(7,-2.0072),(7,2.0072)])
        self.join(clip,cut,op='cut')
        for i,z in enumerate([-7,6]):
            disc('FS8 spacer '+str(i+1),z,z+1,7,BRASS,4.1)
        self.section(side+' hinge bearing',(0,0,-1),45)
        joint=self.drive(side+' hinge',None,Z,p,(0,fold/90,0))
        disc('sleeve',-5.95,5.95,6,BRASS,4.03)
        self.bind('amount','(12 mm - sleeve_bore) / 2','sleeve_bore')
        self.section(side+' boom',radial,76,joint)
        pivot=disc('carrier',-5.95,5.95,11,JADE)
        socket=self.pad(side+' socket',*add(p,radial,16)[:2],4.05,21,15,11.9,2,JADE,angle)
        self.join(pivot,socket)
        self.join(pivot,disc('journal',-7,7,6,black),op='cut')
        self.join(pivot,tube('socket bore',12,30,5.05,steel),op='cut')
        tube('hollow boom',12,length-19,5,carbon,3.7)
        for i,(a,b,r,c) in enumerate([(26.55,29,5.9,orange),(29.05,30.5,5.7,alloy),
                                       (length-36,length-34,6,orange),(length-33.95,length-32,6,ti)]):
            tube('band '+str(i+1),a,b,r,c,5.01)
        for i,color in enumerate([RED,black,orange]):
            y,z=1.5*cos(i*2*pi/3),1.5*sin(i*2*pi/3)
            base=add(add(p,(-radial[1],radial[0],0),y),Z,z)
            self.ring(side+' phase '+str(i+1),12,length-19,.94,color,axis=radial,base=base)
        for j in (15,23):
            q=add(p,radial,j)
            disc('socket boss',5.95,7.2,2.3,ti,base=q)
            disc('socket drive',7.2,7.45,1.1,black,base=q)

        self.section(side+' stator',radial,76,joint)
        def ring(name,a,b,r,c,inner=0):
            return disc(name,a,b,r,c,inner,motor)
        mount=ring('motor carrier',-7,6,18,INK)
        clamp=self.pad(side+' end clevis',*add(p,radial,length-22)[:2],3,20,16,13,2,INK,angle)
        self.join(mount,clamp)
        self.join(mount,tube('wire pocket',length-34,length-18.95,5.04,steel),op='cut')
        # Recess the four M4 shanks through the bottom of the stator.
        holes=[]
        for j,t in enumerate(angles(4,angle+pi/4)):
            q=add(motor,(cos(t),sin(t),0),11.8)
            holes.append(disc('pilot hole',-8,7,2.16,steel,base=q))
            self.screw(side+' mount screw',q[0],q[1],16,12)
        self.join(mount,*holes,op='cut')
        ring('stator neck',6,10.2,7.6,ti,4)
        ring('stator shoulder',10.2,11.5,17.9,orange,4)
        ring('stator core',11.5,22,8.5,INK,7.55)
        for j in [0,1]:
            lo=11.5+5.3*j
            ring('outer race',lo,lo+5,7.5,steel,6.5)
            ring('inner race',lo,lo+5,4.3,steel,3.03)
            for a in angles(8,j*.25):
                q=add(motor,(cos(a),sin(a),0),5.4)
                disc('roller',lo+.15,lo+4.85,1.07,chrome,base=q)
        for t in angles(12):
            q=add(motor,(cos(t),sin(t),0),12.2)
            disc('stator pole',11.5,21.7,1.45,steel,base=q)
            disc('copper coil',11.5,21.7,3.05,copper,1.48,base=q)
        ring('rotor gap',22,22.3,8.5,ti,4.3)
        lift=hypot(76,86)
        self.section(side+' rotor',(76*radial[0]/lift,76*radial[1]/lift,86/lift),lift)
        handed=s*f
        clock=s*(15 if f<0 else 39)
        self.drive(side+' rotor',joint,Z,motor,(handed,(90*s-fold-clock)/90,0))
        ring('shaft',6.1,22.5,3,steel)
        skirt=ring('bell skirt',12,22.5,17.95,JADE,15.7)
        windows=[]
        for t in angles(8,pi/8):
            path=[add(add(motor,Z,17.3),(cos(t),sin(t),0),r) for r in (14,19)]
            windows.append(self.loft(side+' vent',path,9,black,'polygon',up=(-sin(t),cos(t),0),
                           polygon=[(-4.5,-3.3),(2,-3.3),(4.5,2),(4.5,3.3),(-2,3.3),(-4.5,-2)]))
        self.join(skirt,*windows,op='cut')
        ring('bell crown',22.5,25,18,JADE)
        ring('rim line',25,25.9,17.3,orange)
        ring('heat spreader',25.9,27.5,16.7,black)
        for t in angles(12):
            self.pad(side+' cooling vane',motor[0]+13*cos(t),motor[1]+13*sin(t),37.5,4.6,1.7,1,.66,ti,t+.37)
        ring('boss',27.5,34.5,10,ti)
        self.pad(side+' prop hub',motor[0],motor[1],44.5,22,19,10,4.5,INK,radians(clock))
        ring('spider',44.5,46,10,JADE)
        ring('nose ring',46,46.7,8,orange)
        lock=self.ring(side+' lock',46.7,49,6.5,steel,base=motor,endScale=.9)
        hexkey=self.ring(side+' driver',47.15,50,3,black,base=motor,profile='polygon',
                         polygon=[(3*cos(t),3*sin(t)) for t in angles(6)],up=X)
        self.join(lock,hexkey,op='cut')
        for t in angles(3):
            disc('head screw',46,46.8,1,steel,base=add(motor,(cos(t),sin(t),0),9))
        for k in [0,1]:
            self.blade(side,k,handed,clock,add(motor,Z,39.5))

    def blade(self, side, k, hand, clock, center):
        phi=radians(clock)+pi*k
        radial=(cos(phi),sin(phi),0)
        tangent=(-sin(phi),cos(phi),0)
        rows=[(11,9,3.8,23,0),(18,14,3.4,20,-.4),(36,21,2.6,15,-1.6),(56,22,2,11,-.6),
              (74,18.5,1.55,8,2.5),(82,14,1.35,6,4.9),(86,11,1.15,5,6.4),(90,7,1,4,8),(92,2,.6,3,9.2)]
        for a,b,c,label in [(0,5,carbon,'Blade'),(5,6,orange,'Ribbon'),(6,8,MIST,'Tip')]:
            r,w,h,angle,start=rows[a]
            last,ew,eh,twist,sweep=rows[b]
            up=add([x*cos(radians(angle)) for x in tangent],Z,hand*sin(radians(angle)))
            def offset(y,t):
                return [hand*(y-start)*cos(radians(t)),-(y-start)*sin(radians(t))]
            origin=add(center,tangent,hand*start)
            keys=[((u-r)/(last-r),cw/w,ch/h,hand*(t-angle),*offset(y,t))
                  for u,cw,ch,t,y in rows[a+1:b]]
            self.loft(f'{side} {label} {k+1}',[add(origin,radial,r),add(origin,radial,last)],w,c,
                      'ellipse',height=h,up=up,controls=controls(keys),endOffset=offset(sweep,twist),
                      endScale=ew/w,endHeightScale=eh/h,twist=hand*(twist-angle))
            path=self.features[-2]
            for k1,station in enumerate(path['parameters']['path']['_0']['stations']):
                if a==0 and k1==0: continue
                for j in (0,1):
                    pos=station['point'][j]
                    path.setdefault('expressions',[]).append(dict(
                        field=dict(stationCoordinate={'_0':k1+1,'_1':j}),
                        formula=dict(text=f'{pos:.9f} mm + (blade_radius - 92 mm) * ({radial[j]:.12f})',
                                     lengthUnit='mm',parameterBindings={'blade_radius':uid('blade_radius')})))

    def views(self):
        studio=super().views()[0]['pose']['studio']
        studio.update(gradientStart='#050C16',gradientEnd='#4B646E',softboxLift=18,environmentRotation=70)
        def shot(name,center,h,yaw,pitch,**kwargs):
            return dict(name=name,id=uid('view '+name),pose=dict(center=center,radius=345,scale=h/(345*1.14),
                        yaw=radians(yaw),pitch=radians(pitch),projection='perspective',studio={**studio,**kwargs}))
        return [shot('Falco Pro II',[0,0,4],180,-63,26),
                shot('Powertrain',[-148,-118,27],50,-48,27),
                shot('Trunnion',[0,-67,-14],53,-58,-6),
                shot('Pivot',[-59,-51,10],33,-109,34),
                shot('Battery bay',[0,14,35],74,48,55),
                shot('Service',[0,0,43],273,-71,34,explodedPercent=100),
                shot('Plan',[0,0,13],247,-90,89.9),
                shot('Transit',[0,0,6],242,-42,45)]

    def construct(self):
        self.chassis()
        self.camera()
        for f in [-1,1]:
            for s in [-1,1]:
                self.module(s,f)
        for members in [*[j['bodies'] for j in self.joints],*self.groups.values()]:
            members[:]=[b for b in members if b not in self.consumed]
        model=self.package()
        model['documentId']=str(NS)
        model['components']=[dict(id=uid('component '+k),name=k) for k in ['Root',*self.groups]]
        # Keep the hardware independently editable. On the single-sheet
        # service plate combine sets that share one displacement and label.
        service={}
        for group in model['explodedView']['groups']:
            name=group['name']
            if name.endswith(' hinge bearing'):
                name='Hinge sleeves'
            elif name.endswith(' retaining set'):
                name='Pivot hardware'
            elif name.endswith((' boom',' stator')):
                name=name.rsplit(' ',1)[0]+' arm'
            if name in service:
                service[name]['bodyIds'].extend(group['bodyIds'])
            else:
                service[name]=dict(group,name=name,id=uid(name+' group'),bodyIds=list(group['bodyIds']))
        model['explodedView']['groups']=list(service.values())
        model['parameterIdentities']={name:uid(name) for name in PARAMS}
        model['parameters']=[dict(name=k,kind='length',formula=dict(text=f'{v} mm',lengthUnit='mm'))
                             for k,v in PARAMS.items()]
        model['configurations']=[]
        for name,color,span in [('Glacier','pearlWhite',98),('Circuit','rossoMetallic',86)]:
            opts=[dict(kind='finish',target=b['id'],value=color)
                  for b in self.bodies if b['appearance']==JADE and b['id'] not in self.consumed]
            override=dict(parameterId=uid('blade_radius'),parameterName='blade_radius',bindings={},
                          formula=dict(text=f'{span} mm',lengthUnit='mm'))
            model['configurations'].append(dict(id=uid(name),name=name,options=opts,overrides=[override]))
        ids={b['name']:b['id'] for b in self.bodies}
        model['shopDrawings']=[dict(bodyId=ids['Port fore '+k],sectionAxis='y',sectionFraction=.5,
                                    centerMarks=True,isometricView=True,hiddenEdges=True,
                                    **({} if k=='carrier' else dict(shaftDimensions=True,turningAxis='z')))
                               for k in ['FP8 pin','carrier','sleeve','FS8 spacer 1']]
        model['assemblyDrawing']=dict(title='Falco Pro II · Hinge service',number='FP-357',organization='MacCad',
            drawnBy='',checkedBy='',axis='y',stationMM=-50,fraction=.5,offsets={},revisions=[])
        return model


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output',type=Path)
    path=parser.parse_args().output
    model=Airframe().construct()
    path.mkdir()
    (path/'manifest.json').write_text(json.dumps(model,ensure_ascii=False,separators=(',',':'),sort_keys=True)+'\n')
    print(len(model['bodies']), 'body records', len(model['features']), 'features')
