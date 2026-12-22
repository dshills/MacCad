#!/usr/bin/env python3
"""Build Fantasia from editable features and a single primary drive."""
import json
from math import sin, cos, pi, radians
from pathlib import Path
from toymaker import (Toy, enamel, Nautilus, uid, X, Y, Z, FRONT, angles, TEAL,
                      RED, SUN, MILK, JADE, INK, MINT, CORAL, PINK, SKY, BLUE,
                      LIME, WHITE, ORANGE, PLUM, GOLD)

MODEL = "316 Fantasia.maccad"
SAGE, LEAF, PINE, BARK, AMBER, AQUA, BERRY, VIOLET, LAPIS, NIGHT, PETAL, PEACH = [
    enamel(c) for c in ("9DDE69","359953","087464","843F2B","ED7333","05B7D3",
                        "C12D57","8261C2","233F75","071D3F","FFCECF","FFB664")]


class Forest(Toy):
    def __init__(self):
        super().__init__(316)
        self.explode = {}

    def layer(self, title, direction=Z, amount=50):
        self.joint = None
        self.group = title
        self.explode[title] = (direction,amount)

    def button(self, name, x, y, z, radius, color, depth=1, bore=0):
        return self.disc(name,x,z,y-depth,y,radius,color,bore,Y)

    def star(self,name,x,y,z,r,color=GOLD,n=5):
        self.poly(name,[(x+s*cos(t),z+s*sin(t)) for i,t in enumerate(angles(2*n,pi/2))
                        for s in [r if i%2==0 else r*.46]],y-1.4,y,color,Y)

    def cone(self,name,x,y,z,r,h,c,scale=.08):
        self.ring(name,z,z+h,r,c,base=(x,y,0),endScale=scale)

    def cue(self,name,start,rise,hold,fall,travel,axis=Z,pivot=(0,0,0),slide=True,parent=None):
        i=self.drive(name,parent,axis,pivot,(1,0,0),slide)
        p=[(0,0),(start,0),(start+rise,travel),(start+rise+hold,travel),(start+rise+hold+fall,0),(360,0)]
        self.joints[i].update(track=[dict(phase=a,value=v) for a,v in dict(p).items()])
        return i

    def case(self):
        self.layer("Music box",(0,0,-1),28)
        for bottom,top,inset,c,n in [(0,5,5,NIGHT,"Feet"),(5,8,2,GOLD,"Lower brass rail"),
                                     (8,12,0,BERRY,"Cherry piping"),(12,47,3,TEAL,"Cabinet"),
                                     (47,50,0,GOLD,"Upper brass rail"),(50,54,1,MILK,"Ivory rim"),
                                     (54,58,4,LEAF,"Meadow")]:
            self.pad(n,0,0,bottom,top,304-2*inset,148-2*inset,32-inset,c)
        self.pad("Proscenium",0,29.5,-72,-71,236,33,12,NIGHT,Y)
        for x in [-113,-85,-57,-29,29,57,85,113]:
            self.star("Parade star",x,-72,29,5 if abs(x)>100 else 7,SUN)
        for x in range(-112,113,14):
            for z in (15,44):
                self.button("Marquetry",x,-71.5,z,1.1,GOLD)
        self.layer("Escapement",FRONT,32)
        for j in range(-3,4):
            x,z=j*27,29.5
            wheel=self.drive("Handle" if j==0 else f"Idler {j}",None,FRONT,(x,0,z),(1 if j%2==0 else -1,0,0))
            self.gear("Drive gear "+str(j),18,1.5,4,6,(x,-73.5,z),GOLD if j%2==0 else PEACH,(pi/2,0,0),phase=(j%2)*pi/18)
            self.features[-2]["parameters"]["toothThinning"]=.2
            self.button("Gear cap",x,-77.5,z,7,LAPIS if j else RED,1.4)
            self.button("Bearing",x,-79,z,3.2,GOLD,1.2)
            self.button("Inlay",x,-80,z,1.7,RED if j else INK,1.3)
            for a in angles(5):
                self.button("Lightening",x+9.25*cos(a),-77.45,z+9.25*sin(a),1.8,TEAL,.15)
            if not j:
                self.pad("Crank arm",9,29.5,-85,-81,28,8,3.8,GOLD,Y)
                self.button("Fastener",0,-85,z,3,TEAL,1.8)
                self.button("Grip arbor",18,-85,z,2,GOLD,18)
                self.egg("Cherry crank",18,-100,z,6,9,6,RED)
        self.layer("Fascia",(0,-1,0),24)
        for x in [-104,104]:
            self.button("Rosette",x,-73,29,12,BERRY,2)
            self.button("Bezel",x,-75,29,10,GOLD,1.5)
            self.button("Face",x,-76.5,29,8.6,LAPIS,1)
            self.star("North star",x,-78,29,7,MILK,6)

    def pine(self,x,y,z,h,i):
        self.stick("Trunk",(x,y,z),(x,y,z+h*.55),h*.052,BARK)
        for j,c in enumerate([(PINE,TEAL,JADE),(LEAF,JADE,SAGE),(TEAL,PINE,JADE)][i%3]):
            self.cone("Fir tier",x,y,z+h*(.17+j*.19),h*(.245-j*.042),h*.445,c)
        self.egg("Golden bud",x,y,z+h,1.8,1.8,2.4,GOLD)

    def mushroom(self,x,y,z,r,c):
        self.cone("Stipe",x,y,z,r*.44,r*1.24,MILK,.72)
        self.egg("Toadstool",x,y,z+r*1.22,r,r,r*.68,c)
        for a in angles(5):
            self.egg("Sugar dot",x+r*.64*cos(a),y+r*.64*sin(a),z+1.72*r,r*.17,r*.17,r*.105,MILK)

    def flower(self,x,y,z,r,c):
        self.stick("Stem",(x,y,57),(x,y,z),.75,PINE)
        for a in angles(5,pi/2):
            self.button("Petal",x+r*.57*cos(a),y,z+r*.57*sin(a),r*.43,c,1.8)
        self.button("Pollen",x,y-1.8,z,r*.38,SUN,1.3)

    def garden(self):
        self.layer("Fir grove",Y,50)
        for i,(x,y,h) in enumerate([(-117,27,80),(-99,49,103),(-71,47,74),(-36,49,49),
                                    (43,45,102),(68,51,59),(128,27,76),(132,1,53)]):
            self.pine(x,y,58,h,i)
        for i in range(15):
            x=-122+17*i
            self.egg("Fern",x,20+5*sin(i*3),60,12,10,10+5*sin(i*11),[PINE,LEAF,JADE,SAGE][i%4])
        self.layer("Forest floor",(-1,0,0),39)
        for i,(x,y,r) in enumerate([(-122,-20,11),(-106,-30,7),(-50,-14,8),(-38,-13,5),
                                     (88,-7,7),(112,-8,11),(122,-19,6)]):
            self.mushroom(x,y,58,r,[RED,CORAL,BERRY][i%3])
        for i,(x,y) in enumerate([(-127,-38),(-112,-46),(-105,-40),(-55,-33),(-46,-36),
                                  (39,-35),(48,-35),(93,-36),(100,-32),(111,-43),(116,-35)]):
            self.flower(x,y,67+(i*7)%11,4+(i%3),[MILK,PINK,RED,VIOLET][i%4])


    def fox(self):
        x,y=-77,-16
        self.layer("Fox",(-1,0,1),56)
        self.cue("Fox leap",22,92,20,123,21)
        self.egg("Chestnut body",x,y,87,14,12,19,AMBER,12)
        self.egg("Bib",x+3,y-9,90,10,4,14,MILK,15)
        for i in [-1,1]:
            self.egg("Fox boot",x+i*7,y-2,70,6.6,8,4.2,BARK)
            self.egg("Sleeve",x+11*i,y-6,88,4,5,11,AMBER,32*i)
            self.egg("Paw",x+16*i,y-7,95,3.8,4.4,4.4,BARK)
        self.egg("Scarf",x+2,y,102,16,13,5,RED)
        self.egg("Knot",x-8,y-11,101,5,4,5,BERRY)
        self.egg("Silk",x-17,y-5,98,5,3,13,RED,54)
        self.egg("Silk tail",x-20,y-4,105,4,3,12,BERRY,-64)
        self.stick("Jump rod",(x,-14,32),(x,-14,90),2.3,GOLD)
        self.egg("Brush",x-23,y+4,94,8,7,22,AMBER,-43)
        self.egg("White tip",x-37,y+4,108,6.6,6.5,11,MILK,-37)
        x+=3
        self.egg("Fox",x,y,122,25,17,21,ORANGE)
        for i in [-1,1]:
            pts=[(x+i*5,137),(x+i*22,128),(x+i*20,152)]
            self.poly("Ear",pts,y-4,y+4,AMBER,Y)
            self.poly("Inner ear",[(x+i*11,137),(x+i*19,133),(x+i*18,146)],y-4.7,y-4,BARK,Y)
            self.egg("Cream cheek",x+i*10,y-9,115,14,8,9.5,MILK,i*23)
            self.eye("Sparkle",x+i*10,y-15.3,125,3.35)
            self.egg("Blush",x+i*16,y-16.3,117,3.3,1.3,1.7,PINK)
        self.egg("Fox snout",x,y-17,116,8,4.4,6,MILK)
        self.egg("Button nose",x,y-21,119,4,2,2.8,INK)
        self.egg("Nose glint",x-1,y-22.8,120,.85,.6,.65,WHITE)
        self.egg("Smile",x,y-20,112,1.5,1.1,1.2,BARK)

    def bunny(self):
        x,y=68,-17
        self.layer("Carrot basket",(1,0,0),43)
        self.cone("Basket",x,y,58,18,19,AMBER,1.24)
        for z,r,c in [(60,19,GOLD),(67,21,PEACH),(74,23,PEACH),(78,24,GOLD)]:
            self.disc("Braided willow",x,y,z,z+2,r,c,r-3)
        for a in angles(18):
            self.stick("Reed",(x+18*cos(a),y+18*sin(a),59),(x+22*cos(a),y+22*sin(a),78),.95,BARK)
        self.layer("Bunny",(1,0,1),70)
        self.cue("Bunny",0,90,90,110,16)
        self.egg("Bunny body",x,y,83,16,13,18,MILK)
        self.egg("Tummy",x,y-8,85,13,8,12,WHITE)
        self.stick("Bunny pushrod",(x,y,37),(x,y,85),2.25,GOLD)
        for i in [-1,1]:
            self.egg("Marshmallow foot",x+i*10,y-17,83,6,5,5,WHITE)
            self.egg("Velvet ear",x+i*11,y,129,7,6,21,MILK,i*12)
            self.egg("Rose lining",x+i*11,y-4.3,130,4.2,2.6,17,PINK,i*12)
        self.egg("Bunny",x,y,105,22,16.5,19,WHITE)
        for i in [-1,1]:
            self.eye("Starlight",x+i*9,y-15.2,107,3.1)
            self.egg("Cheeks",x+i*14,y-12.8,101,3.6,1.45,2,PINK)
            self.egg("Muzzle",x+i*3,y-16,100,4,2.4,3.4,MILK)
            self.egg("Bow",x+i*4,y-15,91,4.6,3.4,3.6,JADE)
        self.egg("Bow button",x,y-17.5,91,2.4,1.6,2.4,GOLD)
        self.egg("Nose",x,y-18.5,103,2.2,1.6,1.6,BERRY)
        self.egg("Carrot",x+12,y-16,89,4,3.4,10,ORANGE,34)
        for i in [-1,0,1]:
            self.egg("Carrot leaf",x+18+i*2,y-17,100,1.6,1.4,4.6,JADE,20+32*i)

    def owl(self):
        self.layer("Tree house",Z,35)
        self.cone("Hollow tree",0,28,58,26,78,BARK,.62)
        for a in angles(14):
            self.stick("Bark",(23*cos(a),28+23*sin(a),59),(14*cos(a),28+14*sin(a),133),3,AMBER)
        self.stick("Perch",(-32,22,134),(36,21,135),5,BARK)
        self.stick("Branch",(-4,28,102),(-32,22,133),5.3,BARK)
        self.stick("Branch",(8,27,98),(38,20,117),5.5,AMBER)
        self.pad("Door",0,75,1,8,21,34,10,TEAL,Y)
        self.button("Latch",6,0,71,1.5,GOLD,2.5)
        self.button("Dial surround",0,10,111,16,GOLD,7)
        self.button("Dial",0,3,111,14.5,MILK,2)
        for a in angles(12):
            self.button("Hour mark",12*cos(a),1,111+12*sin(a),1,TEAL)
        self.drive("Forest clock",None,FRONT,(0,0,111),(-1,0,0))
        self.pad("Minute hand",0,116,-2,0,2.4,12,1,RED,Y)
        self.button("Clock pin",0,-2,111,2.5,GOLD)
        self.joint=None
        self.egg("Owl coat",0,20,153,17,13,18,TEAL)
        self.egg("Waistcoat",0,10,152,13,5,12,MILK)
        for i in [-1,1]:
            self.egg("Folded wing",16*i,17,153,5,8,12,LAPIS,i*17)
            for j in [-1,0,1]:
                self.egg("Talon",i*8+j*2.8,16,139,1.8,5,3,SUN)
        for i in [-1,0,1]:
            self.button("Feather",i*6,5,152,1.9,PEACH)
        self.layer("Wise owl",Z,75)
        self.wave("Owl looks around",Z,(0,20,171),36)
        self.egg("Owl",0,20,178,24,18,20,LAPIS)
        for i in [-1,1]:
            self.poly("Ear tuft",[(i*8,193),(i*23,202),(i*20,183)],13,23,TEAL,Y)
            self.button("Owl spectacle",i*10.3,10,179,11.7,GOLD,7.5)
            self.button("Owl eye",i*10.3,2.5,179,10.3,MILK,1.3)
            self.button("Amber iris",i*10.3,1.2,179,7.3,SUN,1.6)
            self.eye("Curious eye",i*10.3,-.8,179,5.3)
        self.poly("Beak",[(-4,172),(4,172),(0,165)],-2,5,ORANGE,Y)
        self.egg("Cap",0,18,197,16,14,5.5,RED)
        self.egg("Pom",1,18,203,3.7,3.7,3.4,GOLD)

    def woodpecker(self):
        self.layer("Woodpecker",X,30)
        self.cue("Peck",120,38,6,40,-24,FRONT,(31,18,123),False)
        self.egg("Woodpecker",31,18,129,8,8,13,INK,-12)
        self.egg("Belly",28,12,129,5,3,9,MILK)
        self.egg("Cheek",27,18,141,9,7,8,MILK)
        self.egg("Crest",30,18,147,4,5,8,RED,61)
        self.eye("Bird eye",25,11,142,2.2)
        self.poly("Bill",[(20,143),(20,138),(9,141)],15,19,SUN,Y)
        self.egg("Tail",39,18,121,3.6,3,10,LAPIS,-47)
        self.egg("Wing",35,12,132,5,3,10,TEAL,-36)


    def mill(self):
        self.layer("Windmill",(1,1,0),42)
        x,y=91,28
        self.cone("Tower",x,y,58,20,80,MILK,.63)
        for z,r,h,c in [(59,21,3,RED),(110,18,4,TEAL),(138,16,3,GOLD)]:
            self.disc("Mill band",x,y,z,z+h,r,c)
        self.cone("Copper roof",x,y,141,19,30,RED)
        self.egg("Finial",x,y,172,3,3,4,GOLD)
        self.pad("Stable door",x,71,6,13,14,26,6,BARK,Y)
        self.button("Rose window",x,13,95,7,TEAL,5)
        self.button("Windowpane",x,8,95,5,SUN,1)
        self.layer("Sails",(1,-1,1),45)
        z=133
        self.drive("Windmill",None,FRONT,(x,y,z),(-1,0,0))
        self.button("Windshaft",x,21,z,4,TEAL,26)
        for i,a in enumerate(angles(4,pi/4)):
            def p(u,v):
                return x+u*cos(a)-v*sin(a), z+u*sin(a)+v*cos(a)
            self.poly("Blade", [p(9,1),p(36,1),p(36,12),p(16,7)],0,2.5,[BERRY,JADE,BERRY,JADE][i],Y)
            self.pad("Spar",*p(19,0),-2,1,39,2.6,1.2,GOLD,Y,a)
            for k in range(4):
                self.poly("Sail batten",[p(19+4*k,1),p(20+4*k,1),p(20+4*k,7+k),p(19+4*k,7+k)],-.9,0,MILK,Y)
        self.button("Hub",x,-2,z,7.5,RED,4)
        self.button("Bolt",x,-6,z,4,GOLD,2)

    def skies(self):
        # A rotating celestial arm behind a fixed arched stage.
        self.layer("Night sky",Y,38)
        x,z=0,66
        for y,r,c in [(66,128,GOLD),(64,126,NIGHT),(62,119,LAPIS),(61,117,NIGHT)]:
            arc=[(r*cos(pi*i/48),z+r*sin(pi*i/48)) for i in range(49)]
            self.poly("Sky arch",arc+ [(-r,58),(r,58)],y,y+2,c,Y)
        for i in range(25):
            a=pi*(i+1)/26
            self.button("Firmament",120.8*cos(a),63,z+120.8*sin(a),1.2,MILK)
        for i,(x0,z0) in enumerate([(-98,121),(-71,151),(-33,162),(38,160),(69,149),(85,103),
                                       (-43,132),(0,176),(17,104),(-19,112),(-69,98),(52,119)]):
            self.star("Twinkle",x0,60,z0,4+i%3,SUN,4)
        self.layer("Orrery",Z,75)
        self.wave("Day and night",FRONT,(0,57,102),13)
        self.button("Moon arbor",0,64,102,6,AMBER,11)
        for x0 in [-70,70]:
            self.stick("Orbit arm",(0,56,102),(x0,56,189),1.8,GOLD)
        x,z=-70,189
        self.button("Sun",x,58,z,17,SUN,5)
        for a in angles(12):
            self.pad("Sun ray",x+22*cos(a),z+22*sin(a),54,57,8,4,1.9,GOLD,Y,a)
        self.egg("Sun face",x,52,z,15,5,15,SUN)
        for i in [-1,1]:
            self.eye("Sunbeam",x+i*6,47.4,z+2,1.8)
            self.egg("Rosy",x+i*9,47.7,z-2,2.4,1,1.1,CORAL)
        self.egg("Happy",x,47,z-4,2,1,1.6,BARK)
        x=70
        # Semicircular crescent cutout drawn with two concentric angular sweeps.
        outer=[(x+20*cos(radians(a)),z+20*sin(radians(a))) for a in range(60,301,6)]
        inner=[(x+20+20*cos(radians(a)),z+20*sin(radians(a))) for a in range(234,120,-6)]
        self.poly("Crescent",outer+inner,51,58,MILK,Y)
        self.star("Evening star",x+9,54,z,8,GOLD)
        self.eye("Moon eye",x-9,51,z+3,1.65)
        self.egg("Moon blush",x-11,50,z-2,2,1,1,PINK)
        self.layer("Clouds",Y,76)
        for x,y,z in [(-102,52,158),(104,54,158)]:
            for j in [-1,0,1]:
                self.egg("Cloud",x+j*11,y,z-5*abs(j),11,5,10-3*abs(j),MILK)

    def butterflies(self):
        self.layer("Butterflies",Z,95)
        for n,(x,y,z) in enumerate([(-37,1,162),(39,5,169),(-119,4,119)]):
            self.stick("Butterfly wire",(x,y,62),(x,y,z),.68,GOLD)
            self.egg("Butterfly",x,y-2,z,1.8,2.3,6,BARK)
            for s in [-1,1]:
                self.stick("Antenna",(x,y-2,z+4),(x+4*s,y-2,z+10),.53,BARK)
                self.egg("Antenna tip",x+4*s,y-2,z+10,1,1,1,GOLD)
            for s in [-1,1]:
                self.wave(f"Butterfly {n+1} "+("left" if s<0 else "right"),(0,0,s),(x,y,z),38,ratio=n+2)
                c=[VIOLET,CORAL,SKY][n]
                self.egg("Forewing",x+7*s,y,z+5,5,2.2,9,c,42*s)
                self.egg("Hindwing",x+5*s,y,z-4,4.4,2,6,[PINK,SUN,JADE][n],-30*s)
                self.button("Wing spot",x+9*s,y-1.9,z+7,2.5,MILK,.65)
                self.button("Wing center",x+9*s,y-2.5,z+7,1.35,INK,.55)
            self.joint=None

    def pond(self):
        self.layer("Mill pond",FRONT,44)
        for z,w,h,c in [(58,211,40,TEAL),(59,200,36,SKY),(60,182,33,AQUA)]:
            self.pad("Water",0,-48,z,z+1,w,h,h/2-.15,c)
        for i,(x,y) in enumerate([(-90,-45),(-63,-56),(52,-59),(81,-44),(17,-31),(-13,-52)]):
            self.pad("Ripple",x,y,61,61.7,15+i%3*3,1.5,.7,MILK)
        for i in [-1,1]:
            self.disc("Lily pad",i*72,-49,61,62,9,JADE)
            for a in angles(6):
                self.egg("Lily",i*72+3*cos(a),-49+3*sin(a),63,2,2,3,PINK)
            self.egg("Pollen",i*72,-49,64.5,2,2,2,SUN)
        for i in [-1,1]:
            y,z=-46,69
            self.wave("Trout "+str(i),(i,0,0),(0,0,0),16,True,ratio=1)
            x=37*i
            self.egg("Trout",x,y,z,12,5,6,ORANGE if i==1 else RED)
            self.poly("Tail fin",[(x-i*9,z),(x-i*18,z+6),(x-i*18,z-6)],y-2,y+2,SUN,Y)
            self.egg("Side fin",x-i*3,y-4.7,z,4,1.7,2,PEACH)
            self.eye("Trout eye",x+i*6,y-4.5,z+1,1.5)
            self.stick("Water guide",(x,y,54),(x,y,67),1.1,TEAL)

    def views(self):
        rig=Nautilus.views(self)[0]["pose"]["studio"]
        rig.update(gradientStart="#070F26",gradientEnd="#28556A",gradientAngle=38,
                   occlusionRadiusMM=5,lightRotation=-23,exposure=.22,rimIntensity=158,
                   softboxShape="tall",softboxSize=128,showsGroundShadow=True)
        def shot(n,p,h,yaw,tilt,**settings):
            return dict(id=uid("view "+n),name=n,pose=dict(center=p,radius=h*3,scale=1/(3*1.14),
                    yaw=radians(yaw),pitch=radians(tilt),projection="perspective",studio={**rig,**settings}))
        return [shot("Fantasia",[0,0,102],148,-80,12),
                shot("Foxglove",[-65,-9,110],66,-93,11),
                shot("Peekaboo",[72,-15,101],67,-70,16),
                shot("Starlight",[0,10,158],75,-82,14),
                shot("Workshop",[0,-69,35],56,-65,18),
                shot("Layers",[0,0,119],223,-59,24,explodedPercent=100)]

    def build(self):
        self.case()
        self.garden()
        self.skies()
        self.mill()
        self.woodpecker()
        self.fox()
        self.bunny()
        self.owl()
        self.pond()
        self.butterflies()
        self.layer("Feet",(0,0,-1),15)
        for x in [-114,114]:
            for y in [-42,42]:
                self.disc("Foot",x,y,-6,0,12,GOLD)
                self.diameter("foot_diameter",24)
        doc=self.package()
        doc["explodedView"]=dict(groups=[dict(name=n,id=uid(n+" group"),bodyIds=members,
                direction=self.explode[n][0],distance=self.explode[n][1]) for n,members in self.groups.items()])
        return doc


if __name__=="__main__":
    import argparse
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument("out",type=Path)
    args=cli.parse_args()
    m=Forest().build()
    package=args.out/MODEL
    package.mkdir(parents=True)
    (package/"manifest.json").write_text(json.dumps(m))
    print(len(m["bodies"]),"bodies",len(m["features"]),"features",len(m["compoundMotion"]["joints"]),"joints")
