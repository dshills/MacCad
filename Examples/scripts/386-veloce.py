# VELOCE    /    Direct-drive motor spindle
# X points toward the nose. Dimensions in millimeters. The windows in the
# covers are real cuts for the instructional model. Close them for the exterior.
from maccad import *

title("Veloce")
shell = choice("shell", ["Teaching cutaway", "Closed cartridge"], label="Housing")
gap = parameter("gap", 0.025, 0.005, 0.2, 0.005, label="Deflector gap (mm)")
length = parameter("length", 28, 18, 55, 1, label="Holder reach (mm)")
finish = choice("finish", ["Pacific", "Corsa", "Graphite"], label="Jacket finish")
openwork = shell == "Teaching cutaway"

dark = "anodizedBlack"
silver = "turnedAluminum"
steel = "groundSteel"
bright = "polishedSteel"
iron = "brushedTitanium"
gold = "turnedBrass"
red = color("#F04F11", 0.48, 0.25)
navy = color("#172842", 0.56, 0.26, "anodized")
bronze = color("#D87531", 0.81, 0.31, "turned")
teal = color("#0D739A", 0.69, 0.27, "anodized")
jacket = teal
if finish == "Corsa":
    jacket = "rossoMetallic"
if finish == "Graphite":
    jacket = iron

# All circular dimensions below are radii. Taper scales the end section.
def tube(name, a, b, r, hole, mat, taper=1, y=0, z=0):
    return Cylinder(2*r,b-a,bore=2*hole,axis=X,center=((a+b)/2,y,z),
                    name=name,material=mat,taper=taper)

def window(name,a,b,r,h,mat,level=-9):
    body = tube(name,a,b,r,h,mat)
    # Keep all measured face IDs stable when closing the teaching windows.
    # Four axial gauges retain their split and gain a complementary sector.
    measured = a >= 57 and b <= 123 and r >= 50
    if openwork or measured:
        body.cut(Box(b-a+2,120,120,center=((a+b)/2,-59,level+60),name="Display section"))
    if measured and not openwork:
        cover = tube(name+" window",a,b,r,h,mat)
        cover.intersect(Box(b-a+2,120,120,center=((a+b)/2,-59,level+60),name="Closing sector"))
    return body

def screws(name,n,x,d,r,h,mat,offset=0):
    for i in range(n):
        a = tau*i/n + offset
        y = d*cos(a)
        z = d*sin(a)
        tube(name+" seat",x,x+0.25,r+0.35,0,dark,y=y,z=z)
        head = tube(name,x+0.25,x+h,r,0,mat,y=y,z=z)
        for j in range(3):
            head.cut(Box(h,1.02*r,0.59*r,center=(x+h,y,z),axis=X,angle=a+j*pi/3,name="Hex broach"))

# Motor shaft and tool chain. The 7:24 taper has a straight relief at the small end.
joint("Spindle",axis=X)
group("Spindle shaft", distance=60, direction=X)
shaft = tube("Hollow spindle",-136,146,27.5,15,steel)
shaft.cut(tube("7:24 socket",100,148,15.4,0,steel,taper=22.4/15.4))
tube("Nose deflector",130+gap,135,40,27.5,bright)
tube("Labyrinth land",135,136,39,27.5,dark)
tube("Drive flange",136,144,38.5,27.5,navy)
tube("Index stripe",137,143,38.8,38.5,jacket)
Box(6,4,0.7,axis=X,name="Timing mark",center=(140,0,39.15),material=red)
tube("Datum face",144,146,37.5,27.5,steel)
for y in [-32,32]:
    Box(6,7,9,axis=X,radius=1,center=(149,y,0),name="Drive key",material=dark)
screws("Balance screw",8,146,32.5,2.85,1.65,dark,pi/8)

group("Taper holder",distance=195,direction=X)
taper = tube("7:24 tool shank",100,146,15.4,0,bright,taper=(15.4+46*7/48)/15.4)
taper.hole(14)
tube("Gauge line",146,154,26,7,dark)
tube("Gripper rim",154,157,32,7,steel)
tube("Transfer groove",157,162,27,7,navy)
tube("Gripper lip",162,165,32,7,bright)
tube("Holder shoulder",165,170,26,0,iron,taper=19/26).hole(14)
e = 170 + length
tube("Extension",170,e,19,7,steel)
tube("Tool ID",e,e+3,19,7,red)
tube("Collet seat",e+3,e+6,17.5,7,bright)
nut = tube("Slotted ER nut",e+6,e+24,21,13,dark)
for i in range(6):
    a = i*tau/6
    nut.cut(Box(13,6,6,axis=X,center=(e+19,21*cos(a),21*sin(a)),angle=a,name="Wrench flat"))
