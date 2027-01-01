# SCATTO / hand-driven planetary demonstrator. Dimensions in mm.
# Z points from the output shaft toward the crank. The gear pack prints
# together at z=0. Use the separate plates for the rest of the assembly.
from maccad import *

title("Scatto")
cassette = choice("cassette", ["4:1 · touring", "3.5:1 · sprint"], label="Gear cassette")
pin = parameter("pin", 9.0, 8.6, 9.6, 0.02, label="Planet pin diameter (mm)")
flank = parameter("flank", 24, 12, 25, 1, label="Tooth thinning (% module)")
extension = choice("extension", ["Extended", "Retracted"], label="Output position")
drive = choice("drive", ["Square", "Round cross-drilled"], label="Output tip")
fit = parameter("fit", 0.30, 0.15, 0.55, 0.05, label="Output slide per side (mm)")
thread = parameter("thread", 0.27, 0.10, 0.30, 0.01, label="Nut radial clearance (mm)")
finish = choice("finish", ["Coral", "Regatta", "Graphite"], label="Crank finish")

ink = color("#172334",.41,.33,"satin")
marine = color("#066383",.43,.29,"anodized")
gold = color("#FFC265",.65,.24,"turned")
silver = color("#B3BFCE",.49,.26,"brushed")
coral = color("#FF4C14",.29,.29,"enamel")
accent = coral
if finish == "Regatta":
    accent = color("#00BDB6",.23,.3)
if finish == "Graphite":
    accent = ink

# Each cassette retains the same ring blank, planet bearings and drive keys.
# Pitch radii add up to 54 in both, with three equally indexed planet pins.
ring, sun, module = 54, 18, 2.0
if cassette == "3.5:1 · sprint":
    ring, sun, module = 60, 24, 1.8
planet = (ring-sun)/2
pcd = module*(planet+sun)
reduction = 1+ring/sun
thin = module*flank/100
rivets = BoltCircle(6,123,pi/6)

def disc(name,x,y,z0,z1,d,mat=ink,hole=0):
    return Cylinder(d,z1-z0,center=(x,y,(z0+z1)/2),bore=hole,name=name,material=mat)

def pad(name,x,y,z0,z1,w,h,r=0,a=0,mat=ink):
    return Box(w,h,z1-z0,center=(x,y,(z0+z1)/2),radius=r,angle=a,name=name,material=mat)

def radial(target,n,u,phase,z0,z1,w,d,r,add=False):
    for i in range(n):
        a = tau*i/n+phase
        tab = pad("Profile",u*cos(a),u*sin(a),z0,z1,w,d,r,a)
        if add:
            target.join(tab)
        else:
            target.cut(tab)

# Sliding tailstock. The short triangular carrier floats inside the rear
# bearing plate. Three journal ends ride under the upper keeper.
group("Carrier",distance=39,direction=(0,0,-1))
output = joint("Carrier",axis=Z,ratios=(1/reduction,0,0))
spider = disc("Carrier",0,0,-7.45,-.55,39,marine)
radial(spider,3,23,0,-7.45,-.55,pcd-31,17,7,True)
spider.cut(pad("Square socket",0,0,-8,0,21.2,21.2,1.2))
for x,y in BoltCircle(3,pcd):
    spider.join(disc("Journal",x,y,-1,11.4,pin))
for x,y in BoltCircle(3,57):
    spider.cut(disc("Web hole",x,y,-8,1,7))

# A detachable barrel lets the carrier and rear frame both print flat.
# The widened shoulder is trapped in a matching counterbore.
group("Output barrel",distance=82,direction=(0,0,-1))
barrel = disc("Output barrel",0,0,-40,-7.85,30,marine)
barrel.join(disc("Thrust flange",0,0,-10,-7.85,35))
barrel.join(pad("Drive tang",0,0,-9,-1,20.4,20.4,1.3))
barrel.cut(pad("Drive socket",0,0,-42,1,14+2*fit,14+2*fit,1.25))
barrel.cut(Cylinder(5,40,center=(0,0,-31),axis=X,name="Index bore"))

