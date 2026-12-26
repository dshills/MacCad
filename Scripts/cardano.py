#!/usr/bin/env python3
"""Generate the editable Cardano study into new .maccad folders."""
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

    def footplate(self,w,d,h=8):
        self.stage('Bench')
        base = self.pad('Foundation',0,0,0,h,w,d,8,INK)
        self.make(f'{self.number}-A')
        holes = []
        for s in (-1,1):
            for t in (-1,1):
                x,y=s*(w/2-13),t*(d/2-13)
                holes.append(self.disc(None,x,y,-1,h+1,2.25))
                self.disc('Isolating foot',x,y,-6,0,9,rubber,2.25)
                self.socket(x,y,h,3.8)
        self.cut(base,holes,'Drill four foot mounts Ø4.5')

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

        self.stage('Yaw boom',42,Y)
        self.drive('Pan',2,Z,PIVOT,(1,0,0))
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
        self.drive('Roll',3,Y,PIVOT,(0,1,0))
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
        self.drive('Tilt',4,X,PIVOT,(0,0,1))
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
        a = json.loads((EXAMPLES/'296 Argento Rangefinder.maccad'/'manifest.json').read_text())
        ids = [b['id'] for b in a['bodies']]
        self.joints[5]['bodies'].extend(ids)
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
    parser.add_argument('number',type=int,choices=[376])
    parser.add_argument('path',type=Path,help='Output package, must not exist yet')
    args=parser.parse_args()
    package=generate(args.number)
    args.path.mkdir(parents=True)
    (args.path/'manifest.json').write_text(json.dumps(package,ensure_ascii=False,separators=(',',':'))+'\n')
    print(args.number,len(package['features']),len(package['bodies']))
