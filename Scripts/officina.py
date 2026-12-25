#!/usr/bin/env python3
"""Rebuild Officina's native features. Resolve persistent joint anchors with the local MacCad host."""
import argparse
import json
from math import cos, sin, radians, pi
from pathlib import Path
from maccad_mcp import DEFAULT_APP, DocSession, temp_client
from nautilus import uid, Nautilus, angles, add, X, Y, Z, gold, steel, black, red, chrome, rubber, silver
from printable import Build, oblong

NAMES = {367: "Officina Flywheel", 368: "Officina"}
IVORY, IRON, NAVY, CHERRY = "pearlWhite", "castIron", "cobaltMetallic", "rossoMetallic"
INK = dict(hex="#243446", metallic=.56, roughness=.31)
MOSS = dict(hex="#165B61", metallic=.5, roughness=.29)


class Shop(Build):
    def __init__(self, number):
        super().__init__(number)
        self.anchors = []
        self.steps = {}
        self.cameras = []

    def ring(self, *args, **kw):
        super().ring(*args, **kw)
        self.finish()

    def loft(self, *args, **kw):
        super().loft(*args, **kw)
        self.finish()

    def view(self, name, center, half, yaw=-67, pitch=25, **lighting):
        studio = Nautilus.views(self)[0]["pose"]["studio"]
        studio.update(gradientStart="#0A1421", gradientEnd="#43586A", exposure=.27,
                      lightRotation=-28, occlusionRadiusMM=5, gradientAngle=30,
                      softboxShape="tall", softboxSize=127, rimIntensity=154)
        studio.update(lighting)
        self.cameras.append(dict(id=uid("view "+name),name=name,
            pose=dict(center=center,radius=half*3,scale=1/(3*1.14),yaw=radians(yaw),pitch=radians(pitch),
                      projection="perspective",studio=studio)))

    def views(self):
        return self.cameras

    def stage(self, name, distance=0, direction=Z):
        self.group = name
        self.steps[name] = (distance, direction)

    def model(self):
        result = self.package()
        groups = []
        for name, (length, direction) in reversed(self.steps.items()):
            ids = [k for k in self.groups[name] if k in self.live]
            groups.append(dict(name=name,id=uid("lift "+name),direction=direction,distance=length,bodyIds=ids))
        result["explodedView"] = dict(groups=groups)
        return result

    def wheel(self):
        # A flat-running PLA flywheel. The thrust washer is the hinge datum.
        self.stage("Base",0)
        base = self.pad("Plinth",0,0,0,8,100,88,12,black)
        self.cut(base,[self.disc(None,0,0,-1,9,3.3), self.disc(None,0,0,-1,4.4,6.25)],"Recess axle head")
        self.stage("M6 axle",17,(0,0,-1))
        axle = self.disc("M6 × 25 axle",0,0,4.4,29.4,3,steel)
        self.join(axle,[self.disc(None,0,0,.4,4.5,5.77,steel)],"Axle head envelope")
        self.stage("Lower washer",7)
        washer = self.disc("Thrust washer",0,0,8,9.6,6,steel,3.2)
        self.stage("Rotor",17)
        rotor = self.disc("Perforated wheel",0,0,9.6,19.6,38,CHERRY)
        self.diameter("rim_diameter",76)
        tools = [self.disc(None,0,0,9,20,3.35)]
        for a in angles(8):
            tools.append(self.disc(None,22*cos(a),22*sin(a),9,20,7))
            self.diameter("port_diameter",14)
        self.cut(rotor,tools,"Eight reliefs and axle bore")
        self.stage("Top washer",29)
        upper = self.disc("Top washer",0,0,20,21.6,6,steel,3.2)
        self.stage("Locknut",39)
        nut = self.poly("M6 locking nut",[(5.774*cos(a),5.774*sin(a)) for a in angles(6)],21.6,27.6,gold)
        self.cut(nut,[self.disc(None,0,0,21,28,3)],"Nut thread envelope")
        self.anchors.append(("Flywheel",washer,rotor,(0,0,9.6),"hinge",-pi,pi))
        self.view("Officina",(0,0,10),46,-63,38)
        self.view("Assembly",(0,0,31),64,-60,21,explodedPercent=100)
        self.view("Deck",(0,0,8),53,-90,82)
        m = self.model()
        parts = {nut:("M6-N",.34),axle:("M6-25",.48),upper:("M6-W",.05),washer:("M6-W",.05)}
        for b in self.bodies:
            k = b["id"]
            if k in parts:
                code,price = parts[k]
                b.update(densityKgM3=7850,procurement=dict(code=code,source="buy",unitPrice=price,material="Steel"))
            elif k in self.live:
                b.update(densityKgM3=1240,procurement=dict(code="OF-01" if k==base else "OF-02",
                         source="make",unitPrice=1.7 if k==base else 1.1,material="PLA"))
        m["workshop"]=dict(title="Desktop flywheel",maxMassGrams=165,budgetUSD=5,requiredTools=["10 mm wrench"],
            printMadeParts=True,envelopeMM=[110,100,35],profile=dict(name="Bench printer",tools=["10 mm wrench"],
            printerMM=[180,180,180],flowMM3S=8,materials=["PLA"],hardware=[
                dict(code=k,quantity=q) for k,q in [("M6-N",1),("M6-25",1),("M6-W",2)]]))
        return m

    def workshop(self):
        self.bench()
        self.turning()
        self.vertical(39, True)
        self.vertical(187, False)
        self.vise(92,-71)
        self.lamp()
        self.view("Officina",(0,0,134),202,-69,22)
        self.view("Drive train",(-203,6,165),64,-140,22)
        self.view("Turn",(-133,-6,160),96,-52,18)
        self.view("Bridge",(52,0,208),103,-104,22)
        self.view("Quill",(187,6,210),88,-67,18)
        self.view("Tool chest",(-153,-82,50),78,-108,8)
        self.view("Bench vise",(91,-71,131),33,-45,23)
        self.view("Overhead",(0,0,135),183,-89,62)
        self.view("Stations",(0,0,161),252,-64,27,explodedPercent=100)
        m = self.model()
        self.sourcing()
        m["workshop"]=dict(title="Officina · scale study",envelopeMM=[545,240,345],
            requiredTools=["Mill","Lathe"],profile=dict(name="Model shop",tools=["Mill","Lathe"]))
        return m

    def sourcing(self):
        """Group purchased modules. Keep drawings and stock units distinct for custom solids."""
        owners = {k:group for group,ids in self.groups.items() for k in ids}
        codes = {}
        profiles = {}
        # Repeated unmodified straight extrusions can share a make row. Compare all section
        # dimensions and the vector between stations, independent of their world location.
        for i,feature in enumerate(self.features):
            if feature["type"]!="spatial" or "loft" not in feature["parameters"]:
                continue
            ident = feature["outputs"][0]["bodyId"]
            if self.live.get(ident)!=feature["id"]:
                continue
            path = self.features[i-1]["parameters"]["path"]["_0"]["stations"]
            shape = feature["parameters"]["loft"]["_0"].copy()
            if "polygon" in shape:
                points = shape["polygon"]
                shape["polygon"] = [[round(a-points[0][0],6),round(b-points[0][1],6)] for a,b in points]
            offsets = [add(st["point"],path[0]["point"],-1) for st in path]
            profiles[ident] = json.dumps([shape,offsets],sort_keys=True)
        for b in self.bodies:
            key,name,finish=b["id"],b["name"],b["appearance"]
            if key not in self.live:
                continue
            group=owners[key]
            material,density="Aluminum",2700
            if finish in [steel,chrome,black]:
                material,density="Steel",7850
            elif finish==gold:
                material,density="Brass",8500
            elif finish==rubber:
                material,density="Rubber",1100
            b.update(densityKgM3=density)
            if finish=="walnut":
                b.update(densityKgM3=635,procurement=dict(code="W-220",source="cut",lengthAxis="x",
                         description="Walnut worktop",material="Walnut",unitPrice=22))
                continue
            kit = None
            if name in ["Letter","Badge"]:
                kit = ("ID-01","Printed Officina nameplate")
            elif name in ["Shift columns","Shift chart","Speed plate"]:
                kit = ("ID-02","Lathe speed chart")
            elif name in ["Display bezel","Readout","Digit","Zero"]:
                kit = ("DRO-3","Three-axis readout")
            elif name in ["Gauge face","Depth dial","Pointer"]:
                kit = ("DIAL","Depth gauge")
            elif name in ["Belt return","Flat belt"]:
                kit = ("BELT",group.split()[0]+" belt")
            if kit:
                code,label = kit
                b["procurement"]=dict(source="buy",code=code,group=group+" "+code,description=label)
                continue
            signature=(name,material,str(finish),profiles.get(key,key))
            code=codes.setdefault(signature,"OF-%03d"%(len(codes)+1))
            if name in ["Column","Leadscrew","Hardened way","Tommy bar","Facing blank","Pencil pull"]:
                axis = "z" if name in ["Column","Tommy bar","Facing blank"] else "x"
                b["procurement"]=dict(source="cut",code=code,description=name,material=material,lengthAxis=axis)
            else:
                buy=name in ["Cover screw","Foot stud","Leveling foot","Fastener","Clamp stud","Oil plug","Speed knob"]
                b["procurement"]=dict(source="buy" if buy else "make",code=code,description=name,material=material)

    def bench(self):
        self.stage("Tool chests")
        for x in (-158,158):
            self.pad("Plinth",x,0,6,12,169,158,6,black)
            for i in (-1,1):
                for j in (-1,1):
                    self.disc("Leveling foot",x+i*72,j*67,0,6,8,rubber)
                self.pad("Cabinet upright",x+82*i,0,12,90,6,169,2,INK)
            self.pad("Carcass back",x,81,12,90,161,6,1,IRON)
            for j in range(4):
                z=13+19*j
                if x<0 and j==3:
                    continue
                self.pad("Enamel drawer", x,-78,z,z+17,155,9,2, MOSS if j<3 else CHERRY)
                self.pad("Inset rail",x,-83,z+7,z+14,126,1.4,.4,black)
                self.pad("Pencil pull",x,-85,z+11,z+14,124,4,1,silver)
                self.pad("Brass tab",x-49,-83.5,z+2,z+6,17,1,.4,gold)
        self.stage("Upper tray",60,(0,-1,0))
        stop=self.pad("Drawer stop",-158,76,70,87,154,4,1.5,steel)
        tray=self.pad("Top drawer",-158,-4.5,70,87,154,157,2,CHERRY)
        self.cut(tray,[self.pad(None,-158,-4,73,89,147,148,2)],"Tray recess")
        self.join(tray,[self.pad(None,-158,-85,81,84,124,5,1)],"Integral drawer pull")
        self.anchors.append(("Tool drawer",stop,tray,(-158,74,78.5),"slider",0,110))
        self.stage("Worktop",27)
        self.pad("Bench shadow",0,0,90,94,514,213,6,INK)
        self.pad("Oiled walnut",0,0,94,106,520,220,7,"walnut")
        self.pad("Edge binding",0,0,106,108,517,217,6,steel)
        self.pad("Cutting mat",0,0,108,110,508,209,5,"anodizedBlack")
        for i in range(-24,25):
            self.pad("Rule",10*i,-101,110,110.35,.55,6 if i%5==0 else 3,.2,gold)
        # Graduated collet block across the front of the bed.
        self.pad("Collet rack",-5,-73,110,118,87,24,3,INK)
        for i in range(6):
            x=12*i-35
            self.disc("ER seat",x,-73,118,120,5.4,gold)
            self.disc("Collet",x,-73,120,131,4.9,silver,1+i*.42)
            self.disc("Collet relief",x,-73,127,129,5,black,4.87)
        for j in range(3):
            self.disc("Facing blank",188,-67,110+6*j,116+6*j,21,gold if j==2 else steel,5)
            self.diameter("blank_od",42)
        self.pad("Badge",0,-110,96,104,84,1.1,.4,black)
        self.lettering(0,-110.8,100,1.02)

    def lettering(self,x,y,z,r):
        glyphs = ["75557","74644","74644","72227","74447","75557","75555","72227","75755"]
        for j,idx in enumerate([0,1,2,3,4,3,6,8]):
            for i,bits in enumerate(glyphs[idx]):
                for k in range(3):
                    if int(bits)&(4>>k):
                        self.pad("Letter",x+r*(j*5+k-18.5),z+r*(2-i),y-.35,y+.35,r*.98,r*.98,r*.12,IVORY,Y)

    def wheel_handle(self, pos, axis, r, title):
        x,y,z=pos
        for start,end,radius,finish,hole in [(0,4,r*.36,steel,0),(2,5,r,black,r*.77),(5,5.7,r,chrome,r*.89)]:
            self.ring(title,start,end,radius,finish,hole,axis,pos)
        for a in angles(3,.5):
            v=(cos(a),0,sin(a)) if axis!=X else (0,cos(a),sin(a))
            self.loft("Spoke",[add(pos,axis,3.5),add(add(pos,axis,3.5),v,r*.82)],r*.19,steel)
        self.ring("Crank",5.7,14,1.7,black,axis=axis,base=add(pos,Z,r*.88))
        self.ring("Lock",4,6,2.6,gold,axis=axis,base=pos)

    def turning(self):
        self.stage("Lathe bed",56,(-1,0,0))
        for x in (-205,-65):
            self.pad("Foot",x,7,110,122,46,84,4,MOSS)
        self.pad("Swarf pan",-138,7,122,126,220,99,6,silver)
        self.pad("Web bed",-135,7,126,141,204,56,3,IRON)
        for y in (-12,26):
            self.pad("Hardened way",-135,y,141,146,201,10,1,chrome)
        self.disc("Leadscrew",-26,133,-218,-45,2.5,steel,axis=X)
        for i in range(42):
            self.disc("Lead land",-26,133,-213+i*3.9,-211+i*3.9,2.96,silver,axis=X)
        self.stage("Headstock",70)
        self.pad("Head casting",-209,7,146,207,51,72,7,MOSS)
        self.pad("Upper cover",-209,7,207,213,52,73,6,IVORY)
        self.pad("Speed plate",-209,179,-30,-29,42,34,2,INK,Y)
        for i in range(5):
            self.pad("Shift chart",-209,181+i*2.35,-30.6,-30,35,1,.2,silver,Y)
        for x,c in [(-220,red),(-199,black)]:
            self.disc("Speed knob",x,171,-36,-30,5.5,c,axis=Y)
            self.disc("Knob index",x,171,-37,-36,2.6,chrome,axis=Y)
        for k in range(6):
            self.pad("Shift columns",-224+6*k,186,-30.9,-30.6,.7,11,.15,gold,Y)
        for i in (-1,1):
            for j in (-1,1):
                self.disc("Cover screw",-209+19*i,7+28*j,213,214,2,steel)
            self.disc("Oil plug",-209+i*14,7,213,215,4,gold)
        self.disc("Feed nut",-26,133,-51,-44,5.4,gold,3,X)
        self.pad("Feed support",-47,-22,127,140,7,13,1,MOSS)
        self.wheel_handle((-44,-26,133),X,8,"Lead handwheel")
        fixed=self.disc("Spindle race",7,182,-183.5,-179,24,steel,10,X)
        self.stage("Three jaw chuck",30,X)
        self.drive("Work spindle",None,X,(-179,7,182),(1,0,0))
        chuck=self.disc("Scroll chuck",7,182,-179,-161,23,silver,9,X)
        self.anchors.append(("Lathe spindle",fixed,chuck,(-179,7,182),"hinge",-pi,pi))
        for i in range(3):
            self.disc("Register",7,182,-177+i*6,-176+i*6,23.2,black,23,X)
        self.disc("Jaw seat",7,182,-161,-160,21,steel,9,X)
        for a in angles(3):
            for i in range(3):
                r=13+i*2.4
                self.pad("Jaw",7+cos(a)*r,182+sin(a)*r,-160+2*i,-158+2*i,13-3*i,7,.4,chrome,X,a)
        for a in angles(3,pi/3):
            self.disc("Chuck keyway",7+15*cos(a),182+15*sin(a),-160,-159.5,2.6,black,axis=X)
        self.disc("Workpiece",7,182,-162,-118,6.5,gold,axis=X)
        self.disc("Turned land",7,182,-118,-98,4,gold,axis=X)
        self.joint=None
        self.stage("Change train",37,(-1,0,0))
        for j,(y,z,n,ratio) in enumerate([(7,182,32,1),(7,154,24,-4/3),(7,133,18,16/9)]):
            self.drive("Change gear "+str(j+1),None,X,(-240,y,z),(ratio,0,0))
            self.gear("Change wheel",n,1,6,5,(-243,y,z),gold if j==1 else steel,rotation=(0,pi/2,0),phase=pi/n if j==1 else 0)
            self.features[-2]["parameters"]["toothThinning"] = .08
            self.finish()
            self.disc("Gear arbor",y,z,-245,-233,2.5,chrome,axis=X)
        self.joint=None
        self.stage("Saddle",74,(0,-1,0))
        self.pad("Saddle",-111,7,146,153,44,63,3,silver)
        self.pad("Apron",-111,-31,126,151,42,13,3,MOSS)
        self.pad("Cross slide",-111,-7,153,158,31,73,1.5,steel)
        self.pad("Tool post",-111,-18,158,187,20,18,1.5,black)
        self.pad("Tool holder",-116,-10,178,181,12,25,1,chrome)
        self.poly("Carbide insert",[(-122,-4),(-113,-4),(-119,1)],181,182.8,gold)
        for x in (-116,-106):
            for y in (-22,-14):
                self.disc("Clamp stud",x,y,187,190,2.5,steel)
        self.wheel_handle((-115,-37.5,137),(0,-1,0),12,"Feed")
        self.wheel_handle((-111,-43.5,155),(0,-1,0),8,"Cross feed")
        self.stage("Tailstock",63,X)
        self.pad("Tail slide",-62,7,146,154,37,55,3,steel)
        self.pad("Tail casting",-62,7,154,187,29,29,6,MOSS)
        self.disc("Barrel",7,182,-81,-43,12,MOSS,axis=X)
        self.disc("Tail lock", -61,7,193,197,4,steel)
        self.loft("Lock arm",[(-61,7,195),(-53,-11,198)],3,chrome)
        self.disc("Clamp grip",-53,-11,196,201,3,red)
        self.disc("Live center",7,182,-93,-81,7,chrome,axis=X)
        self.ring("Point",0,5,4,steel,axis=(-1,0,0),base=(-93,7,182),endScale=.04)
        self.wheel_handle((-43,7,182),X,12,"Tail feed")
    def vertical(self,x,mill):
        station="Mill" if mill else "Drill"
        self.stage(station+" base",57,(0,1,0))
        w = 117 if mill else 86
        self.pad(station+" shoe",x,19,110,115,w,122,8,black)
        self.pad(station+" base",x,19,115,128,w-3,118,8,MOSS)
        for i in (-1,1):
            for j in (-1,1):
                self.disc("Foot stud",x+i*(w/2-9),19+j*49,128,131,3,chrome)
        self.disc("Column foot",x,54,128,144,23,IRON)
        self.disc("Column",x,54,144,270,14,chrome)
        if mill:
            self.pad("Dovetail",x,34,129,267,45,15,2,IRON)
            for i in (-1,1):
                self.pad("Gib",x+16*i,26,130,266,6,3,.7,chrome)
            self.pad("Knee",x,-3,128,143,62,61,4,INK)
            self.pad("Cross way",x,-6,143,149,78,55,2,silver)
            self.pad("Table",x,-6,149,157,124,44,2,steel)
            for i in (-1,0,1):
                self.pad("Table land",x,-6+14.5*i,157,161,123,11,.6,silver)
            self.disc("Table feed",-6,153,x+62,x+70,5,gold,axis=X)
            self.wheel_handle((x+70,-6,153),X,13,"X feed")
            self.wheel_handle((x,-36,139),(0,-1,0),11,"Y feed")
        else:
            self.disc("Table clamp",x,54,154,172,19,INK,14)
            self.pad("Table bracket",x,24,154,164,24,58,4,MOSS)
            self.disc("Round table",x,0,164,174,34,silver)
            for i in range(4):
                self.pad("Keyway",x,0,174,174.4,58,2.5,.7,black,a=i*pi/4)
            self.disc("Center relief",x,0,174.4,174.8,6,black)
        self.stage(station+" head",95)
        self.pad("Head",x,21,224,259,55,108,11,IVORY if mill else MOSS)
        if mill:
            self.pad("Digital readout bracket",x-30,14,237,245,16,10,1,silver)
            self.pad("Readout",x-54,236,6,21,39,29,3,INK,Y)
            for j in range(3):
                self.pad("Display bezel",x-58,228+j*8,5,6,26,7,1,black,Y)
                for i in range(4):
                    self.pad("Digit",x-66+5*i,228+j*8,4.8,5,3,4,.6,"anodizedBlue" if j else red,Y)
                self.disc("Zero",x-40,228+j*8,4,6,2,chrome,axis=Y)
            for i in range(10):
                self.pad("Column tooth",x,140+i*8,25,26,8,2,.4,gold,Y)
        else:
            self.pad("Belt housing",x,19,259,265,56,112,19,CHERRY)
            self.disc("Depth dial",x+24,231,-36,-31,8,steel,axis=Y)
            self.disc("Gauge face",x+24,231,-37,-36,6.7,IVORY,axis=Y)
            self.pad("Pointer",x+24,232,-37.5,-37,.8,6,.3,red,Y,.45)
            for i in range(7):
                self.pad("Tach vent",x+27.5,24+i*4,234,248,.8,2,.3,black)
        self.disc("Motor flange",x,54,223,229,23,IRON)
        self.disc("Shaft journal",x,0,265,266,14,silver)
        bearing=self.finish()
        for i in (-1,1):
            self.disc("Fastener",x+i*21,-19,265 if mill else 266,268,2,gold)
        if mill: self.pad("Cap",x,21,259,265,57,110,12,MOSS)
        self.pad("Name plate",x,242,-34,-33,39,19,2,black,Y)
        self.pad("Marker stripe",x,248,-34.3,-34,32,1,.3,gold,Y)
        for i,c in enumerate([red,"anodizedBlue",chrome]):
            self.disc("Control",x-12+i*12,240,-38,-34,3.3,c,axis=Y)
        self.disc("Quill housing",x,0,214,224,20,MOSS)
        self.disc("Quill guide",x,0,210,214,17,silver)
        self.disc("Feed hub",0,241,x+27.5,x+33,10,black,axis=X)
        for a in angles(3,.17):
            origin=(x+31,0,241)
            tip=add(origin,(0,cos(a),sin(a)),35)
            self.loft("Feed lever",[origin,tip],3,silver)
            self.ring("Handle",34,45,3.8,red if mill else black,axis=(0,cos(a),sin(a)),base=origin)
        self.stage(station+" spindle",56,(0,0,-1))
        self.drive(station+" rotor",None,Z,(x,0,210),((0,2,0) if mill else (0,0,2)))
        for z,t,r,c in [(201,210,12,steel),(193,201,13,black),(190,193,10,silver),(186,190,8,gold)]:
            self.disc("Chuck",x,0,z,t,r,c)
        self.disc("Cutter",x,0,178,186,3,chrome)
        for a in angles(8):
            self.disc("Collet rib",x+12.8*cos(a),12.8*sin(a),194,200,.65,steel)
        self.stage(station+" drive",120)
        for j,y in enumerate([0,54]):
            if j:
                self.drive(station+" pulley",None,Z,(x,y,265),((0,2,0) if mill else (0,0,2)))
            for z,r,c in [(265,17,steel),(269,15,gold),(275,17,silver),(278,11,black),(282,12,gold)]:
                disk=self.disc("Step pulley",x,y,max(z,266),z+(6 if z==269 else 3 if z==275 else 4),r,c)
                if not j and z==265:
                    self.anchors.append((station+" spindle",bearing,disk,(x,0,266),"hinge",-pi,pi))
            self.disc("Pulley boss",x,y,286,289,5,chrome)
            self.pad("Timing mark",x+7,y,286,286.4,3,2,.5,red)
        self.joint=None
        for i in (-1,1):
            self.pad("Flat belt",x+16*i,27,269,275,2,54,.2,rubber)
            self.sector("Belt return",269,275,17,15,rubber,base=(x,27+i*27,0),arc=(0,180*i))

    def vise(self,x,y):
        self.stage("Bench vise",78,(0,-1,0))
        self.pad("Vise base",x,y,110,117,81,38,3,MOSS)
        for i in (-1,1):
            self.pad("Slide",x,y+i*12,117,121,80,6,1,silver)
        self.pad("Fixed jaw",x-33,y,121,143,15,37,2,MOSS)
        self.pad("Face",x-24,y,131,143,3,37,.5,steel)
        self.pad("Rear nut",x+33,y,121,132,13,27,2,IRON)
        self.stage("Moving jaw",36,X)
        self.swing("Jaw slide",[],X,(x,y,126),22,True)
        self.joint=len(self.joints)-1
        self.pad("Traveling jaw",x-6,y,121,143,13,37,2,MOSS)
        self.pad("Face",x-14,y,131,143,3,37,.5,steel)
        self.disc("Vise screw",y,126,x+.5,x+48,3,chrome,axis=X)
        self.disc("Handle boss",y,126,x+48,x+55,6,gold,axis=X)
        self.disc("Tommy bar",x+52,y,113,149,1.6,silver)
        self.joint=None

    def lamp(self):
        self.stage("Task light",76,Z)
        self.disc("Lamp foot",-108,81,110,125,17,IRON)
        for j,(p,q) in enumerate([((-108,81,125),(-165,81,261)),((-165,81,261),(-42,81,286))]):
            if j:
                self.drive("Lamp reach",None,Y,p,(1,0,0))
                self.joints[-1]["swing"]=9
            for t in (-1,1):
                self.loft("Parallel link",[add(p,Z,t*5),add(q,Z,t*5)],5,MOSS)
            self.disc("Lamp pivot",p[0],p[2],74,88,10,steel,axis=Y)
            self.disc("Lock knob",p[0],p[2],70,74,6,gold,axis=Y)
        self.drive("Shade tilt",self.joint,X,(-42,81,286),(1,0,0))
        self.joints[-1]["swing"]=14
        self.disc("Tilt pivot",-42,286,73,89,10,black,axis=Y)
        self.loft("Lamp neck",[(-42,81,286),(-42,46,286)],8,gold)
        self.ring("Shade",0,24,11,CHERRY,axis=(0,-.6,-.8),base=(-42,46,286),endScale=2.2)
        self.ring("Diffuser",24,25,22,"ceramicIvory",axis=(0,-.6,-.8),base=(-42,46,286))

    def resolve(self, doc, m):
        def face(body, point):
            rows = doc.call("get_topology",body=body,kind="face",space="authored",
                            filter=dict(surface="plane",nearPointMM=point,withinMM=.05))["items"]
            assert len(rows)==1, (body,point,len(rows))
            return rows[0]["selector"]
        for name,a,b,p,kind,low,high in self.anchors:
            doc.run("create_joint",name=name,kind=kind,parent=face(a,p),child=face(b,p),
                    minimum=low,maximum=high,position=0)
        joints = doc.manifest()["assemblyJoints"]
        for j in joints:
            j["id"]=uid("joint "+j["name"])
        m["assemblyJoints"]=joints


def generate(number, dest, app=DEFAULT_APP):
    shop = Shop(number)
    model = shop.wheel() if number==367 else shop.workshop()
    with temp_client(app,"--mcp-mode","headless",name="Officina",isolate_home=True,timeout=360) as (client,tmp):
        path = tmp/"Study.maccad"
        path.mkdir()
        (path/"manifest.json").write_text(json.dumps({k:v for k,v in model.items() if k!="workshop"}))
        with DocSession.open(client,path,compact=True) as doc:
            assert not doc.opened["rebuildIssues"],str(doc.opened["rebuildIssues"])[:500]
            shop.resolve(doc,model)
            doc.save()
    dest.mkdir(parents=True)
    (dest/"manifest.json").write_text(json.dumps(model,ensure_ascii=False,separators=(",",":"))+"\n")
    print(number,len(shop.live),"solids",len(shop.features),"features")


if __name__=="__main__":
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument("number",type=int,choices=NAMES)
    cli.add_argument("destination",type=Path)
    cli.add_argument("--app",type=Path,default=DEFAULT_APP)
    args=cli.parse_args()
    generate(args.number,args.destination,args.app)
