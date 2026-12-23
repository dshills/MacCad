#!/usr/bin/env python3
"""Build Banco from editable dimensional stock and name every purchased occurrence.

The emitted file is local to a new directory. Use verify-banco.py on a disposable
copy to exercise saved sizes and export the gallery art using native MacCad.
"""
import argparse
import json
from collections import Counter
from math import pi, radians, sin, cos
from pathlib import Path
from uuid import UUID

import nautilus
from nautilus import Nautilus, uid, X, Y, Z, black, chrome, steel, rubber
from maccad_mcp import param

MODEL = '356 Banco.maccad'
NS = UUID('3e1bacaa-5604-43f4-b9e6-93cecd06ed8d')
WIDTH, DEPTH, HEIGHT, WHEEL = 'cabinet_width', 'cabinet_depth', 'working_height', 'caster_diameter'
DEFAULT = {WIDTH:1200, DEPTH:600, HEIGHT:900, WHEEL:100, 'drawer_count':5}


def paint(color, metal=.42, rough=.34, texture='satin', **kw):
    return dict(hex='#'+color, metallic=metal, roughness=rough, texture=texture, **kw)


ink = paint('131A21', .68)
panel = paint('435364', .4, .41, 'metallicFlake')
front = paint('465668', .49, .38, 'metallicFlake')
red = paint('E23120', .12, .37, 'enamel')
scarlet = paint('D32A18', .13, .40, 'rubber')
mist = paint('B8C6CA', .67, .28, 'brushed')
dark = paint('060A0D', .16, .51, 'rubber')
foam = paint('102029', .11, .65, 'textured')
gold = paint('F6AE32', .08, .42, 'enamel')
pearl = 'pearlWhite'
maple = [paint(c, .03, .4, 'wood', grainAngleDegrees=0, grainScale=1.8)
         for c in ('DEAC68','D39B59','ECB971','CC9656','E4B471','DBA360')]


class Dim:
    """Lightweight affine coordinates compiled into native expression fields."""
    def __init__(self, offset=0, **weights):
        self.offset = offset
        self.weights = {k:v for k,v in weights.items() if abs(v)>1e-9}

    def __add__(self, other):
        other = dim(other)
        return Dim(self.offset+other.offset, **{k:self.weights.get(k,0)+other.weights.get(k,0)
                                                  for k in self.weights.keys()|other.weights.keys()})

    __radd__ = __add__

    def __mul__(self, factor):
        return Dim(self.offset*factor, **{k:v*factor for k,v in self.weights.items()})

    __rmul__ = __mul__

    def __neg__(self): return self*(-1)
    def __sub__(self, other): return self+(-other)
    def __rsub__(self, other): return -self+other
    def __truediv__(self, scale): return self*(1/scale)

    def formula(self):
        terms = [f'{v:.12g} * {k}' if v!=1 else k for k,v in sorted(self.weights.items())]
        if abs(self.offset)>1e-9:
            terms.append(f'{self.offset:.12g} mm')
        return dict(text=' + '.join(terms).replace(' + -',' - '), lengthUnit='mm',
                    parameterBindings={k:uid(k) for k in sorted(self.weights)})


def dim(x):
    return x if isinstance(x,Dim) else Dim(x)


def number(x):
    x=dim(x)
    return round(x.offset+sum(v*BASE[k] for k,v in sorted(x.weights.items())), 9)


def length(name): return Dim(**{name:1})


# The mounting datum is the left front corner of the worktop. Keep the leaf
# spindle at the datum when either member size or overall height changes.
W, D, H, C = map(length, (WIDTH,DEPTH,HEIGHT,WHEEL))
bottom = -H+C+40
pitch = length('drawer_pitch')
BASE = dict(DEFAULT, drawer_pitch=(DEFAULT[HEIGHT]-DEFAULT[WHEEL]-160)/DEFAULT['drawer_count'])


