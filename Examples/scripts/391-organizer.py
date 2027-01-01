# LAB / 05   Pull the orange key to the right, then slide out any cassette.
from maccad import *

title("Quick-Release Tool Organizer")
gap=parameter("slideGap",.35,.15,.70,.05,label="Cassette clearance per side (mm)")
bit=parameter("bit",6.85,6.45,7.5,.05,label="Hex socket across flats (mm)")
bore=parameter("bore",.50,.20,1,.05,label="Drill allowance on diameter (mm)")
blue=color("#154772",.25,.34)
green=color("#189A90",.18,.25)
amber=color("#FCA528",.19,.28)
white=color("#E9E4D9",.17,.35)
red=color("#F35219",.13,.30)
group("Rail dock")
dock=Box(140,80,5,radius=3,center=(0,0,2.5),name="Receiver",material=blue)
# Three tracks on a 45 mm pitch, each 40 mm plus the two clearances.
dock.join(Box(140,5,16,radius=2,center=(0,37.5,12),name="Back stop"))
for x in [-67.5,-22.5,22.5,67.5]:
    dock.join(Box(5-gap*2,73,16,center=(x,0,12),radius=1,name="Channel rail"))
dock.cut(Box(146,5.2,9.2,center=(0,-29,12),radius=1,axis=X,name="Key slot"))
for x in [-45,0,45]:
    dock.cut(Box(20,45,7,radius=7,center=(x,5,2.5),name="Finger lift"))
group("Release bar",distance=50,direction=X)
joint("Pull to release",X,linear=True,ratios=(145/360,0,0))
key=Box(143,4.2,8.2,center=(1.5,-29,12),axis=X,radius=.7,name="Release key",material=red)
key.join(Box(15,21,8.2,center=(80,-29,12),radius=5,name="Pull tab"))
key.cut(Cylinder(8,10,center=(80,-29,12),name="Finger loop"))
fixed()
group("Bit tray",distance=45,direction=(0,-1,0))
tray=Box(40,59,20,center=(0,4,15.8),radius=4,name="Tool cassette",material=green)
# Three crossing rectangles form a regular hexagon in the XY plane.
for i in [-1,0,1]:
    for j in range(5):
        for k in range(3):
            tray.cut(Box(bit,bit/sqrt(3),17,center=(i*12,4+(j-2)*11,18.3),angle=k*pi/3,name="Bit seat"))
group("Drill index",distance=31,direction=Z)
index=Box(40,59,31,center=(-45,4,21.3),radius=4,name="Drill index",material=amber)
for j in range(5):
    for i in [0,1,2]:
        d=2+j+i*.5+bore
        index.hole(d,at=((i-1)*12,(j-2)*11),depth=26,counterbore=(d+1.6,1.2))
group("Parts bins",distance=30,direction=(0,-1,0))
bins=Box(40,59,17,center=(45,4,14.3),radius=4,name="Parts cassette",material=white)
for j in [-1,1]:
    bins.cut(Box(34,25,16,center=(45,4+j*14,16.8),radius=3,name="Pocket"))
view("Quick release",(6,0,14),68,-66,41,exposure=.31)
view("Bit index",(-22,0,21),53,-77,72)
view("Bench kit",(15,-15,22),92,-70,45,explodedPercent=100)
