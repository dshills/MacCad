# LAB / 02    Light-duty screw vise. Print the bed, sliding jaw and handwheel separately.
from maccad import *
title("Miniature Bench Vise")
gap=parameter("slideGap",.30,.15,.75,.05,label="Rail clearance per side (mm)")
flat=parameter("nutFlat",13.45,13.1,14,.05,label="M8 pocket across flats (mm)")
knob=parameter("knob",36,31,39,1,label="Handwheel diameter (mm)")
navy = color("#173D65",.27,.34)
jade = color("#10AEAA",.12,.31)
orange = color("#F47824",.10,.32)
group("Bed and guides",distance=18,direction=(-1,0,0))
bed=Box(96,67,6,radius=5,center=(-5,0,3),name="Bed",material=navy)
bed.holes(Grid(2,2,83,54),5,counterbore=(9,3))
bed.join(Box(14,60,34,radius=1.5,center=(-33,0,22),name="Fixed jaw"))
bed.join(Box(16,44,29,radius=2,center=(27,0,19.5),name="Thrust bridge"))
for sign in [-1,1]:
    bed.join(Box(58,5,7,center=(1,sign*(25.5+gap),8.5),name="Rail"))
    for k in range(11):
        bed.cut(Box(1,2.2,2,center=(-21+4*k,sign*(27.5+gap),12), name="Jaw scale"))
# Place an M8 nut in the short pocket facing the moving jaw. A flat ended
# M8 x 55 hex bolt runs from the wheel to the flat back of the moving jaw.
def hexsocket(part,x):
    for k in range(3):
        part.cut(Box(8,flat,flat/sqrt(3),angle=k*pi/3,axis=X,center=(x,0,20),name="Across flats"))
bed.cut(Cylinder(8.9,18,axis=X,center=(27,0,20),name="Bolt clearance"))
hexsocket(bed,21.8)
group("Traveling jaw",distance=27,direction=Z)
joint("Jaw feed",X,ratios=(-6.25/360,0,0),linear=True)
jaw=Box(14,46,32.7,radius=1.5,center=(-7.2,0,22.65),name="Traveling jaw",material=jade)
jaw.join(Box(12,60,20,center=(-8.2,0,29),radius=1.5,name="Jaw wings"))
for part,x,name in [(bed,-26,"Bed and guides"),(jaw,-14.2,"Traveling jaw")]:
    group(name)
    part.cut(Box(6,6,15,angle=pi/4,center=(x,0,33),name="Round stock V"))
    for j in range(7):
        for side in [-1,1]:
            part.cut(Box(1.6,1.6,12,angle=pi/4,center=(x,side*(7+3*j),34),name="Jaw serration"))
group("Wheel",distance=22,direction=X)
feed=joint("Bolt advance",X,ratios=(-6.25/360,0,0),linear=True)
joint("Five turns",X,pivot=(0,0,20),ratios=(-5,0,0),parent=feed)
wheel=Cylinder(knob,11,center=(55.5,0,20),axis=X,name="Handwheel",material=orange)
wheel.holes(BoltCircle(6,22),4.5)
wheel.holes(BoltCircle(24,knob+1),3.3)
wheel.hole(8.9)
hexsocket(wheel,59)
# Plain shank and hexes show the purchased hardware envelope only.
fixed()
group("Purchased hardware",distance=24,direction=X)
def hexhead(name,x,height):
    head=Box(height,13,13/sqrt(3),axis=X,center=(x,0,20),name=name,material="groundSteel")
    for k in [1,2]:
        head.join(Box(height,13,13/sqrt(3),angle=k*pi/3,axis=X,center=(x,0,20),name="Hex flat"))
    return head
hexhead("M8 nut",22.4,6.5).hole(8.15)
joint("Bolt spin",X,pivot=(0,0,20),ratios=(-5,0,0),parent=feed)
bolt=Cylinder(8,56,center=(28,0,20),axis=X,name="M8 x 55 bolt",material="groundSteel")
bolt.join(hexhead("Bolt head",57.65,5.3))
view("Vise",(3,0,17),58,-59,30,exposure=.37)
view("Hex seat",(20,0,20),33,-65,24)
view("Assembly",(11,0,32),77,-65,30,explodedPercent=100)
