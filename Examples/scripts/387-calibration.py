# LAB / 01   Print together. Do not let the slicer rotate individual samples.
from maccad import *

title("Intelligent Calibration Plate")
allowance = parameter("holeAllowance",0.30,0.20,0.80,0.05,label="Center bore allowance (mm)")
pin = parameter("pin",10,8,12,0.5,label="Pin diameter (mm)")
blue = color("#0C5D99",0.23,0.33)
amber = color("#F9A728",0.13,0.30)
white = color("#F1EAD4",0.16,0.34)
green = color("#0EB69D",0.18,0.27)
group("Through bores",distance=14,direction=(0,-1,0))
block = Box(100,24,10,radius=4,center=(0,-24,5),material=blue,name="Bore block")
for i in range(5):
    x = (i-2)*19
    block.hole(pin + allowance + (i-2)*0.10,at=(x,0))
    for j in range(i+1):
        block.cut(Box(1.2,2.8,2,center=(x+(j-i/2)*2.5,-34,10),name="Index cut"))
# The outside of this thin-walled part is the measurement reference.
group("Datum",distance=18,direction=(-1,0,0))
frame=Box(40,40,20,radius=3,center=(-30,12,10),material=green,name="Datum frame")
frame.cut(Box(34,34,22,radius=2,center=(-30,12,10),name="Open center"))
frame.hole(1.5,at=(0,-18.5))
frame.hole(1.5,at=(18.5,0))
frame.hole(1.5,at=(18.5,3))
group("Round master",distance=18,direction=Z)
gauge = Cylinder(pin,26,center=(4,3,13),material=amber,name="Gauge pin")
gauge.join(Cylinder(19,5,center=(4,3,2.5),name="Grip"))
for i in range(12):
    a=tau*i/12
    gauge.cut(Cylinder(3,7,center=(4+10*cos(a),3+10*sin(a),2.5),name="Scallop"))
group("Wall steps",distance=18,direction=X)
steps = Box(31,19,2,radius=2,center=(34,2,1),material=white,name="Wall ladder")
for i in range(5):
    steps.join(Box(0.8+i*0.4,15,6+i*3,center=(22+6*i,2,4+1.5*i),name="Wall"))
group("Reference span",distance=22,direction=Y)
bar=Box(56,13,8,radius=1,center=(22,25,4),material=blue,name="Span bar")
for i in range(11):
    bar.cut(Box(1.1,9 if i%5==0 else 5,2,center=(22+5*(i-5),18.5,8),name="Five millimeter pitch"))
view("Calibration",(0,0,6),51,-77,44,exposure=.36)
view("Gauge map",(0,0,6),64,-90,89)
view("Separated",(0,0,12),72,-69,35,explodedPercent=100)