group("Sliding drive",distance=109,direction=(0,0,-1))
travel = 0
if extension == "Extended":
    travel = 14
shaft = pad("Output shaft",0,0,-46-travel,-2-travel,14,14,1.1,mat=accent)
for level in (-31,-17):
    shaft.cut(Cylinder(5,24,center=(0,0,level-travel),axis=X,name="Index hole"))
shaft.join(disc("Stop collar",0,0,-51-travel,-45.5-travel,27))
if drive == "Square":
    shaft.join(pad("Square tip",0,0,-68-travel,-50-travel,12,12,.8))
else:
    shaft.join(disc("Round tip",0,0,-68-travel,-50-travel,13))
shaft.join(Cylinder(13,7,taper=26.5/13,center=(0,0,-54.25-travel),name="Shoulder"))
shaft.cut(Cylinder(4.5,22,center=(0,0,-60-travel),axis=X,name="Cross bore"))
group("Index key",distance=50,direction=X)
key = Cylinder(4.3,34,axis=X,center=(.5,0,-31),name="Index key",material=gold)
key.join(Cylinder(8,3,axis=X,center=(17,0,-31),name="Pull tab"))

# The planets spin relative to their orbiting journals. The planet phase
# puts a tooth space on the line joining the sun and each journal.
for i in range(3):
    a = i*tau/3
    x,y = pcd*cos(a)/2,pcd*sin(a)/2
    group("Planet "+str(i+1),distance=15,direction=Z)
    joint("Planet "+str(i+1),axis=Z,pivot=(x,y,0),parent=output,ratios=(-ring/planet/reduction,0,0))
    gear = Gear(planet,module,12,bore=10,center=(x,y,6),name="Planet "+str(i+1),material=gold,phase=pi/planet,thinning=thin)
    gear.holes(BoltCircle(6,module*10,pi/6),module*2.75)

group("Input wheel",distance=15)
inputWheel = joint("Crank",axis=Z)
wheel = Gear(sun,module,12,center=(0,0,6),name="Sun",material=accent,thinning=thin)
wheel.cut(pad("Square drive",0,0,-1,13,13.6,13.6,1))
wheel.holes(BoltCircle(6,24,pi/6),3.8)
fixed()
group("Ring")
rim = Gear(ring,module,12,center=(0,0,6),name="Ring",material=ink,rim=66.5-module*(ring+2.5)/2,thinning=thin)
rim.holes(rivets,6.6)
rim.holes(BoltCircle(30,134.2),4.4)

# Stator and keeper. A recessed annular lip captures the planets. The
# three spokes retain the sun and pilot the handle on its cylindrical land.
group("Rear frame",distance=60,direction=(0,0,-1))
rear = disc("Rear frame",0,0,-13,0,136,marine,31)
rear.cut(disc("Seat",0,0,-8,1,103))
rear.cut(disc("Thrust recess",0,0,-10.5,-7,36))
rear.holes(rivets,6.6)
radial(rear,6,36,0,-14,-7,26,22,7)
rear.holes(BoltCircle(30,137.2),4.8)

group("Keeper",distance=49)
cover = disc("Keeper",0,0,12,17.4,136,silver,94)
cover.cut(disc("Lip",0,0,11,12.6,113.4))
radial(cover,3,30,pi/3,12.6,17.4,51,8,3.5,True)
cover.join(disc("Pilot",0,0,12.6,17.4,32))
cover.cut(disc("Bearing",0,0,12,18,21))
cover.holes(rivets,6.6)
radial(cover,6,54,0,11,18,4.6,21,2.2)
cover.holes(BoltCircle(24,136,pi/24),5)
cover.holes(BoltCircle(12,123,pi/12),5.4)
radial(cover,3,32,pi/3,11,18,21,3.2,1.5)

