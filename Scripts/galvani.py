#!/usr/bin/env python3
"""Generate the editable Galvani five-axis machining center, with the Stradivari tool library."""
import argparse
from math import cos, sin, pi, radians
from pathlib import Path
from uuid import UUID

import nautilus
from nautilus import Nautilus, uid, add, angles, vector, X, Y, Z, black, steel, chrome, silver, copper
from stradivari import Changer, g, HEAD, INK, RUBY, HONEY, LIGHT, WHITE, DOWN, LEFT, FRONT

MODEL = "294 Galvani Five-Axis Machining Center.maccad"
NS = UUID("e890a2c7-fc28-4e59-84e4-f412c07c294f")
TABLE = (735,65,130)
BLUE = dict(hex="#0951A6",metallic=.54,roughness=.24,texture="metallicFlake")
ICE = dict(hex="#D4E4ED",metallic=.41,roughness=.24)
ORANGE = dict(hex="#F6691C",metallic=.47,roughness=.29)
TEAL = dict(hex="#018B96",metallic=.66,roughness=.19)


def pos(x=0,y=0,z=0,a=0,c=0):
    return dict(x=x,y=y,z=z,a=a,c=c)


class Center(Changer):
    def guide(self, label, center, size, depth, *, moving=False):
        """T-shaped guide and captive shoe. Split solids expose every bearing face in MCP."""
        across = {"X":2,"Y":0,"Z":1}[label]
        # depth is normal to the guide and points from shoe to rail.
        def pad(name,offset,w,d,h,color):
            p,s = list(center),list(size)
            p[across] += offset
            p[depth] += d
            s[across],s[depth] = w,h
            self.box(label+" "+name,p[0],p[1],p[2]-s[2]/2,*s,color)
        w,h = size[across],size[depth]
        if moving:
            pad("shoe",0,w+14,0,h,steel)
            for side in (-1,1):
                pad("gib",side*(w/2+5.52),2.96,h/2+3.04,6.08,INK)
                pad("keeper",side*(w/2+2.04),4,h/2+4.58,3,chrome)
        else:
            pad("rail",0,w,0,h,chrome)
            for side in (-1,1):
                pad("flange",side*(w/2+2),4,1.5-h/2,3,steel)

    def ring(self, name, start, end, r, color, inner=0, axis=Z, base=(0,0,0), **opts):
        # The right fork must release the T00 neck horizontally before traverse.
        if name.startswith("Gripper") and tuple(base)==HEAD and inner:
            return self.sector(name, start+.25, end-.25, r, inner+.5, color, base=base, arc=(91,269))
        if name == "Taper receiver":
            # A 24 mm seating band at the gauge line, then clearance into the
            # rotor. The loft subtracts a constant radial wall along the cone.
            return super().ring(name,399,423,35,steel,19,Z,HEAD,endScale=.9,ruled=True)
        if name == "Belleville spring":
            # Conical pairs share the inner rim then the outer rim. Maintain
            # radial clearance to the 16 mm draw rod at the narrow end.
            ascending = (start-492)%10 == 0
            large,small = (16,13) if ascending else (13,16)
            return super().ring(name,start,start+5,large,color,large-4,Z,HEAD,endScale=small/large)
        if name == "Tie rod":
            offset = tuple((v-u)/53 for u,v in zip(HEAD,base))
            base = add(HEAD,offset,55)
        return super().ring(name,start,end,r,color,inner,axis,base,**opts)

    def gauge(self, **formulas):
        if self.features[-1]["name"] == "Taper receiver":
            formulas["amount"] = "35 mm - gauge / 2"
        super().gauge(**formulas)

    def lathe(self, name, axis, base, sections):
        if name == "Rotor":
            sections = [(423,485,35,steel,17),*sections[1:]]
        elif name == "Drawbar":
            sections = [(474,480,16,steel),(480,679,8,chrome),*sections[2:]]
        elif name == "Pneumatic release":
            sections = [*sections[:3],(726,730,45,chrome),*sections[4:]]
        super().lathe(name,axis,base,sections)

    def box(self, name, x,y,z, w,d,h, color, bevel=0):
        if name == "Spine" and x > 155:
            w = 69
        super().box(name,x,y,z,w,d,h,color,bevel)

    def foundation(self):
        self.group = "Mineral bed"
        for x in (-430,305,1040):
            for y in (-259,382):
                self.lathe("Leveling jack",Z,(x,y,0),[(-174,-163,51,black),(-163,-145,45,steel),
                          (-145,-140,41,HONEY),(-140,-116,24,chrome),(-116,-103,37,black)])
        self.box("Sump",305,65,-103,1610,749,58,INK,40)
        self.box("Reveal",305,65,-45,1604,745,9,ORANGE,38)
        self.box("Casting",305,65,-36,1625,764,62,BLUE,45)
        self.box("Changer plinth",-160,65,26,700,720,49,steel,34)
        self.box("Machine pan",648,65,26,907,712,8,steel,22)
        for i in range(19):
            x = 229+46*i
            if min(abs(x-stand) for stand in (510,960)) < 60:
                for sign in (-1,1):
                    self.box("Coolant return",x,65+sign*190,34,29,215,9,black,6)
            else:
                self.box("Coolant return",x,65,34,29,595,9,black,6)
        for y in (-255,385):
            self.box("Swarf trough",646,y,34,870,34,9,INK,8)
        for x in range(-425,1100,65):
            self.box("Stiffener",x,-320,-34,25,12,57,ICE,3)
        self.group = "Bridge"
        for x in (142,1023):
            z = 75 if x==142 else 34
            self.box("Column",x,355,z,128,129,705-z,BLUE,16)
            for dx in (-42,42):
                self.box("Rib",x+dx,281,z,15,20,685-z,ICE,4)
            self.box("Anchor",x,348,z,192,182,26,INK,15)
            for dx in (-78,78):
                self.fasten("Foot bolt",(x+dx,277,z+26),Z,9)
        self.box("Bridge beam",586,330,548,1046,139,179,ICE,16)
        self.box("Bridge cap",586,330,727,1050,145,15,BLUE,10)
        self.box("Arm bracket",148,209,566,53,112,67,INK,6)
        self.box("Arm saddle",155,130,574,72,53,52,BLUE,7)
        for z in (560,687):
            self.guide("X",(623,249.5,z+12.5),(877,22,25),1)
        self.box("X magnetic track",623,251.75,600,877,17.5,70,INK)

    def gripper(self, z):
        # Four independent radial shoes capture the underside of the pull
        # stud. Withdraw before the first pickup and release before return.
        bar = len(self.joints)
        self.spindle()
        self.joints[bar]["parent"] = z
        self.joints[bar]["track"] = [dict(phase=p,value=v) for p,v in
            [(0,0),(12,-3),(160,-3),(175,0),(185,0),(197,-3),(340,-3),(355,0),(360,0)]]
        for i,t in enumerate(angles(4)):
            j = self.drive(f"Collet release {i+1}",bar,vector(t),HEAD,(1,0,0),True)
            self.joints[j]["track"] = [dict(phase=p,value=v) for p,v in
                [(0,0),(6,0),(16,4),(160,4),(169,0),(185,0),(191,0),(200,4),(340,4),(349,0),(360,0)]]
            arc=(90*i-24,90*i+24)
            self.sector(f"Draw finger {i+1}",460,474,12,9.3,steel,base=HEAD,arc=arc)
            self.sector(f"Stud hook {i+1}",457,460,12,6.3,HONEY,base=HEAD,arc=arc)
        self.joint=None

    def gantry(self):
        self.group = "X saddle"
        x = self.drive("X · Traverse",None,X,slide=True)
        self.box("Saddle",285,204,532,181,30,194,BLUE,12)
        # Linear drives with a 0.8 mm air gap. Each axis has two guide
        # strips, four shoes and 0.04 mm running clearance at the guide face.
        self.box("X forcer",285,230.6,604,148,23.2,62,copper)
        self.box("Overarm",302,84,833,272,350,39,ICE,12)
        self.box("Upper riser",285,205,726,181,30,107,INK)
        for dx in (-70,70):
            for z in (560,687):
                self.guide("X",(285+dx,228.73,z+12.5),(36,19.46,25),1,moving=True)
        for xrail in (205,406):
            self.guide("Y",(xrail,50,829),(22,270,8),2)
        self.box("Y magnetic track",304,50,825,78,270,8,INK)
        self.group = "Y carriage"
        y = self.drive("Y · Infeed",x,Y,slide=True)
        self.box("Cross slide",304,65,802,260,112,13,BLUE,8)
        for xrail in (205,406):
            for station in (30,100):
                self.guide("Y",(xrail,station,819.98),(22,30,9.96),2,moving=True)
        self.box("Y forcer",304,65,815,70,90,9.2,copper)
        self.box("Z column",407.5,65,458,39,104,344,BLUE,5)
        for station in (27,103):
            self.guide("Z",(382,station,629),(12,21,338),0)
        self.box("Z magnetic track",382,65,460,12,34,338,INK)
        self.group = "Z quill"
        z = self.drive("Z · Quill",y,Z,slide=True)
        self.box("Quill carriage",364,65,558,6,104,100,BLUE,2)
        for station in (27,103):
            for level in (566,622):
                self.guide("Z",(371.48,station,level+14),(8.96,21,28),0,moving=True)
        self.box("Z forcer",371.1,65,561,8.2,32,92,copper)
        # The radial clamp and two saddle pads back onto the carriage.
        self.ring("Quill clamp",568,634,76,ICE,70,base=HEAD)
        for sign in (-1,1):
            r = 76/cos(radians(1))
            arc = [(r*cos(t),sign*r*sin(t)) for t in (radians(i) for i in range(5,36,2))]
            self.ring("Clamp pad",568,634,76,INK,base=HEAD,up=X,profile="polygon",
                      polygon=arc+[(76,arc[-1][1]),(76,arc[0][1])])
        for dx in (-1,1):
            self.ring("Coolant union",555,568,6.4,steel,base=(285+dx*61,22,0))
            self.loft("Coolant hose",[(285+dx*61,22,555),(285+dx*61,22,526),(285+dx*73,8,474),
                      (285+dx*73,8,394),(285+dx*54,22,352)],10,BLUE)
            self.features[-2]["parameters"]["path"]["_0"]["smooth"] = False
            self.loft("Jet",[(285+dx*54,22,352),(285+dx*44.5,29,331)],11,ORANGE,endScale=.5)
        self.gripper(z)
        return [x,y,z]

    def trunnion(self):
        self.group = "A pedestals"
        for sign in (-1,1):
            x = TABLE[0] + sign*225
            p = (x,65,130)
            r=76/cos(radians(1))
            cradle = [(r*sin(radians(i)),-r*cos(radians(i))) for i in range(60,-61,-2)]
            self.ring("Bearing stand",-43.5,43.5,76,BLUE,axis=X,base=p,profile="polygon",
                      up=Y,polygon=[(-76,-96),(76,-96),*cradle])
            self.lathe("Torque motor",X,p,[(-45,45,76,INK,37),(-46,46,37,chrome,32)])
            self.ring("Trunnion journal", -46,46,32,steel,29.04,X,p)
            side = LEFT if sign < 0 else X
            self.ring("Seal",45,50,72,ORANGE,37,side,p)
            self.ring("Encoder",50,68,64,steel,30,side,p)
            self.screws("Encoder",add(p,side,68),side,52,8,5)
        self.group = "Tilt cradle"
        a = self.drive("A · Trunnion",None,X,TABLE)
        self.ring("A left stub",-296,-163.5,29,steel,axis=X,base=TABLE)
        self.ring("A right stub",163.5,296,29,steel,axis=X,base=TABLE)
        for s in (-1,1):
            self.box("Cheek",735+s*152,65,81,23,122,95,ORANGE,10)
            self.ring("Boss",0,15,44,INK,29,X if s==1 else LEFT,(735+s*163.5,65,130))
        self.box("Rocker",735,65,79,281,150,15,INK,15)
        self.lathe("Direct drive",Z,TABLE,[(-36,-19,112,BLUE,29.04),(-19,-14,113,HONEY,29.04),
                   (-14,-7,115,steel,29.04),(-7,-6.04,53,chrome,30)])
        self.group = "C platter"
        c = self.drive("C · Work spindle",a,Z,TABLE)
        self.ring("C journal",-35,-6,29,steel,axis=Z,base=TABLE)
        self.lathe("Platter",Z,TABLE,[(-6,1,116,black),(1,22,118,steel,7),(22,26,114,chrome,7),
                   (3,20,120,BLUE,118),(19,20,121,HONEY,120)])
        for i,t in enumerate(angles(60)):
            p = add(TABLE,vector(t),120.6)
            self.ring("C graduation",6 if i%5 else 3,16,.6,HONEY,base=p)
        self.group = "Low profile vise"
        # The pilot locates the forging. A central draw stud seats it axially
        # on the raised shoulder. The jaw arcs span the OD below the vanes.
        self.lathe("Fixture",Z,TABLE,[(26,35,106,INK,7.2),(35,39,42,chrome,7.2)])
        for t in angles(8,pi/8):
            p = add(TABLE,vector(t),98)
            self.fasten("Fixture screw",add(p,Z,35),Z,6)
        self.ring("Draw stud",1,120,7,steel,axis=Z,base=TABLE)
        self.ring("Locating sleeve",39,60,7.98,chrome,7,base=TABLE)
        self.ring("Impeller washer",117,120,11.5,steel,7.1,base=TABLE)
        self.ring("Hex head",120,125,11,INK,base=TABLE,profile="polygon",
                  polygon=[(11*cos(t),11*sin(t)) for t in angles(6)])
        self.ring("Torque mark",125,125.2,6,HONEY,base=TABLE,profile="rectangle",height=1.5,up=X)
        for sign in (-1,1):
            center = 0 if sign>0 else 180
            arc = (center-58,center+58)
            self.sector("Jaw",35,59,69,50,TEAL,base=TABLE,arc=arc)
            # Circumscribe the boss so the facets touch instead of gouging.
            self.sector("Soft insert",35,59,50,43/cos(radians(2)),chrome,base=TABLE,arc=arc)
            for theta in (-36,36):
                t = radians(center+theta)
                lug = [radians(center+theta+j) for j in range(-10,11,4)]
                self.ring("Jaw lug",35,42,91,TEAL,base=TABLE,profile="polygon",up=X,
                          polygon=[(r*cos(p),r*sin(p)) for r,ts in [(91,lug),(69,lug[::-1])] for p in ts])
                self.fasten("Jaw screw",add(add(TABLE,vector(t),84),Z,42),Z,5)
        self.group = "Impeller"
        self.lathe("Forging",Z,TABLE,[(39,63,43,steel,8),(63,70,77,silver,8),(70,76,67,HONEY,8)])
        self.ring("Ogive",76,117,28,chrome,24,base=TABLE,endScale=.42)
        # Root sections sit flush on the disc. Sweep a cambered profile
        # upward with progressively smaller chord and a backwards rake.
        u = [i/12 for i in range(13)]
        foil = [(37*f-18.5,12*f*f-4+s*(.4+1.5*sin(pi*f)))
                for s,samples in ((-1,u),(1,u[::-1])) for f in samples]
        for j,t in enumerate(angles(15)):
            self.ring(f"Impeller vane {j+1}",76,106,19,HONEY,base=add(TABLE,vector(t),46.5),
                      profile="polygon",polygon=foil,up=vector(t),twist=20,endScale=.57,endOffset=[-12,3],
                      controls=[dict(fraction=.47,scale=.90,twistDegrees=8,offset=[-4,1])])
        self.joint = None
        return [a,c]

    def cabinet(self):
        self.group = "Enclosure"
        for x in (-487,1096):
            for y in (-295,425):
                self.box("Corner",x,y,26,47,53,855,ICE,9)
                self.box("Edge light",x,y-28,113,12,3,697,LIGHT)
            self.box("Side window",x,65,49,7,656,773,"acrylic")
            self.box("Lintel",x,65,824,44,678,56,ICE,4)
        for y in (-295,425):
            self.box("Top beam",305,y,841,1567,57,53,ICE,6)
            self.box("Strip light",305,y,833,1407,22,8,LIGHT)
        self.box("Back wall",304,435,34,1537,9,807,INK)
        self.box("Door track",305,-308,35,1565,31,31,black)
        self.box("Door header",305,-310,795,1542,29,44,BLUE,5)
        self.group = "Sliding doors"
        for sign in (-1,1):
            i = self.drive("Guard left" if sign<0 else "Guard right",None,X,ratios=(1,0,0),slide=True)
            self.joints[i]["track"] = [dict(phase=t,value=v*sign) for t,v in [(0,0),(24,-618),(334,-618),(360,0)]]
            x = 305+sign*1000
            self.box("Safety glass",x,-309,82,738,6,697,"acrylic")
            for dx in (-374,374):
                self.box("Stile",x+dx,-309,66,16,28,729,ICE,4)
            for z in (66,779):
                self.box("Door edge",x,-309,z,738,24,16,ICE,4)
            self.ring("Grip",318,514,11,black,base=(x-sign*374,-359,0))
            for z in (318,514):
                self.ring("Grip stud",-39,0,15,ORANGE,axis=Y,base=(x-sign*374,-321,z))
        self.joint = None
        self.group = "Control pendant"
        self.box("Operator station",1027,-372,331,174,78,304,INK,13)
        self.box("Bezel",1027,-415,472,151,12,140,steel,4)
        self.box("Display",1027,-422,485,128,4,114,black)
        for i in range(6):
            self.box("Axis display",1013,-425,505+i*15,45+6*i,2,4,LIGHT if i<5 else ORANGE)
        for i in range(4):
            for j in range(6):
                self.box("Soft key",970+j*21,-417,400+i*16,15,12,10,ICE if j<5 else BLUE)
        for x,c in [(978,chrome),(1027,LIGHT),(1076,RUBY)]:
            self.ring("Switch",0,17,15,c,axis=FRONT,base=(x,-410,367))
        self.lathe("Stack light",Z,(1035,418,0),[(894,939,19,black),(939,976,25,LIGHT),
                   (976,979,25,black),(979,1016,25,HONEY),(1016,1019,25,black),
                   (1019,1056,25,RUBY),(1056,1066,24,INK)])

    def views(self):
        studio = Nautilus.views(self)[0]["pose"]["studio"]
        studio.update(gradientStart="#071220",gradientEnd="#566F8B",exposure=.37,lightRotation=41,
                      environmentRotation=38,shadowSoftness=76,softboxSize=115)
        def view(name,p,h,yaw,pitch,**kw):
            return dict(id=uid(name),name=name,pose=dict(center=p,radius=1500,scale=h/(1500*1.14),
                yaw=radians(yaw),pitch=radians(pitch),projection="perspective",studio={**studio,**kw}))
        return [view("Galvani",[300,65,375],879,-103,15),
                view("Work zone",[728,66,289],270,-109,17),
                view("Impeller",[735,65,166],146,-114,38),
                view("Magazine",[-112,56,377],395,-72,17),
                view("Exchange",[158,65,346],231,-97,11),
                view("Fixture",[735,65,190],149,-102,22),
                view("Linear drives",[316,83,655],235,-80,-8),
                view("Service",[282,65,390],1070,-67,24,explodedPercent=100)]

    def assemble(self):
        nautilus.NAMESPACE = NS
        self.foundation()
        self.transfer()
        self.turret()
        axes = self.gantry() + self.trunnion()
        # Complete the double exchange in the first third, then park the arm.
        for joint in self.joints:
            if "track" in joint:
                for stop in joint["track"]:
                    stop["phase"] /= 3
                joint["track"].append(dict(phase=360,value=joint["track"][-1]["value"]))
        self.cabinet()
        self.explode = {"Mineral bed":(DOWN,285),"Bridge":(Y,358),"Exchange arm":(FRONT,254),
            "Spindle tool":(DOWN,211),"Arm drive":(Z,225),"Magazine support":(DOWN,69),
            "Index carousel":(Z,194),"Tool library":(Z,404),"Index motor":(Y,120),
            "Safety screen":(LEFT,193),"Motor spindle":(X,205),"Duplex bearings":(FRONT,219),
            "Drawbar":(Z,323),"X saddle":(Z,278),"Y carriage":(Z,425),"Z quill":(FRONT,203),
            "A pedestals":(X,219),"Tilt cradle":(DOWN,101),"C platter":(Z,124),
            "Low profile vise":(Z,267),"Impeller":(Z,451),"Enclosure":(Y,520),
            "Control pendant":(X,214),"Sliding doors":(FRONT,560)}
        m = self.package()
        cid = lambda name: uid("component · "+name)
        m["components"] = [dict(id=cid(k),name=k) for k in ["Root"]+list(self.groups)]
        branches = {"Spindle tool":"Z quill","Motor spindle":"Z quill","Duplex bearings":"Motor spindle",
                    "Drawbar":"Motor spindle","Y carriage":"X saddle","Z quill":"Y carriage",
                    "Control pendant":"Enclosure","Sliding doors":"Enclosure","Safety screen":"Magazine support",
                    "Tool library":"Index carousel","Index carousel":"Magazine support","Index motor":"Magazine support",
                    "Tilt cradle":"A pedestals","C platter":"Tilt cradle","Low profile vise":"C platter",
                    "Impeller":"Low profile vise","Exchange arm":"Arm drive"}
        for record in m["components"]:
            if record["name"] in branches:
                record["parentID"] = cid(branches[record["name"]])
            if record["name"] in ("Low profile vise","Motor spindle"):
                record["mode"] = "rigid"
        owners = {bid:cid(name) for name,ids in self.groups.items() for bid in ids}
        for i,f in enumerate(self.features):
            if f["outputs"]:
                owner = owners[f["outputs"][0]["bodyId"]]
                f["componentId"] = owner
                if i and not self.features[i-1]["outputs"]:
                    self.features[i-1]["componentId"] = owner
        stops = [(0,),(120,),(135,97),(165,450,0,27),(193,450,0,-22),
                 (221,476,-34,-14,16,85),(248,417,31,-8,-17,174),
                 (274,460,-23,-19,12,265),(295,450,0,22,0,320),
                 (314,450,0,35),(336,98),(351,),(360,)]
        m["compoundMotion"]["machine"] = dict(axes=axes,toolTip=[285,65,288],payload=self.groups["Spindle tool"],
            lower=pos(0,-76,-102,-20,-360),upper=pos(620,56,44,20,360),
            path=[dict(phase=t,position=pos(*p)) for t,*p in stops])
        m.update(documentId=str(NS),parameterIdentities={"gauge":uid("gauge")},
                 parameters=[dict(name="gauge",kind="length",formula=dict(text="38 mm",lengthUnit="mm"))])
        # The cutaway family inherits the gauge. The flag switches the complete
        # enclosure branch and the properties populate configuration drawings.
        m["parameters"].append(dict(name="guard",kind="number",formula=dict(text="1",lengthUnit="mm")))
        m["parameterIdentities"]["guard"] = uid("guard")
        m["configurations"] = []
        for name,number,gauge,guard in [("Production","GV-38",38,1),("Service","GV-38-S",38,0),("Large taper","GV-40",40,1)]:
            family = dict(partNumber=number, properties=dict(title="Galvani · "+name))
            if name=="Production":
                family["properties"]["machine"]="GV-5"
            else:
                family.update(parentID=uid("variant Production"),inherited=[uid("gauge" if guard==0 else "guard")])
            row = dict(id=uid("variant "+name),name=name,family=family,overrides=[
                dict(parameterId=uid("gauge"),parameterName="gauge",bindings={},formula=dict(text=f"{gauge} mm",lengthUnit="mm")),
                dict(parameterId=uid("guard"),parameterName="guard",bindings={},formula=dict(text=str(guard),lengthUnit="mm"))])
            if name=="Production":
                row["options"]=[dict(kind="component",target=cid("Enclosure"),value="if:"+uid("guard"))]
            m["configurations"].append(row)
        m["assemblyDrawing"] = dict(title="Galvani · Five-axis machining center",number="GV-294",organization="MacCad",
            drawnBy="",checkedBy="",axis="y",stationMM=65,fraction=.5,offsets={},revisions=[],
            additionalSections=[dict(id="C",axis="x",stationMM=285,fraction=.5,offsets={}),
                                dict(id="E",axis="x",stationMM=735,fraction=.5,offsets={})])
        return m


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder",type=Path)
    args = parser.parse_args()
    args.folder.mkdir(exist_ok=True)
    m = Center().assemble()
    print(len(m["bodies"]),len(m["features"]),g.write(args.folder,MODEL,m))
