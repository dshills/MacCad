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
        self.plate('Lower rail', (172,38,7), -8,-1, ALLOY, bevel=.48)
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

    def cage(self):
        for s in [-1,1]:
            self.group_at(f'Side rail {s}', (s,0,0), 25)
            # A gap around both original strap eyes lets the camera slide in.
            x = s*82
            self.rect(f'Return rail {s}', (x,0),8,34,3,-1,95,ALLOY,True,.3)
            for z in (11,25,39,53,67,81):
                self.rect(f'Guide {s}.{z}', (x,z),4.5,9,2.2,-17.17,-17,ink)
                self.disk(f'Guide pin {s}.{z}', (x,z+1.6),-17.35,1.45,steel,d=.18)
            self.screw(f'Foot {s}', (x,3), -17,1.85)
            self.screw(f'Cap {s}', (x,90), -17,1.85)
        self.group_at('Cage crown', Z, 31)
        rail = self.plate('Cold shoe bridge', (172,38,7), 95,102,ALLOY, bevel=.45)
        for s in [-1,1]:
            self.window(rail, (43*s,0), 56,24,6,94,104,True)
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

    def side_grip(self):
        self.group_at('Walnut side grip', X, 68)
        self.ring('Rosette shoulder',86,90,13,black,axis=X,base=(0,0,44))
        self.ring('Rosette index',90,91.2,12.5,EMBER,axis=X,base=(0,0,44))
        first = len(self.features)
        self.ring('Extension tube',91.2,95,11,ALLOY,axis=X,base=(0,0,44))
        self.translate(first,0,'grip_offset',fixed=91.2)
        first = len(self.features)
        self.rect('Grip dovetail', (98,0),6,23,2.5,7,79,ALLOY,True)
        self.rect('Grip tang', (112,-7),22,42,8,7,12,ALLOY,True)
        self.rect('Grip head', (112,-7),22,42,8,74,79,ALLOY,True)
        x, y = 117,-7
        for i,(a,b,material) in enumerate([(12,13,EMBER),(13,15,rubber),(71,73,rubber),(73,74,EMBER)]):
            self.ring(f'Side grip band {i}',a,b,20.5,material,base=(x,y,0),
                      profile='ellipse',height=30,up=Y)
        # Sculpted front and flatter thumb side. Keep the inboard edge above X=101.
        controls = [dict(fraction=t,scale=h,heightScale=w,offset=[v,-u],twistDegrees=0)
                    for t,w,h,u,v in [(.06,1.04,1.06,1,-1),(.22,.96,.92,1,0),
                                      (.45,1.03,1.13,2,-2.4),(.75,.90,.94,.4,1),
                                      (.93,1,1,1,-.75)]]
        self.ring('Walnut palm swell',15,71,20.5,'pianoWalnut',base=(x,y,0),
                  profile='ellipse',height=30,up=Y,controls=controls)
        self.ring('Grip trigger rim',79,81.5,7,black,base=(112,-16,0))
        self.ring('Grip trigger',81.5,83,5.6,EMBER,base=(112,-16,0),endScale=.82)
        for j in range(6):
            self.rect(f'Thumb rib {j}',(112,-3+j*2.3),14,1.5,.72,79,80,rubber,True)
        for i,z in enumerate([10,76]):
            self.screw(f'Grip stop {i}',(112,z),-28,1.7)
        self.translate(first,0,'grip_offset')

    def handle(self):
        self.group_at('Carry handle', Z, 88)
        self.rect('Handle plinth',(0,0),16,30,4,102,107,black,True,.5)
        self.rect('Neck trim',(0,0),14,26,3,107,108.5,EMBER,True)
        # Forged neck, overhanging the lens. Handle axis is parallel to Y.
        first = len(self.features)
        self.rect('Neck',(0,0),14,24,3,108.5,134,ALLOY,True)
        self.translate(first,2,'handle_lift',fixed=108.5)
        self.disk('Bridge bush',(0,120),-12.8,5.4,black,3.6,d=.8)
        self.disk('Bridge plug',(0,120),-12.5,3.6,ink,d=.5)
        first = len(self.features)
        self.rect('Handle spine',(0,2),18,118,6,134,147,ALLOY,True,.7)
        for s in (-1,1):
            for i in range(7):
                y=2+(i+1)*7.1*s
                self.ring(f'Grip bushing {i}.{s}',147,147.31,2.62,TITAN,1.83,base=(0,y,0))
                self.ring(f'Grip hole {i}.{s}',147,147.18,1.83,ink,base=(0,y,0))
            self.rect(f'Handle cheek {s}',(s*10.6,2),3.2,108,1.5,134.25,146.5,'walnut',True,.25)
            for i,y in enumerate((-42,2,46)):
                self.ring(f'Handle rivet {s}.{i}',12.2,12.7,2.1,steel,axis=(s,0,0),base=(0,y,140))
                self.ring(f'Rivet drive {s}.{i}',12.7,12.8,1.1,ink,axis=(s,0,0),base=(0,y,140))
        for j,y in enumerate([-40,-22,22,40]):
            self.rect(f'Finger pad {j}',(0,y),16,16,4,131.5,134,rubber,True,.48)
        self.screw('Handle nose',(0,140),-57,3.6)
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
        for i in range(10):
            self.rect(f'Heat rib {i}',(-98,144+5.5*i),97,2,.9,11,13,oxide)
        self.screen()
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

    def travel_case(self):
        # An open case in its own optional component. Lid and tray sidewalls have
        # equal height so the lid clears the extended lens when latched.
        self.fixed(CASE)
        first = len(self.features)
        center = (-14,96)
        def tray(title,p,finish,start):
            body = len(self.bodies)
            self.rect(title,p,342,270,18,start,80,finish)
            self.window(body,p,330,258,12,start-1,74)
            edge = len(self.bodies)
            self.rect(title+' lip',p,343,271,18.5,start-2,start,black)
            self.window(edge,p,329,257,11.5,start-3,start+1)
            rim = len(self.bodies)
            self.rect(title+' seal',p,340,268,17,start-2.8,start-2,EMBER)
            self.window(rim,p,332,260,13,start-3,start-1)
        tray('Field tray', center, ALLOY, 0)
        foam = dict(hex='#20282D', metallic=.04, roughness=.86, texture='textured')
        insert = len(self.bodies)
        self.rect('Fitted insert',center,329,257,11.5,2,74,foam)
        # Separate depths avoid an unnecessarily deep, loose pocket. Hand
        # scallops at both ends allow the assembly to lift along the lens axis.
        pockets = [
            ((0,47),177,116,5,28), ((0,-11),80,12,2,22),
            ((0,123),36,59,6,65), ((110,45),54,86,5,26),
            ((-103,46),47,80,5,24), ((-129,92),57,59,9,12),
            ((-98,104),58,79,6,14), ((-98,170),128,83,9,20),
            ((-120,135),35,40,6,51), ((66,-7),30,26,9,23)]
        for p,w,h,r,d in pockets:
            self.window(insert,p,w,h,r,0,d)
        # Lift-off lid, shown face up alongside the tray.
        tray('Lid', (339,96),ALLOY,0)
        self.rect('Lid pad',(339,96),329,257,11.5,68,74,foam)
        for i in range(12):
            self.rect(f'Foam rib {i}',(192+i*26.6,96),23,242,10,62,68,foam,bevel=1.6)
        for i,x in enumerate((-123,95,230,448)):
            for j,z in enumerate((-39,231)):
                side = -1 if not j else 1
                self.rect(f'Catch {i}.{j}',(x,24),34,29,4,min(z,z+side*4),max(z,z+side*4),black,True)
                self.rect(f'Lever {i}.{j}',(x,26),21,23,2,min(z+side*4,z+side*7),max(z+side*4,z+side*7),EMBER,True)
        for i,x in enumerate((-66,38)):
            self.rect(f'Lug {i}',(x,31),15,23,5,231,251,black,True)
        # Set a flush tally in the empty patch between the monitor and grip.
        self.rect('Case plaque',(86,171),97,26,4,0,2,ALLOY)
        self.rect('Case signal',(50,171),11,16,2,-.65,0,EMBER)
        glyphs = [
            [(0,0),(0,13),(10,13),(10,11),(2,11),(2,7.6),(8,7.6),(8,5.6),(2,5.6),(2,0)],
            [(4.8,0),(2,0),(0,2),(0,11),(2,13),(8,13),(10,11),(10,2),(8,0),
             (5.2,0),(5.2,2),(7,2),(8,3),(8,10),(7,11),(3,11),(2,10),(2,3),(3,2),(4.8,2)],
            [(0,0),(0,13),(8,13),(10,11),(10,7),(7,5.5),(10,0),(7.7,0),(4.4,6),
             (2.6,6),(2.6,8),(7,8),(8,9),(8,10),(7,11),(2,11),(2,0)],
            [(0,0),(0,13),(2,13),(5,6),(8,13),(10,13),(10,0),(8,0),(8,8),(5,2),(2,8),(2,0)],
            [(0,0),(4,13),(6,13),(10,0),(8,0),(7,3),(4.3,3),(4.3,5),(6.4,5),(5,9.8),(2,0)]]
        for letter,offset,poly in zip('FORMA',range(61,130,14),glyphs):
            self.poly('Badge '+letter,[(offset+x,164.5+z) for x,z in poly],-.5,0,ivory)
        self.ring('Carry bar',-58.5,30.5,7.5,rubber,axis=X,base=(0,31,243))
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
        return [view('Forma',[-9,-12,95],139,-64,17),
                view('Dock',[0,0,-10],40,-68,-63),
                view('Walnut',[85,-8,44],60,-36,21),
                view('Tilt',[-109,0,125],92,-134,22),
                view('Carry',[-12,0,113],81,-35,46),
                view('Monitor',[-96,0,143],76,-81,7),
                view('In transit',[161,28,102],237,-73,17),
                view('Service',[-20,0,105],210,-52,26,explodedPercent=100)]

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
            dict(id=uid('config '+label), name=label, overrides=overrides,
                 options=[dict(kind='component',target=uid('component '+CASE),value=state)])
            for label,state in [('Ready','off'),('Packed','on')]]
        model['components'] = [dict(id=uid('component '+name),name=name) for name in ['Root',*self.groups]]
        model['parameterIdentities'] = {p:uid(p) for p in PARAMS}
        model['parameters'] = [dict(name=p,kind='length',formula=dict(text=f'{x} mm',lengthUnit='mm'))
                               for p,x in PARAMS.items()]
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
