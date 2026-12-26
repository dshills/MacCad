#!/usr/bin/env python3
"""Generate the six editable feedback-control studies into new .maccad folders."""
import argparse
from collections import Counter
import json
from math import cos, sin, pi, tan
from pathlib import Path
from maccad_mcp import EXAMPLES
from nautilus import X, Y, Z, uid, steel, chrome, gold, silver, black, rubber, angles
from officina import Shop
from falco import carbon, alloy, ti, graphite, glass, front, ice
from carrello import ORANGE, INK, MINT

TITLES = {371: 'Livella Leveling Platform', 372: 'Passo Linear Carriage',
          373: 'Mirino Camera Tracker', 374: 'Bilancia Balancing Arm',
          375: 'Quiete Isolation Bench', 376: 'Cardano'}
O = (0,0,0)
RED = 'rossoMetallic'
WHITE = 'pearlWhite'
JADE = dict(hex='#008284', metallic=.53, roughness=.28)
DUSK = dict(hex='#172735', metallic=.48, roughness=.32)
SAND = dict(hex='#FFA464', metallic=.12, roughness=.28)
PIVOT = (2,0,32)
# Equivalent winding parameters (SI). This is a torque-axis model, not a commutation model.
TORQUER = dict(resistance=2, inductance=.0018, ke=.19, inertia=.00008, drag=.00036, load=0)
GEARMOTOR = dict(resistance=4, inductance=.002, ke=.04, inertia=.00001, drag=.00002, load=0)


def regulator(p, i, d, target=0, steps=(), mode="position", limit=12):
    control = dict(mode=mode, target=target, kp=p, ki=i, kd=d, limitV=limit)
    if steps:
        control['targets'] = [dict(time=t, target=v) for t,v in steps]
    return control


def shaker(joint, amplitude, frequency, phase=90):
    return dict(baseJoint=joint, amplitude=amplitude, frequencyHz=frequency, phaseDegrees=phase)


