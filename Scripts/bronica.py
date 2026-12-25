#!/usr/bin/env python3
"""Rebuild the ETR study. Coordinates in mm, +Y toward the film, +Z toward the finder."""
import argparse
import base64
import json
import struct
from math import sin, cos, pi, radians, sqrt
from pathlib import Path
from uuid import UUID

import nautilus
from nautilus import uid, X, Y, Z, angles, black, rubber, steel, chrome, gold
from argento import Argento, rounded, pebble, ebony, oxide, ink, ivory, enamel, coating, violet, blue
from galileo import Galileo, GLYPHS
from regulator import front, radial

MODEL = '362 Bronica ETR.maccad'
NS = UUID('8daa9329-9106-4324-89a7-45ef9934a5ba')
LEFT = (-1,0,0)
DOWN = (0,0,-1)
FRAME = 'ETR mirror box'
BACK = '120 film magazine'
FINDER = 'Prism finder'
CUP = 'Rubber eyecup'
GRIP = 'Speed Grip'
LENS = '75 mm lens'
HOOD = 'Square shade'
SATIN = dict(hex='#15191F',metallic=.58,roughness=.28,texture='anodized')
GLOSS = dict(hex='#0F1218',metallic=.54,roughness=.17,texture='polished')
KNURL = dict(hex='#1D2023',metallic=.19,roughness=.56,texture='textured')
GREEN = dict(hex='#39BD67',metallic=.15,roughness=.35)
GLASS = dict(hex='#121533',metallic=.82,roughness=.075,texture='polished')
# Direct caliper readings. X is positive toward the left in a rear view.
CALIPER = dict(body_depth=68.91, face_width=90.56, face_height=83.54,
               gate_width=54.61, gate_height=43.34, left_margin=15, top_margin=20.93,
               shade_width=95.37, shade_height=81.08, shade_depth=42.34)
PARAMS = dict(**CALIPER, magazine_depth=45)
# The 1463 plan includes the flared eyecup. The internal hood trace is a
# two-dimensional projection registered on the optical axis, not a 3D scan.
PRISM = (63,119)
TRACE = Path(__file__).resolve().parents[1]/'Examples/references/362-hood.xyz'
TYPE = {**GLYPHS,
 'Z':[(0,10),(8,10),(8,8.5),(2,1.5),(8,1.5),(8,0),(0,0),(0,1.5),(6,8.5),(0,8.5)],
 'N':[(0,0),(0,10),(1.6,10),(6.4,3),(6.4,10),(8,10),(8,0),(6.4,0),(1.6,7),(1.6,0)],
 'B':[(0,0),(0,10),(6.4,10),(8,8.6),(8,6),(7,5),(8,4),(8,1.4),(6.4,0),(2,0),(2,1.5),
      (5.8,1.5),(6.5,2.2),(6.5,3.6),(5.8,4.3),(2,4.3),(2,5.7),(5.8,5.7),(6.5,6.4),
      (6.5,7.8),(5.8,8.5),(1.5,8.5),(1.5,0)],
 'R':[(0,0),(0,10),(6.6,10),(8,8.6),(8,5.7),(6.5,4.2),(5,4.2),(8,0),(6,0),(3,4.2),
      (2,4.2),(2,5.6),(5.9,5.6),(6.5,6.3),(6.5,7.8),(5.8,8.5),(1.5,8.5),(1.5,0)],
 'C':[(8,7),(6.5,7),(5,8.5),(3,8.5),(1.5,7),(1.5,3),(3,1.5),(5,1.5),(6.5,3),
      (8,3),(8,2),(6,0),(2,0),(0,2),(0,8),(2,10),(6,10),(8,8)],
 'T':[(0,10),(8,10),(8,8.5),(4.8,8.5),(4.8,0),(3.2,0),(3.2,8.5),(0,8.5)],
 'M':[(0,0),(0,10),(1.8,10),(4,5),(6.2,10),(8,10),(8,0),(6.5,0),(6.5,7),(4,2),(1.5,7),(1.5,0)],
 '1':[(1,7),(3.5,10),(5,10),(5,1.5),(7,1.5),(7,0),(1,0),(1,1.5),(3.5,1.5),(3.5,8),(1,5.5)],
 '2':[(0,7),(0,8.5),(1.5,10),(6.5,10),(8,8.5),(8,6),(2,1.5),(8,1.5),(8,0),(0,0),
      (0,1.8),(6.5,6.7),(6.5,7.8),(5.8,8.5),(2.2,8.5),(1.5,7.8),(1.5,7)],
 '5':[(0,10),(8,10),(8,8.5),(1.5,8.5),(1.5,6),(6.5,6),(8,4.5),(8,1.5),(6.5,0),(0,0),
      (0,1.5),(6,1.5),(6.5,2),(6.5,4),(6,4.5),(0,4.5)],
 '7':[(0,10),(8,10),(8,8.5),(3,0),(1.25,0),(6.3,8.5),(0,8.5)]}
TYPE['0']=TYPE['O']
TYPE['.']=[(3,0),(5,0),(5,2),(3,2)]
TYPE['6']=[(8-x,10-y) for x,y in [(0,1.5),(1.5,0),(6.5,0),(8,1.5),(8,8.5),(6.5,10),
(1.5,10),(0,8.5),(0,5),(1.5,4),(6,4),(6,5.5),(1.6,5.5),(1.6,8.5),(6.5,8.5),
(6.5,1.5),(1.5,1.5),(1.5,2.3),(0,2.3)]]
TYPE['8']=[(0,0),*TYPE['B'][1:-2],(1.5,8.5),(1.5,0)]
TYPE['4']=[(0,4),(5,10),(6.7,10),(6.7,4),(8,4),(8,2.5),(6.7,2.5),(6.7,0),
           (5.2,0),(5.2,2.5),(0,2.5),(0,3.8),(5.2,3.8),(5.2,8),(1.8,4)]