tube("Ground lip",e+24,e+25,17.5,13,iron)
collet = tube("Split collet",e+6,e+26,13,7,bright)
for i in range(12):
    a = i*tau/12
    collet.cut(Box(19,8,0.52,axis=X,center=(e+17,10*cos(a),10*sin(a)),angle=a,name="Flex slot"))

group("Drawbar and collet fingers",distance=260,direction=(-1,0,0))
tube("Drawbar",-158,81,6,0,steel)
tube("Gripper head",81,87,11,0,iron)
tube("Pull stud",87,100,6,0,steel)
tube("Retention button",87,90,8.5,6,bright)
for i in range(8):
    a = i*tau/8
    Box(12,4.8,4,axis=X,angle=a,center=(93,11.5*cos(a),11.5*sin(a)),name="Gripper finger",material=iron)
tube("Spring seat",-132,-128,14,6,iron)
tube("Spring nut",-157,-152,13.5,6,dark)
for i in range(10):
    tube("Disc spring",-152+2*i,-151+2*i,13.8,8,iron,taper=0.91)
    tube("Disc spring",-151+2*i,-150+2*i,13.8*0.91,8-13.8*0.09,steel,taper=1/0.91)
tube("Rod button",-163,-158,11,0,bright)

group("Balanced rotor",distance=60,direction=X)
tube("Rotor core",-79,27,34.5,27.5,iron)
tube("Rotor core sleeve",-77,25,35.45,34.5,navy)
for i in range(24):
    a = tau*i/24
    Box(100,0.36,6.6,axis=X,angle=a,name="Rotor strip",
        center=(-26,35.65*cos(a),35.65*sin(a)),material=iron)
for x in [-77,-74,19,22]:
    tube("Rotor binding",x,x+2.5,36.7,36,bronze)
for x in [-79,25]:
    tube("Rotor end band",x,x+2,36,34.5,bright)
tube("Seat shoulder",48,57,32.5,27.5,steel)
tube("Bearing locknut",123,129,33,27.5,navy)
tube("Retaining shim",129,130,32.5,27.5,gold)
tube("Encoder drum",-132,-122,39,27.5,navy)
for i in range(32):
    a = i*tau/32
    Box(8,1,3,axis=X,center=(-127,39.5*cos(a),39.5*sin(a)),angle=a,name="Encoder bar",material=gold)
tube("Rear inner race",-118,-97,33,27.5,steel)

group("Matched inner set",distance=110,direction=X)
# Opposed contact bands tangent to the ball envelopes at 20 degrees.
# The model leaves 0.01 mm radial play for the no-load demonstration.
slope = tan(radians(20))
half = 6.25/cos(radians(20))
def shoulder(x,d,inner):
    r = 38.75-half+1.4*slope
    s = 38.75-half+4.3*slope
    if not inner:
        r = 77.5-r
        s = 77.5-s
    if d < 0:
        r,s = s,r
    low = min(x+d*1.4,x+d*4.3)
    high = low+2.9
    if inner:
        band = tube("Inner contact band",low,high,r,0,steel,s/r)
        band.hole(65)
    else:
        band = window("Outer contact band",low,high,45,43.2,steel)
        band.cut(tube("Raceway form",low,high,r,0,steel,s/r))

tube("Inboard inner race",57,78,32.5,27.5,steel)
shoulder(67.5,1,True)
shoulder(112.5,-1,True)
tube("Inner spacer",78,102,32.5,27.5,steel)
for x in [80,98]:
    tube("Ground witness",x,x+2,32.8,32.5,navy)
tube("Pair marking",89,91,32.8,32.5,red)
tube("Outboard inner race",102,123,32.5,27.5,steel)

fixed()
group("Duplex housing",distance=0)
window("Bearing sleeve",57,123,60,50,iron)
window("Inboard outer race",57,78,50,45,steel)
window("Outer spacer",78,102,50,45,gold)
window("Outboard outer race",102,123,50,45,steel)
shoulder(67.5,-1,False)
shoulder(112.5,1,False)
for x in [57,102]:
    for a in [x+1.5,x+17.5]:
        tube("Cage land",a,a+2,43.5,34,gold)
    for i in range(16):
        phi = tau*(i+0.5)/16
        tube("Cage pin",x+3.5,x+17.5,1.05,0,bronze,y=38.75*cos(phi),z=38.75*sin(phi))

group("Nose seal",distance=143,direction=X)
tube("Labyrinth gland",123,130,60,35,steel)
tube("Purge groove",130,130.18,43.5,42,dark)
tube("Ground register",130,130.65,46.5,43.5,bright)
tube("Outer seal",130,130.3,59,58,dark)
screws("Gland screw",12,130,52.5,3.7,3.2,iron,pi/12)

