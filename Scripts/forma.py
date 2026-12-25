#!/usr/bin/env python3
"""Build Forma around Argento's editable, working rangefinder. No external assets."""
import argparse
import json
from math import cos, sin, pi, radians
from pathlib import Path
from uuid import UUID

import nautilus
from nautilus import X, Y, Z, uid, angles, black, steel, rubber
from argento import Argento, ivory, oxide, ebony, ink, coating
from galileo import Galileo

MODEL = '360 Forma Camera Rig.maccad'
NS = UUID('3fbc39ab-720c-4769-8c8e-c33b1a1043b9')
SHOE = [(x, y) for x in (-22, 22) for y in (-12, 12)]
PARAMS = {'hood_depth': 4.5, 'shoe_thickness': 6, 'grip_offset': 27, 'handle_lift': 0}
TITAN = 'brushedTitanium'
EMBER = dict(hex='#EB581A', metallic=.6, roughness=.32, texture='anodized')
ALLOY = dict(hex='#30363E', metallic=.65, roughness=.35, texture='anodized')
JADE = dict(hex='#62FDD4', metallic=.07, roughness=.27)
CASE = 'Fitted travel case'
SEAT = 'lid_seated'
HINGE = (-98, 0, 116)


class Forma(Galileo):
    def __init__(self):
        super().__init__()
        nautilus.NAMESPACE = NS

    def window(self, index, center, w, h, r, start, end, top=False):
        name = self.bodies[index]['name']
        self.rect(f'{name} opening {len(self.bodies)}', center, w, h, r, start, end, steel, top)
        self.join(index, len(self.bodies)-1, op='cut')

    def screw(self, name, center, y, r=2.1, color=TITAN):
        self.disk(name+' collar', center, y-.3, r*1.18, black, d=.3)
        self.disk(name, center, y-1.1, r, color, d=.8, endScale=1.07)
        self.disk(name+' hex', center, y-1.2, r*.51, ink, d=.1, up=X, profile='polygon',
                  polygon=[[r*.51*cos(a),r*.51*sin(a)] for a in angles(6,pi/6)])

    def translate(self, first, axis, key, fixed=None, sign=1):
        for feature in self.features[first:]:
            path = feature['parameters'].get('path')
            if path is None:
                continue
            for i, station in enumerate(path['_0']['stations']):
                value = station['point'][axis]
                if fixed is not None and abs(value-fixed) < 1e-8:
                    continue
                text = f"{value-sign*PARAMS[key]:.9f} mm {'+' if sign > 0 else '-'} {key}"
                feature.setdefault('expressions', []).append(dict(
                    field=dict(stationCoordinate={'_0':i+1, '_1':axis}),
                    formula=dict(text=text, lengthUnit='mm', parameterBindings={key:uid(key)})))

    def dock(self):
        self.group_at('Quick release', (0,0,-1), 42)
        # Keep the top registered at -8. The stock thickens away from the camera.
        first = len(self.features)
        shoe = self.plate('Dock shoe', (60,38,4), -14,-8,black)
        self.translate(first, 2, 'shoe_thickness', fixed=-8, sign=-1)
        self.drill(shoe, SHOE, -20, -7, 2)
        first = len(self.features)
        for i,(x,y) in enumerate(SHOE):
            self.ring(f'Dock bolt {i}', -13.8,-8,1.85,steel,base=(x,y,0))
            self.ring(f'Dock socket {i}', -13.9,-13.8,.96,ink,base=(x,y,0),
                      profile='polygon', polygon=[[.96*cos(a),.96*sin(a)] for a in angles(6)])
        self.translate(first, 2, 'shoe_thickness', fixed=-8, sign=-1)
        self.group_at('Cage floor', (0,0,-1), 22)
        floor = self.plate('Lower rail', (172,38,7), -8,-1, ALLOY, bevel=.48)
        self.drill(floor, SHOE, -9, -2, 2)
        self.rail_bolts(floor,False)
        for i,(x,y) in enumerate(SHOE):
            self.ring(f'Dock shank {i}',-8,-2.5,1.85,steel,base=(x,y,0))
        for s in [-1,1]:
            self.rect(f'Cradle pad {s}', (44*s,0), 36,28,4, -1,0,rubber,True)
            self.rect(f'Lap stripe {s}', (53*s,-4.5), 30,1.1,.5,-19.16,-19,EMBER)
            self.screw(f'Cam lock {s}', (76*s,-4.5), -19, 2)
        # Opposed wedge keepers locate the plate without changing its scan datum.
        for s in (-1,1):
            self.poly(f'Dock jaw {s}',[(s*x,z) for x,z in [(30.2,-8),(37,-8),(37,-11.8),
                      (33.5,-13.5),(30.2,-13.5)]],-15,15,black)
            self.screw(f'Jaw adjuster {s}',(33.55*s,-10.6),-15,1.85)
        # Orange release on a stacked axle, proud of the front lip.
        self.disk('Lock boss', (0,-4.5), -21,3.25,black,d=2)
        self.disk('Lock rim', (0,-4.5), -21.9,2.9,EMBER,d=.9)
        self.rect('Lock paddle', (5,-4.5), 15,4.7,2.32,-24,-21.9,EMBER)
        self.screw('Latch axle', (0,-4.5), -24,1.45)
        for i in range(4):
            self.rect(f'Latch key {i}', (6+i*1.4,-4.5), .48,3,.2,-24.19,-24,oxide)

    def rail_bolts(self,plate,upper):
        # M3 clearance holes, a 3 mm deep counterbore and a recessed socket.
        z = 102 if upper else -8
        axis = (0,0,-1) if upper else Z
        tools = len(self.bodies)
        for s in (-1,1):
            for y in (-10,10):
                p = (s*82,y,z)
                for depth,r in ((8,1.65),(3,2.9)):
                    self.ring(f'Rail bore {p} depth {depth}',-1,depth,r,steel,axis=axis,base=p)
        self.join(plate,*range(tools,len(self.bodies)),op='cut')
        for s in (-1,1):
            for y in (-10,10):
                p = (s*82,y,z)
                self.ring(f'Rail head {p}',.25,3,2.7,steel,axis=axis,base=p)
                self.ring(f'Rail key {p}',.15,.25,1.35,ink,axis=axis,base=p,
                          profile='polygon',polygon=[[1.35*cos(a),1.35*sin(a)] for a in angles(6)])
                self.ring(f'Rail bolt {p}',3,13,1.5,black,axis=axis,base=p)

    def cage(self):
        for s in [-1,1]:
            self.group_at(f'Side rail {s}', (s,0,0), 25)
            # A gap around both original strap eyes lets the camera slide in.
            x = s*82
            rail = len(self.bodies)
            self.rect(f'Return rail {s}', (x,0),8,34,3,-1,95,ALLOY,True,.3)
            for z in (13,27,61,75):
                self.disk(f'Rail drill {s}.{z}',(x,z),-18,2.45,steel,d=36)
                self.join(rail,len(self.bodies)-1,op='cut')
                self.disk(f'Rail rim {s}.{z}',(x,z),-17.25,3.25,black,2.45,d=.25)
            for z in (7,20,68,83):
                self.cross_bore(rail,0,z,x-5,x+5,3.1)
            for start,end in ((-2,6),(88,96)):
                self.drill(rail,[(x,-10),(x,10)],start,end,1.55)
        self.group_at('Cage crown', Z, 31)
        rail = self.plate('Cold shoe bridge', (172,38,7), 95,102,ALLOY, bevel=.45)
        self.rail_bolts(rail,True)
        for s in [-1,1]:
            self.window(rail, (43*s,7), 56,38,6,94,104,True)
            for i in range(4):
                x = (23+i*13)*s
                self.disk(f'Stud bush {s}.{i}', (x,98.5),-19.4,2.7,TITAN,1.75,d=.4)
                self.disk(f'Stud drill {s}.{i}', (x,98.5),-20,1.75,steel,d=10)
                self.join(rail, len(self.bodies)-1, op='cut')
            # Paired clamp feet press only on the crown, outside the film controls.
            self.rect(f'Clamp jaw {s}',(71*s,0),14,10,2.5,92,95,black,True)
            self.ring(f'Clamp post {s}',82,92,1.9,steel,base=(66*s,0,0))
            self.ring(f'Crown bumper {s}',80.3,82,2.15,rubber,base=(66*s,0,0))
            self.rect(f'Clamp key {s}', (74*s,98.5), 11,2.4,1.1,-19.35,-19,EMBER)
            self.rect(f'Bridge shoe {s}', (10*s,0), 3,27,1.4,102,103,EMBER,True)

    def cross_bore(self, body, y, z, start, end, radius):
        self.ring(f'Cross bore {len(self.bodies)}',start,end,radius,steel,axis=X,base=(0,y,z))
        self.join(body,len(self.bodies)-1,op='cut')

    def side_grip(self):
        self.group_at('Walnut side grip', X, 68)
        pivot = (0,0,44)
        # A clamp spindle runs through the two halves of the indexing hub.
        self.ring('Rosette shoulder',86,90,13,black,3.2,X,pivot)
        self.ring('Rosette index',90,91.2,12.5,TITAN,3.2,X,pivot)
        first = len(self.features)
        self.ring('Extension tube',91.2,95,11,ALLOY,3.2,X,pivot)
        self.translate(first,0,'grip_offset',fixed=91.2)
        first = len(self.features)
        self.ring('Clamp spindle',86,109,3,steel,axis=X,base=pivot)
        self.translate(first,0,'grip_offset',fixed=86)
        first = len(self.features)
        self.ring('Grip dovetail',95,100,15,black,3.2,X,pivot)
        for j,a in enumerate(angles(28)):
            self.ring(f'Index roll {j}',95.2,99.8,.72,ALLOY,axis=X,
                      base=(0,15.72*cos(a),44+15.72*sin(a)))
        self.ring('Clamp witness',100,101,13.5,EMBER,3.2,X,pivot)
        barrel=len(self.bodies)
        self.ring('Lock barrel',101,109,12,black,3.2,X,pivot)
        self.rect('Lock tab',(105,-14),6,9,2.8,41.5,46.5,ALLOY,True)
        self.join(barrel,barrel+1)
        self.rect('Clamp lever',(105,34),6,25,2.9,-22,-18.5,black,bevel=.45)
        self.screw('Clamp stud',(105,44),-22,2.4,EMBER)

        # Flatten the inboard face after lofting. The rear shelf carries the thumb,
        # the front flare supports the forefinger and the heel tapers into the palm.
        wood = len(self.bodies)
        stations = [(.045,1.33,1.42,0,0),(.18,1.51,1.56,-1,0),
                    (.4,1.66,1.62,-2,1),(.65,1.37,1.46,-1,4),
                    (.74,1.61,1.6,1,3),(.83,2.22,1.78,6,2),
                    (.91,2.2,1.72,5,1),(.97,1.92,1.57,3,0)]
        self.ring('Walnut palm swell',-2,94,16,'walnut',base=(131,-4,0),
                  profile='ellipse',height=24,up=Y,endScale=1.53,endHeightScale=1.25,
                  controls=[dict(fraction=t,scale=a,heightScale=b,offset=[y,-x],twistDegrees=0)
                            for t,a,b,y,x in stations])
        self.rect('Grip bedding cut',(99,0),32,100,2,-4,96,steel,True)
        self.join(wood,wood+1,op='cut')
        pad = len(self.bodies)
        self.rect('Grip bedding plate',(112,0),6,25,2.75,17,72,ALLOY,True)
        for z in (23,65):
            self.cross_bore(pad,0,z,108,116,2.15)
            self.cross_bore(wood,0,z,114,125,2.15)
            self.ring(f'Grip fixing {z}',109,124,2,steel,axis=X,base=(0,0,z))
            self.ring(f'Grip screw {z}',106,109,3.65,black,axis=X,base=(0,0,z))
        self.rect('Thumb saddle',(131,-4),21,32,10,94,96,black,True,.4)
        self.ring('Thumb dial',96,98,7,ALLOY,base=(131,-10,0))
        self.ring('Thumb dial bezel',98,98.6,6.4,TITAN,base=(131,-10,0))
        self.ring('Thumb dial center',98.6,99,4.8,black,base=(131,-10,0))
        self.rect('Dial index',(131,-13),.8,2,.36,99,99.12,ivory,True)
        for j in range(3):
            self.rect(f'Thumb land {j}',(131,1+j*2.7),12,1.6,.7,96,96.7,rubber,True)
        self.ring('Heel ferrule',-3,-2,8,black,base=(131,-4,0))
        self.ring('Heel button',-3.8,-3,5.7,TITAN,base=(131,-4,0))
        self.rect('Heel drive',(131,-4),8,1,.45,-3.9,-3.8,ink,True)
        self.translate(first,0,'grip_offset')

    def handle(self):
        self.group_at('Carry handle', Z, 88)
        # A front-mounted cantilever frees the long rear span for all four fingers.
        self.rect('Handle plinth',(0,-9),16,48,3.5,102,107,black,True,.5)
        self.rect('Neck trim',(0,-18),14,27,3,107,108.5,EMBER,True)
        self.ring('Clamp wheel',107,112,7,ALLOY,base=(0,5,0))
        for j,a in enumerate(angles(20)):
            self.ring(f'Wheel flute {j}',107.5,111.5,.55,black,base=(7.55*cos(a),5+7.55*sin(a),0))
        self.ring('Wheel cap',112,112.6,4,steel,base=(0,5,0))
        self.rect('Wheel slot',(0,5),6.2,1.2,.55,112.6,112.7,ink,True)
        first = len(self.features)
        neck = len(self.bodies)
        self.rect('Neck',(0,-18),14,24,3,108.5,136,ALLOY,True)
        self.translate(first,2,'handle_lift',fixed=108.5)
        self.cross_bore(neck,-18,122, -9,9,7)
        for s in (-1,1):
            self.ring(f'Bridge bush {s}',7,7.45,8,black,7,axis=(s,0,0),base=(0,-18,122))
        self.screw('Neck bolt',(0,122),-30,2.7)
        first = len(self.features)
        spine = len(self.bodies)
        self.rect('Handle spine',(0,17),22,120,5,136,154,ALLOY,True,.65)
        # Accessory bores alternate directions so they never intersect.
        for i in range(8):
            y=-32+i*14
            self.cross_bore(spine,y,145,-13,13,3.25)
            for s in (-1,1):
                self.ring(f'Handle seat {i}.{s}',11,11.36,4.32,black,3.25,(s,0,0),(0,y,145))
        self.drill(spine,[(0,-25+14*i) for i in range(7)],135,155,3.18)
        for i in range(7):
            self.ring(f'Spigot seat {i}',154,154.32,4.3,black,3.18,base=(0,-25+14*i,0))
        for j in range(4):
            y=4+j*19
            self.rect(f'Finger pad {j}',(0,y),21,18.9,5,131,136,rubber,True,1)
        self.rect('Handle heel',(0,74),22,6,2.8,126,136,ALLOY,True,.45)
        for s in (-1,1):
            self.ring(f'Heel fastener {s}',11,11.5,2.1,steel,axis=(s,0,0),base=(0,74,131))
            self.rect(f'Shoe ledge {s}',(8*s,65),6,18,1,154,156,black,True)
            self.rect(f'Shoe return {s}',(6.5*s,65),9,18,1,156,157,black,True)
        self.screw('Handle nose',(0,145),-43,4)
        self.translate(first,2,'handle_lift')

    def power(self):
        self.group_at('Monitor power', (-1,0,0), 42)
        self.rect('Power mount',(-88,0),4,28,1.8,14,74,ALLOY,True)
        socket = len(self.bodies)
        self.rect('Battery well', (-105,44),30,68,5,-15,16,black)
        self.window(socket, (-105,44),24,62,3,-16,13)
        self.rect('Cell pack',(-105,44),23,61,2.8,-14,13,oxide)
        for x in (-118.5,-91.5):
            self.rect(f'Door rail {x}',(x,44),2,56,.96,-15.35,-15,steel)
        self.group_at('Service hatch', (0,-1,0), 41)
        self.track('Battery access',[(28,0),(121,-32),(218,-32),(315,0)],X,(-105,0,44),linear=True)
        self.rect('Battery hatch',(-105,44),30,68,4.9,-18.5,-15.35,ALLOY,bevel=.38)
        self.rect('Power badge',(-105,61),17,10,2,-18.8,-18.5,black)
        for j in range(4):
            self.rect(f'Charge {j}', (-111+4*j,61),2.6,6,.65,-19,-18.8,JADE if j<3 else oxide)
        for j in range(6):
            self.rect(f'Intake fin {j}', (-105,29+j*3.3),18,1.64,.8,-18.76,-18.5,ink)
        for z in (17,71):
            self.screw(f'Power screw {z}',(-105,z),-18.5,1.8)

    def monitor(self):
        self.group_at('Tilt cradle', (-1,0,0), 78)
        self.rect('Arm tie',(-100,0),28,15,3,82,93,ALLOY,True)
        # Two bored cheeks ride on the monitor's hollow trunnion.
        for j,x in enumerate((-110,-89)):
            index = len(self.bodies)
            self.rect(f'Yoke {j}',(x,0),5,14,2.3,93,124,black,True)
            self.ring(f'Yoke bore {j}', x-5,x+5,4.1,steel,axis=X,base=(0,0,116))
            self.join(index,index+1,op='cut')
        self.ring('Trunnion',-117,-79,4,TITAN,2.3,X,(0,0,116))
        for i,(start,end,finish) in enumerate([(-117,-113,EMBER),(-86.5,-81,EMBER),(-81,-75,black)]):
            self.ring(f'Tilt nut {i}',start,end,7,finish,4,X,(0,0,116))
        self.ring('Dial jewel',-75,-74.7,4.4,steel,axis=X,base=(0,0,116))
        for j,a in enumerate(angles(20)):
            self.ring(f'Tilt knurl {j}',-80.6,-75.4,.53,ALLOY,axis=X,base=(0,7.53*cos(a),116+7.53*sin(a)))
        self.group_at('Field monitor', Z, 67)
        self.track('Tilt monitor',[(90,-22),(220,-22),(325,0)],X,HINGE)
        index = len(self.bodies)
        self.rect('Tilt stem',(-98,0),12,14,3,109,133,ALLOY,True)
        self.ring('Tilt bearing',-108,-88,4.05,steel,axis=X,base=(0,0,116))
        self.join(index,index+1,op='cut')
        self.screw('Stem stud',(-98,125),-7,1.9)
        panel = len(self.features)
        for i,(w,h,r,a,b,c) in enumerate([
            (113,65,6,8,11,ALLOY),(120,72,8,-3,8,black),(119.5,71.5,7.8,-3.7,-3,EMBER),
            (120,72,8,-7,-3.7,ALLOY),(118,70,7,-8,-7,ink),(107,56,3,-8.45,-8,coating)]):
            self.rect(f'Field monitor {i}',(-98,169),w,h,r,a,b,c)
        for i in range(5):
            self.rect(f'Mode {i}',(-142+i*9,137.2),6.8,3,1.4,-8.85,-8,ebony)
            self.rect(f'Mode light {i}',(-142+i*9,137.2),1.8,.38,.13,-9,-8.85,JADE if not i else ivory)
        self.screw('Menu dial',(-53,137.2),-8,2.5,EMBER)
        for j in range(2):
            self.rect(f'Meter grip {j}',(-124+j*52,2),30,6,2.8,205,206,rubber,True)
        self.screen()
        # Turn the screen toward the photographer. All its panel profiles are
        # symmetric about their local X origins, including the rectangular cut.
        for f in self.features[panel:]:
            path = f['parameters'].get('path')
            if path:
                for station in path['_0']['stations']:
                    x,y,z=station['point']
                    station['point']=[-196-x,-y,z]
                if path['_0']['stations'][0]['point'][1] > path['_0']['stations'][-1]['point'][1]:
                    path['_0']['stations'].reverse()
        # Outward-facing heat spreader, mounting slots, vents and a captive kick plate.
        for i in range(2):
            x=-139+82*i
            for j in range(15):
                self.rect(f'Cooling fin {i}.{j}',(x,143.5+3.59*j),21,1.75,.86,-13.6,-11,black)
            for z in (140,198):
                self.screw(f'Monitor stud {i}.{z}',(x,z),-11,1.9)
        plate = len(self.bodies)
        self.rect('Monitor carrier',(-98,169),53,56,4,-14,-11,oxide,bevel=.38)
        for s in (-1,1):
            self.window(plate,(-98+18*s,169),5.5,35,2.7,-15,-10)
            self.rect(f'Monitor way {s}',(-98+25*s,169),2.8,45,1.3,-16,-14,black)
            for z in (147,191):
                self.screw(f'Carrier stud {s}.{z}',(-98+18*s,z),-14,1.65)
        self.rect('Field computer',(-98,169),26,49,2,-15,-14,black)
        self.disk('Instrument thread',(-98,181),-15.6,5.6,TITAN,3.2,d=.6)
        self.disk('Instrument bore',(-98,181),-15.3,3.2,ink,d=.3)
        for i in range(5):
            self.rect(f'Panel groove {i}',(-98,150+i*2),19,1,.49,-15.35,-15,ALLOY)
        self.wordmark(-109,165,-15,.33)
        self.group_at('Cable loom', (-1,0,0), 119)
        # Terminate in the pivot axis so the flex does not need to move with the display.
        self.ring('Elbow collar',-122,-117,3.8,black,axis=X,base=(0,0,116))
        self.ring('Power collar',-125,-120,3.8,black,axis=X,base=(0,0,70))
        for i,(x,z) in enumerate([(-122,116),(-125,70)]):
            self.ring(f'Ferrule {i}',x-1,x,3.65,EMBER,axis=X,base=(0,0,z))
            self.ring(f'Anti-kink {i}',x-6,x-1,2.9,rubber,2.4,axis=X,base=(0,0,z))
            for j in range(3):
                self.ring(f'Boot {i}.{j}',x-5.6+j*1.45,x-5+j*1.45,3.24,ALLOY,2.9,X,(0,0,z))
        self.loft('Braided lead',[(-127.6,0,116),(-137,0,116),(-147,0,110),(-151,0,94),
                                (-149,0,78),(-142,0,71),(-135,0,70),(-130.6,0,70)],4.5,rubber)

    def screen(self):
        # The instrument shows a 1:1 drawing of the mating part. Dots and lines
        # occupy successive planes so no two raised graphics interpenetrate.
        x, z = -103, 169
        bezel = len(self.bodies)
        self.rect('Dock outline',(x,z),60,38,4,-8.59,-8.45,JADE)
        self.window(bezel,(x,z),58.9,36.9,3.45,-9,-8)
        for i,(u,v) in enumerate(SHOE):
            self.disk(f'Bore outline {i}',(x+u,z+v),-8.59,2,JADE,1.42,d=.14)
        for i in range(9):
            self.rect(f'Center line {i}',(x+6.5*(i-4),z),3,.3,.12,-8.62,-8.45,ALLOY)
        self.rect('Vertical datum',(x,z),.3,31,.13,-8.68,-8.62,ALLOY)
        self.disk('Bore selected',(x+22,z-12),-8.76,4.3,EMBER,3.85,d=.17)
        self.disk('Tally',(-145,192),-8.75,1.64,'rossoMetallic',d=.30)
        self.rect('Battery',(-54,192),8,3.3,.8,-8.65,-8.45,JADE)
        self.rect('Battery tip',(-49.4,192),.7,1.65,.28,-8.65,-8.45,JADE)
        for j,w in enumerate((10,5,7,9)):
            self.rect(f'Header {j}',(-135+j*21,192),w,1.47,.7,-8.67,-8.45,ivory)
        for i in range(19):
            self.rect(f'Axis tick {i}',(-143+5*i,146),.55,3 if i%3==0 else 1.4,.23,-8.68,-8.45,ivory)
        for i in range(15):
            w = 7.7 + 4*sin(.77*i) + 1.6*cos(1.5*i)
            self.rect(f'Meter {i}',(-51-w/2,151+2.5*i),w,1.47,.54,-8.68,-8.45,
                      JADE if i<11 else EMBER)
        for i in range(6):
            self.disk(f'Status {i}',(-144,154+6*i),-8.67,1.2,JADE if i<4 else ALLOY,d=.22)

    def wordmark(self,left,bottom,face,scale=1,reverse=False):
        glyphs = [
            [(0,0),(0,13),(10,13),(10,11),(2,11),(2,7.6),(8,7.6),(8,5.6),(2,5.6),(2,0)],
            [(4.8,0),(2,0),(0,2),(0,11),(2,13),(8,13),(10,11),(10,2),(8,0),
             (5.2,0),(5.2,2),(7,2),(8,3),(8,10),(7,11),(3,11),(2,10),(2,3),(3,2),(4.8,2)],
            [(0,0),(0,13),(8,13),(10,11),(10,7),(7,5.5),(10,0),(7.7,0),(4.4,6),
             (2.6,6),(2.6,8),(7,8),(8,9),(8,10),(7,11),(2,11),(2,0)],
            [(0,0),(0,13),(2,13),(5,6),(8,13),(10,13),(10,0),(8,0),(8,8),(5,2),(2,8),(2,0)],
            [(0,0),(4,13),(6,13),(10,0),(8,0),(7,3),(4.3,3),(4.3,5),(6.4,5),(5,9.8),(2,0)]]
        for letter,offset,poly in zip('FORMA',range(0,69,14),glyphs):
            sign = -1 if reverse else 1
            points = [(left+scale*(offset+x),bottom+sign*scale*z) for x,z in poly]
            self.poly(f'{self.group} badge {letter} {left}',points,*sorted([face-.28*sign,face]),ivory)

    def travel_case(self):
        self.fixed(CASE)
        first = len(self.features)
        foam = dict(hex='#262A30', metallic=.04, roughness=.86, texture='textured')
        shell = dict(hex='#252C30', metallic=.06, roughness=.48, texture='textured')
        def tray(title,x,depth):
            p = (x,96)
            body = len(self.bodies)
            self.rect(title,p,376,270,18,0,depth,shell)
            self.window(body,p,364,258,12,-1,depth-6)
            for name,w,h,r,a,b,c in [('flange',380,274,20,0,6,oxide),
                                     ('lip',377,271,18.5,-2,0,black),
                                     ('seal',373,267,16.5,-2.8,-2,rubber)]:
                edge = len(self.bodies)
                self.rect(title+' '+name,p,w,h,r,a,b,c)
                inner = 376 if a==0 else 365
                self.window(edge,p,inner,inner-106,(inner-340)/2,a-1,b+1)
            for s in (-1,1):
                # External stiffening bands and rubber feet on the shell.
                for j in range(2):
                    y = 17+j*(depth-29)
                    self.rect(f'{title} skid {s}.{j}',(x+s*189.5,y),3,10,1.4,-18,210,shell,True)
                # The lid turns over for storage. Its feet must finish on the
                # same floor as the tray, below the 18.5 mm catch projection.
                base = (x+s*147,36)
                a,b = (231,248) if x else (-56,-39)
                self.rect(f'{title} heel {s}',base,36,55,8,a,b,shell,True,1.5)
                a,b = (248,253) if x else (-61,-56)
                self.rect(f'{title} foot {s}',base,31,50,7,a,b,rubber,True,.8)
                for z in (-39,231):
                    direction = 1 if z>0 else -1
                    cx = x+105*s
                    def block(label,y,w,d,r,a,b,material):
                        bounds = sorted([z+direction*t for t in (a,b)])
                        self.rect(f'{title} {label} {s}.{z}',(cx,y),w,d,r,*bounds,material,True)
                    block('catch base',25,43,38,4,0,4,oxide)
                    block('latch',19,30,32,3,4,10,black)
                    block('release',24,22,8,2,10,12,EMBER if x==0 else ALLOY)
                    self.ring(f'{title} cross pin {s}.{z}',cx-18,cx+18,2.9,steel,axis=X,
                              base=(0,9,z+direction*13))
                    # The latch saddle seats the pin against the lever.
                    for q in (-1,1):
                        self.rect(f'{title} ear {s}.{z}.{q}',(cx+q*17,10),4,8,1.8,
                                  *sorted([z+direction*t for t in (4,10.1)]),oxide,True)
                    if x==0:
                        # Closed bail reaches over both mating cross pins.
                        block('bail',-2.8,24,30,3,15.9,18.5,black)
        tray('Field tray',0,98)
        insert = len(self.bodies)
        self.rect('Fitted insert',(0,96),363,257,11.5,2,92,foam)
        # Set each pocket depth along Y. Clear the control deck and the projecting
        # backs of the heel and handle independently of the shallower bridge.
        for p,w,h,r,d in [
            ((0,47),177,116,5,23), ((0,-11),80,12,2,22),
            ((0,130),34,64,6,78), ((131,47),53,111,9,42),
            ((104,44),37,62,6,20), ((-103,46),47,80,5,18),
            ((-129,92),57,59,9,12), ((-98,104),58,79,6,14),
            ((-98,170),128,83,9,13), ((-120,135),35,40,6,51),
            ((66,-7),30,26,9,23), ((-164,168),23,33,11,25),
            ((158,44),23,33,11,25)]:
            self.rect(f'Pocket {len(self.bodies)-insert}',p,w,h,r,0,d,steel)
        for i,x in enumerate((52,94,136)):
            self.disk(f'Can recess {i}',(x,140),0,16.7,steel,d=51)
            self.rect(f'Finger recess {i}',(x,140),16,48,7.9,0,13,steel)
        # Keep one cut history result for all the nested steps in the insert.
        self.join(insert,*range(insert+1,len(self.bodies)),op='cut')
        self.rect('Case plaque',(94,188),105,26,4,0,2,ALLOY)
        self.rect('Case signal',(52,188),9,14,2,-.65,0,EMBER)
        self.wordmark(64,181.5,0)
        # A set of capped 35 mm film cassettes packed end-on. Leave a cutout
        # behind each rim so it can be pinched and lifted out of the foam.
        for i,x in enumerate((52,94,136)):
            p=(x,140)
            for j,(y,d,r,c) in enumerate([(0,51,15.4,oxide),(-4,4,16,black),(-4.3,.3,13,ivory),
                                         (-4.55,.25,11.8,[EMBER,'turnedBrass','brushedTitanium'][i])]):
                self.disk(f'Film can {i}.{j}',p,y,r,c,d=d)
            self.rect(f'Film code {i}',p,19,7,1,-4.7,-4.55,black)
            for j in range(i+1):
                self.rect(f'Speed {i}.{j}',(x+(j-i/2)*4,140),2.2,4,.4,-4.85,-4.7,ivory)
        for s in (-1,1):
            self.rect(f'Lug {s}',(s*56,31),16,25,5,231,254,black,True)
            self.screw(f'Strap pivot {s}',(s*56,245),18.5,3)
        self.ring('Carry bar',-48,48,8.6,rubber,axis=X,base=(0,31,245))
        for j in range(6):
            self.ring(f'Handle land {j}',-42+15*j,-33+15*j,9.4,oxide,8.6,X,(0,31,245))
        lid_start = len(self.features)
        tray('Lid',410,80)
        self.rect('Lid pad',(410,96),363,257,11.5,70,74,foam)
        # Stackable runners protect a recessed identification panel when set down.
        for s in (-1,1):
            for j in range(2):
                self.rect(f'Lid runner {s}.{j}',(410+s*(131+j*24),96),14,245,6,80,86,shell,bevel=1)
            self.rect(f'Stacking rail {s}',(410,96+s*110),231,18,8,80,86,shell,bevel=1)
        self.rect('Lid escutcheon',(410,96),188,53,7,80,82,oxide,bevel=.6)
        # The outside of the open lid faces +Y with its top toward the floor.
        self.wordmark(344,109,82,2,reverse=True)
        for i in range(14):
            x=410+(i-6.5)*25
            for j in range(9):
                z=96+(j-4)*27+(i%2-.5)*9
                self.disk(f'Lid cushion {i}.{j}',(x,z),63,6,foam,d=7,endScale=2,
                          profile='polygon',up=X,ruled=True,
                          polygon=[[6*cos(a),6*sin(a)] for a in angles(16)])
        # Two discrete placements of the same stock. Translate the lid by
        # -410 X and half-turn about X through (Y=-2.8,Z=96). All nonround
        # profiles use X up, so flipping the path also turns the inscription.
        for feature in self.features[lid_start:]:
            path=feature['parameters'].get('path')
            if not path:
                continue
            terms=[]
            for i,station in enumerate(path['_0']['stations']):
                x,y,z=station['point']
                for axis,(v,w) in enumerate(zip((x,y,z),(x-410,-5.6-y,192-z))):
                    terms.append(dict(field=dict(stationCoordinate={'_0':i+1,'_1':axis}),
                        formula=dict(text=f'{v:.8f} mm + ({w-v:.8f} mm) * {SEAT}',
                                     lengthUnit='mm',parameterBindings={SEAT:uid(SEAT)})))
            feature['expressions']=terms
        for feature in self.features[first:]:
            feature['enabled'] = False

    def views(self):
        studio = Argento.views(self)[0]['pose']['studio']
        studio.update(softboxLift=15, exposure=1.09, fillIntensity=87,lightRotation=-35,
                      keyFilter='#FFF4E6',fillFilter='#DFEFFB',rimFilter='#E8FFFC',
                      gradientStart='#04060A',gradientEnd='#465562',gradientAngle=47)
        def view(name, center, h, yaw, pitch, **options):
            return dict(name=name,id=uid('view '+name),pose=dict(center=center,radius=238,
                        scale=h/(238*1.14),yaw=radians(yaw),pitch=radians(pitch),projection='perspective',
                        studio={**studio,**options}))
        return [view('Forma',[-3,0,95],141,-60,18),
                view('Dock',[0,0,-10],40,-68,-63),
                view('Walnut',[100,-5,47],72,-84,19),
                view('Tilt',[-109,0,125],92,-134,22),
                view('Carry',[-4,12,118],82,-25,34),
                view('Monitor',[-83,0,145],78,111,9),
                view('In transit',[205,31,99],269,-79,20),
                view('Closed',[0,3,91],237,-57,19),
                view('Service',[-20,0,114],226,-52,26,explodedPercent=100)]

    def construct(self):
        self.housing()
        self.transport()
        self.controls()
        Argento.optics(self)
        self.camera_count = len(self.bodies)
        # Keep Argento assembled while the fit kit comes away.
        for name in self.groups:
            self.explode[name] = (Z,1)
        self.dock()
        self.cage()
        self.side_grip()
        self.handle()
        self.power()
        self.monitor()
        self.travel_case()
        for ids in [*self.groups.values(),*[j['bodies'] for j in self.joints]]:
            ids[:] = [bid for bid in ids if bid not in self.consumed]
        model = self.package()
        ids = {b['name']:b['id'] for b in self.bodies}
        layout = model['explodedView']
        layout['groups'] = [g for g in layout['groups'] if g['name'] != CASE]
        model['documentId'] = str(NS)
        overrides = [dict(parameterId=uid(p),parameterName=p,bindings={},
                          formula=dict(text=f'{PARAMS[p]} mm',lengthUnit='mm'))
                     for p in ('grip_offset','handle_lift')]
        model['configurations'] = [
            dict(id=uid('config '+label), name=label,
                 overrides=overrides+[dict(parameterId=uid(SEAT),parameterName=SEAT,bindings={},
                     formula=dict(text=str(lid),lengthUnit='mm'))],
                 options=[dict(kind='component',target=uid('component '+CASE),value=state)])
            for label,state,lid in [('Ready','off',0),('Packed','on',0),('Closed','on',1)]]
        model['components'] = [dict(id=uid('component '+name),name=name) for name in ['Root',*self.groups]]
        model['parameterIdentities'] = {p:uid(p) for p in PARAMS}
        model['parameters'] = [dict(name=p,kind='length',formula=dict(text=f'{x} mm',lengthUnit='mm'))
                               for p,x in PARAMS.items()]
        model['parameterIdentities'][SEAT]=uid(SEAT)
        model['parameters'].append(dict(name=SEAT,kind='number',formula=dict(text='0',lengthUnit='mm')))
        model['shopDrawings'] = [dict(bodyId=ids['Dock shoe'],sectionAxis='x',sectionFraction=.5,
                                   centerMarks=True,isometricView=True,hiddenEdges=True)]
        return model


if __name__=='__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output',type=Path)
    args = parser.parse_args()
    rig = Forma()
    model = rig.construct()
    args.output.mkdir()
    (args.output/'manifest.json').write_text(json.dumps(model,ensure_ascii=False,separators=(',',':'),sort_keys=True)+'\n')
    print(len(rig.bodies)-len(rig.consumed),'solids,',len(rig.features),'features')
