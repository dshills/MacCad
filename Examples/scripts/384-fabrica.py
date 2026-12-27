# FABRICA   /   A family of precision lathes
# All working dimensions refer to the Toolroom size in millimeters.
# X follows the spindle, Y points away from the operator and Z is up.
from maccad import *

title("Fabrica")
size = choice("size", ["Watchmaker", "Toolroom", "Industrial"], 1)
centers = parameter("centers", 710, 460, 1050, 10, label="Between centers (mm)")
swing = parameter("swing", 300, 250, 350, 10, label="Swing over bed (mm)")
bore = parameter("bore", 38, 22, 50, 2, label="Spindle bore (mm)")
chuck = parameter("chuck", 180, 140, 210, 5, label="Chuck diameter (mm)")
ways = choice("ways", ["Flat", "Prismatic"], 1)
gearbox = choice("gearbox", ["Direct", "Back gear", "Compound"], 2)
motor = parameter("motor", 2.2, 1, 4, 0.2, label="Motor envelope (kW)")
pitch = parameter("pitch", 5, 3, 6, 0.5, label="Leadscrew pitch (mm)")
toolpost = choice("toolpost", ["Quick change", "Four way"], 0)
enclosure = choice("enclosure", ["Open", "Splash back", "Canopy"], 2)
finish = choice("finish", ["Glacier", "Corsa", "Pacific"], 0)

s = 1
if size == "Watchmaker":
    s = 0.52
if size == "Industrial":
    s = 1.6

# Derived stations. The chuck face is the axial origin.
L = centers
W = -swing/2
D = W - 155
H = D - 460
end = L + 255
mid = (end - 430)/2
span = end + 430
car = 36 + L*0.31
R = chuck/2
print("Between centers", L*s, "mm   /   Swing", swing*s, "mm   /   Bore", bore*s, "mm")

# Finishes and engraved markings
shell = "pearlWhite"
trim = color("#FF5C0C", metallic=0.44, roughness=0.26)
if finish == "Corsa":
    shell = "rossoMetallic"
    trim = "turnedBrass"
if finish == "Pacific":
    shell = "cobaltMetallic"
    trim = color("#41EED5", metallic=0.3, roughness=0.23)
paint = color("#203049", metallic=0.3, roughness=0.34)
slate = color("#455876", metallic=0.57, roughness=0.27)
dark = "anodizedBlack"
steel = "groundSteel"
alloy = "turnedAluminum"
polish = "polishedSteel"
iron = "castIron"
brass = "turnedBrass"
rubber = "rubber"
red = "rossoMetallic"
ice = color("#ABDBED", metallic=0.27, roughness=0.22)
cyan = color("#28FCFF", metallic=0.09, roughness=0.14)
lime = color("#72F479", metallic=0.05, roughness=0.16)
amber = color("#FFC00B", metallic=0.14, roughness=0.18)
screen = color("#071524", metallic=0.28, roughness=0.15)

# Small helpers use center coordinates. Rounding follows the extrusion axis.
def block(name, x, y, z, w, d, h, mat, r=0, axis=Z, angle=0):
    return Box(w*s, d*s, h*s, center=(x*s,y*s,z*s), radius=r*s, axis=axis,
               name=name, material=mat, angle=angle)

def disk(name, axis, x, y, z, length, r, mat, hole=0, taper=1):
    return Cylinder(2*r*s, length*s, bore=2*hole*s, center=(x*s,y*s,z*s),
                    axis=axis, name=name, material=mat, taper=taper)

def shaft(name, x0, x1, y, z, r, mat, hole=0, taper=1):
    return disk(name, X, (x0+x1)/2, y, z, x1-x0, r, mat, hole, taper)

def face(name, x, y, z, w, d, h, mat, r=2, angle=0):
    return block(name, x, y-d/2, z, w, d, h, mat, r, Y, angle)

def roundel(name, x, y, z, depth, r, mat, hole=0):
    return disk(name, Y, x, y-depth/2, z, depth, r, mat, hole)