class Banco(Nautilus):
    def __init__(self):
        nautilus.NAMESPACE=NS
        super().__init__()
        self.explode={}
        self.labels=Counter()
        self.tools=set()
        self.active={}
        self.stock=None
        self.metadata={}

    def assembly(self, name, direction, distance):
        self.group=name
        self.explode[name]=(direction,distance)
        self.joint=None
        self.stock=None

    def buy(self, code, group, material, description, finish=None):
        self.stock=dict(code=code, source='buy', group=group, material=material, description=description)
        if finish: self.stock["finish"]=finish

    def cutstock(self, code, axis, material, description):
        self.stock=dict(code=code, source='cut', lengthAxis=axis, material=material, description=description)

    def make(self, code, material, description):
        self.stock=dict(code=code, source='make', material=material, description=description)

    def motion(self, name, axis, pivot, keys, slide=False, parent=None):
        idx=self.drive(name,parent,axis,list(map(number,pivot)),(1,0,0),slide)
        self.joints[idx]['track']=[dict(phase=p,value=v) for p,v in keys]
        return idx

    def bind(self, f, field, quantity):
        if dim(quantity).weights:
            f.setdefault('expressions',[]).append(dict(field=field,formula=quantity.formula()))

    def label(self, name):
        self.labels[name]+=1
        return name if self.labels[name]==1 else f'{name} {self.labels[name]}'

    def feature(self, *args, **kw):
        fid=super().feature(*args, **kw)
        self.features[-1]['componentId']=uid('component '+self.group)
        if self.group=='Drawer 6':
            self.features[-1]['enabled']=False
        return fid

    def member(self, name, a, b, color, width, profile='circle', height=1, up=None, wall=0, **kw):
        opts=dict(up=up) if up else {}
        self.loft(self.label(name),[list(map(number,p)) for p in (a,b)], number(width),color,
                  profile=profile,height=number(height),wall=wall,**opts,**kw)
        path, solid=self.features[-2:]
        for i,p in enumerate((a,b)):
            for j,x in enumerate(p):
                self.bind(path,{'stationCoordinate':{'_0':i+1,'_1':j}},x)
        if profile=='rectangle':
            self.bind(solid,{'profileWidth':{}},width)
            self.bind(solid,{'profileHeight':{}},height)
        if profile=='circle':
            self.bind(solid,{'diameter':{}},width)
        return self.register(solid['id'])

    def register(self, fid):
        bid=self.bodies[-1]['id']
        self.active[bid]=fid
        if self.stock:
            self.metadata[bid]=self.stock
        return bid

    def box(self, name, x0, x1, y0, y1, z0, z1, color, wall=0):
        x,y=(x0+x1)/2,(y0+y1)/2
        assert number(x1-x0)>0 and number(y1-y0)>0 and number(z1-z0)>0, name
        return self.member(name,(x,y,z0),(x,y,z1),color,x1-x0,'rectangle',y1-y0,X,wall)

    def rod(self, name, p, axis, a, b, dia, color, bore=0):
        def point(t):return [c+t*v for c,v in zip(p,axis)]
        return self.member(name,point(a),point(b),color,dia,wall=(number(dia)-bore)/2 if bore else 0)

    def profile(self, name, p, axis, a, b, shape, color):
        def point(t):return [c+t*v for c,v in zip(p,axis)]
        points=shape if axis!=Y else [(u,-v) for u,v in shape]
        return self.member(name,point(a),point(b),color,1,'polygon',up=Y if axis==X else X,polygon=points)

    def cut(self, part, tools, name):
        for i in range(0,len(tools),24):
            batch=tools[i:i+24]
            fid=self.feature(self.label(name),'boolean',dict(operation='cut'))
            inputs=[dict(kind='body', role='target' if b==part else 'tool',
                         bodyId=b,featureId=self.active[b]) for b in (part,*batch)]
            self.features[-1].update(inputs=inputs,outputs=[dict(bodyId=part,disposition='update',
                                                                 provenanceKey='target/'+part)])
            self.active[part]=fid
            self.tools.update(batch)

    def rail(self,name,center,axis,start,end):
        self.cutstock('T40','xyz'[(X,Y,Z).index(axis)],'Aluminum','40 × 40 extrusion · 8 slot')
        self.stock['finish']='Black anodized'
        path=[]
        for k in range(4):
            for u,v in ((-20,-20),(-4,-20),(-4,-16),(-8,-16),(-8,-13),(-5,-10),
                        (5,-10),(8,-13),(8,-16),(4,-16),(4,-20)):
                path.append([(u,v),(-v,u),(-u,-v),(v,-u)][k])
        beam=self.profile(name,center,axis,start,end,path,black)
        self.cut(beam,[self.rod('Extrusion core',center,axis,start-1,end+1,7,black)],'Core drilling')
        return beam

    def bolt(self,label,center,axis,seat,sign=1,size=6,shank=16):
        """True native socket screw seated against a matching clearance washer."""
        hole,od,thick={4:(4.3,9,.8),6:(6.4,12,1.6),8:(8.4,16,1.6)}[size]
        prior=self.stock
        self.buy('WASHER-M'+str(size),self.label('flat'),'Steel',f'M{size} plain washer','Satin')
        self.rod(label+' washer',center,axis,*sorted((seat,seat+sign*thick),key=number),od,mist,hole)
        self.buy('SHCS-M'+str(size),self.label('screw'),'Steel',f'M{size} × {shank} socket screw','Satin')
        title=self.label(label+' screw')
        fid=self.feature(title,'socketHeadFastener',dict(size='m'+str(size),length=shank),steel)
        bid=self.register(fid)
        self.features[-1]['outputs'][0]['provenanceKey']='socket-head-fastener/'+fid
        rotation={X:(0,sign*pi/2,0),Y:(-sign*pi/2,0,0),Z:((0 if sign>0 else pi),0,0)}[axis]
        v=[x+(seat+sign*thick)*s for x,s in zip(center,axis)]
        self.active[bid]=self.feature(title+' · mount','transform',dict(translation=list(map(number,v)),rotation=rotation))
        self.features[-1].update(inputs=[dict(kind='body',role='target',bodyId=bid,featureId=fid)],
                                 outputs=[dict(bodyId=bid,disposition='update',provenanceKey='target/'+bid)])
        for j,q in enumerate(v):self.bind(self.features[-1],{'translation':{'_0':j}},q)
        self.stock=prior

    def backed_bolt(self,label,point,seat,sign,back,shank):
        """M6 through-bolt with a second washer and hex nut on the far side."""
        prior=self.stock
        self.bolt(label,point,X,seat,sign,6,shank)
        self.buy('WASHER-M6',self.label('flat'),'Steel','M6 plain washer','Satin')
        def span(a,b):
            return sorted((back-sign*a,back-sign*b),key=number)
        self.rod(label+' backing washer',point,X,*span(0,1.6),12,mist,6.4)
        self.buy('NUT-M6',self.label('nut'),'Steel','M6 hex nut','Satin')
        nut=self.profile(label+' nut',point,X,*span(1.6,6.6),
                         [(10/3**.5*cos(a),10/3**.5*sin(a)) for a in nautilus.angles(6)],steel)
        self.cut(nut,[self.rod('Pilot',point,X,*span(1,7),6.05,ink)],'Nut thread')
        self.stock=prior

    def frame(self):
        self.assembly('Chassis',Z,6)
        for z in (-60,bottom+20):
            for y in (20,D-20):
                self.rail('Cross rail',(0,y,z),X,40,W-40)
            for x in (20,W-20):
                self.rail('Return',(x,0,z),Y,40,D-40)
        for x in (20,380,W-20):
            for y in (20,D-20):
                self.rail('Upright',(x,y,0),Z,bottom if number(x)!=380 else bottom+40,
                          -40 if number(x)!=380 else -80)
        self.assembly('Cabinet skins',Y,200)
        self.cutstock('SHEET-3','y','Graphite aluminum','Side cover · 3 mm')
        cover=self.box('Side cover',8,11,40,D-40,bottom+40,-80,panel)
        bores=[self.rod('Mount clearance',(0,y,z),X,7,12,6.6,ink)
               for y in (62,D-62) for z in (-108,-162,-216)]
        self.cut(cover,bores,'Brace holes')
        right=self.box('Side cover',W-11,W-8,40,D-40,bottom+40,-80,panel)
        divider=self.box('Partition',377,380,40,D-40,bottom+40,-80,ink)
        for skin,start,end,seat,back,sign,shank in [(divider,380,401,401,377,1,35),
                                                    (right,W-41,W-11,W-41,W-8,-1,45)]:
            self.cutstock('LINER-'+str(int(number(end-start))),'y','Birch plywood','Runner mounting panel')
            ledger=self.box('Runner backing',start,end,40,D-40,bottom+40,-80,ink)
            pilots=[]
            through=[]
            for y in (65,D-65):
                for z in (-94,bottom+54):
                    point=(0,y,z)
                    pilots.append(self.rod('Panel pilot',point,X,start-1,end+1,6.6,ink))
                    lo,hi=sorted((back-sign,back+sign*4),key=number)
                    through.append(self.rod('Panel bore',point,X,lo,hi,6.6,ink))
                    self.backed_bolt('Runner mount',point,seat,sign,back,shank)
            self.cut(ledger,pilots,'Runner mounting holes')
            self.cut(skin,through,'Skin clearance holes')
        self.cutstock('SHEET-3','x','Graphite aluminum','Cabinet back · 3 mm')
        self.box('Rear cover',40,360,D-9,D-6,bottom+40,-80,ink)
        self.box('Rear cover',400,W-40,D-9,D-6,bottom+40,-80,ink)
        self.cutstock('SHEET-4','x','Graphite aluminum','Tray and shelf stock · 4 mm')
        self.box('Base tray',40,W-40,40,D-40,bottom+36,bottom+40,panel)
        for z in (-345,bottom+54):
            self.box('Shelf',42,358,42,D-48,z,z+4,panel)
            self.box('Folded edge',42,358,38,42,z-12,z+4,mist)
        self.assembly('Maple worktop',Z,178)
        self.boards('Top lamella',0,W,0,D,-40,0,14)

    def boards(self,name,x0,x1,y0,y1,z0,z1,n):
        self.cutstock('MAPLE-'+str(int(z1-z0)),'x','Hard maple',name)
        w=(y1-y0)/n
        for i in range(n):
            self.box(name,x0,x1,y0+i*w+.08,y0+(i+1)*w-.08,z0,z1,maple[i%6])

    def pull(self,x,z,key,face,vertical=False):
        self.buy('PULL128',key,'Brushed stainless','128 mm bridge pull')
        if vertical:
            self.rod('Cabinet handle',(x,-25.5,0),Z,z-75,z+75,13,mist)
        else:
            self.rod('Hand grip',(0,-25.5,z),X,x-75,x+75,13,mist)
        bores=[]
        for side in (-1,1):
            station=(x,0,z+side*64) if vertical else (x+side*64,0,z)
            boss=self.rod('Pull foot',station,Y,-19,-5,14,black)
            self.cut(boss,[self.rod('Pilot',station,Y,-11,-4,4.1,ink)],'Pull thread')
            self.rod('Pull ferrule',station,Y,-5,-2,18,chrome,4.5)
            bores.append(self.rod('Through',station,Y,-3,15,4.5,ink))
            self.bolt('Pull',station,Y,14,1,4,25)
        self.cut(face,bores,'Handle holes')

    def drawers(self):
        # Each bank is built from folded sheet stock. The sixth tray is a
        # dormant alternative switched on only by the six-drawer configuration.
        for i in range(6):
            name=f'Drawer {i+1}'
            self.assembly(name,(0,-1,0),300+i*57)
            start=62+i*26
            travel=300 if i==0 else 192 if i==1 else 94
            def keys(distance):
                return [(0,0),(start,0),(start+24,-distance),(start+55,-distance),(start+79,0),(360,0)]
            # Only drive trays shared by all saved configurations. MacCad
            # requires every member of the motion tree to be an active solid.
            slide=middle=None
            if i<5:
                slide=self.motion(name,Y,(0,0,0),keys(travel),True)
                middle=self.motion(f'Interposer {i+1}',Y,(0,0,0),keys(travel/2),True)
            low,high=-80-(i+1)*pitch,-80-i*pitch
            mid=(high+low)/2
            self.joint=slide
            self.cutstock('FACE-16','x','Graphite powder coat','Drawer front · 16 mm')
            face=self.box('Drawer fascia',403,W-43,-2,14,low+2,high-2,front)
            self.make('REVEAL','Red powder coat','Rolled drawer lip')
            self.box('Leading edge',404,W-44,-3,-2,high-6,high-3,red)
            self.cutstock('TRAY-2','x','Zinc steel','Drawer stock · 2 mm')
            self.box('Tray bottom',415,W-55,14,464,low+7,low+9,mist)
            self.box('Tray rear',415,W-55,462,464,low+9,high-15,ink)
            self.cutstock('TRAY-2','y','Zinc steel','Drawer flank · 2 mm')
            for side in (415,W-57):
                self.box('Tray flank',side,side+2,14,462,low+9,high-15,mist)
            self.make('MAT','Foam','Cut liner')
            self.box('Anti-slip mat',417,W-57,14,462,low+9,low+12,foam)
            self.pull((W+360)/2,mid,'Pull'+str(i+1),face)
            for s,x in enumerate((401,W-54)):
                self.buy('SLIDE450',f'Runner{i+1}{"LR"[s]}','Zinc steel','450 × 13 × 45 full-extension slide')
                for stage,(joint,w,depth,shade) in enumerate([(None,4,45,steel),(middle,5,34,black),(slide,4,24,mist)]):
                    self.joint=joint
                    offset=[0,4,9][stage] if s==0 else [9,4,0][stage]
                    self.box(['Carcase rail','Interposer','Drawer runner'][stage],x+offset,x+offset+w,14,464,
                             mid-depth/2,mid+depth/2,shade)
            self.joint=slide
            self.buy('CARD72','Label'+str(i+1),'Aluminum','Pull-out index holder','Brushed')
            self.box('Index surround',W-139,W-67,-4,-2,mid-11,mid+11,black)
            self.box('Index card',W-136,W-70,-4.4,-4,mid-8,mid+8,mist)
            for j in range(i+1):
                self.box('Index notch',W-131+j*8,W-127+j*8,-4.8,-4.4,mid-4,mid+4,ink)

    def base(self):
        for i,x in enumerate((72,W-72)):
            for j,y in enumerate((54,D-54)):
                tag=('Right' if i else 'Left')+(' aft' if j else ' front')
                self.assembly(tag+' caster',(0,0,-1),145)
                self.make('SADDLE','Aluminum','128 × 108 × 12 mounting saddle')
                deck=self.box('Wheel saddle',x-64,x+64,y-54,y+54,bottom-12,bottom,ink)
                self.buy('CAST100',tag+' swivel','PU tire and zinc fork','100 × 32 locking caster')
                plate=self.box('Wheel mounting plate',x-46,x+46,y-36,y+36,bottom-18,bottom-12,steel)
                holes=[]
                taps=[]
                for du in (-34,34):
                    for dv in (-24,24):
                        p=(x+du,y+dv,0)
                        holes.append(self.rod('Clearance',p,Z,bottom-19,bottom-11,9,black))
                        taps.append(self.rod('Saddle pilot',p,Z,bottom-13,bottom+1,8,black))
                        self.bolt('Fork mount',p,Z,bottom-18,-1,8,18)
                self.cut(plate,holes,'Fork mounting holes')
                self.cut(deck,taps,'Saddle taps')
                self.rod('Upper bearing',(x,y,0),Z,bottom-23,bottom-18,62,black)
                # A single pivot at the datum corner remains on-axis on every width.
                turn=None
                if i==0 and j==0:
                    turn=self.motion('Steer caster',Z,(x,y,0),[(0,0),(35,-40),(304,-40),(360,0)])
                self.rod('Swivel race',(x,y,0),Z,bottom-30,bottom-23,60,mist)
                self.rod('Swivel collar',(x,y,0),Z,bottom-34,bottom-30,56,black)
                center=-H+C/2
                self.box('Fork crown',x-25,x+25,y-24,y+24,bottom-39,bottom-34,mist)
                for side in (-1,1):
                    lo,hi=(-24,-19) if side<0 else (19,24)
                    # Side cheek is a real plate with sloping trailing edge.
                    self.profile('Fork cheek',(x,y,center),Y,lo,hi,
                                 [(-25,39),(25,39),(43,9),(43,-6),(37,-16),(20,-16),(-7,10)],mist)
                    self.box('Fork return',x-25,x+25,y+lo,y+hi,center+39,bottom-39,mist)
                    axle=(x+28,y,center)
                    self.rod('Axle boss',axle,Y,*sorted((side*24,side*26)),24,black)
                    self.rod('Axle cap',axle,Y,*sorted((side*26,side*28)),15,chrome)
                self.box('Brake arm',x-46,x-28,y-19,y+19,center+16,center+22,steel)
                for offset in (-19,17):
                    self.box('Brake tab',x-28,x-9,y+offset,y+offset+2,center+16,center+22,steel)
                self.box('Brake pedal',x-51,x-32,y-17,y+17,center+22,center+27,dark)
                for k in range(3):
                    self.box('Brake tread',x-49+k*6,x-47+k*6,y-16,y+16,center+27,center+28,red)
                axle=(x+28,y,center)
                if turn is not None:
                    self.motion('Roll wheel',Y,axle,[(0,0),(36,180),(300,180),(360,360)],parent=turn)
                self.rod('Polyurethane tread',axle,Y,-16,16,C,scarlet,60)
                self.bind(self.features[-1],{'amount':{}},(C-60)/2)
                self.rod('Wheel hub',axle,Y,-15,15,60,ink,22)
                self.rod('Wheel bearing',axle,Y,-18,18,22,steel,10)
                self.rod('Axle',axle,Y,-19,19,10,chrome)
                for side in (-1,1):
                    lo,hi=(-17,-15) if side<0 else (15,17)
                    self.rod('Spoke rim',axle,Y,lo,hi,56,chrome,50)
                    for theta in nautilus.angles(6):
                        def web(r,t):return (r*cos(theta+t),r*sin(theta+t))
                        self.profile('Wheel spoke',axle,Y,lo,hi,
                                     [web(11.15,-.16),web(25,-.12),web(25,.12),web(11.15,.16)],mist)
                self.joint=None
                fx,fy=(185 if i==0 else W-185),(20 if j==0 else D-20)
                self.buy('FOOT40',tag+' pad','Rubber and steel','40 mm pad · M12 × 95 stud')
                block=self.box('Height adjuster',fx-18,fx+18,fy-18,fy+18,bottom-36,bottom,black)
                self.cut(block,[self.rod('Stud bore',(fx,fy,0),Z,bottom-37,bottom+1,12.1,steel)],'Tap leveler')
                self.motion(tag+' leveling screw',Z,(0,0,0),[(0,0),(48,0),(70,-20),(276,-20),(300,0),(360,0)],True)
                self.rod('Adjusting stud',(fx,fy,0),Z,-H+32,-H+43,12,chrome)
                self.rod('Adjusting stud',(fx,fy,0),Z,-H+53,-H+127,12,chrome)
                self.rod('Non-slip pad',(fx,fy,0),Z,-H+20,-H+32,40,rubber)
                self.rod('Pad rim',(fx,fy,0),Z,-H+32,-H+36,36,steel,12)
                self.profile('Adjusting nut',(fx,fy,0),Z,-H+43,-H+53,
                             [(11*cos(a),11*sin(a)) for a in nautilus.angles(6)],steel)

    def door(self):
        self.assembly('Vented door',(0,-1,0),330)
        self.motion('Open cupboard',Z,(43,-4,0),[(0,0),(166,0),(210,-86),(260,-86),(300,0),(360,0)])
        self.make('DOOR','Graphite powder coat','Folded cabinet door')
        skin=self.box('Door skin',47,356,-2,14,bottom+42,-82,panel)
        vents=[]
        for i in range(6):
            z=bottom+87+i*17
            vents.append(self.box('Vent slot',89,311,-4,16,z,z+6,black))
        self.cut(skin,vents,'Six air slots')
        self.pull(312,-189,'Cupboard grip',skin,True)
        self.buy('LOCK22','Door lock','Steel','Quarter turn lock')
        self.rod('Lock rose',(263,0,-127),Y,-6,-2,25,black)
        self.rod('Lock cylinder',(263,0,-127),Y,-8,-6,18,chrome)
        self.box('Lock keyway',262,264,-8.3,-8,-132,-122,ink)
        # A raised twin-stripe emblem and individually editable block letters.
        self.buy('BANCO','Nameplate','Enamel','Banco badge')
        self.box('Badge backing',74,222,-4,-2,-150,-110,ink)
        for dx in (79,92):
            self.profile('Scarlet inlay',(dx,0,-130),Y,-5,-4,[(0,-12),(10,-12),(18,12),(8,12)],red)
        glyphs=[
            [(0,0),(13,0),(16,3),(16,9),(14,11),(16,13),(16,19),(13,22),(0,22)],
            [(0,0),(0,18),(4,22),(12,22),(16,18),(16,0),(12,0),(12,8),(4,8),(4,0)],
            [(0,0),(0,22),(4,22),(12,8),(12,22),(16,22),(16,0),(12,0),(4,14),(4,0)],
            [(0,4),(4,0),(16,0),(16,4),(5,4),(4,5),(4,17),(5,18),(16,18),(16,22),(4,22),(0,18)],
            [(0,4),(4,0),(12,0),(16,4),(16,18),(12,22),(4,22),(0,18)]]
        for i,shape in enumerate(glyphs):
            x=113+21*i
            initial=self.profile('Badge '+str(i+1),(x,0,-141),Y,-5,-4,shape,pearl)
            holes=[self.box('Stencil counter',x+4,x+12,-6,-3,-141+a,-141+b,ink)
                   for a,b in {0:[(4,9),(13,18)],1:[(12,18)],4:[(4,18)]}.get(i,[])]
            self.cut(initial,holes,'Stencil cut')
        self.joint=None
        for i,z in enumerate((-155,bottom+119)):
            self.buy('HINGE80','Door hinge '+str(i+1),'Stainless steel','80 × 40 hinge')
            self.rod('Door hinge pin',(43,-4,z),Z,-40,40,8,steel)
            self.box('Jamb leaf',23,39,-4,0,z-40,z+40,ink)
            self.joint=len(self.joints)-1
            plate=self.box('Door leaf',47,63,-6,-2,z-40,z+40,ink)
            holes=[]
            taps=[]
            for dz in (-25,25):
                point=(55,0,z+dz)
                holes.append(self.rod('Hinge bore',point,Y,-7,-1,4.5,ink))
                taps.append(self.rod('Door pilot',point,Y,-3,10,4.1,ink))
                self.bolt('Hinge',point,Y,-6,-1,4,16)
            self.cut(plate,holes,'Hinge holes')
            self.cut(skin,taps,'Hinge taps')
            self.joint=None

    def leaf(self):
        self.assembly('Folding leaf',(-1,0,0),178)
        # Two triangular brackets swing into the cabinet wall before the
        # drop-leaf rotates. The pin travels along the same line at both hinges.
        rotate=self.motion('Drop side leaf',Y,(-43,0,-40),
                           [(0,0),(275,0),(309,-90),(327,-90),(353,0),(360,0)])
        self.boards('Side lamella',-349,-49,0,D,-32,0,14)
        self.cutstock('MAPLE-40','y','Hard maple','Fixed leaf margin')
        self.joint=None
        self.box('Leaf margin',-37,0,0,D,-40,0,maple[2])
        for i,y in enumerate((62,D-62)):
            tag=str(i+1)
            self.buy('HINGE80','Leaf hinge '+tag,'Stainless steel','80 × 40 hinge')
            self.rod('Leaf pivot',(-43,y,-40),Y,-40,40,4,steel)
            self.rod('Leaf knuckle',(-43,y,-40),Y,-19,19,12,ink,4.1)
            self.box('Hinge seat',-37,-17,y-19,y+19,-44,-40,black)
            self.joint=rotate
            for t in (-40,20):
                self.rod('Leaf knuckle',(-43,y,-40),Y,t,t+20,12,ink,4.1)
                self.box('Hinge plate',-69,-49,y+t,y+t+20,-36,-32,black)
            self.joint=None
            self.buy('LOCK300','Side brace '+tag,'Steel','Folding support for 300 mm leaf')
            brace=self.box('Leaf upright',0,8,y-15,y+15,-257,-80,ink)
            bores=[]
            for z in (-108,-162,-216):
                point=(0,y,z)
                bores.append(self.rod('Bracket bore',point,X,-1,9,6.6,ink))
                self.backed_bolt('Bracket',point,0,-1,11,20)
            self.cut(brace,bores,'Bracket holes')
            self.rod('Brace kingpin',(-20,y,0),Z,-247,-65,10,chrome)
            self.box('Pivot block',-27,0,y-10,y+10,-257,-247,steel)
            self.box('Pivot block',-27,0,y-10,y+10,-65,-55,steel)
            sign=1 if i else -1
            self.motion('Fold brace '+tag,Z,(-20,y,0),[(0,0),(240,0),(272,sign*90),
                                                       (353,sign*90),(360,0)])
            self.rod('Brace collar',(-20,y,0),Z,-243,-75,18,ink,10.2)
            self.box('Support arm',-236,-29,y-8,y+8,-88,-75,steel)
            self.profile('Brace link',(0,y,0),Y,-6,6,[(-222,-88),(-197,-88),(-29,-213),(-29,-232)],ink)
            # Raised pads touch only the underside beyond the hinge.
            self.box('Support pad',-236,-212,y-8,y+8,-75,-40,black)
            self.joint=rotate
            self.box('Leaf pad',-236,-212,y-8,y+8,-40,-32,black)
            self.joint=None

    def fittings(self):
        self.assembly('Joinery',Y,81)
        def splice(axis,plane,sign,at,z,vertical=False):
            w=at+60
            self.buy('SPLICE120',self.label('Splice'),'Aluminum','120 × 34 × 5 slotted-frame connector','Black anodized')
            def block(name,a,b,u,v,high,color):
                l,r=sorted((plane+sign*u,plane+sign*v),key=number)
                if vertical:
                    return self.box(name,z-high/2,z+high/2,l,r,a,b,color)
                return self.box(name,*((a,b,l,r) if axis==Y else (l,r,a,b)),z-high/2,z+high/2,color)
            plate=block('Bridge plate',w-60,w+60,0,5,34,ink)
            bores=[]
            for delta in (-40,0,40):
                t=w+delta
                point=(t,0,z) if axis==Y else (0,t,z)
                if vertical: point=(z,0,t)
                bores.append(self.rod('Seat',point,axis,plane-6,plane+6,6.6,ink))
                self.bolt('Bridge',point,axis,plane+sign*5,sign)
                self.buy('TNUT-M6',self.label('Slot nut'),'Steel','Slide-in M6 slot nut','Satin')
                # Longer side follows the extrusion slot.
                post=number(t)==20 or abs(number(t)-number(W if axis==Y else D)+20)<.01
                if vertical: post=delta==(40 if number(at)>-200 else -40)
                width,height=(10,16) if post else (16,10)
                nut=block('Slot nut',t-width/2,t+width/2,-4.4,-9.4,height,steel)
                a,b=sorted((plane-sign*3,plane-sign*11),key=number)
                self.cut(nut,[self.rod('M6 pass',point,axis,a,b,6.05,ink)],'Tap nut')
            self.cut(plate,bores,'Connector holes')

        for z in (-60,bottom+20):
            for end in (0,W-120):
                splice(Y,0,-1,end,z)
                splice(Y,D,1,end,z)
            for end in (0,D-120):
                splice(X,W,1,end,z)
                if number(z)!=-60:
                    splice(X,0,-1,end,z)
        for at in (-160,bottom):
            splice(Y,0,-1,at,380,True)
            splice(Y,D,1,at,380,True)
        for z in (20,428):
            for end in (0,W-120):
                splice(Y,D-40,-1,end,z)
                splice(Y,D,1,end,z)

    def wall(self):
        self.assembly('Tool wall',Y,250)
        for x in (20,W-20):
            self.rail('Tool wall post',(x,D-20,0),Z,0,448)
        for z in (20,428):
            self.rail('Tool wall rail',(0,D-20,z),X,40,W-40)
        self.make('GRID','Graphite sheet','Punched backboard')
        grid=self.box('Tool wall',40,W-40,D-37,D-34,40,408,panel)
        apertures=[]
        for i in range(24):
            x=63+i*(W-126)/23
            for j in range(8):
                z=71+43*j
                apertures.append(self.box('Punch',x-5,x+5,D-39,D-32,z-9,z+9,ink))
        self.cut(grid,apertures,'Tool slots')
        self.make('GRID-BACK','Black sheet','Tool wall liner')
        self.box('Tool wall backing',40,W-40,D-26,D-24,40,408,ink)
        self.assembly('Power rail',Z,215)
        self.buy('PDU-6','PDU','Black aluminum','Six-outlet power bar')
        left=W/2-267
        self.box('Mains rail',left,left+534,D-88,D-37,42,102,ink)
        for j in range(6):
            x=left+48+j*76
            self.rod('Socket surround',(x,0,72),Y,D-92,D-88,48,black)
            self.rod('Socket insert',(x,0,72),Y,D-94,D-92,39,mist)
            for sign in (-1,1):
                self.box('Blade port',x+sign*6-1.5,x+sign*6+1.5,D-94.5,D-94,70,81,dark)
            self.rod('Earth',(x,0,64),Y,D-94.5,D-94,5,dark)
        self.box('Rocker housing',left+468,left+510,D-92,D-88,54,90,black)
        self.box('Mains rocker',left+474,left+504,D-96,D-92,58,86,red)
        self.box('Switch mark',left+488,left+490,D-97,D-96,72,82,pearl)
        self.rod('Supply lead',(0,D-61,72),X,left+534,W-40,11,rubber)
        self.buy('TRUNK-30','Cable tray','Aluminum','Cable duct')
        self.box('Power duct',145,W-145,D,D+30,51,79,dark,2)
        for x in (164,W-164):
            self.box('Duct standoff',x-12,x+12,D-24,D,56,74,ink)
        self.assembly('Tool set',Z,300)
        self.buy('MAG-400','Magnet','Steel','400 mm magnetic tool strip')
        self.box('Tool strip',71,471,D-69,D-37,278,322,black)
        self.box('Magnetic strip',71,471,D-72,D-69,282,318,steel)
        for i in range(7):
            x=106+i*55
            self.buy('SPANNER-'+str(8+i*2),'Spanner'+str(i),'Chrome steel',f'{8+i*2} mm combination spanner')
            # Flared open-end profile. The ring’s central bore remains editable.
            z=190-i*10
            r=14+i*.8
            self.rod('Ring head',(x,0,z),Y,D-79,D-72,2*r,chrome,15+2*i)
            self.profile('Shank',(x,D-72,0),Y,-7,0,
                         [(-6,z+r),(6,z+r),(8,325),(13,342),(-13,342),(-8,325)],mist)
            self.profile('Open jaw',(x,D-72,342),Y,-7,0,
                         [(-13,0),(13,0),(20,12),(18,29),(11,33),(8,12),(-8,12),(-11,33),(-18,29),(-20,12)],chrome)
        self.buy('DRIVER-6','Drivers','Steel and rubber','Six drivers and wall rack')
        base=W-408
        self.box('Driver rack',base,base+336,D-78,D-37,242,268,red)
        for i in range(6):
            x=base+31+i*55
            p=(x,D-93,0)
            self.rod('Bit',p,Z,120+(i%3)*14,243,6,chrome)
            self.rod('Nose',p,Z,243,268,15,steel)
            self.rod('Flange',p,Z,268,277,32,dark)
            self.rod('Driver grip',p,Z,277,349,30,red if i<3 else gold)
            self.rod('Grip end',p,Z,349,366,30,dark)
            self.rod('Driver cap',p,Z,366,369,23,steel)
            for stripe in range(3):
                self.rod('Molded grip',p,Z,286+stripe*23,292+stripe*23,32,dark,30)
            self.box('Driver clip',x-12,x+12,D-85,D-78,246,263,ink)

    def views(self):
        rig=super().views()[0]['pose']['studio']
        rig.update(gradientStart='#0C121B',gradientEnd='#59728C',gradientAngle=44,
                   lightRotation=-25,keyIntensity=141,fillIntensity=85,rimIntensity=164,
                   softboxSize=147,environmentRotation=35,exposure=.69,occlusionRadiusMM=35,
                   rayTracing=True,softboxShape='tall',softboxLift=12)
        def shot(name,p,half,yaw,pitch,**kw):
            return dict(name=name,id=uid('view '+name),pose=dict(center=p,radius=1200,scale=half/(1200*1.14),
                        yaw=radians(yaw),pitch=radians(pitch),projection='perspective',studio={**rig,**kw}))
        return [shot('Banco',[505,285,-277],910,-68,16),
                shot('Service',[580,135,-220],1220,-60,22,explodedPercent=100),
                shot('Hardware',[130,60,-804],155,-112,3),
                shot('Top drawer',[760,25,-168],250,-62,23),
                shot('Wall',[545,480,210],415,-81,8),
                shot('Leaf',[0,156,-72],336,-129,20)]

    def construct(self):
        self.frame()
        self.base()
        self.door()
        self.drawers()
        self.leaf()
        self.wall()
        self.fittings()
        for ids in [*self.groups.values(),*[j['bodies'] for j in self.joints]]:
            ids[:]=[b for b in ids if b not in self.tools]
        for b in self.bodies:
            if b['id'] not in self.tools:
                b['procurement']=self.metadata[b['id']]
        model=self.package()
        # The optional tray stays seated in Garage. A saved exploded view
        # must reference active members to export a sheet in every size.
        layout=model['explodedView']
        layout['groups']=[g for g in layout['groups'] if g['name']!='Drawer 6']
        model['documentId']=str(NS)
        model['components']=[dict(id=uid('component '+k),name=k) for k in ['Root',*self.groups]]
        model['parameters']=[param(k,v,'number' if k=='drawer_count' else 'length') for k,v in DEFAULT.items()]
        model['parameters'].append(param('drawer_pitch','(working_height - caster_diameter - 160 mm) / drawer_count'))
        model['parameterIdentities']={k:uid(k) for k in BASE}
        model['assemblyDrawing']=dict(title='Banco · Cabinet assembly',number='BC-356',organization='MacCad',
                                      drawnBy='',checkedBy='',axis='y',stationMM=195,fraction=.5,offsets={},revisions=[])
        model['configurations']=[]
        for label,w,count in [('Workshop',1200,5),('Garage',950,6),('Long bench',1500,5)]:
            overrides=[dict(parameterId=uid(k),parameterName=k,bindings={},formula=param(k,v,kind)['formula'])
                       for k,v,kind in [(WIDTH,w,'length'),('drawer_count',count,'number')]]
            options=[dict(kind='component',target=uid('component Drawer 6'),value='on' if count==6 else 'off')]
            model['configurations'].append(dict(id=uid('config '+label),name=label,options=options,overrides=overrides))
        return model


if __name__=='__main__':
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument('folder',type=Path)
    args=ap.parse_args()
    content=Banco().construct()
    model=args.folder/MODEL
    model.mkdir(parents=True)
    (model/'manifest.json').write_text(json.dumps(content,ensure_ascii=False,separators=(',',':'))+'\n')
    print(model,len(content['features']),'features',len(content['bodies']),'body records')
