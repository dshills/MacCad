#!/usr/bin/env python3
"""Generate Galileo, a folding ground-glass fixture for a bench, and its two synthetic targets."""
import argparse
import base64
import json
from math import cos, sin, radians, sqrt, ceil
from pathlib import Path
import struct
from uuid import UUID
import zlib

import nautilus
from nautilus import uid, angles, X, Y, Z, steel, black, rubber, chrome
from argento import Argento, champagne, ivory, oxide, pebble, ebony, ink
from falco_pro import Pro

MODEL = '359 Galileo Ground Glass.maccad'
NS = UUID('1208a524-1bb6-4300-8afe-50399585c943')
TARGET = '359-galileo-plate.png'
SECTION = '359-galileo-section.png'
FASTENERS = [(x,y) for x in (-40,40) for y in (-30,30)]
OUTER, INNER = (96,76,8), (56,44,2)


def gray_png(width, height, rows):
    def chunk(key, data):
        return struct.pack('>I',len(data))+key+data+struct.pack('>I',zlib.crc32(key+data))
    return (b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>2I5B',width,height,8,0,0,0,0))
            +chunk(b'IDAT',zlib.compress(rows,9))+chunk(b'IEND',b''))


def plate_image():
    """Rasterize the nominal, unoccluded plate silhouette at 10 px/mm with 4x sampling."""
    shapes = [(0,0,*OUTER,32), (0,0,*INNER,255), *((x,y,4,4,2,255) for x,y in FASTENERS)]
    rows = bytearray()
    for row in range(960):
        band = bytearray([255])*19200
        for j in range(4):
            y = 48-(row*4+j+.5)/40
            for cx,cy,w,h,r,value in shapes:
                dy = abs(y-cy)-h/2+r
                if dy>=r:
                    continue
                span = w/2-r+sqrt(r*r-max(0,dy)**2)
                start,end = [j*4800+ceil(40*(60+cx+d)-.5) for d in (-span,span)]
                band[start:end] = bytes([value])*(end-start)
        bins = [band[4800*j+k:4800*(j+1):4] for j in range(4) for k in range(4)]
        rows.append(0)
        rows.extend((sum(samples)+8)//16 for samples in zip(*bins))
    return gray_png(1200,960,rows)


def section_image():
    """XZ through Y = 30 mm cuts the northern bores and misses the central aperture."""
    blank = bytes([0])+bytes([255])*1200
    cut = bytearray(blank)
    for left,right in [(-48,-42),(-38,38),(42,48)]:
        cut[601+10*left:601+10*right] = bytes([32])*(10*(right-left))
    return gray_png(1200,175,blank*75+cut*25+blank*75)


PARAMS = {'plate_thickness':2.5,'screen_lift':1.0}
MIST = 'hairlineSilver'
RUBY = 'rossoMetallic'
NAVY = dict(hex='#133445', metallic=.65, roughness=.32, texture='brushed')
GLYPHS = {
    'G':[(8,7),(6.7,7),(5.8,8.6),(2.6,8.6),(1.5,7.1),(1.5,2.8),(2.6,1.4),(5.8,1.4),
         (6.5,2.6),(6.5,4),(4,4),(4,5.3),(8,5.3),(8,2),(6.3,0),(2,0),(0,2),(0,8),(2,10),(6.3,10),(8,8)],
    'A':[(0,0),(3,10),(5,10),(8,0),(6.4,0),(5.6,2.6),(2.5,2.6),(2.9,3.9),
         (5.2,3.9),(4,8.2),(1.6,0)],
    'L':[(0,10),(1.5,10),(1.5,1.4),(7,1.4),(7,0),(0,0)],
    'I':[(3.25,10),(4.75,10),(4.75,0),(3.25,0)],
    'E':[(0,10),(7.5,10),(7.5,8.6),(1.5,8.6),(1.5,5.7),(6.3,5.7),(6.3,4.3),
         (1.5,4.3),(1.5,1.4),(7.5,1.4),(7.5,0),(0,0)],
    'O':[(3.8,10),(2,10),(0,8),(0,2),(2,0),(6,0),(8,2),(8,8),(6,10),(4.2,10),(4.2,8.6),
         (5.4,8.6),(6.5,7.2),(6.5,2.8),(5.4,1.4),(2.6,1.4),(1.5,2.8),(1.5,7.2),(2.6,8.6),(3.8,8.6)]
}


class Galileo(Argento):
    join = Pro.join

    def __init__(self):
        nautilus.NAMESPACE = NS
        super().__init__()
        self.consumed = set()
        self.explode = {}

    def feature(self,*args,**kwargs):
        f = super().feature(*args,**kwargs)
        self.features[-1]['componentId'] = uid('component '+self.group)
        return f

    def group_at(self,name,axis=Z,distance=1):
        self.fixed(name)
        self.explode[name] = (axis,distance)

    def plate(self,name,dimensions,start,end,finish,opening=None,bevel=0):
        self.rect(name,(0,0),*dimensions,start,end,finish,True,bevel)
        index = len(self.bodies)-1
        if opening:
            self.rect(name+' aperture',(0,0),*opening,start-1,end+1,steel,True)
            self.join(index,index+1,op='cut')
        return index

    def move_z(self,first,param,stop=None):
        for f in self.features[first:]:
            if 'path' not in f['parameters']:
                continue
            for i,pt in enumerate(f['parameters']['path']['_0']['stations']):
                z=pt['point'][2]
                if stop is not None and abs(z-stop)<1e-8:
                    continue
                formula = '2.5 mm - plate_thickness' if param=='plate_thickness' else f'{z-1:.4f} mm + screen_lift'
                f.setdefault('expressions',[]).append(dict(field=dict(stationCoordinate={'_0':i+1,'_1':2}),
                     formula=dict(text=formula,lengthUnit='mm',parameterBindings={param:uid(param)})))

    def drill(self,index,centers,start,end,radius):
        name=self.bodies[index]['name']
        for k,(x,y) in enumerate(centers):
            self.ring(f'{name} drill {k}',start,end,radius,steel,base=(x,y,0))
            self.join(index,len(self.bodies)-1,op='cut')

    def base(self):
        self.group_at('Replaceable adapter',(0,0,-1),35)
        plate=self.plate('Adapter plate',OUTER,0,2.5,MIST)
        self.move_z(0,'plate_thickness',2.5)
        self.rect('Gate cutter',(0,0),*INNER,-3,4,steel,True)
        self.join(plate,plate+1,op='cut')
        # Native Hole preserves a single editable layout and four drawing callouts.
        # This reference is the +Z face of the pierced stock at the fixed 2.5 mm datum.
        face='shape/f3f482e698e1a661c20163d94dbd360003864650d29678d060b9dcf8dc0eb038'
        bid=self.bodies[plate]['id']
        stock=dict(bodyId=bid,featureId=self.features[-1]['id'])
        self.feature('Mounting holes','hole',dict(
            center=FASTENERS[0],centerOnFace=True,depthKind='throughAll',diameter=4,entrance='standard',
            frame=dict(origin=(0,0,2.5),xDirection=X,yDirection=Y),placementOrigin='faceCentroid',
            pattern=dict(columnSpacing=80,columns=2,rowSpacing=60,rows=2)))
        self.features[-1].update(inputs=[dict(**stock,kind='body',role='target'),
            dict(**stock,kind='subshape',role='support',provenanceKey=face,subshapeType='face')],
            outputs=[dict(bodyId=bid,disposition='update',provenanceKey='target/'+bid)])

        self.group_at('Light seal',(0,0,-1),17)
        self.plate('Black labyrinth seal',(74,61,4),2.5,3.2,rubber,INNER)
        self.group_at('Saddle')
        frame=self.plate('Carrier housing',OUTER,3.2,10.8,NAVY,(64,50,2.5),.55)
        self.drill(frame,FASTENERS,2,13,2)
        for name,a,b,c in [('Isolator',2.5,3.2,oxide),('Reveal',10.8,11.15,champagne),('Deck',11.15,12.3,MIST)]:
            index=self.plate(name,(95,75,7.5),a,b,c,(75,62,4) if a==2.5 else (64,50,2.5))
            self.drill(index,FASTENERS,1,13,2)
        self.group_at('Reference ruler',(0,-1,0),26)
        self.rect('Scale bed',(0,-33.35),54.6,4.64,1,12.3,12.45,oxide,True)
        for n in range(-25,26):
            h=2.85 if n%5==0 else 1.52
            self.rect(f'Graduation {n}',(n,-32-h/2),.18 if n%5==0 else .1,h,.034,
                      12.45,12.5,RUBY if n==0 else ivory,True)
        for x in (-30,30):
            self.ring(f'Register {x}',12.3,12.56,1.31,black,base=(x,-33.35,0))
            self.ring(f'Register pin {x}',12.56,12.74,.78,champagne,base=(x,-33.35,0))
        self.group_at('Adapter screws',Z,31)
        for i,base in enumerate(FASTENERS):
            p=(*base,0)
            n=f'Anchor {i+1}'
            self.ring(n+' shank',.1,12.3,1.93,steel,base=p)
            self.ring(n+' washer',12.3,12.74,3.9,black,2.02,base=p)
            self.ring(n+' stem',12.3,12.74,1.93,steel,base=p)
            self.ring(n+' cap',12.74,13.95,3.05,steel,base=p,endScale=.88)
            self.ring(n+' socket',13.95,14.02,1.52,ink,profile='polygon',base=p,
                      polygon=[(1.52*cos(a),1.52*sin(a)) for a in angles(6)],up=X)

    def optics(self):
        self.group_at('Focus shim',Z,13)
        start=len(self.features)
        self.plate('Depth spacer',(63.4,49.4,2.65),3.2,4.2,champagne,INNER)
        self.move_z(start,'screen_lift',3.2)
        self.group_at('Screen carrier',Z,24)
        start=len(self.features)
        self.plate('Gate seat',(63.6,49.6,2.55),4.2,5.5,black,INNER)
        self.plate('Cushion',(63.6,49.6,2.55),5.5,7.1,rubber,(60.2,47.2,1))
        self.group_at('Focusing screen',Z,42)
        self.plate('Ground glass',(60,47,1),5.5,7.1,'frostedGlass')
        # Thin markings share the screen datum. Each gap leaves free optical area.
        for i,(r,inner,c) in enumerate([(6.6,6.44,ink),(6.38,6.31,ink),(3.68,3.54,ink)]):
            self.ring(f'Focusing ring {i}',7.1,7.14,r,c,inner)
        self.rect('Focus split',(0,0),6.95,.12,.04,7.1,7.14,ink,True)
        for i,a in enumerate(angles(24)):
            end=6.15 if i%3==0 else 5.31
            self.loft(f'Microprism {i}',[(l*cos(a),l*sin(a),7.14) for l in (4.95,end)],.08,ink)
        for sign in (-1,1):
            self.rect(f'Horizontal {sign}',(sign*16.4,0),18,.085,.025,7.1,7.14,ink,True)
            self.rect(f'Vertical {sign}',(0,sign*13.7),.085,12.6,.025,7.1,7.14,ink,True)
            for other in (-1,1):
                self.poly(f'Fiducial {sign},{other}',[(sign*x,other*y) for x,y in
                    [(21,20),(26,20),(26,15),(25.63,15),(25.63,19.63),(21,19.63)]],7.1,7.14,ink,True)
                self.rect(f'Thirds H {sign},{other}',(sign*9.2,other*7.1),3,.14,.04,7.1,7.14,oxide,True)
                self.rect(f'Thirds V {sign},{other}',(sign*9.2,other*7.1),.14,3,.04,7.14,7.18,oxide,True)
        self.group_at('Retainer',Z,55)
        self.plate('Screen retainer',(63.6,49.6,2.55),7.1,8.4,black,INNER,.16)
        self.plate('Window register',(57.1,45.1,2.55),8.4,8.52,champagne,INNER)
        for k in (-1,1):
            for j in (-1,1):
                p=(k*29.8,j*23.05,0)
                self.ring(f'Clip {k},{j}',8.4,8.72,1.08,chrome,base=p)
                self.rect(f'Clip slot {k},{j}',p[:2],1.42,.31,.12,8.72,8.76,ink,True)
        self.move_z(start,'screen_lift')

    def dials(self):
        for s in (-1,1):
            self.group_at('Left trim' if s<0 else 'Right trim',(s,0,0),25)
            p=(s*41.25,0,0)
            name='A' if s<0 else 'B'
            for j,(z,t,r,c) in enumerate([(12.3,12.9,5.83,black),(12.9,13.2,5.58,chrome),
                    (13.2,13.55,4.85,oxide),(13.55,15.9,5.31,'knurledBrass'),
                    (15.9,16.24,5.32,champagne),(16.24,16.39,4.91,ebony),(16.39,16.55,3.16,steel)]):
                detail = {}
                if j==3:
                    profile=[(d*cos(a),d*sin(a)) for a,d in zip(angles(64),[r,5.54]*32)]
                    detail=dict(profile='polygon',polygon=profile,up=X)
                self.ring(f'Dial {name} · {j}',z,t,r,c,base=p,**detail)
            for j,a in enumerate(angles(24)):
                q=(p[0]+4.1*cos(a),4.1*sin(a),0)
                self.ring(f'Click {name} · {j}',16.39,16.47,.34 if j%4==0 else .16,
                          RUBY if j==12 else ivory,base=q)
            self.rect('Index '+name,p[:2],4.4,.73,.3,16.55,16.62,ink,True)
            for j in (-1,1):
                self.rect(f'Trim rail {s},{j}',(s*41,j*16.5),7.5,15,3.6,12.3,12.51,oxide,True)
                self.rect(f'Grip insert {s},{j}',(s*41,j*16.5),6.6,14,3.2,12.51,12.84,pebble,True)
                for k in range(-3,4):
                    self.rect(f'Grip rib {s},{j},{k}',(s*41,j*16.5+k*1.55),4.75,.58,.28,12.84,13.1,black,True)

    def shade(self,name,axis,s):
        # Lower pair seats beneath the two wide flaps. Opposed leaves have
        # clearance to close at the same time. Delay the outer pair 85 degrees.
        wide=axis==X
        z,half,length,offset=(17.65,30.7,26.7,27.7) if wide else (14.35,24,31.4,33.8)
        pivot=(0,s*offset,z) if wide else (s*offset,0,z)
        direction=(0,s,0) if wide else (s,0,0)
        self.group_at(name+' pivot',direction,29)
        self.ring(name+' axle',-half-1.4,half+1.4,.66,steel,axis=axis,base=pivot)
        for p in (-1,1):
            point=(p*half,s*offset) if wide else (s*offset,p*half)
            tower=len(self.bodies)
            self.rect(f'{name} pillar {p}',point,2.6 if wide else 3.4,3.4 if wide else 2.6,
                      .5,12.3,z-.8,black,True)
            lo,hi=sorted([p*(half-1.3),p*(half+1.3)])
            self.ring(f'{name} bearing {p}',lo,hi,1.4,steel,.69,axis,pivot)
            self.join(tower,tower+1)
            lo,hi=sorted([p*(half+1.4),p*(half+1.81)])
            self.ring(f'{name} cap {p}',lo,hi,1.12,champagne,axis=axis,base=pivot)

        lower=(0,s*offset) if wide else (s*offset,0)
        self.rect(name+' blackout',lower,*((58.6,1.55) if wide else (1.55,45.2)),
                  .21,12.3,z-1.37,ink,True)
        self.group_at(name+' shade',direction,29)
        phases=[(85,0),(162,s*90),(198,s*90),(275,0)] if wide else [(72,-s*90),(288,-s*90)]
        self.track(name+' fold',phases,axis,pivot)
        span=half-1.48
        self.ring(name+' tube',-span,span,1.35,black,.69,axis,pivot)
        def strip(label,width,h,t,depth,c,base=z+1.35):
            dims=(width,t) if wide else (t,width)
            pt=(0,s*(offset+depth)) if wide else (s*(offset+depth),0)
            self.rect(name+' '+label,pt,*dims,min(.11,t*.4),base,base+h,c,True)

        flag=len(self.bodies)
        strip('flag',span*2,length-1.0,.75,0,black,z+1)
        self.join(flag,flag-1)
        upper=34.4 if wide else 25.68
        for end in (-1,1):
            pos=end*(span+upper)*.5
            pt=(pos,s*offset) if wide else (s*offset,pos)
            size=(upper-span,.75) if wide else (.75,upper-span)
            self.rect(f'{name} ear {end}',pt,*size,.15,z+1.7,z+length,black,True)
            if wide:
                self.rect(f'{name} baffle {end}',(33.8*end,s*(offset-.375-.716)),1.1,1.432,
                          .17,z+1.7,z+length,black,True)
        span=upper
        strip('lip',span*2,.47,.96,0,MIST,z+length)
        strip('flock',span*2-(2.5 if wide else .7),length-2.43,.18,-.465,ink,z+1.91)
        strip('hide',span*2-1.2,length-2.8,.36,.555,pebble,z+2.12)
        if wide and s<0:
            # Product mark on the outside of the front shade.
            self.rect('Badge',(0,z+length*.56),43,8.65,1.7,-offset-.98,-offset-.735,oxide)
            for i,ch in enumerate('GALILEO'):
                x=(i-3)*4.42+2.38
                self.poly('Letter '+str(i),[(x+(u-4)*.356,z+length*.56+(v-5)*.36)
                          for u,v in GLYPHS[ch]],-offset-1.06,-offset-.98,MIST)
            self.disk('Signal',(-16.55,z+length*.56),-offset-1.11,2.36,RUBY,d=.13)
            self.disk('Signal dot',(-16.55,z+length*.56),-offset-1.19,.87,ivory,d=.08)
        else:
            for j in range(3):
                strip('fold '+str(j),span*2-5,.51,.24,.855,oxide,z+length-3-1.65*j)

    def views(self):
        studio=super().views()[0]['pose']['studio']
        studio.update(softboxLift=9,exposure=.62,fillIntensity=82,lightRotation=-106,
            environmentRotation=119,softboxShape='wide',keyFilter='#FFF7E8',fillFilter='#E2EDF8',
            rimFilter='#DFF6FF',gradientStart='#060911',gradientEnd='#354352')
        def view(name,center,h,yaw,pitch,**options):
            return dict(name=name,id=uid('view '+name),pose=dict(center=center,radius=105,
                scale=h/(105*1.14),yaw=radians(yaw),pitch=radians(pitch),projection='perspective',
                studio={**studio,**options}))
        return [view('Galileo',[0,0,16],64,-66,53),
                view('Ground glass',[0,0,11],53,-90,89.99,rayTracing=False,exposure=.24),
                view('Fold',[0,0,9],51,-56,39,exposure=.53),
                view('Service',[0,0,15],88,-59,22,explodedPercent=100,exposure=.53),
                view('Datum',[0,0,4],60,-113,-58,softboxLift=33),
                view('Pivot',[36,-15,15],34,-26,33)]

    def construct(self):
        self.base()
        self.optics()
        self.dials()
        for name,axis,sign in [('West',Y,-1),('East',Y,1),('South',X,-1),('North',X,1)]:
            self.shade(name,axis,sign)
        for ids in self.groups.values():
            ids[:]=[i for i in ids if i not in self.consumed]
        for item in self.joints:
            item['bodies']=[i for i in item['bodies'] if i not in self.consumed]
        ids={b['name']:b['id'] for b in self.bodies}
        assert len(ids)==len(self.bodies)
        model=self.package()
        model['documentId']=str(NS)
        model['components']=[dict(id=uid('component '+name),name=name) for name in ['Root',*self.groups]]
        model['parameterIdentities']={p:uid(p) for p in PARAMS}
        model['parameters']=[dict(name=p,kind='length',formula=dict(text=f'{x} mm',lengthUnit='mm')) for p,x in PARAMS.items()]
        model['shopDrawings']=[dict(bodyId=ids[name],sectionAxis='x',sectionFraction=.5,centerMarks=True,
                                    isometricView=True,hiddenEdges=True) for name in ('Adapter plate','Gate seat')]
        model['assemblyDrawing']=dict(title='Galileo · Prototype ground glass',number='GG-359',
            organization='MacCad · Bench study',drawnBy='',checkedBy='',axis='y',stationMM=0,
            fraction=.5,offsets={},revisions=[])
        return model


def add_references(model,image,section):
    ref=uid('Plate silhouette')
    model['photoReferences']=[dict(id=ref,name='Adapter plate · synthetic silhouette',
        image=dict(data=base64.b64encode(image).decode(),width=1200,height=960),plane='XY',
        calibration=dict(points=[[0,0],[1200,0],[1200,960],[0,960]],widthMM=120,heightMM=96,
                         origin=[-60,48,0]),opacity=.55,visible=True),
        dict(id=uid('Plate section'),name='Adapter section · Y = 30 mm',
             image=dict(data=base64.b64encode(section).decode(),width=1200,height=175),plane='XZ',
             calibration=dict(points=[[120,100],[1080,100]],widthMM=96,origin=[-48,30,0]),
             opacity=.55,visible=True)]
    model['photoMeasurements']=[
        dict(id=uid('Pitch by design'),name='Mount pitch',source='known',valueMM=80,uncertaintyMM=0,points=[]),
        dict(id=uid('Pitch by photo'),name='Mount pitch',source='photo',referenceID=ref,
             points=[[200,180],[1000,180]],uncertaintyMM=.1)]


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output',type=Path)
    parser.add_argument('--plate',type=Path)
    parser.add_argument('--section',type=Path)
    args=parser.parse_args()
    camera=Galileo()
    model=camera.construct()
    image=plate_image()
    section=section_image()
    add_references(model,image,section)
    args.output.mkdir()
    (args.output/'manifest.json').write_text(json.dumps(model,ensure_ascii=False,separators=(',',':'),sort_keys=True)+'\n')
    if args.plate:
        args.plate.write_bytes(image)
    if args.section:
        args.section.write_bytes(section)
    print(len(camera.bodies)-len(camera.consumed),'visible parts,',len(camera.features),'features')