def bolt(x, y, z, r=4):
    roundel("Socket head", x, y, z, 2, r, steel)
    roundel("Hex recess", x, y-2, z, 0.35, r*0.52, dark)

def corner_bolts(x, y, z, u, v, r=4):
    for i in [-1, 1]:
        for j in [-1, 1]:
            bolt(x+i*u,y,z+j*v,r)

def digits(value, x, y, z, h, mat):
    segments = ["abcdef","bc","abged","abgcd","fgbc","afgcd","afgecd","abc","abcdefg","abfgcd"]
    for digit in value:
        if digit == ".":
            roundel("Decimal point", x, y, z-h*0.43, 0.6, h*0.065, mat)
            x = x + 0.3*h
        else:
            led = segments[int(digit)]
            for i in range(3):
                if "agd"[i] in led:
                    face("Readout", x+h*0.24, y, z+h*(1-i)*0.5, h*0.4, 0.6, h*0.085, mat, 0)
            for j in range(4):
                if "febc"[j] in led:
                    face("Readout", x+(j//2)*h*0.48, y, z+h*(0.25-(j%2)*0.5), h*0.085, 0.6, h*0.36, mat, 0)
            x = x + 0.75*h

# A seven-segment maker's mark built from raised inlays
def badge(x,y,z,h):
    for letter in ["agfe", "abcefg", "afgedcb", "abefg", "bc", "adef", "abcefg"]:
        for i in range(3):
            if "agd"[i] in letter:
                face("Fabrica inlay",x+h*0.28,y,z+h*0.5*(1-i),h*0.5,0.7,h*0.1,ice,0)
        for j in range(4):
            if "febc"[j] in letter:
                face("Fabrica inlay",x+(j//2)*h*0.56,y,z+h*(0.25-(j%2)*0.5),h*0.1,0.7,h*0.38,ice,0)
        if letter == "abefg":
            face("Fabrica leg", x+h*0.39,y,z-h*0.25,h*0.095,0.7,h*0.40,ice,0,-0.6)
        x = x+h*0.9

# Welded stand, four jack feet, drawer bank and lower service bay
group("Stand")
block("Stand sill",mid,0,H+20,span-40,412,40,dark,12)
cabinet = block("Stand chassis",mid,0,H+220,span-58,386,360,paint,16)
for x in [-238, end-192]:
    cabinet.cut(block("Service cavity",x,-10,H+220,264,383,298,steel,7,Y))
cabinet.cut(block("Drawer cavity",mid,-10,H+220,span-734,383,316,steel,7,Y))
block("Isolation band",mid,0,H+405,span-40,412,10,dark,12)
block("Accent reveal",mid,0,H+413,span-32,420,6,trim,12)
block("Coolant tray",mid,0,H+438,span,472,44,shell,14)
face("Chip lip",mid,-236,H+442,span-46,4,10,slate,3)
face("Pinstripe",mid,-240,H+442,span-58,2,4,trim,1)
block("Side hatch",end-25,0,H+220,8,327,314,dark,11,X)
block("Pump cover",end-16,0,H+220,10,311,300,slate,9,X)
for i in range(10):
    block("Pump grille",end-9,0,H+210+i*13,4,243,7,dark,2,X)
for side in [-1,1]:
    for z in [H+86,H+354]:
        shaft("Hatch screw",end-11,end-8,side*138,z,5,alloy)
block("Level gauge surround",end-8,0,H+131,6,144,37,paint,6,X)
block("Level gauge",end-4,0,H+131,2,128,24,screen,5,X)
block("Coolant",end-2,0,H+126,2,117,8,ice,3,X)

for x in [-344,end-86]:
    for y in [-148,148]:
        disk("Damping foot",Z,x,y,H-42,15,40,rubber)
        disk("Leveling pad",Z,x,y,H-31,7,40,steel)
        disk("Level adjuster",Z,x,y,H-19,17,18,polish)
        disk("Lock collar",Z,x,y,H-5.25,10.5,27,dark)

for x in [-238, end-192]:
    face("Door rebate",x,-193,H+220,302,10,332,dark,10)
    face("Pedestal door",x,-203,H+220,287,11,316,shell,9)
    face("Latch well",x,-214,H+329,141,5,34,paint,9)
    face("Pull",x,-219,H+329,118,12,10,dark,4)
    for j in range(6):
        face("Air intake",x,-214,H+96+j*15,197,4,8,paint,3)
    for y in [H+110,H+314]:
        face("Hinge",x-148.5,-203,y,9,14,48,slate)
    roundel("Key switch",x+114,-214,H+330,5,11,alloy)
    face("Slot",x+114,-219,H+330,2,1,11,dark,0)

for i in range(3):
    z = H+114+106*i
    tray = block("Drawer bin",mid,-9,z,span-757,368,88,steel,5)
    tray.cut(block("Tray cavity",mid,-9,z+6,span-765,360,92,steel,3))
    face("Drawer",mid,-193,z,span-724,16,98,slate,6)
    face("Drawer pull",mid,-209,z+27,span-761,9,22,dark,6)
    face("Handle highlight",mid,-218,z+30,span-780,2,4,alloy,1)
    face("Bin label",mid-60,-209,z-15,64,1,16,paint)
    face("Bin index",mid-83,-210,z-15,6,1,8,trim,1)
    face("Bin rule",mid-55,-210,z-15,42,1,2,ice,0)
face("Isolation switch plate",-238,-214,H+242,73,4,73,amber,9)
roundel("Disconnect",-238,-218,H+242,19,28,red)
face("Isolator key",-238,-237,H+242,12,14,46,red,5,0.62)
corner_bolts(-238,-218,H+242,29,29,3)

# Box bed cheek beams and transverse webs leave a clear chip path
group("Bed and ways",78*s,Z)
length = end+124
bx = (end-124)/2
for sign in [-1,1]:
    block("Bed web",bx,sign*78,D+68,length,52,136,iron,5)
    block("Way strip",bx,sign*78,W-14,length,62,10,steel,2)
    width = 56
    if ways == "Prismatic" and sign == -1:
        width = 32
        for side in [-1,1]:
            block("Gib wear strip", bx, -78+side*23, W-6, length,13,6,alloy,1)
    block("Hardened way",bx,sign*78,W-4.5,length,width,9,polish,2)
webs = int(length/160)
for i in range(webs+1):
    block("Casting rib",-112+(length-24)*i/webs,0,D+60,22,104,120,iron)
face("Bed facing",bx,-104,W-84,length,6,124,paint,4)
face("Saddle rack",bx-24,-110,W-30,length-75,12,18,steel)
block("End bearing",end-23,-145,W-92,46,70,119,shell,5,X)
shaft("Feed rod",-124,end-46,-144,W-121,8,polish)
for u in [-124,end-56]:
    shaft("Feed bushing",u,u+10,-144,W-121,16,brass,8.1)
    shaft("Screw bushing",u,u+10,-144,W-68,19,brass,12.1)
for z in [W-68,W-121]:
    shaft("Bearing keeper",end,end+5,-144,z,18,steel)
    shaft("Dust cap",end+5,end+8,-144,z,13,dark)
bolt(end-23,-180,W-45)
bolt(end-23,-180,W-141)
group("Feed screw",97*s,(0,-1,0))
joint("Leadscrew",X,(0,-144*s,(W-68)*s),(0.5,0,0))
shaft("Trapezoidal screw core",-124,end-46,-144,W-68,10.5,steel)
# Pitch rings represent the major diameter. The feed law uses the selected pitch.
for i in range(int((length-46)/pitch)):
    start = -124+i*pitch
    shaft("Pitch witness",start,start+0.53*pitch,-144,W-68,12,alloy,10.5)
fixed()

# Headstock, spindle bore, motor and speed controls
group("Headstock",122*s,(-1,0,0))
block("Headstock plinth",-269,0,D+14,290,374,28,paint,16)
block("Feed housing",-269,0,D+96,290,374,136,shell,12)
block("Case seal",-269,0,W+13,290,374,8,dark,16)
case_h = 154-W-17
casting = block("Head casting",-269,0,154-case_h/2,290,374,case_h,shell,21,X)
casting.cut(shaft("Spindle cavity",-415,-123,0,0,72,steel))
block("Lid seam",-269,0,157,288,334,6,dark,12)
block("Spindle cover",-269,0,171,288,334,22,shell,14)
block("VFD ventilator",-269,-16,184,242,236,4,paint,14)
for i in range(14):
    block("Cooling fin",-269,-118+i*15.5,188,211,9,4,slate,3)
for i in [-1,1]:
    for j in [-1,1]:
        disk("Cover screw",Z,-269+i*122,j*142,184,4,6,steel)
# The visible motor diameter and fan housing track the selected motor power.
mr = 42+6*motor
shaft("Motor stator",-374,-164,0,0,mr,slate,37)
shaft("Front bearings",-164,-124,0,0,72,steel,37)
shaft("Rear bearings",-414,-374,0,0,72,steel,37)
shaft("Retainer",-124,-117,0,0,87,slate,37)
shaft("Bearing seat",-117,-110,0,0,77,polish,37)
shaft("Oil seal",-110,-107,0,0,56,dark,37)
shaft("Motor cover",-430,-414,0,0,76,paint,37)
shaft("Fan rim",-439,-430,0,0,mr+5,steel,37)
for i in range(10):
    a = i*pi/5
    shaft("Flange bolt",-117,-114,82*cos(a),82*sin(a),3,alloy)
shaft("Oil window",-124,-119,-125,85,27,slate)
shaft("Oil bezel",-119,-116,-125,85,24,alloy)
shaft("Sight glass",-116,-115,-125,85,19,dark)
block("Oil level",-114.4,-125,80,1.2,30,10,amber,3,X)
for i in range(6):
    block("Spindle grille",-121,-132,-60+13*i,6,71,7,paint,2,X)
for y in [-147,147]:
    for z in [-87,124]:
        shaft("Case bolt",-124,-118,y,z,6,steel)
        shaft("Case socket",-118,-117,y,z,3,dark)


# A narrow instrument panel leaves the casting visible at both edges
face("Operator console",-269,-187,10,263,9,216,paint,13)
face("Fascia",-269,-196,10,251,3,205,slate,10)
face("Instrument glass",-269,-199,47,232,4,103,screen,6)
corner_bolts(-269,-199,10,116,94,3)
badge(-365,-203,76,18)
face("Series key",-373,-203,76,6,2,19,trim,1)
digits("56",-204,-203,76,16,trim)
face("Separator",-269,-203,57,208,1,1.4,slate,0)
speed = "1450"
if gearbox == "Direct":
    speed = "3000"
if gearbox == "Back gear":
    speed = "750"
digits(speed,-355,-203,29,28,cyan)
for i in range(12):
    face("Power bar",-248+i*7,-203,28,4,1,17,slate,1)
    if i < motor*3:
        face("Load",-248+i*7,-204,28,4,1,16,lime,1)
for x in [-344,-277]:
    roundel("Jog bezel",x,-199,-47,6,27,dark)
    roundel("Jog wheel",x,-205,-47,14,23,steel)
    roundel("Selector center",x,-219,-47,4,20,dark)
    face("Pointer",x+4,-223,-40,4,2,18,ice,1,-0.52)
    for i in range(10):
        a = i*0.48-0.59
        roundel("Selector mark",x+30*cos(a),-199,-47+30*sin(a),1,1.4,ice)
roundel("Emergency collar",-196,-199,-47,6,34,amber)
roundel("Stop plunger",-196,-205,-47,13,19,dark)
roundel("Mushroom button",-196,-218,-47,14,27,red)
roundel("Stop face",-196,-232,-47,3,23,red)

# Optional reduction cassette behind a transparent inspection cover
group("Reduction cassette",127*s,(0,-1,0))
gz = W-63
face("Reducer well",-269,-187,gz,263,8,112,paint,10)
face("Inspection recess",-269,-195,gz,244,3,94,dark,5)
for x in [-387,-151]:
    face("Glass spacer",x,-198,gz,8,29,90,slate,1)
    for z in [gz-36,gz+36]:
        bolt(x,-230,z,3)
for z in [gz-43,gz+43]:
    face("Top rail",-269,-198,z,228,29,8,slate,0)
face("Inspection glass",-269,-227,gz,244,3,94,"glass",4)
wheels = 3
if gearbox == "Direct":
    wheels = 1
if gearbox == "Compound":
    wheels = 4
for i in range(wheels):
    x = -269 + (i-(wheels-1)/2)*54
    direction = (1-2*(i%2))
    joint("Idler", Y, (x*s, -207*s, gz*s), (direction*0.5,0,0))
    Gear(24,2.2*s,16*s,bore=17*s,center=(x*s,-211*s,gz*s),axis=Y,
         name="Feed gear",material=brass,phase=(i%2)*pi/24)
    roundel("Gear shaft",x,-198,gz,25,8.4,steel)
    roundel("Shaft keeper",x,-223,gz,2,12,steel)
    roundel("Key",x,-225,gz,1,5,dark)
    fixed()

# Spindle and scroll chuck. A single motion drives the chuck, feed and reduction.
group("Spindle and chuck",72*s,X)
joint("Work spindle",X)
shaft("Spindle tube",-441,-104,0,0,36.95,steel,bore/2)
shaft("Spindle nose",-104,-92,0,0,50,polish,bore/2)
shaft("Chuck taper",-92,-78,0,0,52,steel,bore/2,1.23)
shaft("Mounting flange",-78,-69,0,0,R-4,dark,bore/2)
shaft("Scroll housing",-69,-15,0,0,R,"turnedSteel",bore/2)
shaft("Witness groove",-15,-13,0,0,R-1,dark,bore/2)
shaft("Jaw guide",-13,-2,0,0,R,steel,bore/2)
shaft("Chuck face",-2,0,0,0,R-1,alloy,bore/2)
for r in [31,44,51,R-9]:
    shaft("Face engraving",0,0.4,0,0,r,dark,r-0.7)
for i in range(3):
    a = pi/2+i*2*pi/3
    y = cos(a)
    z = sin(a)
    for j in range(3):
        r0 = 30.05
        r1 = R-2-(R-51)*j/2
        c = (r0+r1)/2
        block("Hardened jaw",7+j*13,y*c,z*c,13,r1-r0,24,steel,2,X,a)
        for k in range(3):
            x = 3+j*13+k*3
            block("Jaw serration",x,y*(r1+0.45),z*(r1+0.45),1.5,0.9,20,dark,0,X,a)
    shaft("Jaw keeper",39.5,41.5,y*39,z*39,6,slate)
    shaft("Allen socket",41.5,42,y*39,z*39,3,dark)
    for offset in [-0.31,0.31]:
        b = a+pi/3+offset
        d = R-19
        shaft("Chuck screw",0.4,3,d*cos(b),d*sin(b),6,steel)
        shaft("Socket",3,3.5,d*cos(b),d*sin(b),3,dark)
    b = a+pi/3
    disk("Scroll key seat",(0,cos(b),sin(b)),-41,(R+0.5)*cos(b),(R+0.5)*sin(b),1,12,dark)
    disk("Scroll key",(0,cos(b),sin(b)),-41,(R+2)*cos(b),(R+2)*sin(b),2,10,alloy)
    block("Square keyway",-41,(R+3.25)*cos(b),(R+3.25)*sin(b),9,0.5,9,dark,0,X,b)

# Turned shaft on a live center
shaft("Stock",0,75,0,0,30,steel)
shaft("First shoulder",75,81,0,0,30,steel,0,1.2)
shaft("Boss",81,104,0,0,36,"turnedSteel")
shaft("Land",104,car-32,0,0,26,steel)
shaft("Finishing pass",car-32,car+62,0,0,22,polish)
shaft("Relief",car+62,car+68,0,0,20,steel)
shaft("Tapered journal",car+68,L-111,0,0,22,alloy,0,1.3)
shaft("Thrust collar",L-111,L-88,0,0,36,brass)
shaft("Support journal",L-88,L-26,0,0,26,steel)
shaft("Knurl",L-26,L-5,0,0,27,"knurledSteel")
shaft("Center seat",L-5,L,0,0,25,alloy)
for i in range(6):
    shaft("Index witness",86+i*2,86.8+i*2,0,0,36.4,slate,36)
fixed()

# Handwheels built in local planes with separate scales, spokes and crank grips
def hub(pos,label,start,length,radius,mat,hole=0,u=0,v=0):
    x,y,z,side = pos
    if side:
        return shaft(label,x+start,x+start+length,y+u,z+v,radius,mat,hole)
    return roundel(label,x+u,y-start,z+v,length,radius,mat,hole)

def wheel(name,x,y,z,r,side):
    pos = (x,y,z,side)
    hub(pos,name,0,11,r*0.45,dark)
    hub(pos,"Vernier",11,19,r*0.44,alloy)
    hub(pos,"Hub",30,23,r*0.26,steel)
    hub(pos,"Rim",30,21,r,rubber,r*0.8)
    hub(pos,"Polished lip",51,2,r*0.96,polish,r*0.86)
    hub(pos,"Hub cap",53,5,r*0.22,dark)
    hub(pos,"Cap screw",58,2,r*0.13,alloy)
    for j in range(3):
        a = j*2*pi/3
        u = r*0.52*cos(a)
        v = r*0.52*sin(a)
        if side:
            block("Spoke",x+41,y+u,z+v,10,r*0.52,r*0.18,steel,2,X,a)
        else:
            face("Spoke",x+u,y-36,z+v,r*0.52,10,r*0.18,steel,2,a)
    for j in range(24):
        a = j*pi/12
        h = 0.393 + 0.025*(j%3)
        hub(pos,"Scale mark",30,0.5,0.95,dark,0,r*h*cos(a),r*h*sin(a))
    hub(pos,"Crank pivot",53,9,r*0.14,polish,0,r*0.88)
    hub(pos,"Handle",62,54,r*0.16,dark,0,r*0.88)
    hub(pos,"Crank tip",116,4,r*0.14,steel,0,r*0.88)


# Saddle and apron. The feed screw passes through bored bosses in the apron.
group("Saddle and apron",226*s,(0,-1,0))
joint("Carriage travel",X,ratios=(pitch*0.5*s/360,0,0),linear=True)
apron = block("Apron casting",car,-172,W-75,226,94,150,shell,11,Y)
apron.cut(shaft("Half nut seat",car-115,car+115,-144,W-68,13,steel),
          shaft("Clutch passage",car-115,car+115,-144,W-121,9,steel))
for i in [-1,1]:
    disk("Nut",X,car+i*117,-144,W-68,8,18,brass,12.2)
    disk("Rod wiper",X,car+i*117,-144,W-121,8,15,dark,8.2)
face("Apron inset",car,-219,W-75,211,6,130,paint,9)
corner_bolts(car,-225,W-75,97,56,3)
wheel("Traverse",car-36,-225,W-75,69,False)
face("Feed gate",car+65,-225,W-45,53,4,40,slate,5)
for j in range(4):
    face("Feed indicator",car+46+j*12,-229,W-45,7,2,18,ice,1)
roundel("Half nut lever boss",car+59,-225,W-103,13,24,polish)
roundel("Half nut pivot",car+59,-238,W-103,6,18,dark)
face("Half nut lever",car+84,-244,W-91,70,11,12,alloy,4,0.45)
roundel("Clutch grip",car+112,-255,W-78,50,15,dark)
roundel("Clutch cap",car+112,-305,W-78,3,14,trim)
block("Saddle",car,-49,W+13,244,342,26,slate,8)
for i in [-1,1]:
    for j in [-1,1]:
        x = car+i*102
        y = j*79
        block("Gib",x,y,W+28,34,79,4,steel,4)
        for side in [-1,1]:
            disk("Gib screw",Z,x,y+side*24,W+32.5,5,6,dark)
    block("Oil groove",car+i*77,-47,W+27,4,318,2,dark)
block("Cross slide",car,-71,W+39,146,378,26,steel,4)
for x in [car-67,car+67]:
    block("Tee slot",x,-76,W+52.5,9,348,1,dark,1)
face("Cross feed boss",car,-260,W+39,77,17,42,slate,7)
wheel("Cross feed",car,-277,W+39,39,False)
for i in range(20):
    mark = 6
    if i%5 == 0:
        mark = 13
    block("Slide scale",car+57-mark/2,-248+4*i,W+52.5,mark,0.9,1,dark)
for i in [-1,1]:
    x = car+102*i
    disk("Lubricator bezel",Z,x,-179,W+28,4,12,brass)
    disk("Ball oiler",Z,x,-179,W+31,2,7,steel)
    bolt(car+i*54,-260,W+39,4)


group("Tooling",340*s,(0,-1,0.7))
disk("Compound base",Z,car,-106,W+58,12,62,dark)
disk("Compound scale",Z,car,-106,W+67,6,61,alloy)
for i in range(36):
    a = i*pi/18
    if abs(59*cos(a+0.15)) > 46:
        disk("Index",Z,car+59*cos(a),-106+59*sin(a),W+70.4,0.8,1,dark)
block("Compound slide",car,-112,(W+70-41)/2,86,121,-111-W,slate,5,Z,-0.15)
face("Gib adjustment",car,-180,-50,46,9,17,dark,3)
for x in [-16,0,16]:
    bolt(car+x,-189,-50,4)
block("Compound gib",car,-112,-35,81,130,12,steel,3,Z,-0.15)
block("Post",car,-101,-1,78,78,56,dark,5)
block("Tool socket",car,-50,-3,77,24,36,slate,3)
block("Turning bar",car-12,-32.5,-9,115,11,17,steel,2)
block("Insert",car-61,-33.2,2,11.5,11.5,5,brass,1,Z,0.24)
disk("Insert lock",Z,car-61,-33.2,5,1,3,dark)
if toolpost == "Four way":
    for i in [1,2,3]:
        a = pi/2*i
        x = car-51*sin(a)
        y = -101+51*cos(a)
        block("Turret slot",x,y,-3,74,24,36,slate,3,Z,a)
        for j in [-25,0,25]:
            disk("Clamping screw",Z,x+j*cos(a),y+j*sin(a),20,10,6,dark)
else:
    block("Quick change wedge",car+43,-101,0,8,51,48,alloy,2)
    disk("Height adjuster",Z,car+22,-100,35,16,8,brass)
for j in [-29,-10,10,29]:
    disk("Lock screw",Z,car+j,-50,21,12,7,dark)
    disk("Socket",Z,car+j,-50,27.5,1,3,steel)
disk("Post nut",Z,car,-101,37,20,13,steel)
block("Clamp arm",car+27,-132,53,108,12,12,polish,5,Z,-0.85)
disk("Lock handle",Z,car+57,-166,71,24,12,dark)
fixed()

# Sliding tailstock, quill and center. The ram shares the spindle centerline.
group("Tailstock",146*s,X)
t = L+149
block("Tailstock foot",t,0,W+11,188,218,22,slate,9)
block("Adjustment shim",t,0,W+26,181,204,8,steel,6)
block("Casting foot",t,0,W+42,172,184,24,shell,8)
column = block("Tail casting",t,0,(W+54)/2,147,125,-W-54,shell,9)
column.cut(shaft("Barrel seat",t-82,t+82,0,0,55,steel))
shaft("Barrel",t-88,t+88,0,0,55,shell,28)
shaft("Seal",t-93,t-88,0,0,48,dark,28)
shaft("Graduated collar",t-106,t-93,0,0,44,steel,28)
shaft("Quill",L+29,t+88,0,0,27.95,polish)
shaft("Live center",L,L+23,0,0,2,steel,0,8.5)
shaft("Dust shield",L+23,L+29,0,0,23,dark)
block("Quill lock",t-31,0,65,57,55,20,slate,7)
disk("Lock pin",Z,t-31,0,84,18,16,polish)
block("Pinch arm",t-7,-28,100,94,14,14,steel,5,Z,-0.86)
disk("Pinch grip",Z,t+17,-56,123,32,13,dark)
face("Tailstock badge",t,-62.5,-35,109,4,38,paint,5)
face("Tailstock accent",t,-66.5,-34,81,2,5,trim,2)
for i in [-1,1]:
    bolt(t+i*48,-66.5,-35,3)
    bolt(t+i*68,-92,W+42)
wheel("Quill advance",t+88,0,0,68,True)


# Folded splash shield and LED light bar
if enclosure != "Open":
    group("Splashback",160*s,Y)
    block("Rear panel",mid,211,(D+143)/2,span-18,30,143-D,paint,11,Y)
    block("Upper trim",mid,210,148,span-14,34,10,trim,3)
    block("Back rail",bx,190,88,length-30,12,34,slate,4,Y)
    face("Linear light",bx,184,87,length-60,5,14,ice,3)
    for i in range(6):
        bolt(-105+i*(length-43)/5,184,98,2.5)
    if enclosure == "Canopy":
        block("Canopy",bx,142,165,length,170,24,shell,9)
        block("Diffuser",bx,86,150,length-28,33,6,ice,2)
        face("Visor edge",bx,57,164,length-32,3,9,dark)
        # Segmented flood coolant line from the underside of the visor
        nozzle = car-93
        disk("Coolant union",Z,nozzle,64,142,10,12,brass)
        for j in range(6):
            y = 64-8*j
            z = 127-12*j
            disk("Coolant joint",(0,2,3),nozzle,y,z,11,11,"anodizedBlue",0,0.71)
            disk("Coolant collar",(0,2,3),nozzle,y-4,z-6,3,8,dark)
        disk("Nozzle",(0,2,3),nozzle,12,49,21,4,trim,0,2.3)
        block("Readout strut",car,96,198,54,36,42,slate,5)
        face("Readout",car,78,245,265,56,111,shell,9)
        face("Display frame",car,22,245,255,6,102,paint,8)
        face("Display glass",car-35,16,245,162,4,80,screen,5)
        digits("44.00",car-100,12,263,23,cyan)
        digits("0.000",car-100,12,227,23,amber)
        for i in range(3):
            for j in range(3):
                key = slate
                if j == 2 and i == 2:
                    key = trim
                face("Membrane key",car+65+20*i,16,266-j*20,15,3,15,key,3)

# Five inspection cameras retained in the editable native document
view("Fabrica", (mid*s,0,(H+136)*s/2), (550+0.125*span+(swing-300)*0.4)*s, -61,15,exposure=0.84)
view("Operator", (mid*s,0,(W+11)*s/2), (span*0.37)*s, -90,6,exposure=0.76)
view("Fine feed", (95*s,-90*s,-58*s),325*s,-54,27,exposure=0.54)
view("Controls", (-255*s,-164*s,-51*s),236*s,-77,8,exposure=0.84)
view("Service", (mid*s,0,(H+262)*s/2), (528+0.25*span)*s,-57,28,explodedPercent=100,exposure=0.84)