group("Mounting flange",distance=82,direction=(-1,0,0))
flange = tube("Installation flange",35,52,86,35,silver)
flange.holes(BoltCircle(12,151),3.8)
flange.holes(BoltCircle(12,151,pi/12),9,counterbore=(14,8))
tube("Flange register",52,57,60,35,bright)
tube("Flange pilot",32,35,66,36,iron)
tube("Flange bead",52,52.3,64,62,dark)
tube("Flange chamfer",52,53,86,84,iron,85/86)
for i in range(12):
    a = i*tau/12
    tube("Dowel bush",52,52.5,3.8,1.9,navy,y=75.5*cos(a),z=75.5*sin(a))

group("Synchronous stator",distance=100,direction=Z)
window("Stator back iron",-90,32,58,55,iron,7)
for i in range(24):
    a = tau*(i+0.5)/24
    y = cos(a)
    z = sin(a)
    if not openwork or y > 0 or z < 0.11 or z > 0.84:
        Box(97,9,8.6,axis=X,radius=1.2,name="Stator tooth",center=(-26,41.5*y,41.5*z),angle=a,material=iron)
        for j in range(3):
            r = 47.35+2.61*j
            Box(102+3*j,2.52,9.8,axis=X,radius=0.7,name="Copper winding",center=(-26,r*y,r*z),angle=a,material="copper")
        for x in [-82,30]:
            Box(3.6,15.5,9.8,axis=X,radius=1.5,name="Return winding",center=(x,46.5*y,46.5*z),angle=a,material=bronze)

group("Cooling jacket",distance=119,direction=Y)
window("Coolant mantle",-91,32,62,58,jacket,17)
for i in range(13):
    x = -84+8.8*i
    window("Fin",x,x+3.2,65.5,62,iron,17)
for x in [-91,26]:
    window("Manifold ring",x,x+6,66,62,jacket,17)
    window("Seal witness",x+2,x+3,66.5,66,red,17)

group("Floating rear bearing",distance=195,direction=(-1,0,0))
window("Rear carrier",-122,-91,62,48,iron)
window("Rear outer race",-118,-97,48,43,steel)
for i in range(20):
    a = i*tau/20
    tube("Cylindrical roller",-116,-99,4.96,0,bright,y=38*cos(a),z=38*sin(a))
for x in [-118,-99]:
    tube("Roller cage",x,x+2,42.65,33.5,gold)
window("Rear clamp",-126,-122,63,42,navy)
window("Rear collar",-138,-126,61,42,jacket)
if openwork:
    Box(10,9,15,radius=1,axis=X,center=(-131.5,-46.5,1),name="Encoder read head",material=navy)
    Box(10,2,11,axis=X,center=(-131.5,-41,1),name="Sensor face",material=iron)
    Box(6,10,7,axis=X,center=(-131.5,-56,1),name="Sensor cable",material="rubber")
    Box(10,8,2.5,axis=X,center=(-131.5,-46.5,-7.75),name="Encoder shoe",material=iron)
    tube("Pickup plug",-126.5,-124,1.5,0,gold,y=-47,z=2)
window("Encoder bezel",-140,-138,60,43,red)

group("Service end",distance=263,direction=(-1,0,0))
window("Release cylinder",-174,-140,53,30,iron)
for x in [-173,-147]:
    window("Piston band",x,x+4,54,53,navy)
tube("Rear lid",-178,-174,53,0,navy)
tube("Rear cover bead",-178.5,-178,52.5,50.5,bright)
for i in range(8):
    a = (i+0.5)*tau/8
    tube("Cap screw",-181,-178,3,0,steel,y=47*cos(a),z=47*sin(a))
    tube("Cap socket",-181.1,-181,1.4,0,dark,y=47*cos(a),z=47*sin(a))
tube("Release piston",-174,-164,27,0,steel)
for i in range(4):
    a = i*pi/2+pi/4
    y = 40*cos(a)
    z = 40*sin(a)
    tube("Service boss",-182,-178,9,0,iron,y=y,z=z)
    tube("Port collar",-190,-182,7.5,0,gold,y=y,z=z)
    tube("Push fitting",-196,-190,6.5,4,red if i%2 else jacket,y=y,z=z)
    tube("Bore",-191,-190,3.9,0,dark,y=y,z=z)
tube("Supply plug",-189,-178,20,0,iron)
tube("Cable gland",-200,-189,16,9,"knurledSteel")
tube("Strain relief",-208,-200,13,8,"rubber")

view("Veloce", (13,0,1), 146, -59, 27, exposure=0.49, lightRotation=-46,gradientStart="#071019",gradientEnd="#46505B")
view("Matched spacers", (88,-17,12), 76, -82, 21, exposure=0.55)
view("Drive end", (115,0,0), 114, -33, 23, exposure=0.65)
view("Service", (-126,0,0), 100, -126, 19, exposure=0.6)
view("Exploded", (-10,22,24), 304, -66, 24, exposure=0.68, explodedPercent=100)
