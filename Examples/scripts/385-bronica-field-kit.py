# Bronica ETR · Slip cap and fit gauge
# Only the outer width and height of the hood mouth are caliper readings.
# Check actual corner radius and seating length with the gauge before use.
from maccad import *

title("Bronica Field Kit")
width = parameter("width", 95.37, 85, 110, 0.01, label="Hood outside width (mm)")
height = parameter("height", 81.08, 70, 95, 0.01, label="Hood outside height (mm)")
gap = parameter("gap", 0.35, 0.1, 1, 0.05, label="Clearance per side (mm)")
dx = parameter("dx", 0, -0.2, 0.8, 0.01, label="Opening correction X (mm)")
dy = parameter("dy", 0, -0.2, 0.8, 0.01, label="Opening correction Y (mm)")
corner = parameter("corner", 3, 0.5, 8, 0.5, label="Inside radius (mm)")
seat = parameter("seat", 10, 6, 16, 1, label="Seating length (mm)")
wall = 2.4
w = width + 2*gap + dx
h = height + 2*gap + dy
blue = color("#174B69",metallic=0.22,roughness=0.36)
gold = color("#E89638",metallic=0.2,roughness=0.32)

# The inner rim stops at Z zero. The outside face is flat for printing.
cap = Box(w+2*wall,h+2*wall,seat+wall,radius=corner+wall,
          center=(0,0,(wall-seat)/2),material=blue,name="Slip cap")
cap.cut(Box(w,h,seat+1,radius=corner,center=(0,0,-(seat+1)/2)))
# Recess the outer bezel and the iris engraving 0.55 mm.
cap.cut(Cylinder(57,1,bore=55,center=(0,0,wall-0.05)))
cap.cut(Cylinder(51,1,bore=50,center=(0,0,wall-0.05)))
cap.cut(Cylinder(22,1,center=(0,0,wall-0.05)))
for i in range(8):
    a = i*pi/4
    cap.cut(Box(14,3.6,1,radius=1.6,angle=a+0.86,
                center=(18*cos(a),18*sin(a),wall-0.05)))
# Opposed finger grips, cut only into the outside wall.
for side in [-1,1]:
    for i in range(-6,7):
        cap.cut(Cylinder(2.5,seat+wall+2,center=(side*(w/2+wall+0.55),i*4,-seat/2+wall/2)))
# Separate shallow gauge, same opening and inside corners as the finished cap.
x = w + 2*wall + 9
gauge = Box(w+2*wall,h+2*wall,3,radius=corner+wall,center=(x,0,-seat+1.5),
            material=gold,name="Test gauge")
gauge.cut(Box(w,h,5,radius=corner,center=(x,0,-seat+1.5)))
view("Field kit",(x/2,0,-3),84,-68,54,exposure=0.6,gradientStart="#0A1823",gradientEnd="#71899B")
view("Engraving",(0,0,0),52,-90,65)
view("Gauge",(x,0,-seat),52,-90,76)
view("Seating face",(x/2,0,-5),79,-70,-55)