class Mechanism(Shop):
    def __init__(self, number):
        super().__init__(number)
        self.labels = Counter()

    def feature(self, name, *args, **kw):
        self.labels[name] += 1
        if self.labels[name]>1:
            name = f'{name} · {self.labels[name]}'
        fid = super().feature(name,*args,**kw)
        self.features[-1]['componentId'] = uid('section '+self.group)
        return fid

    def make(self, code, material='Aluminum'):
        self.bodies[-1].update(procurement=dict(code=code,source='make',material=material))

    def machine(self, seconds, axes, **program):
        m = self.model()
        # Consumed cutter bodies stay in the editable feature history only.
        for joint in self.joints:
            joint['bodies'] = [bid for bid in joint['bodies'] if bid in self.live]
        m['compoundMotion']['experience'] = dict(seconds=seconds, axes=axes, **program)
        m['components'] = [dict(id=uid('section '+g),name=g) for g in self.steps]
        return m

    def compose(self, center, half, yaw=-63, pitch=26, **opts):
        self.view(TITLES[self.number].split()[0], center, half, yaw, pitch, **opts)
        self.view('Assembly', center, half*1.56, yaw, pitch, explodedPercent=100)
        self.view('Plan', center, half*1.25, -90, 84)

    def socket(self,x,y,z,r=2.5,axis=Z,direction=1):
        """Surface-mounted head and dark six-sided drive, normal points outward."""
        self.disc('Socket screw',x,y,*sorted((z,z+direction*r*.66)),r,steel,0,axis)
        self.poly('Hex drive',[(x+.53*r*cos(a),y+.53*r*sin(a)) for a in angles(6,pi/6)],
                  *sorted((z+direction*r*.66,z+direction*r*.69)),black,axis)

    def footplate(self,w,d,h=8,z=0):
        self.stage('Bench')
        base = self.pad('Foundation',0,0,z,z+h,w,d,8,INK)
        self.make(f'{self.number}-A')
        holes = []
        for s in (-1,1):
            for t in (-1,1):
                x,y=s*(w/2-13),t*(d/2-13)
                holes.append(self.disc(None,x,y,z-1,z+h+1,2.25))
                self.disc('Isolating foot',x,y,z-6,z,9,rubber,2.25)
                self.socket(x,y,z+h,3.8)
        return self.cut(base,holes,'Drill four foot mounts Ø4.5')

    def motor(self,u,v,face,axis,r=21,depth=22,side=1):
        """Circular stator. Inboard encoder pilot is the rotating attachment datum."""
        def band(name,a,b,radius,finish,inner=0):
            self.disc(name,u,v,*sorted((face+side*a,face+side*b)),radius,finish,inner,axis)
        k=depth/22
        for name,a,b,rad,c in [('Bearing land',0,2,.64,chrome),('Oil seal',2,3,.84,black),
                               ('Copper index',3,4,.95,ORANGE),('Encoder housing',4,6,1,alloy),
                               ('Motor can',6,18,1,ti),('Trim',18,19,1,ORANGE),
                               ('Cover',19,21,.98,graphite),('Insulator',21,22,.91,black)]:
            band(name,a*k,b*k,rad*r,c)
        for a in angles(32):
            self.disc('Cooling flute',u+.999*r*cos(a),v+.999*r*sin(a),
                      *sorted((face+side*7*k,face+side*17*k)),.018*r,graphite,0,axis)
        band('Rotor cover',depth,depth+1,.66*r,carbon)
        band('Witness ring',depth+1,depth+1.25,.54*r,ORANGE,.51*r)
        band('Bearing shield',depth+1,depth+1.5,.3*r,steel)
        band('Motor bore',depth+1.5,depth+1.7,.21*r,black)
        for a in angles(6,pi/6):
            self.socket(u+.79*r*cos(a),v+.79*r*sin(a),face+side*depth,r*.076,axis,side)

    def passo(self):
        base=self.footplate(246,102)
        self.cut(base,[self.disc(None,-100,0,-1,9,3)],'Clear Ø5 drive spindle')
        for s in (-1,1):
            x=s*100
            end=self.pad('Guide support',x,0,8,43,15,74,4,alloy)
            self.make('372-B')
            self.cut(end,[self.disc(None,y,28,x-9,x+9,4.05,axis=X) for y in (-26,26)]+[
                self.pad(None,x,0,7,37,20,32,3)],'Guide bores and drive window')
            for y in (-26,26):
                self.socket(x,y,43,3)
            self.disc('Guide',26*s,28,-107.5,107.5,4,chrome,0,X)
            self.disc('Drum spindle',x,0,8 if s>0 else 0,32,2.5,steel)
        self.disc('Motor pilot',-100,0,8,12,9,black,2.55)
        self.disc('Direct drive',-100,0,-32,0,13,ti)
        self.disc('Motor cap',-100,0,-35,-32,13,ORANGE)
        self.disc('Encoder',-100,0,-42,-35,11,black)
        for s in (-1,1):
            for t in (-1,1):
                x,y=111*s,38*t
                self.disc('Riser',x,y,-48,-6,8,steel)
                self.disc('Foot',x,y,-51,-48,10,rubber)
        self.pad('Gauge rail',0,-42,8,11,169,13,3,DUSK)
        for j in range(-40,41):
            self.pad('Scale',j*2,-42,11,11.24,.55,9 if j%5==0 else 4,.2,
                     ORANGE if j%5==0 else silver)
        for x in (-74,74):
            self.pad('End sensor',x,39,8,35,12,14,2,graphite)
            self.pad('Sensor window',x,39,35,36,6,7,1,ice)
        # The straight cable spans are tangent to the drum pitch envelopes.
        for sign in (-1,1):
            self.disc('Cord',sign*8,22,-100,100,.45,ORANGE,0,X)
            self.features[-2]['expressions'] = [dict(
                field=dict(stationCoordinate={'_0':j,'_1':1}),formula=dict(lengthUnit='mm',
                parameterBindings={'drum_diameter':uid('drum_diameter')},
                text='drum_diameter / '+str(sign*2))) for j in (1,2)]
        self.stage('Sled',42)
        self.drive('Travel',None,X,slide=True,ratios=(16*pi/360,0,0))
        for y in (-26,26):
            self.disc('Bushing',y,28,-18,18,8,steel,4.05,X)
            for x in (-19,19):
                self.disc('Seal',y,28,x-1,x+1,8,black,4.1,X)
        self.pad('Cable clamp',0,-8,19,36,10,6,1,black)
        sled=self.pad('Slide',0,0,36,43,44,74,4,JADE)
        self.make('372-C')
        self.cut(sled,[self.disc(None,x,y,35,44,2.25) for x in (-12,12) for y in (-12,12)],
                 'Drill platform pattern')
        self.poly('Vernier', [(-5,-37),(0,-44),(5,-37)],36,38,ORANGE)
        self.disc('Payload boss',0,0,43,46,11,ti,4)
        self.disc('Mount',0,0,46,49,8,ORANGE,4)
        for y in (-26,26):
            for x in (-15,15):
                self.socket(x,y,43,3)
        for k,x in enumerate((-100,100)):
            self.stage('Drive' if not k else 'Idler',31)
            self.drive(self.group,None,Z,(x,0,0),(1,0,0))
            body=self.disc('Pitch envelope',x,0,14,30,8,graphite)
            self.diameter('drum_diameter',16)
            self.cut(body,[self.disc(None,x,0,13,31,2.55)],'Drum bore Ø5.1')
            self.disc('Lower flange',x,0,12,14,11,alloy,2.55)
            self.disc('Upper flange',x,0,30,32,11,ORANGE,2.55)
            self.pad('Witness',x,6,32,32.5,1.4,6,.5,black)
            self.socket(x,0,32,3)
        self.compose((0,0,3),103,-65,27)
        self.view('Drive',(-95,0,12),58,-62,31)
        return self.machine(3,[dict(joint=0,lower=-68,upper=68,start=-54,inertia=.42,
            motor=GEARMOTOR,travel=16*pi,volts=0,friction=.45,damping=2.2,proximity=15,
            control=regulator(.125,.08,.0026,54))],
            followers=[dict(joint=j,driver=0,gain=360/(16*pi)) for j in [1,2]])

    def livella(self):
        self.drive('Bench roll',None,Y,(0,0,76))
        self.drive('Bench pitch',0,X,(0,0,76))
        self.footplate(258,178)
        for s in (-1,1):
            x=s*111
            p=self.pad('Upright',x,0,8,97,12,52,4,ti)
            self.make('371-B')
            self.cut(p,[self.disc(None,0,76,x-7,x+7,5.1,axis=X),
                        self.pad(None,0,36,x-7,x+7,26,30,5,axis=X)],'Drill pivot and relieve stand')
            self.pad('Foot flange',x,0,8,14,23,76,4,steel)
            for y in (-32,32):
                self.socket(x,y,14,3)
            self.disc('Journal',0,76,*sorted((s*96,x+s*8)),5,steel,0,X)
        self.motor(0,76,117,X)
        self.disc('End cap',0,76,-123,-117,11,ORANGE,5,X)
        self.drive('Pitch',1,X,(0,0,76),(1,0,0))
        self.stage('Outer trunnion',35)
        frame=self.pad('Cross frame',0,0,68,84,192,144,11,JADE)
        self.make('371-C')
        self.cut(frame,[self.pad(None,0,0,64,87,168,116,9),
                        self.disc(None,0,76,-75,75,5.1,axis=Y)],'Mill through window and roll pivot')
        self.motor(0,76,72,Y,18,19)
        self.disc('End flange',0,76,-76,-72,10,ORANGE,5,Y)
        for s in (-1,1):
            self.disc('Journal',0,76,*sorted((s*48,s*76)),5,chrome,0,Y)
            for t in (-1,1):
                self.socket(88*s,59*t,84,2.7)
        self.drive('Roll',2,Y,(0,0,76),(0,1,0))
        self.stage('Leveling tray',72)
        plate=self.pad('Tooling plate',0,0,69,83,144,96,6,alloy)
        self.make('371-D')
        self.cut(plate,[self.disc(None,x,y,68,84,2.25) for x in range(-60,61,20) for y in (-30,-10,10,30)],
                 'Drill Ø4.5 tooling matrix')
        self.disc('Level cup',0,0,83,86,16,black)
        self.disc('Vial',0,0,86,87,14,JADE)
        self.disc('Center ring',0,0,87,87.4,9,WHITE,8)
        self.disc('IMU datum',0,0,87,87.4,4,ice)
        for s in (-1,1):
            self.pad('Datum strip',0,s*42,83,83.3,112,2,.8,ORANGE)
        self.compose((0,0,51),134,-58,30)
        return self.machine(6,[dict(joint=j,lower=-20,upper=20,inertia=m,travel=360,
            motor=TORQUER,volts=0,damping=.01,proximity=3,control=regulator(1.45,.18,.06),
            disturbance=shaker(3-j,a,f)) for j,m,a,f in [(2,.0055,9,.55),(3,.003,12,.37)]])

    def mirino(self):
        self.footplate(148,122,z=-60)
        self.disc('Pedestal',0,0,-52,-43,41,ti)
        self.motor(0,0,-19,Z,25,24,-1)
        for a in angles(8,pi/8):
            self.socket(33*cos(a),33*sin(a),-43,3.2)
        self.disc('Pan reference',0,0,-31,-27,38,JADE,26)
        self.disc('Riser',0,0,-43,-31,32,steel,26)
        for j in range(-18,19):
            a=j*pi/36
            self.pad('Azimuth tick',34*sin(a),-34*cos(a),-27,-26.6,1.15,6 if j%3==0 else 3,.4,
                     ORANGE if j==0 else WHITE,Z,a)
        self.drive('Pan',None,Z,O,(1,0,0))
        self.stage('Azimuth',49)
        self.disc('Pan pilot',0,0,-19,-14,20,steel)
        self.poly('Pan witness',[(-5,-16),(0,-35),(5,-16)],-16,-14,ORANGE)
        yoke=self.pad('Fork',0,0,-14,-6,128,30,6,INK)
        self.make('373-B')
        self.cut(yoke,[self.disc(None,x,y,-15,-5,1.7) for x in (-10,10) for y in (-9,9)],'M3 flange pattern')
        for x in (-10,10):
            for y in (-9,9):
                self.socket(x,y,-6)
        for sign in (-1,1):
            x=55*sign
            part=self.pad('Cheek',x,0,-6,48,10,30,3,alloy)
            self.make('373-C')
            self.cut(part,[self.disc(None,0,32,x-6,x+6,4.05,axis=X)],'Drill trunnion')
            self.pad('Locator',x,-15,0,37,4,1,.45,ORANGE)
        self.motor(0,32,60,X,17,21)
        self.disc('Retainer',0,32,-64,-60,10,steel,4.05,X)
        self.drive('Tilt',0,X,(0,0,32),(0,1,0))
        self.stage('Camera',92)
        for sign in (-1,1):
            self.disc('Trunnion',0,32,*sorted((sign*40,sign*64)),4,chrome,0,X)
            self.disc('Shoulder',0,32,*sorted((sign*40,sign*47)),8,ti,4,X)
        self.pad('Vision body',0,0,7,57,80,39,8,graphite)
        self.pad('Faceplate',0,32,-22,-19.5,70,43,6,JADE,Y)
        for x in (-30,30):
            for z in (16,48):
                self.socket(x,z,-22,2,Y,-1)
        for y,top,r,c in [(-24,-22,19,alloy),(-34,-24,18,black),(-36,-34,18,ORANGE),
                          (-42,-36,18,ti),(-44,-42,17,black),(-44.3,-44,14,glass),
                          (-44.5,-44.3,11,JADE),(-44.7,-44.5,8,glass)]:
            self.disc('Optical cell',2,32,y,top,r,c,0,Y)
        for a in angles(36):
            self.disc('Focus flute',2+18*cos(a),32+18*sin(a),-33,-25,.45,steel,0,Y)
        self.disc('Tally lamp',-24,32,-24,-22,3,RED,0,Y)
        self.pad('Shutter',21,0,57,60,14,9,4,ORANGE)
        self.pad('Rear display',0,32,19.5,21,64,39,4,glass,Y)
        self.joint=None
        self.chart()
        self.compose((0,0,-1),102,-67,17)
        self.view('Lens',(2,-1300,32),tan(pi/10)*1206,90,0,focalLengthMM=37,showsGroundShadow=False)
        return self.machine(6,[
            dict(joint=0,lower=-45,upper=45,start=-16,inertia=.0025,motor=TORQUER,
                 travel=360,damping=.008,volts=0,proximity=8,
                 control=regulator(.022,.24,0,12,[(2.7,-12),(5.4,0)],'velocity')),
            dict(joint=1,lower=-15,upper=15,travel=360,volts=0,inertia=.0004,motor=TORQUER,
                 damping=.005,proximity=3,control=regulator(.46,.1,.011,0,[(1,7),(3,-6),(5,0)]))],
            cameraJoint=1)

    def bilancia(self):
        self.footplate(288,106)
        self.pad('Spine',0,0,8,15,91,86,9,JADE)
        for sign in (-1,1):
            y=sign*29
            bracket=self.pad('Bridge',0,y,15,100,48,10,4,ti)
            self.make('374-B')
            self.cut(bracket,[self.disc(None,0,79,y-6,y+6,5.1,axis=Y),
                              self.pad(None,0,42,y-6,y+6,29,34,8,axis=Y)],'Pivot and relief')
            for x in (-33,33):
                self.socket(x,y,15,3.5)
        self.motor(0,79,34,Y,22,24)
        self.disc('Angle scale',0,79,-38,-34,30,black,5.2,Y)
        for j in range(-12,13):
            a=j*pi/72
            self.pad('Arc graduation',26*sin(a),79+26*cos(a),-38.5,-38,.85,7 if j%4==0 else 3,.3,
                     ice if j else ORANGE,Y,-a)
        self.stage('Balance',55,front)
        self.drive('Balance',None,Y,(0,0,79),ratios=(1,0,0))
        self.disc('Spindle',0,79,-42,34,5,chrome,0,Y)
        self.disc('Carrier',0,79,-21,21,17,JADE,5,Y)
        self.poly('Pointer',[(-4,79),(0,108),(4,79)],-41,-39,ORANGE,Y)
        self.disc('Indicator boss',0,79,-44,-41,8,steel,0,Y)
        self.socket(0,79,-44,3,Y,-1)
        for sign in (-1,1):
            arm=self.pad('Slotted arm',sign*74,0,75,83,116,24,4,alloy)
            self.make('374-C')
            self.cut(arm,[self.pad(None,sign*76,0,74,84,94,6.5,3)],'Weight adjustment')
            for i in range(19):
                self.pad('Index',sign*(30+5*i),-8,83,83.25,.6,6 if i%4==0 else 3,.26,black)
            x=sign*98
            self.disc('Trim screw',x,0,66,108,3,steel)
            self.disc('Clamp nut',x,0,66,75,7,black,3)
            for i in range(3):
                self.disc('Trim weight',x,0,83+i*7,90+i*7,16,ORANGE if sign==1 else gold,3.15)
                self.disc('Knurl band',x,0,85+i*7,88+i*7,16.3,steel,16)
            self.disc('Top nut',x,0,104,109,8,black,3)
            self.socket(x,0,109,4)
        self.compose((0,0,51),106,-69,24)
        self.view('Scale',(0,0,77),60,-90,8)
        return self.machine(5,[dict(joint=0,lower=-26,upper=26,inertia=.007,damping=.009,
            travel=360,motor=TORQUER,volts=0,proximity=4,control=regulator(.82,3,.053),
            disturbance=dict(force=.14,payload=.0014,startTime=1,endTime=3.5))])

    def quiete(self):
        self.drive('Shaker',None,Z,slide=True)
        self.footplate(210,154)
        self.pad('Exciter',0,0,8,23,73,63,9,INK)
        self.disc('Witness',0,0,23,27,24,ORANGE)
        for x in (-76,76):
            for y in (-48,48):
                self.disc('Guide boss',x,y,8,14,13,alloy)
                self.disc('Guide',x,y,14,102,4,chrome)
                self.disc('Stop',x,y,102,107,8,ORANGE)
                self.socket(x,y,107,3)
                # The installed spring at equilibrium. Sleeve conceals end travel.
                path=[(x+9*cos(j*2*pi/7),y+9*sin(j*2*pi/7),14+46*j/56) for j in range(57)]
                self.loft('Isolation spring',path,.877,ORANGE)
        self.drive('Mass',0,Z,slide=True,ratios=(.035,0,0))
        self.stage('Isolated payload',55)
        plate=self.pad('Suspension deck',0,0,60,70,180,124,9,JADE)
        self.make('375-B')
        self.cut(plate,[self.disc(None,x,y,59,71,6.05) for x in (-76,76) for y in (-48,48)]
                        +[self.disc(None,x,y,59,71,2.25) for x in (-38,38) for y in (-28,28)],
                 'Drill four sleeves and payload fasteners')
        for x in (-76,76):
            for y in (-48,48):
                self.disc('Sleeve',x,y,51,73,6,steel,4.1)
                self.disc('Seat',x,y,51,60,12.5,black,10.6)
                self.disc('Lock',x,y,70,73,11,alloy,6)
        self.pad('Mass block',0,0,70,86,98,76,7,ti)
        self.pad('Sensor',0,0,86,90,65,55,5,carbon)
        for x in (-38,38):
            for y in (-28,28):
                self.socket(x,y,86,3.5)
        for j in range(15):
            h=3+22*abs(cos(j*pi/4))/(1+j/5)
            self.pad('Amplitude',-21+3*j,0,90,90.25,1.5,h,.5,ice)
        self.compose((0,0,52),111,-64,20)
        return self.machine(4,[dict(joint=1,lower=-12,upper=12,inertia=1,spring=500,neutral=19.62,
            damping=5,proximity=2,disturbance=shaker(0,1.5,8))],gravity=-9.81)

    def gimbal(self):
        """Pitch, roll and yaw of the operator. Inverse Z/Y/X stages share the lens center."""
        self.drive('Platform pitch',None,X,PIVOT)
        self.drive('Base roll',0,Y,PIVOT)
        self.drive('Base yaw',1,Z,PIVOT)
        self.stage('Power grip',70,(0,0,-1))
        for z,t,r,c in [(-276,-270,22,black),(-270,-268,22,ORANGE),(-268,-260,23,ti),
                        (-260,-156,21,rubber),(-156,-152,22,black),(-152,-149,22,ORANGE),
                        (-149,-143,22,alloy)]:
            self.disc('Battery handle',2,0,z,t,r,c)
        for j in range(19):
            self.disc('Grip rib',2,0,-257+j*5.25,-255+j*5.25,21.55,graphite,21)
        self.pad('Battery sled',2,-20,-256,-159,17,5,2,black)
        self.pad('Latch',2,-23,-253,-236,13,2,.9,ORANGE)
        for j in range(4):
            self.pad('Fuel gauge',2,-22.6,-178+j*4,-176+j*4,9,.7,.24,ice if j!=3 else steel)
        self.stage('Hand controls',0)
        self.pad('Power head',2,0,-143,-78,57,51,13,INK)
        self.pad('Front bezel',2,-114,-28,-25.5,46,49,7,alloy,Y)
        self.pad('Control inset',2,-114,-29,-28,44,47,6,black,Y)
        self.pad('Display',2,-103,-29.3,-29,36,16,2,glass,Y)
        for j,h in enumerate((2,3,4,5,8,10,9,7,4,3,4,5,6)):
            self.pad('Horizon trace',-12+1.55*j,-107+h/2,-29.6,-29.3,.9,h,.35,ice,Y)
        for j in range(4):
            self.pad('Signal bars',10+1.9*j,-105+j,-29.6,-29.3,1.2,3+j*2,.3,MINT,Y)
        for j,(r,c) in enumerate(((7,black),(6,ORANGE),(5,rubber))):
            self.disc('Thumb wheel',-7,-123,-32-1.5*j,-29-1.5*j,r,c,0,Y)
        for j in range(2):
            self.disc('Command key',12,-118-j*11,-31,-29,4,steel,0,Y)
            self.disc('Button',12,-118-j*11,-32,-31,3,RED if not j else black,0,Y)
        self.pad('Safety catch',2,26,-123,-104,14,9,4,ORANGE)
        self.stage('Outriggers',38,front)
        # Two off-axis carbon tubes sit above/below a central wiring channel.
        for s in [-1,1]:
            for z in (-124,-104):
                self.disc('Carbon outrigger',0,z,*sorted((2+28.5*s,2+153*s)),7,carbon,5,X)
                for a,b,c in [(28.5,40,black),(40,42,ORANGE),(136,138,ORANGE),(138,151,steel)]:
                    self.disc('Tube ferrule',0,z,*sorted((2+a*s,2+b*s)),9,c,7,X)
            self.pad('Internal cable duct',2+s*90,0,-117,-111,124,8,3,black)
            x=2+165*s
            self.pad('Grip socket',x,0,-135,-92,34,39,9,ti)
            self.disc('Grip flange',x,0,-92,-87,19,alloy)
            self.disc('Trim',x,0,-87,-84,19,ORANGE)
            self.disc('Rubber grip',x,0,-84,23,17,rubber)
            for a in angles(24):
                self.disc('Grip flute',x+16.9*cos(a),16.9*sin(a),-78,17,.65,graphite)
            for z,c,r,h in [(23,black,18,3),(26,ORANGE,18,2),(28,ti,18,6),(34,steel,14,1),(35,carbon,12,1)]:
                self.disc('End cap',x,0,z,z+h,r,c)
            for z in (-124,-104):
                self.socket(x,z,-19.5,3,Y,-1)
            self.disc('Trigger bezel',x,-7,36,38,4.5,black)
            self.disc('Trigger',x,-7,38,40,3.75,ORANGE if s==1 else RED)
        self.stage('Yaw stator',24,(0,0,-1))
        self.motor(2,0,-48,Z,26,30,-1)

        tilt=self.remote_head(2)
        self.joint=None
        self.chart()
        self.compose((2,4,-84),218,-57,19,exposure=.65)
        self.view('Gimbal',(10,9,18),101,-54,19,exposure=.4)
        self.view('Instruments',(24,2,-134),99,-82,24,exposure=.58)
        self.view('Lens',(2,-1300,32),tan(pi/10)*1206,90,0,focalLengthMM=37,showsGroundShadow=False)
        self.view('Suspension',(2,53,0),119,30,32,exposure=.41)
        axes = [dict(joint=j,lower=-25,upper=25,inertia=mass,damping=.013,travel=360,volts=0,
                     motor=TORQUER,control=regulator(kp,.44,kd),proximity=3,
                     disturbance=shaker(5-j,amp,freq))
                for j,mass,kp,kd,amp,freq in [(3,.016,3.4,.16,12,.48),(4,.0095,2.7,.115,10,.76),(5,.0048,2.2,.077,7,.94)]]
        m = self.machine(8,axes,cameraJoint=5)
        return self.include_argento(m,tilt)

    def remote_head(self, parent):
        self.stage('Yaw boom',42,Y)
        pan=self.drive('Pan',parent,Z,PIVOT,(1,0,0))
        self.disc('Driven plate',2,0,-48,-42,24,black)
        self.pad('Pan slide',2,47,-42,-34,42,132,9,ti)
        for x in (-12,16):
            self.pad('Slide rail',x,48,-34,-32,4,90,1.8,steel)
            for y in (8,80):
                self.socket(x,y,-32,2)
        self.pad('Battery bus',2,50,-34,-31,13,88,4,carbon)
        self.pad('Boom clamp',2,103,-34,-21,41,30,7,INK)
        for s in (-1,1):
            self.disc('Upright',2+s*12,103,-21,3,7,carbon,5)
            self.disc('Clamp ring',2+s*12,103,-21,-18,8,ORANGE,7)
        saddle=self.pad('Roll saddle',2,100,3,31,55,18,5,alloy)
        self.cut(saddle,[self.disc(None,2,32,89,111,25,axis=Y)],'Saddle to match Ø50 housing')
        for x in (-20,24):
            self.socket(x,11,109,2.2,Y)
        self.motor(2,32,79,Y,25,31)

        self.stage('Roll bridge',66,X)
        roll=self.drive('Roll',pan,Y,PIVOT,(0,1,0))
        self.disc('Roll coupling',2,32,74,79,19,black,0,Y)
        bridge=self.pad('Roll slide',46,32,62,74,130,35,9,graphite,Y)
        self.cut(bridge,[self.pad(None,53,32,61,76,63,22,6,axis=Y)],'Bridge lightening pocket')
        for z in [26,38]:
            self.disc('Armature',68,z,21.5,84.5,3.1,carbon,0,X)
        for x in (15,94):
            self.socket(x,32,74,3.4,Y)
        for z in [18,46]:
            self.pad('Trim line',52,z,74,74.3,61,1,.4,ORANGE,Y)
        for j in range(17):
            self.pad('Balance tick',15+j*4,45,61.6,62,.48,5 if j%4==0 else 2,.2,ORANGE if j==8 else silver,Y)
        self.pad('Pitch collar',99,53,11,53,29,21,6,ti)
        for z in (21,43):
            self.disc('Tilt wand',99,z,18,42.5,7.5,carbon,5,Y)
            self.disc('Wand collar',99,z,40,42.5,8.5,ORANGE,7.5,Y)
        self.motor(0,32,84,X,26,30)
        self.stage('Tilt tray',58,(0,0,-1))
        tilt=self.drive('Tilt',roll,X,PIVOT,(0,0,1))
        self.disc('Tilt spindle',0,32,81,84,18,alloy,0,X)
        self.pad('Balance cheek',77,0,-19,46,8,35,3,ti)
        self.pad('Tilt datum',77,-17.5,-10,40,5,1,.45,ORANGE)
        self.pad('Balance tray',6,0,-19,-12,134,48,7,ti)
        self.pad('Safety dovetail',1,0,-12,-7,102,43,3,ORANGE)
        self.pad('Removable shoe',1,0,-7,-1,98,35,3,black)
        self.pad('Cork pad',1,0,-1,0,94,34,2,rubber)
        for j in range(-11,12):
            self.pad('Lateral scale',1+4*j,-11,-21.9,-21.5,.45,3 if j%5==0 else 1.4,.15,black,Y)
        for x in [-54,64]:
            self.disc('Slide release',x,-15,-27,-24,4,black,0,Y)
        self.disc('Clamp shaft',-14,-8,60,76,4,steel,0,X)
        self.disc('Knob',62,-8,-31,-22,7,black,0,Y)
        self.disc('Lock',62,-8,-32,-31,5,ORANGE,0,Y)
        self.pad('Inertial package',-52,9,-27,-19,17,22,3,JADE)
        self.pad('Gyroscope',-52,9,-29,-27,9,9,1,black)
        self.loft('Flex lead',[(-44,9,-23),(-30,16,-23),(26,16,-23),(57,16,-23),(70,13,-22),(76,12,-17)],3.2,black)
        return tilt

    def include_argento(self, m, tilt):
        a = json.loads((EXAMPLES/'296 Argento Rangefinder.maccad'/'manifest.json').read_text())
        ids = [b['id'] for b in a['bodies']]
        self.joints[tilt]['bodies'].extend(ids)
        m['explodedView']['groups'].insert(0,dict(id=uid('Camera'),name='Argento',direction=Z,distance=132,bodyIds=ids))
        for key in ['bodies','features','parameters','components']:
            m[key].extend(a[key])
        m['parameterIdentities'].update(a['parameterIdentities'])
        return m

    def chart(self):
        """A freestanding optical target, viewed from the positive Y side."""
        self.stage('Horizon target')
        self.pad('Backdrop',2,32,-1312,-1300,2070,1190,37,DUSK,Y)
        self.disc('Solar disk',-197,147,-1300,-1298,104,ORANGE,0,Y)
        for j in range(7):
            self.pad('Light band',-197,60+14*j,-1298,-1297,214,9-j,1.4,DUSK,Y)
        for i,(color,pts) in enumerate([
            (JADE,[(-920,85),(-609,140),(-407,254),(-362,193),(-275,143),(-220,57),
                   (-32,90),(90,149),(131,139),(248,253),(295,225),(418,305),(515,179),(680,236),(920,61)]),
            (INK,[(-920,46),(-595,90),(-415,176),(-367,103),(-270,79),(-177,30),
                  (84,69),(236,112),(336,173),(405,143),(531,204),(703,55),(920,38)])]):
            self.poly('Mountain',[(-920,0),*pts,(920,0)],-1297+i,-1296+i,color,Y)
        self.pad('Waterline',0,0,-1295,-1293,1880,6,2,ice,Y)
        for j in range(25):
            self.pad('Wave',-197+46*cos(8*j),-17-8*j,-1300,-1298,39+68*(1+cos(13*j)),4,1.9,
                     SAND if j%4==0 else ORANGE,Y)
        for j in range(66):
            x=679*cos(23*j)
            if abs(x+197)>140:
                self.pad('Reflection',x,-10-7*(j%31),-1300,-1298,35+27*cos(j),3,1.3,JADE,Y)
        for k in (-1,1):
            x=475*k
            self.pad('Registration datum',x,32,-1294,-1290,2.8,562,1,WHITE,Y)
            for i in range(-9,10):
                self.pad('Level tick',x,32+i*30,-1290,-1288,41 if i%3==0 else 18,3,1,WHITE,Y)
        for r,c in [(54,WHITE),(42,ORANGE),(30,WHITE),(18,ORANGE)]:
            self.disc('Sight',2,32,-1294,-1291,r,c,r-4,Y)
        self.pad('Sight datum',2,32,-1291,-1289,167,4,1,WHITE,Y)
        self.pad('Sight datum',2,32,-1291,-1289,4,167,1,WHITE,Y)
        for k in (-1,1):
            self.pad('Target leg',650*k,-613,-1330,-1312,55,258,9,black,Y)
            self.pad('Stand',650*k,-1310,-750,-742,156,220,14,steel)


def generate(number):
    rig = Mechanism(number)
    return getattr(rig,"gimbal" if number==376 else TITLES[number].split()[0].lower())()


if __name__=='__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('number',type=int,choices=TITLES)
    parser.add_argument('path',type=Path,help='Output package, must not exist yet')
    args=parser.parse_args()
    package=generate(args.number)
    args.path.mkdir(parents=True)
    (args.path/'manifest.json').write_text(json.dumps(package,ensure_ascii=False,separators=(',',':'))+'\n')
    print(args.number,len(package['features']),len(package['bodies']))
