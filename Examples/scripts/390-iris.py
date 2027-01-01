# LAB / 04    Six sectors with eccentric pivots and radial follower slots.
# Hood diameter refers to a cylindrical barrel OD, not filter thread size.
from maccad import *

title("Iris Lens Cap")
gap=parameter("hoodGap",.35,.10,.80,.05,label="Barrel radial gap (mm)")
barrel=parameter("barrel",58,54,63,.5,label="Barrel outside diameter (mm)")
opened=parameter("opened",12,0,18,1,label="Initial leaf angle (degrees)")
teal=color("#128F92",.31,.32)
jade=color("#34CCB9",.20,.25)
navy=color("#112743",.28,.33)
bronze=color("#DF9953",.40,.29)
cream=color("#F6EBCC",.16,.29)
group("Slip collar",distance=22,direction=(0,0,-1))
collar=Cylinder(69,10,bore=barrel+gap*2,center=(0,0,-5),name="Filter seat",material=navy)
collar.holes(BoltCircle(24,70),3)
group("Bearing plate")
seat=Cylinder(125,4,bore=48,center=(0,0,2),name="Bearing plate",material=navy)
seat.join(Cylinder(125,7.3,bore=113,center=(0,0,6.65),name="Guide lip"))
def pivot(i):
    a=i*tau/6
    return Cylinder(4,4,center=(35*cos(a)-14*sin(a),35*sin(a)+14*cos(a),4.5),name="Pivot")

seat.join(pivot(0),pivot(1),pivot(2),pivot(3),pivot(4),pivot(5))
def pilot(i):
    a=i*tau/6
    return Cylinder(2.6,9,center=(59.5*cos(a),59.5*sin(a),7.3),name="Pilot for retaining screw")

seat.cut(pilot(0),pilot(1),pilot(2),pilot(3),pilot(4),pilot(5))
# Intersection of two half planes and a circle produces each sector. The
# gap between neighboring sectors is 0.6 mm when closed.
t=radians(opened)
def follower(beta):
    return atan2(14-3*sin(beta)-26*cos(beta),35-3*cos(beta)+26*sin(beta))
for i in range(6):
    a=i*tau/6
    u=35*cos(a)-14*sin(a)
    v=35*sin(a)+14*cos(a)
    cx=u-u*cos(t)+v*sin(t)
    cy=v-u*sin(t)-v*cos(t)
    group(f"Blade {i+1}",distance=14,direction=Z)
    joint(f"Blade {i+1}",Z,pivot=(u,v,0),ratios=((24-opened)/360,0,0))
    leaf=Cylinder(82,2.2,center=(cx,cy,5.3),material=[teal,jade,cream][i%3],name=f"Blade {i+1}")
    for s in [-1,1]:
        b=a+t+s*pi/6
        leaf.cut(Box(100,90,4,angle=b,center=(cx-44.7*s*sin(b),cy+44.7*s*cos(b),5.3),name="Radial edge"))
    leaf.cut(Cylinder(4.6,4,center=(u,v,5.3),name="Pivot eye"))
    leaf.join(Cylinder(3.4,4,center=(cx+32*cos(a+t)+12*sin(a+t),cy+32*sin(a+t)-12*cos(a+t),7.5),name="Follower"))
group("Drive ring",distance=29,direction=Z)
joint("Iris dial",Z,ratios=(degrees(follower(radians(24))-follower(t))/360,0,0))
dial=Cylinder(112,3,bore=52,center=(0,0,8.3),name="Drive ring",material=bronze)
# Batch independent cuts to keep the native rebuild short.
def slot(i):
    a=i*tau/6+follower(t)
    return Box(17,4.6,5,radius=2.2,center=(39*cos(a),39*sin(a),8.3),angle=a,name="Radial slot")

def window(i):
    b=i*tau/6+follower(t)+pi/6
    return Box(10,19,5,radius=4.8,center=(39*cos(b),39*sin(b),8.3),angle=b,name="Blade window")

def mark(i):
    a=i*tau/48+follower(t)
    return Box(5 if i%4==0 else 3,1.4,2,center=(52*cos(a),52*sin(a),9.8),angle=a,name="Scale")

for i in range(0,48,8):
    dial.cut(mark(i),mark(i+1),mark(i+2),mark(i+3),mark(i+4),mark(i+5),mark(i+6),mark(i+7))
dial.cut(slot(0),slot(1),slot(2),slot(3),slot(4),slot(5),
         window(0),window(1),window(2),window(3),window(4),window(5))
# Finger button outside the swept blade envelope, below the retaining washers in radius.
a=follower(t)+pi/4
dial.join(Cylinder(8,7,center=(47*cos(a),47*sin(a),12),name="Finger button"))
view("Iris",(0,0,2),62,-75,56,exposure=.32)
view("Blade train",(0,0,2),74,-90,89)
view("Cap assembly",(0,0,5),80,-67,29,explodedPercent=100)