class ETR(Galileo):
    def __init__(self):
        super().__init__()
        nautilus.NAMESPACE=NS

    def lettering(self, word, origin, h, u=X, v=Z, finish=ivory, pitch=1.03):
        normal = tuple(u[(i+1)%3]*v[(i+2)%3]-u[(i+2)%3]*v[(i+1)%3] for i in range(3))
        for j,c in enumerate(word):
            offset = (j-(len(word)-1)/2)*h*pitch
            p = tuple(x+offset*a for x,a in zip(origin,u))
            self.ring(f'{word} {j+1} · {c}',0,.085,1,finish,axis=normal,base=p,up=u,profile='polygon',
                      polygon=[((x-4)*h/10,(y-5)*h/10) for x,y in TYPE[c]])

    def sections(self, name, profiles, finish):
        refs=[]
        for i,pts in enumerate(profiles):
            path=dict(closed=True,smooth=False,stations=[dict(point=p) for p in pts])
            fid=self.feature(f'{name} · station {i+1}','spatial',{'path':{'_0':path}})
            refs.append(dict(kind='feature',role='source',featureId=fid))
        self.feature(name,'spatial',{'loft':{'_0':dict(profile='sections',width=2,height=2,
                     wall=0,endScale=1,twist=0,railCount=0,ruled=True)}},finish)
        self.features[-1]['inputs']=refs

    def sight(self,name,p,w,h,r,a,b,finish,opening):
        i=len(self.bodies)
        self.rect(name,p,w,h,r,a,b,finish)
        self.rect(name+' aperture',p,*opening,a-1,b+1,steel)
        self.join(i,i+1,op='cut')

    def pin(self,name,p,axis,r=1.4,finish=steel):
        self.ring(name,0,.52,r,finish,axis=axis,base=p,endScale=.9)
        self.ring(name+' socket',.52,.58,.45*r,ink,axis=axis,base=p,
                  profile='polygon',polygon=[(.45*r*cos(a),.45*r*sin(a))for a in angles(6)])

    def position(self,first,key,anchor,sign,nominal):
        for f in self.features[first:]:
            if 'path' not in f['parameters']: continue
            for j,s in enumerate(f['parameters']['path']['_0']['stations']):
                y=s['point'][1]
                if sign*(y-anchor)<=0: continue
                f.setdefault('expressions',[]).append(dict(field={'stationCoordinate':{'_0':j+1,'_1':1}},
                    formula=dict(text=f'{y-sign*nominal:.6f} mm {"+" if sign>0 else "-"} {key}',
                                 parameterBindings={key:uid(key)},lengthUnit='mm')))

    def register(self):
        # Pin the rear seating plane to Y=0. In a rear view screen left is
        # positive X. Widths and margins can be remeasured independently.
        for part,keys,r,depths in [('Magazine register',('face_width','face_height'),2.5,(-3,0)),
                                   ('Film opening',('gate_width','gate_height'),.85,(-4,1))]:
            start=len(self.features)
            profiles=[]
            for depth in depths:
                pts=[]
                for i,(sx,sz) in enumerate([(1,1),(-1,1),(-1,-1),(1,-1)]):
                    for n in range(6):
                        a=(i+n/5)*pi/2
                        pts.append([sx*(PARAMS[keys[0]]/2-r)+r*cos(a),depth,
                                    sz*(PARAMS[keys[1]]/2-r)+r*sin(a)])
                profiles.append(pts)
            self.sections(part,profiles,SATIN)
            for f,points in zip(self.features[start:],profiles):
                terms=[]
                for j,p in enumerate(points):
                    for axis,key,edge,offset in [(0,keys[0],'face_width','left_margin'),
                                                 (2,keys[1],'face_height','top_margin')]:
                        sign=1 if p[axis]>0 else -1
                        text=f'{p[axis]-sign*PARAMS[key]/2:.8f} mm + {sign} * {key} / 2'
                        bindings={key:uid(key)}
                        if key==edge:
                            gate='gate_width' if axis==0 else 'gate_height'
                            text+=f' - {edge} / 2 + {offset} + {gate} / 2'
                            bindings.update({k:uid(k)for k in (gate,offset)})
                        terms.append(dict(field={'stationCoordinate':{'_0':j+1,'_1':axis}},
                            formula=dict(text=text,lengthUnit='mm',parameterBindings=bindings)))
                f['expressions']=terms
        self.join(len(self.bodies)-2,len(self.bodies)-1,op='cut')
        # Upper catches, lower steel hooks, register screws and toothed
        # drive slot. These are estimates from 1460 and 1479.
        seats=[]
        register = len(self.bodies)-2
        for s in (-1,1):
            for z in (-34,32):
                x=25*s
                self.rect(f'Catch recess {x}.{z}',(x,z),9,3.6,.7,-2,1,steel)
                seats.append(len(self.bodies)-1)
                self.rect(f'Catch bed {x}.{z}',(x,z),8.8,3.4,.65,-2,-1.75,ink)
                self.rect(f'Catch nose {x}.{z}',(x,z),4.5,2.2,.35,-1.75,-.9,steel,bevel=.15)
            for j,(x,z) in enumerate([(32,25),(32,-24),(22,-26),(31,38)]):
                self.disk(f'Register screw {s}.{j}',(s*x,z),0,1.14,black,d=.012)
                self.rect(f'Screw cut {s}.{j}',(s*x,z),1.6,.32,.15,.012,.015,steel)
            self.rect(f'Guide {s}',(s*36,0),.65,58,.31,0,.009,steel)
            self.rect(f'Rebate {s}',(0,s*29),71,.8,.35,0,.009,ink)
        self.rect('Drive slot',(-40,0),5.5,22,1,-2.5,1,ink)
        self.join(register,*seats,len(self.bodies)-1,op='cut')
        for i in range(8):
            self.rect(f'Drive tooth {i}',(-40,-8.4+2.4*i),4,1.1,.5,-2.5,-.55,steel)
        self.disk('Rear pin cup',(-40,-25),0,2.23,steel,1.58,d=.12)
        self.disk('Rear pin',(-40,-25),0,1.58,ebony,d=.09)

    def register_depth(self):
        # Early sketches used a 70 mm envelope. Move the seated lens, hood
        # and front chassis features together when the measured depth changes.
        for f in self.features:
            path=f['parameters'].get('path')
            if not path: continue
            for j,station in enumerate(path['_0']['stations']):
                y=station['point'][1]
                if y>-65: continue
                station['point']=[station['point'][0],y+70-PARAMS['body_depth'],station['point'][2]]
                field={'stationCoordinate':{'_0':j+1,'_1':1}}
                expr=next((e for e in f.get('expressions',[]) if e['field']==field),None)
                if expr is None:
                    expr=dict(field=field,formula=dict(text=f'{y:.8f} mm',lengthUnit='mm',parameterBindings={}))
                    f.setdefault('expressions',[]).append(expr)
                expr['formula']['text']+=' + 70 mm - body_depth'
                expr['formula']['parameterBindings']['body_depth']=uid('body_depth')

    def chassis(self):
        self.group_at(FRAME,Z,1)
        casting=len(self.bodies)
        self.sight('Casting',(0,0),85,82,4,-66,-3,ebony,(62,55,2))
        self.rect('Finder well cutter',(0,-33),55.1,42.5,1,26,42,steel,True)
        self.join(casting,len(self.bodies)-1,op='cut')
        self.sight('Front standard',(0,0),85,82,4,-68,-66,GLOSS,(64,58,4))
        self.register()
        tunnel=len(self.bodies)
        self.sight('Flocked tunnel',(0,0),61.9,54.9,2,-65,-3,ink,(56,51,.9))
        self.rect('Flocking aperture',(0,-33),55.1,42.5,1,25,29,steel,True)
        self.join(tunnel,len(self.bodies)-1,op='cut')
        for j,(a,b,r,q,c) in enumerate([(-69,-68,41,32,black),(-70,-69,39.8,33,chrome),
                                         (-70,-69,33,29,oxide)]):
            self.disk(f'Bayonet seat {j}',(0,0),a,r,c,q,d=b-a)
        for i in range(2):
            self.disk(f'Bayonet liner {i}',(0,0),-68.75,31.95-i*1.4,black,30.55-i*1.4,d=.75)
        for j,a in enumerate(angles(10,.15)):
            x,z=radial(a,36.4)
            self.disk(f'Bayonet screw {j}',(x,z),-70.03,1.2,ink,d=.03)
            self.rect(f'Screw slot {j}',(x,z),1.75,.25,.1,-70.06,-70.03,steel)
        for s in (-1,1):
            self.rect(f'Side Morocco {s}',(43*s,-34),1,57,.46,-35,36,pebble,True)
            for z in (-38,38):
                self.rect(f'Edge {s}.{z}',(43*s,-34),1,58,.45,z-1,z+1,GLOSS,True)
            for z in (-33,31):
                self.pin(f'Body stud {s}.{z}',(s*43.5,-12,z),(s,0,0),1.9)
            self.ring(f'Finder way {s}',41,43,1,black,base=(35.5*s,-31,0))
        for j,(x,z,r) in enumerate([(-35,-33,4.2),(36,33,4),(-35,34,2.7)]):
            self.disk(f'Body control {j}',(x,z),-72,r,steel,d=4)
            self.disk(f'Body button {j}',(x,z),-73,r*.74,black,d=1)
            self.disk(f'Control core {j}',(x,z),-73.2,r*.37,chrome,d=.2)
        # Shutter-speed dial opposite the grip. The winding coupling is coaxial
        # with the Speed Grip drive on the other side.
        for side,y,z,r in [(1,-31,21,13),(-1,-33,0,14)]:
            for j,(a,b,c,k) in enumerate([(43.5,46,black,1),(46,47,chrome,.99),
                                          (47,51.4,SATIN,.96),(51.4,52,steel,.91),
                                          (52,52.5,pebble,.83)]):
                self.ring(f'Hub {side}.{j}',a,b,r*k,c,axis=(side,0,0),base=(0,y,z))
            for j,a in enumerate(angles(40)):
                self.ring(f'Dial serration {side}.{j}',47.2,51,.44,black,axis=(side,0,0),
                          base=(0,y+(r*.96+.44)*cos(a),z+(r*.96+.44)*sin(a)))
        for j in range(4):
            self.rect(f'Speed dial bar {j}',(52.65,-33.4+j*1.56),.3,.9,.14,11,31,steel,True)
        self.ring('Sync socket',43.5,45,3.3,chrome,2.4,X,(0,-14,23))
        self.ring('Sync dark',43.5,44,2.4,ink,axis=X,base=(0,-14,23))
        self.ring('Body release',43.5,47,2.7,steel,axis=X,base=(0,-13,-6))
        self.ring('Double exposure',43.5,44.6,3,chrome,axis=LEFT,base=(0,-32,24))
        self.rect('Exposure lever',(-45,-38),.8,5,.39,23,25,steel,True)
        self.ring('Lever pivot',44.6,45.4,3.45,SATIN,axis=LEFT,base=(0,-32,24))
        self.ring('Red index',43.5,43.9,1.25,enamel,axis=LEFT,base=(0,-32,29))
        self.rect('Maker plate',(44,-46),1,24,.48,-20,-12,steel,True)
        self.lettering('ZENZA',(44.5,-52,-16),1.56,Y,Z,ink)
        self.lettering('BRONICA',(44.5,-41,-16),1.92,Y,Z,ink)
        self.lettering('ETR',(-43.5,-52,-29),3.4,(0,-1,0))
        self.rect('Sole',(0,-34),72,58,2,-43,-41,black,True)
        self.rect('Tripod plate',(0,-33),62,46,2,-44,-43,steel,True)
        self.ring('Tripod socket',-44.3,-44,4.6,chrome,3.2,base=(0,-42,0))
        self.rect('Battery slider',(0,-24),43,15,1,-45,-44,black,True)
        for j in range(9):
            self.rect(f'Battery rib {j}',(-8+j*2,-24),1,12,.45,-45.35,-45,rubber,True)
        # Viewing screen, two banks of contacts and removable prism foot.
        self.rect('Finder bed',(0,-33),69,59.8,1.5,41,43,steel,True)
        self.rect('Screen rebate',(0,-33),64,59,1,43,44,ink,True)
        for name in ('Finder bed','Screen rebate'):
            n=next(i for i,b in enumerate(self.bodies) if b['name']==name)
            self.rect(name+' cutter',(0,-33),54,41,1,40,45,steel,True)
            self.join(n,len(self.bodies)-1,op='cut')
        self.rect('Ground glass',(0,-33),55.1,42.5,1,44,44.25,'pearlWhite',True)
        self.ring('Split screen',44.25,44.32,3.6,steel,3.3,base=(0,-33,0))
        for side in (-1,1):
            for i in range(5):
                self.ring(f'Finder contact {side}.{i}',44,44.4,.96,gold,base=(side*(14+3*i),-59,0))

        # A schematic SLR mirror. Keep the moving back plate and optical
        # face together on the transverse shaft while the iris stops down.
        pivot=(0,-5.5,23.9)
        self.ring('Mirror shaft',-28,28,.65,steel,axis=X,base=pivot)
        self.track('Reflex lift',[(123,0),(164,-45),(200,-45),(239,0)],X,pivot)
        a=sqrt(.5)
        for label,x,h0,h1,c in [('Reflex carrier',27,-.75,.1,oxide),('First surface',26.5,.1,.54,chrome)]:
            self.sections(label,[[(u,pivot[1]-a*(t+h),pivot[2]-a*(t-h))
                for u,h in [(-x,h0),(x,h0),(x,h1),(-x,h1)]] for t in (1,57.5)],c)

    def magazine(self):
        self.group_at(BACK,Y,96)
        self.track('Withdraw magazine',[(15,0),(90,64),(275,64),(345,0)],Y,(0,0,0),linear=True)
        self.sight('120 gate',(0,-1),84,70,2,.3,2.5,black,(55.1,42.5,.6))
        self.sight('Light trap',(0,-1),74,61,2,.11,.3,oxide,(56.4,44,1))
        self.rect('Dark slide',(0,-1),79,63,2,2.5,2.82,'hairlineSilver')
        for s in (-1,1):
            for i,z in enumerate((-34,32)):
                self.rect(f'Latch {s}.{i}',(s*25,z),3,1.8,.4,-.7,.3,chrome)
            for j in range(3):
                self.disk(f'Gate detent {s}.{j}',(s*(12+j*5),-28),.03,1.36,ebony,d=.08)
        self.rect('Slide pull',(46.5,-1),6,68,2,2.82,6,GLOSS)
        for x in (-32,32):
            for z in (-28,26):
                self.disk(f'Gate screw {x}.{z}',(x,z),.03,1.18,steel,d=.08)
        first=len(self.features)
        self.rect('Magazine shell',(0,-1),87,72,5,2.82,42,GLOSS,bevel=.8)
        self.rect('Magazine leather',(0,-1),71,68,3,42,43,pebble)
        self.rect('Memo bezel',(0,5),51,33,2,43,45,black)
        self.rect('Memo pad',(12,5),22,28,1,45,45.65,oxide)
        self.rect('Film memo',(-10,5),19,21,1,45,45.5,ink)
        self.lettering('ETR',(12,45.65,4),3,LEFT,Z,steel)
        self.lettering('BRONICA',(12,45.65,12),1.65,LEFT,Z,steel)
        for z in (-3,13):
            self.rect(f'Memo rail {z}',(-10,z),16,1.1,.52,45.5,46,ebony)
        for s in (-1,1):
            self.rect(f'Back cheek {s}',(44*s,24),1,32,.46,-31,29,pebble,True)
        self.rect('Counter frame',(0,23),56,21,5,35,36,GLOSS,True)
        self.rect('Counter well',(0,23),15,13,2,36,36.7,ink,True)
        self.lettering('120',(0,23,36.7),3.3,LEFT,(0,-1,0))
        for j,(a,b,r,c) in enumerate([(44.5,46,12,black),(46,47,11,steel),(47,48,10,oxide),(48,49,3,gold)]):
            self.ring(f'Magazine winder {j}',a,b,r,c,axis=LEFT,base=(0,25,-14))
        self.position(first,'magazine_depth',7,1,45)

    def prism(self):
        self.group_at(FINDER,Z,87)
        lift=self.track('Lift finder',[(40,0),(115,54),(250,54),(320,0)],Z,(0,0,0),linear=True)
        # The finder sits on two runners, with the entrance glass recessed
        # above the screen. The underside of the tail carries a service plate.
        self.rect('Finder flange',(0,-37.25),63,52.5,1.6,45.1,47,black,True)
        self.rect('Finder window cut',(0,-33),51,41,1,44,48,steel,True)
        self.join(len(self.bodies)-2,len(self.bodies)-1,op='cut')
        self.rect('Prism entrance',(0,-33),50.9,40.9,1,46.25,47,GLASS,True)
        for s in (-1,1):
            self.rect(f'Prism runner {s}',(s*28,-33),2.1,44,.55,44.4,45.1,oxide,True)
            for y in (-51,-17):
                self.rect(f'Runner shoe {s}.{y}',(s*29.8,y),1.5,10,.3,44.5,45.1,steel,True)
        self.poly('Prism cover',[(-26,-11),(26,-11),(27,-9),(18,22),(16,24),(-16,24),
                  (-18,22),(-27,-9)],44.7,47,ebony,True)
        for s in (-1,1):
            for x,y in [(23,-7),(15,20)]:
                self.pin(f'Cover screw {s}.{y}',(s*x,y,44.7),DOWN,1.35,black)
        # The plan tapers behind the shoulder. Keep the belt level all the
        # way to the eye end, independent of the three facets above it.
        half=PRISM[0]/2
        def belt(y,w):
            return [(x,y,z) for x,z in [(-w+.65,47),(w-.65,47),(w,47.65),(w,54.9),
                    (w-.22,55.12),(-w+.22,55.12),(-w,54.9),(-w,47.65)]]
        self.sections('Finder skirt',[belt(y,w) for y,w in
                      [(-64,30.8),(-63,half),(-15,half),(-13,31.2),(35,17.3),(39,16)]],ebony)
        def roof(y):
            return 55.5+.4*(y+62)
        def station(y,w,shoulder,ridge,top):
            return [(x,y,z) for x,z in [(-w,55.12),(w,55.12),(w,shoulder-.22),
                       (w-.22,shoulder),(ridge,top),(-ridge,top),(-w+.22,shoulder),
                       (-w,shoulder-.22)]]
        self.sections('Prism casting',[station(*row) for row in [
            (-62,31.3,55.4,30.7,roof(-62)),(-22,31.3,71.1,30.7,roof(-22)),
            (-15,31.3,71.35,24.5,roof(-15)),(-13,31,71.35,22.5,roof(-13)),
            (1,26.95,71.35,5.2,roof(1)),(2,26.65,71.35,5.4,80.7),
            (32,17.95,71.35,15.5,74.1),(34,17.4,71.2,15.7,73.5),
            (39,15.8,66.5,14.8,67)]],SATIN)
        self.lettering('ZENZA',(-10.2,-64,51),2.15)
        self.lettering('BRONICA',(9.5,-64,51),3.38)
        def pad(y,w,h):
            return [(x,y,roof(y)+z) for x,z in [(-w,0),(w,0),(w,h),(-w,h)]]
        self.sections('Prism leather',[pad(y,w,.4) for y,w in
            [(-59.7,26.4),(-59.1,27.4),(-58.2,27.8),(-24,25.7),(-23.2,25.4),(-22.7,24.7)]],pebble)
        self.lettering('Z',(0,-36,roof(-36)+.405),7.3,X,(0,1/sqrt(1.16),.4/sqrt(1.16)),black)
        for s in (-1,1):
            self.pin(f'Finder screw {s}',(s*half,-44,49.3),(s,0,0),1.65,black)
            self.pin(f'Finder tail screw {s}',(s*20.775,23,49.3),(s*48/sqrt(48**2+13.9**2),13.9/sqrt(48**2+13.9**2),0),1.55,black)
        # Rounded-square eyecup, rolled edge, and a rectangular field stop.
        # The projecting cushion is hollow all the way back to the glass.
        def section(y,w,h,r):
            return [(x,y,57+z) for x,z in rounded(w,h,r)]
        self.rect('Eyepiece',(0,57),30,19.5,3,39,41.7,black,bevel=.45)
        self.sight('Ocular bezel',(0,57),22,16,1.8,41.7,43.1,ink,(17,11,.85))
        self.rect('Ocular',(0,57),16.99,10.99,.85,41.7,42,coating)
        # Treat the slip-on cup as its own component for removal. In motion
        # it follows the finder. The exploded view draws it off the bezel.
        travel=sqrt(87**2+44**2)
        self.group_at(CUP,(0,44/travel,87/travel),travel)
        self.joint=lift
        soft=dict(hex='#181A1E',metallic=0,roughness=.81,texture='rubber',reflectivity=.15)
        self.sections('Eye cushion',[section(*p) for p in [
            (39.3,31.6,22.5,4.1),
            (41.7,31.8,23.4,4.8),(42.5,33,24.4,5.3),(45,33.6,25,5.6),
            (51.8,41,32.3,8.5),(53.6,42,33,9),(54.6,41.8,32.8,9),
            (PRISM[1]-64,40.8,31.8,8.75)]],soft)
        self.sections('Eye relief',[section(*p) for p in [
            (39,30.1,19.6,3),(41.7,30.1,19.6,3),(42.3,22.7,16.7,1.85),(43.5,23.2,17.2,2),(47,28,21,4.5),
            (53.4,37.7,28.9,7.3),(54.6,38.5,29.6,7.7),(56,40,31,8)]],steel)
        self.join(len(self.bodies)-2,len(self.bodies)-1,op='cut')

    def lens(self):
        self.group_at(LENS,front,88)
        # The narrow register enters the open annulus without fouling the
        # screws in the camera flange. The patterned ring is behind the scale.
        def band(name,a,b,r,q,c):
            self.disk(name,(0,0),-b,r,c,q,d=b-a)
        for side in (-1,1):
            for j in range(3):
                x,z=radial(side*radians(20+9*j),23)
                self.disk(f'Lens contact {side}.{j}',(x,z),-67,1,gold,d=2.7)
        band('Rear lens cell',67,72,25,19,oxide)
        for j,a in enumerate(angles(8,.2)):
            self.disk(f'Lens key {j}',radial(a,27),-70.08,1.08,oxide,d=.38)
        band('Rear baffle',68,72,18.8,16,black)
        for i in range(4):
            band(f'Rear coating {i}',67.4+i*.24,67.64+i*.24,16,15.4,violet if i==1 else oxide)
        band('Flange contact',70,70.08,33.5,29.3,steel)
        band('Lock shoulder',70.08,72,35,25,chrome)
        band('Bayonet land',72,74,36,19,steel)
        band('Datum barrel',74,80,38,19,GLOSS)
        band('Focusing collar',80,91,37.7,24,KNURL)
        band('Ring lip',91,92,37.3,24,ebony)
        band('Scale carrier',92,115,33,24,SATIN)
        band('Aperture click ring',115,119,33.3,24,black)
        band('Front tube',119,125,31.6,24,GLOSS)
        band('Green enamel',125,126.1,31.7,24,GREEN)
        band('Filter mount',126.1,138,31.5,29,ebony)
        band('Filter lip',138,139,31.55,29,black)
        band('Index shoulder',126.1,137,29,26,SATIN)
        band('Front inscription',126.1,136.9,26,20,ink)
        for i in range(4):
            band(f'Anti flare {i}',133-i*1.5,134-i*1.5,20-i*.8,19.2-i*.8,oxide)
        for i in range(3):
            band(f'Filter thread {i}',137.25+.6*i,137.5+.6*i,29,28.7,oxide)
        for j,a in enumerate(angles(108)):
            base=(33.62*sin(a),0,33.62*cos(a))
            self.ring(f'Aperture flute {j}',-118.9,-115.1,.32,ebony,axis=Y,base=base)
        for row in range(5):
            for j,a in enumerate(angles(72,(row%2)*pi/72)):
                n=(sin(a),0,cos(a))
                self.ring(f'Focus pyramid {row}.{j}',37.7,38.31,1,KNURL,axis=n,
                          base=(0,-81.9-1.8*row,0),up=(cos(a),0,-sin(a)),profile='polygon',
                          polygon=[(-1.59,0),(0,-1.72),(1.59,0),(0,1.72)],endScale=.26)
        def scale(s,y,h,a,r,c):
            for i,char in enumerate(s):
                angle=a+(i-(len(s)-1)*.5)*h/r
                self.lettering(char,(r*sin(angle),y,r*cos(angle)),h,
                               (cos(angle),0,-sin(angle)),Y,c)
        for i,(s,a) in enumerate(zip(['22','16','11','8','5.6','4','2.8'],range(-36,37,12))):
            scale(s,-111.9,1.96,radians(a),33,ivory)
        for j in range(-6,7):
            a=radians(j*4.1)
            base=(33.09*sin(a),0,33.09*cos(a))
            self.ring(f'Scale rule {j}',-109.7,-96.1 if not j else -98,.09,
                      enamel if j==0 else GREEN if abs(j)==1 else ivory,axis=Y,base=base)
        for j,s in enumerate(['1','1.5','2','2.5','5','10']):
            scale(s,-94.5,1.92,radians(-42+15*j),33,GREEN if j%2 else ivory)
        scale('75MM',-76.8,2.4,-.64,38,ivory)
        scale('62',-76.8,2.4,-.3,38,ivory)
        self.ring('Alignment dot',38,38.65,1.23,enamel,axis=(.6,0,.8),base=(0,-77,0))
        for word,theta in [('ZENZA',-.61),('BRONICA',.35),('75MM',pi-.5),('2.8',pi+.45)]:
            for i,char in enumerate(word):
                a=theta+(i-(len(word)-1)/2)*.114
                self.lettering(char,(23*sin(a),-136.9,23*cos(a)),2.28,
                               (cos(a),0,-sin(a)),(sin(a),0,cos(a)))
        # Concentric coatings follow the bevels of the recessed front element.
        for j,(r,q,c) in enumerate([(16.8,16.4,steel),(16.4,15.6,ink),(15.6,15.25,blue),
                                    (15.25,14.6,ink),(14.6,14.3,violet),(14.3,13.8,ebony)]):
            band(f'Optical bevel {j}',121,129.4-j*.32,r,q,c)
        self.disk('Front meniscus',(0,0),-133,.7,GLASS,d=10,
                  controls=[dict(fraction=t,scale=r/.7,twistDegrees=0) for t,r in
                            [(.1,5),(.27,8.2),(.55,11.4),(.75,12.55)]],endScale=19.2)
        self.disk('Rear element',(0,0),-73,15.24,GLASS,d=8,endScale=.16,
                  controls=[dict(fraction=t,scale=v,twistDegrees=0) for t,v in ((.35,.98),(.7,.81),(.93,.46))])
        self.track('Iris ring',[(90,0),(155,33),(205,33),(270,0)],Y,(0,0,0))
        band('Aperture rotor',103,104,24,19,ebony)
        for j,a in enumerate(angles(8)):
            self.track(f'Stop down {j}',[(90,0),(155,17),(205,17),(270,0)],Y,radial(a,17.8))
            self.poly(f'Iris leaf {j}',[radial(a,r,across=t) for t,r in
                      [(-10,9),(-9,15),(-4,18),(1,18.5),(9,15),(13,10),(9,8),(3,7)]],
                      -102+j*.23,-101.83+j*.23,oxide)
        self.group_at(HOOD,front,154)
        # The rear mask clips the circular throat at the top and bottom.
        band('Hood collar',139,143,35.2,29,black)
        band('Shade latch band',141,143,35.6,35.2,GLOSS)
        self.rect('Shade key',(0,36.5),6,1.8,.8,-142.8,-141.2,steel)
        self.disk('Throat mask',(0,0),-145,35.2,SATIN,d=2)
        contour=[(float(x),float(z)) for x,_,z in (row.split() for row in TRACE.read_text().splitlines())]
        # Respect the spatial profile limit. Drop the least deviation first,
        # then verify the fitted edge against all samples through Scan Studio.
        def chord(i):
            (x,z),(u,v),(a,b) = contour[i-1],contour[i],contour[(i+1)%len(contour)]
            return abs((u-x)*(b-z)-(v-z)*(a-x))/sqrt((a-x)**2+(b-z)**2)
        while len(contour)>64:
            contour.pop(min(range(len(contour)),key=chord))
        self.poly('Traced shade opening',contour,-146,-142,steel)
        self.join(len(self.bodies)-2,len(self.bodies)-1,op='cut')
        first=len(self.features)
        # Sample the same rays in the round collar and the rounded rectangular lip.
        def perimeter(y,w,h,r):
            pts=[]
            for a in angles(48):
                u,v=cos(a),sin(a)
                lo,hi=0,80
                for _ in range(24):
                    t=(lo+hi)/2
                    if max(0,abs(t*u)-w+r)**2+max(0,abs(t*v)-h+r)**2<=r*r:
                        lo=t
                    else: hi=t
                pts.append((lo*u,y,lo*v))
            return pts
        self.sections('Shade shell',[perimeter(-145,35,35,35),perimeter(-161,47.685,40.54,5),
                                     perimeter(-182,47.685,40.54,5)],SATIN)
        self.sections('Shade cavity',[perimeter(-146,33.6,33.6,33.6),perimeter(-161,45.685,38.54,4),
                                     perimeter(-183,45.685,38.54,4)],steel)
        self.join(len(self.bodies)-2,len(self.bodies)-1,op='cut')
        self.disk('Clear path',(0,0),-148,32.4,steel,d=4)
        self.join(len(self.bodies)-3,len(self.bodies)-1,op='cut')
        self.lettering('75MM',(0,-167,40.54),2.8,LEFT,(0,-1,0))
        self.lettering('ZENZA',(47.685,-172,2.45),1.75,Y,Z)
        self.lettering('BRONICA',(47.685,-171,-.6),2.95,Y,Z)
        self.position(first,'shade_depth',-161,-1,43)
        # Use nominal Y locations for the original 43 mm hood, adjusting
        # only the forward part. The collar retains its measured datum.
        for f in self.features[first:]:
            path=f['parameters'].get('path')
            if not path: continue
            for j,s in enumerate(path['_0']['stations']):
                x,y,z=s['point']
                if y<=-161:
                    for axis,v,key in [(0,x,'shade_width'),(2,z,'shade_height')]:
                        f.setdefault('expressions',[]).append(dict(field={'stationCoordinate':{'_0':j+1,'_1':axis}},
                            formula=dict(text=f'{v/PARAMS[key]:.10f} * {key}',lengthUnit='mm',
                                         parameterBindings={key:uid(key)})))

    def grip(self):
        self.group_at(GRIP,LEFT,79)
        self.track('Separate drive',[(50,0),(155,-48),(245,-48),(320,0)],X,(0,0,0),linear=True)
        self.rect('Speed plate',(-4,-33),84,44,3,-58,-45.35,GLOSS,True,.75)
        self.rect('Drive extension',(-53,-35),14,18,3,-58,-48,SATIN,True,.46)
        self.rect('Pressure shoe',(-3,-33),69,39,2,-60,-58,ebony,True)
        for x in (-30,24):
            self.pin(f'Clamp bolt {x}',(x,-33,-60),DOWN,3)
        self.lettering('ZENZA',(-32,-55,-52),1.74)
        self.lettering('BRONICA',(-18,-55,-52),2.42)
        for j,(a,b,r,c) in enumerate([(52.5,54,11,chrome),(54,58,12,black),(58,59.5,11.5,steel)]):
            self.ring(f'Coupling {j}',a,b,r,c,axis=LEFT,base=(0,-33,0))
        self.rect('Grip core',(-77,-35),34,48,16,-48,40,GLOSS,True,.9)
        self.rect('Grip heel',(-77,-35),34,48,16,-58,-48,SATIN,True,.55)
        self.rect('Speed Grip wrap',(-77,-35),35,49,16.5,-45,31,pebble,True)
        self.rect('Wrap bore',(-77,-35),34,48,16,-46,32,ink,True)
        self.join(len(self.bodies)-2,len(self.bodies)-1,op='cut')
        self.rect('Release cap',(-77,-35),35,49,16.5,40,46,black,True,.5)
        self.disk('Release base',(-77,36),-59.5,3.6,black,d=.5)
        for i,(a,b,r,c) in enumerate([(-60,-59.5,6.6,steel),(-61,-60,5.8,black),(-64,-61,4.2,chrome)]):
            self.disk(f'Release {i}',(-77,39),a,r,c,d=b-a)
        self.rect('Flash contact plate',(-77,-46),24,21,1.5,46,47,steel,True)
        for s in (-1,1):
            self.rect(f'Shoe rail {s}',(-77+s*10.5,-46),3,20,.5,47,49,chrome,True)
            self.rect(f'Shoe lip {s}',(-77+s*9.5,-46),5,20,.5,49,50,chrome,True)
        self.ring('Flash isolator',47,47.5,4,ink,base=(-77,-46,0))
        self.ring('Flash contact',47.5,47.9,2,gold,base=(-77,-46,0))
        self.ring('Advance seat',46,47,11,steel,base=(-79,-24,0))
        self.poly('Advance lever',[(-88,-27),(-85,-34),(-73,-34),(-69,-27),(-69,-20),
                  (-64,-3),(-65,0),(-69,0),(-81,-15),(-87,-19)],47,50,black,True)
        self.ring('Advance bezel',50,50.75,10,steel,base=(-79,-24,0))
        self.ring('Advance button',50.75,51.1,9.1,pebble,base=(-79,-24,0))

    def views(self):
        style=Argento.views(self)[0]['pose']['studio']
        style.update(exposure=.89,keyIntensity=174,fillIntensity=106,rimIntensity=214,
                     softboxSize=170,softboxLift=22,gradientStart='#090D15',gradientEnd='#536779',
                     keyFilter='#FFEAD4',fillFilter='#D6E7FF',rimFilter='#E1FFFF')
        def shot(name,ctr,h,yaw,pitch,projection="perspective",**opts):
            return dict(id=uid('view '+name),name=name,pose=dict(center=ctr,radius=213,scale=h/(213*1.14),
                        yaw=radians(yaw),pitch=radians(pitch),projection=projection,studio={**style,**opts}))
        return [shot('Bronica',[-15,-35,8],106,-120,19),shot('Field',[-15,-53,7],116,-132,18),
                shot('Magazine',[0,-3,5],98,57,18),shot('Prism',[-8,-33,10],116,-43,37),
                shot('Optics',[0,-110,0],57,-112,16,lightRotation=-33),shot('Gate',[0,0,0],57,90,0,lightRotation=90,exposure=.66),
                shot('System',[-12,-68,14],198,-133,21,explodedPercent=100),
                shot('Rear window',[0,49,61],31,90,0,'orthographic',lightRotation=-52,exposure=.78),
                shot('Remove cup',[0,16,145],59,43,20,explodedPercent=100,lightRotation=8),
                shot('Eyepiece',[0,-5,59],50,67,13,exposure=.84,lightRotation=1),
                shot('Underside',[0,-6,53],62,-29,-53,lightRotation=-27,exposure=1.04),
                shot('Shoulder',[0,-5,60],50,171,10,lightRotation=68,exposure=.79),
                shot('Interface',[0,15,0],63,-75,12),shot('Winder',[1,-26,0],71,12,17),
                shot('Mount',[0,-42,0],64,-98,10),shot('Contact',[0,-92,0],61,97,9,lightRotation=89,exposure=.55),
                shot('Darkroom',[-17,-34,7],102,-110,16,exposure=.67,lightRotation=-55,
                     gradientStart='#08070A',gradientEnd='#765443',keyFilter='#FFE3BD')]

    def construct_etr(self):
        self.chassis()
        self.prism()
        self.magazine()
        self.lens()
        self.grip()
        self.register_depth()
        for ids in [*self.groups.values(),*[j['bodies'] for j in self.joints]]:
            ids[:]=[bid for bid in ids if bid not in self.consumed]
        for f in self.features:
            f['enabled']=f['componentId']!=uid('component '+HOOD)
        model=self.package()
        model.update(documentId=str(NS),parameterIdentities={p:uid(p) for p in PARAMS},
                     parameters=[dict(name=p,kind='length',formula=dict(text=f'{v} mm',lengthUnit='mm'))
                                 for p,v in PARAMS.items()])
        model['components']=[dict(id=uid('component '+n),name=n) for n in ['Root',*self.groups]]
        # Store the readings and the projected trace without the owner's photographs.
        # 0.05 mm is a working comparison band, not an instrument specification.
        model['photoMeasurements']=[
            dict(id=uid('caliper '+k),name=k.replace('_',' ').capitalize(),source='caliper',
                 valueMM=v,uncertaintyMM=.05,points=[]) for k,v in CALIPER.items()]
        points=b''.join(struct.pack('<3d',*map(float,row.split())) for row in TRACE.read_text().splitlines())
        model['scanStudy']=dict(
            scan=dict(name=TRACE.name,xyz64LE=base64.b64encode(points).decode(),triangles32LE=''),
            links=[dict(parameterID=uid(k),measurementID=uid('caliper '+k),offsetMM=0) for k in CALIPER],
            trials=[])
        model['configurations']=[]
        for name,enabled in [('Portrait',[FRAME,GRIP,LENS,BACK,FINDER,CUP]),('Field kit',list(self.groups)),
                             ('Body',[FRAME]),('Finder',[FINDER,CUP]),('Bare finder',[FINDER]),
                             ('Magazine',[BACK]),('Lens',[LENS]),('Open back',[FRAME,LENS,FINDER,CUP])]:
            model['configurations'].append(dict(id=uid('config '+name),name=name,
                overrides=[dict(parameterId=uid(k),parameterName=k,bindings={},formula=p['formula'])
                           for k,p in zip(PARAMS,model['parameters']) if k=='magazine_depth'],
                options=[dict(kind='component',target=uid('component '+n),value='on' if n in enabled else 'off')
                         for n in self.groups]))
        return model


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output',type=Path)
    args=parser.parse_args()
    model=ETR().construct_etr()
    args.output.mkdir()
    (args.output/'manifest.json').write_text(json.dumps(model,ensure_ascii=False,separators=(',',':'),sort_keys=True)+'\n')
    print(len(model['features']),'features')