# Six removable, split push fasteners. The oversized tapered tip snaps
# below the lower plate. Pinch both tails together to disassemble.
group("Snap studs",distance=75)
for i,point in enumerate(rivets):
    x,y = point
    stud = disc("Latch "+str(i+1),x,y,-15.4,18,5.9,accent)
    stud.join(disc("Head",x,y,17.4,20,11))
    stud.join(disc("Barb",x,y,-14.5,-13.4,7.8))
    stud.join(Cylinder(4.4,2.6,taper=7.8/4.4,center=(x,y,-15.7),name="Ramp"))
    stud.cut(pad("Spring slit",x,y,-18,1,2.3,12),
             pad("Spring flat",x,y-4.2,-18,-12.5,9,4),
             pad("Spring flat",x,y+4.2,-18,-12.5,9,4))
    stud.cut(pad("Driver slot",x,y,18.7,21,8,2,0.9,i*pi/3))

# A 13 mm square tenon keys the removable crank into the sun. The lower
# flange sits on the pilot. The split operation is a real through slot.
group("Crank",distance=92)
armJoint = joint("Driver",axis=Z)
arm = pad("Crank arm",38,0,22,30,101,25,12,mat=accent)
arm.join(disc("Boss",0,0,17.9,23,30))
arm.join(disc("Journal",0,0,12.1,19,20))
arm.join(pad("Drive key",0,0,.5,14,13,13,1.3))
arm.cut(pad("Web opening",39,0,21,31,43,12,5.9))
for x in (21,38,55):
    arm.cut(pad("Side groove",x,-12.5,24.5,27.5,13,2.2,1),pad("Side groove",x,12.5,24.5,27.5,13,2.2,1))
arm.cut(disc("Cap recess",0,0,26.6,31,15))
arm.cut(disc("Cap bore",0,0,0,28,7))
arm.cut(pad("Socket",76,0,21.5,24,17.7,17.7,1))
arm.cut(disc("Knob seat",76,0,21,31,14.7))
plug = disc("Hub button",0,0,26.6,30.6,14.2,ink)
plug.join(disc("Spigot",0,0,21.5,28,6.5))
plug.cut(pad("Index",0,0,29,32,10,2,.8))
# Mating 12 x 3 leadscrew and dial share their thread generator. The
# flat post head resists rotation in a square pocket below the handle.
group("Adjuster",distance=62)
post = LeadScrew(12,3,24,center=(0,0,12),name="Grip post",material=ink)
group("Tension dial",distance=135)
dial = MatchingNut(post,15,thread,name="Tension dial",material=accent)
dial.move((58,0,50.5))
dial.holes(BoltCircle(12,19),3)
group("Adjuster",distance=62)
post.move((76,0,44.5))
post.join(disc("Plain land",76,0,21.4,45.2,14))
post.join(pad("Anti-turn",76,0,20.6,23.8,17,17,1.1))
# The grip remains free about its post. A counter-turn holds it steady.
group("Grip",distance=112)
joint("Grip",axis=Z,pivot=(76,0,0),parent=armJoint,ratios=(-1,0,0))
grip = disc("Free grip",76,0,30.8,49.8,27,marine,15)
grip.holes(BoltCircle(18,29),4)
grip.join(disc("Upper lip",76,0,48.5,50,28,ink,15),disc("Lower lip",76,0,30.6,32.1,28,ink,15))
fixed()
view("Scatto",(10,0,4),85,-113,49,exposure=.46,lightRotation=-13,gradientStart="#051020",gradientEnd="#324858")
view("Planetary",(9,0,6),91,-78,72,exposure=.55,lightRotation=-35)
view("Output",(3,0,-15),112,-55,-30,exposure=.53)
view("Exploded",(6,0,6),198,-58,22,exposure=.62,explodedPercent=100)
view("Gear train",(8,0,11),79,-58,59,exposure=.41,lightRotation=-34,gradientStart="#080914",gradientEnd="#2B4050")
