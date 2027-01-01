# LAB / 03   Sloped races retain the wheel. The blue cantilever is integral to
# the frame. Print in place at +Z and leave the race and spring slot empty.
from maccad import *

title("Print-in-Place Ratchet")
gap=parameter("runningGap",.50,.25,.75,.05,label="Race radial gap (mm)")
spring=parameter("spring",1.6,1.2,2,.10,label="Leaf thickness (mm)")
slot=parameter("square",6.85,6.50,8,.05,label="Center square (mm)")
navy=color("#116BA3",.26,.29)
orange=color("#F97321",.22,.27)
joint("Drive stroke",axis=Z,ratios=(-.25,0,0))
group("Handle",distance=12,direction=(0,0,-1))
frame=Cylinder(70,8,center=(0,0,4),material=navy,name="Frame")
frame.join(Box(99,27,10,radius=12.9,center=(-75.5,0,5),name="Grip"))
frame.cut(Cylinder(9,12,center=(-112,0,5),name="Lanyard hole"))
frame.cut(Box(60,10,12,radius=4.9,center=(-71,0,5),name="Open grip"))
for i in range(11):
    for s in [-1,1]:
        frame.cut(Cylinder(5,12,center=(-101+6*i,14.8*s,5),name="Finger grip"))
# Matched V races. The ramps move 3 mm radially over 4 mm in Z.
frame.cut(Cylinder(41.85+2*gap,4.1,center=(0,0,1.95),name="Lower race",taper=(48+2*gap)/(41.85+2*gap)))
frame.cut(Cylinder(48+2*gap,4.1,center=(0,0,6.05),name="Upper race",taper=(41.85+2*gap)/(48+2*gap)))
frame.cut(Box(13,24,12,center=(32,-7,5),name="Leaf recess"))
# The tip lies on the flat just counterclockwise from a tooth shoulder.
leaf=Box(spring,24,15,center=(27+spring/2,-8.25,7.5),name="Leaf spring")
leaf.join(Box(5,2.4,6,center=(26,2,12),name="Pawl"))
frame.join(leaf)
group("Ratchet",distance=22,direction=Z)
wheel=Cylinder(42,4,taper=48/42,center=(0,0,2),name="Ratchet wheel",material=orange)
wheel.join(Cylinder(39,13,center=(0,0,7.5),name="Through hub"))
wheel.join(Cylinder(48,4,taper=42/48,center=(0,0,6),name="Retaining slope"))
wheel.join(Cylinder(42,4,taper=50/42,center=(0,0,10),name="Crown"))
wheel.join(Cylinder(50,4,center=(0,0,14),name="Teeth"))
for i in range(12):
    a=i*tau/12
    wheel.cut(Box(7,16,9,angle=a,center=(26.2*cos(a)-8*sin(a),26.2*sin(a)+8*cos(a),13.5),name="Tooth flat"))
for i in range(6):
    a=i*tau/6
    wheel.cut(Cylinder(10,19,center=(14*cos(a),14*sin(a),8), name="Spoke opening"))
wheel.cut(Box(slot,slot,19,center=(0,0,8),name="Square drive"))
view("Ratchet",(-43,0,6),54,-104,43,exposure=.33)
view("Spring",(8,0,10),35,-61,62)
view("Captive race",(0,0,12),46,-121,20,explodedPercent=100)
