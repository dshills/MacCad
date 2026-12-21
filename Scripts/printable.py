#!/usr/bin/env python3
"""Build the nine editable maker studies. Write to a new directory, never over an original."""
from math import cos, sin, pi, radians, hypot, atan2
from pathlib import Path
from uuid import uuid5, NAMESPACE_URL
import argparse
import json
import nautilus
from nautilus import Nautilus, uid, angles, X, Y, Z
from maccad_mcp import param

NAMES = dict(enumerate([
    "Scalo Phone Stand", "Banco Tool Organizer", "Maglia Cable Chain",
    "Fiore Iris Box", "Orbita Planetary Gearbox", "Segreto Puzzle Box",
    "Fabbro Bench Vise", "Luce Folding Lamp", "Rosone Clock",
], 299))

# Display colors for separate spools.
# No extra bodies are needed for paint or moving hardware.
def satin(code):
    return dict(hex="#" + code, metallic=.17, roughness=.36)


INK, CYAN, CORAL, PEARL, HONEY, JADE = map(satin, (
    "15243C", "2DBBC9", "FF5A36", "F8EDCD", "FFAF30", "1A7976"))


def xy(u, v, angle=0, x=0, y=0):
    return x + u*cos(angle) - v*sin(angle), y + u*sin(angle) + v*cos(angle)


def oblong(w, d, r, x=0, y=0, a=0):
    return [xy(i*(w/2-r)+r*cos(t), j*(d/2-r)+r*sin(t), a, x, y)
            for k, (i,j) in enumerate(((1,1),(-1,1),(-1,-1),(1,-1)))
            for t in (pi/2*(k+n/6) for n in range(7))]


class Build(Nautilus):
    def __init__(self, number):
        nautilus.NAMESPACE = uuid5(NAMESPACE_URL, "org.maccad.app/print/" + str(number))
        super().__init__()
        self.number = number
        self.gauges = {}
        self.count = 0
        self.live = {}
        self.shot = ((0,0,20), 80, -57, 32)

    def package(self):
        model = dict(schemaVersion=1, writtenWithOCCT="8.0.2", documentId=uid("model"),
                     displayLengthUnit="mm", revision=1, bodies=self.bodies, features=self.features,
                     payloads=[], sketchVisibility={}, savedCameraViews=self.views(),
                     parameters=[param(k,v) for k,v in self.gauges.items()],
                     parameterIdentities={k:uid(k) for k in self.gauges})
        if self.joints:
            model["compoundMotion"] = dict(joints=self.joints)
        return model

    def views(self):
        rig = super().views()[0]["pose"]["studio"]
        rig.update(gradientStart="#091120", gradientEnd="#3F5367", exposure=.28,
                   lightRotation=-19, occlusionRadiusMM=5, gradientAngle=38,
                   softboxShape="tall", softboxSize=140, rimIntensity=179)
        c, half, yaw, pitch = self.shot

        def shot(name, yaw, pitch):
            return dict(id=uid("view "+name), name=name, pose=dict(center=c, radius=half*3,
                        scale=1/(3*1.14), yaw=radians(yaw), pitch=radians(pitch),
                        projection="perspective", studio=rig))
        return [shot(NAMES[self.number].split()[0], yaw, pitch), shot("Details", -94, 73)]

    def finish(self):
        bid = self.bodies[-1]["id"]
        self.live[bid] = self.features[-1]["id"]
        return bid

    def tool(self):
        self.count += 1
        return f"Tool {self.count}"

    def disc(self, name, x, y, z, top, r, c=INK, bore=0, axis=Z):
        base = (x,y,0) if axis==Z else (0,x,y) if axis==X else (x,0,y)
        self.ring(name or self.tool(), z, top, r, c, inner=bore, axis=axis, base=base)
        return self.finish()

    def poly(self, name, points, z, top, c=INK, axis=Z):
        if axis == Y:
            points = [(x,-y) for x,y in points]
        self.ring(name or self.tool(), z, top, 1, c, axis=axis,
                  profile="polygon", polygon=points, up=Y if axis==X else X)
        return self.finish()

    def pad(self, name, x, y, z, top, w, d, r, c=INK, axis=Z, a=0):
        return self.poly(name, oblong(w,d,r,x,y,a), z,top,c,axis)

    def resize(self, key, baseline, station=1, coord=2):
        """Make an endpoint offset follow an editable length in Parameters."""
        self.gauges[key] = baseline
        path = self.features[-2]
        delta = path["parameters"]["path"]["_0"]["stations"][station]["point"][coord] - baseline
        expression = key if delta==0 else f"{key} + ({delta} mm)"
        path.setdefault("expressions",[]).append(dict(
            field=dict(stationCoordinate={"_0":station+1, "_1":coord}),
            formula=dict(lengthUnit="mm", parameterBindings={key:uid(key)}, text=expression)))

    def diameter(self, key, baseline):
        self.gauges[key] = baseline
        child = self.features[-1]
        assert child["parameters"]["loft"]["_0"]["profile"]=="circle"
        child["expressions"] = [dict(field=dict(diameter={}),
                                     formula=dict(lengthUnit="mm", parameterBindings={key:uid(key)}, text=key))]

    def combine(self, operation, target, tools, title):
        fid = self.feature(title, "boolean", dict(operation=operation))
        f = self.features[-1]
        f["inputs"] = [dict(kind="body", role="tool" if i else "target",
                            bodyId=k, featureId=self.live[k]) for i,k in enumerate([target,*tools])]
        f["outputs"] = [dict(bodyId=target, disposition="update", provenanceKey="target/"+target)]
        for k in tools:
            del self.live[k]
        self.live[target] = fid
        return target

    def cut(self, target, tools, title):
        return self.combine("cut", target, tools, title)

    def join(self, target, tools, title):
        return self.combine("union", target, tools, title)

    def swing(self, name, ids, axis, pivot, arc, linear=False):
        self.drive(name,None,axis,pivot,(1,0,0),slide=linear)
        self.joints[-1].update(bodies=ids, track=[dict(phase=t,value=v) for t,v in
                                [(0,0),(150,arc),(210,arc),(360,0)]])
        self.joint = None

    def scalo(self):
        # YZ side plates joined to the base. A pair of M4 friction pivots leaves
        # the center clear for the charging cable, in both cradle positions.
        self.shot = ((0,3,48),88,-58,24)
        base = self.pad("Foot",0,0,0,6,104,85,9,INK)
        self.resize("foot_thickness",6)
        walls = [self.poly(None,[(-31,4),(31,4),(11,32),(7,36),(-7,36),(-11,32)],
                           x,x+6,axis=X)
                 for x in (-40,34)]
        self.join(base,walls,"Raise cheeks")
        self.cut(base,[self.disc(None,0,28,-45,45,2.25,axis=X),
                       self.pad(None,0,0,-1,11,42,58,8)],"Pivot and cable window")
        def back(p):
            return [xy(u,v,radians(-20),0,28) for u,v in p]
        shelf = self.poly("Cradle",back([(-22,-15),(5,-15),(5,9),(1,15),(1,83),(-2,86),
                                        (-5,86),(-5,-10),(-17,-10),(-17,0),(-22,0)]),
                          -33.5,33.5, CYAN,X)
        self.cut(shelf,[self.disc(None,0,28,-42,42,2.25,axis=X),
                        self.pad(None,0,-20,4,41,18,26,3),
                        *[self.pad(None,x,78,-8,49,7,44,3,axis=Y) for x in (-16,0,16)]],"Charging port and airflow")
        knobs = []
        for i,x in enumerate((-48,40.4)):
            knob = self.disc(f"Thumbwheel {i+1}",0,28,x,x+7.6,13,CORAL,2.25,X)
            self.cut(knob,[self.disc(None,14*cos(a),28+14*sin(a),x-1,x+9,2.55,axis=X)
                            for a in angles(14)], "Thumb flutes")
            start = x-.5 if i==0 else x+3.7
            self.cut(knob,[self.poly(None,[(4.3*cos(a),28+4.3*sin(a)) for a in angles(6)],
                                     start,start+4.4,axis=X)],"Capture M4 nut")
            knobs.append(knob)
        self.swing("Recline",[shelf,*knobs],X,(0,0,28),-12)

    def banco(self):
        self.shot = ((0,0,27),89,-57,35)
        tray = self.pad("Organizer",0,0,0,17,154,102,9,INK)
        cups = []
        for i,x in enumerate((-49,0,49)):
            self.cut(tray,[self.pad(None,x,21,4,22,46,50,6)],"Socket "+str(i+1))
            cup = self.pad(f"Caddy {i+1}",x,21,4.3,48+12*i,45,49,5.5,(CYAN,HONEY,CORAL)[i])
            if i==0: self.resize("low_cup_height",43.7)
            self.cut(cup,[self.pad(None,x,21,7.3,99,39,43,3)],"Hollow liner")
            cups.append(cup)
        self.cut(tray,[self.pad(None,28,-27,4,20,86,34,5),
                       *[self.poly(None,[xy(4.05*cos(a),4.05*sin(a),0,x,y) for a in angles(6)],
                                   6,21) for x in range(-65,-18,10) for y in (-16,-27,-38)]],
                 "Hardware dish and quarter-inch bit rack")
        self.swing("Lift caddy",[cups[1]],Z,(0,0,0),35,True)

    def maglia(self):
        self.shot = ((0,0,14),64,-49,39)
        x,y = -49, 21
        for i,degrees in enumerate((-70,-37,-4,29,62,95)):
            a = radians(degrees)
            end = xy(28,0,a,x,y)
            mid = xy(14,0,a,x,y)
            # Alternate wide and narrow links. Each lap uses two short pivots
            # so no hardware passes through the center of the conduit.
            lo = 4.6 if i%2 else 0
            top = 30-lo
            link = self.pad(f"Link {i+1}",*mid,lo,lo+4,40,14,5.8, CYAN if i%2 else INK, a=a)
            upper = self.pad(None,*mid,top-4,top,40,14,5.8,a=a)
            self.resize("link_height",30,station=0)
            self.resize("link_height",30)
            ribs=[]
            for side in (-1,1):
                ribs.append(self.pad(None,*xy(14,side*8,a,x,y),lo+.1,top-.1,7,6,2.5,a=a))
                self.resize("link_height",30)
            self.join(link,[upper,*ribs],"Bridge the eyes")
            self.cut(link,[self.disc(None,*p,-1,31,1.75) for p in ((x,y),end)],"Pivot pair")
            if i==5:
                self.swing("Fold tip",[link],Z,(x,y,0),-50)
            x,y=end

    def orbita(self):
        self.shot = ((0,0,7),78,-52,44)
        # 18-tooth gears, 54-tooth fixed ring. The carrier turns once for four
        # turns of the sun. 0.5 mm pitch-circle thinning on both gear flanks.
        self.gear("Ring",54,2,11,0,(0,0,0),INK,rim=10)
        self.finish()
        self.drive("Sun",None,Z,ratios=(4,0,0))
        self.gear("Sun",18,2,11,10,(0,0,0),CORAL)
        self.finish()
        self.joint = None
        # Use an above-plane carrier with downward pivot pins. The
        # spider is printed separately, inverted. The gear pack stays together.
        spider = self.disc("Carrier",0,0,11.55,16.55,13,CYAN,6)
        self.resize("hub_height",5)
        self.cut(spider,[self.disc(None,9.5*cos(a),9.5*sin(a),10,23,1.4)
                         for a in angles(3,pi/3)],"Index holes")
        arms=[]
        for a in angles(3):
            arms.append(self.pad(None,22*cos(a),22*sin(a),11.55,16.55,41,12,5.5,a=a))
            self.resize("hub_height",5)
        # Exclude the shaft relief from the roots of the arms.
        self.join(spider,arms,"Three-arm carrier")
        self.cut(spider,[self.disc(None,0,0,10,22,6)],"Through shaft")
        carrier = self.drive("Orbit",None,Z,ratios=(1,0,0))
        self.joints[carrier]["bodies"]=[spider]
        self.joint = None
        pins=[]
        for i,a in enumerate(angles(3)):
            p=(36*cos(a),36*sin(a))
            self.drive(f"Spin {i+1}",carrier,Z,(*p,0),(-3,0,0))
            self.gear(f"Planet {i+1}",18,2,11,10,(*p,0),HONEY,phase=pi/18)
            self.finish()
            self.joint=None
            pins.append(self.disc(None,*p,.5,11.8,4.5))
            self.diameter("axle_diameter",9)
        self.join(spider,pins,"Add axles")
        for f in self.features:
            if f["type"]=="spurGear":
                angle=20 if f["name"]=="Sun" else -20
                f["parameters"].update(herringbone=True,helixAngle=radians(angle))

    def fiore(self):
        # Six manually operated petals share a plane. Position the pivots
        # forward of each sector bisector so the edges separate during travel.
        self.shot = ((0,0,22),72,-75,40)
        vase=self.disc("Reliquary",0,0,0,39,48,INK)
        dish=self.disc(None,0,0,4,41,31)
        self.resize("floor_thickness",4,station=0)
        self.cut(vase,[dish,
                       *[self.disc(None,49*cos(a),49*sin(a),-6,41,3)
                         for a in angles(30)]], "Hollow and flute")
        mounts=[]
        for i,a in enumerate(angles(6)):
            p=xy(36,15,a)
            mounts.append(self.disc(None,*p,24,41,1.35))
            profile=[xy(3,1.15,a),xy(3,-1.15,a)] + [xy(45*cos(t)+1,45*sin(t),a) for t in
                                     [radians(-30+n*3) for n in range(21)]]
            petal=self.poly(f"Petal {i+1}",profile,39.5,43,(CYAN,JADE,PEARL)[i%3])
            self.cut(petal,[self.disc(None,*p,38,44,1.75),
                            self.pad(None,*xy(36,-9,a),38,44,13,4,1.8,a=a+.35)],
                     "Pivot and finger slot")
            self.swing(f"Petal {i+1}",[petal],Z,(*p,0),34)
        self.cut(vase,mounts,"Six pilot bores")

    def segreto(self):
        # On the plug, a single projecting key can cross each wheel only
        # through its radial gap. Three separate gates stack on a guide tube.
        self.shot = ((0,0,35),68,-61,31)
        case=self.disc("Vault",0,0,0,6,42,INK)
        self.join(case,[self.disc(None,0,0,5,55,32,INK,26),
                        self.disc(None,0,0,5,11,39,INK,31)],"Raise guide")
        self.cut(case,[self.pad(None,0,-31,5.6,56,9,20,1)],"Keyway")
        lid=self.disc("Plug",0,0,56,62,42,INK)
        self.resize("cap_thickness",6)
        self.join(lid,[self.disc(None,0,0,7.2,57,25.4,INK,22.4),
                       self.pad(None,0,-29,7.5,10.5,7,11,1.2)],"Hollow plug and key")
        self.cut(lid,[self.pad(None,*xy(29,0,t),59.5,74,12,3,1,a=t)
                      for t in angles(12,-pi/2)] + [self.disc(None,0,-19,59.5,74,2.5)],
                 "Engrave index")
        for i,c in enumerate((CORAL,PEARL,HONEY)):
            lo=11.5+i*14
            ring=self.disc(f"Wheel {i+1}",0,0,lo,lo+13,41,c,32.6)
            a=radians(-90+30*(2,5,9)[i])
            self.cut(ring,[self.pad(None,*xy(32.7,0,a),lo-1,lo+14,7,9,1,a=a),
                           *[self.disc(None,*xy(41.2,0,t),lo-1,lo+14,
                                       2.8 if k==0 else 1.65) for k,t in enumerate(angles(12,-pi/2))]],
                     "Gate and tactile scale")
            self.swing(f"Dial {i+1}",[ring],Z,(0,0,0),-30*(2,5,9)[i])
        self.swing("Release plug",[lid],Z,(0,0,0),61,True)
        self.joints[-1]["track"]=[dict(phase=t,value=v) for t,v in
                                  [(0,0),(150,0),(180,61),(210,0),(360,0)]]

    def fabbro(self):
        # Two Ø6 smooth rods and an M8 fully threaded screw complete the guide.
        self.shot = ((5,0,23),70,-59,28)
        frame=self.pad("Bed",0,0,0,7,144,78,6,INK)
        self.resize("bed_thickness",7)
        self.join(frame,[self.pad(None,-60,0,5,48,20,74,2),
                         self.pad(None,60,0,5,34,20,74,2)],"Fixed jaw and thrust bridge")
        slider=self.pad("Moving jaw",3,0,10,48,22,74,2,CYAN)
        for k in (frame,slider):
            self.cut(k,[self.disc(None,y,21,-75,75,3.25,axis=X) for y in (-23,23)]
                     +[self.disc(None,0,21,-75,75,4.5,axis=X)],"Guide pair and lead screw")
        self.cut(slider,[self.poly(None,[(7.82*cos(a),21+7.82*sin(a)) for a in angles(6)],
                                   6.8,16,axis=X)],"Hex nut socket")
        self.cut(frame,[self.pad(None,0,0,-1,8,77,30,7)]+
                 [self.disc(None,x,y,-1,8,2.8) for x in (-37,37) for y in (-29,29)],"Tie to bench")
        knob=self.disc("Thrust wheel",0,21,73,87,20,CORAL,4.5,X)
        self.cut(knob,[self.poly(None,[(7.82*cos(a),21+7.82*sin(a)) for a in angles(6)],
                                 80,89,axis=X)] +
                 [self.disc(None,21*cos(a),21+21*sin(a),72,88,3,axis=X)
                  for a in angles(18)],"Hex socket and scallops")
        self.swing("Clamp",[slider],X,(0,0,0),-38,True)
        self.swing("M8 coarse",[knob],X,(0,0,21),38/1.25*360)

    def luce(self):
        self.shot=((0,-18,75),117,-34,21)
        foot=self.pad("Base",0,-18,0,12,108,130,22,INK)
        self.resize("base_thickness",12)
        self.join(foot,[self.pad(None,0,20,x,x+6,30,32,7,axis=X)
                       for x in (-16.4,-1.6)],"Mount yoke")
        self.cut(foot,[self.disc(None,0,26,-19,10,2.7,axis=X),
                       self.pad(None,0,-46,5,18,75,43,12)],"Pivot and ballast dish")
        def bar(name,p,q,x,c):
            y,z=p
            u,v=q
            arm=self.pad(name,(y+u)/2,(z+v)/2,x,x+8,hypot(u-y,v-z)+17,18,8.4,c,
                         axis=X,a=atan2(v-z,u-y))
            self.cut(arm,[self.disc(None,*r,x-1,x+9,2.7,axis=X) for r in (p,q)] +
                     [self.pad(None,(y+u)/2,(z+v)/2,x-1,x+9,hypot(u-y,v-z)-23,6,2.9,
                               axis=X,a=atan2(v-z,u-y))],"Hinge pair and spine relief")
            return arm
        p,q,r=(0,26),(56,108),(-41,135)
        bar("Upright",p,q,-10,JADE)
        elbow=bar("Cantilever",q,r,-1.5,CYAN)
        head=self.disc("Puck carrier",0,-82,123,143,31,HONEY,25.4)
        self.join(head,[self.disc(None,0,-82,123,126,27,INK,22),
                        self.pad(None,-49,135,-10,-2,34,16,7,axis=X)],"Lens ledge and hinge")
        self.cut(head,[self.disc(None,*r,-15,4,2.7,axis=X),
                       self.disc(None,0,-82,126,149,25.4)],"Open puck seat and pivot")
        self.swing("Fold arm",[elbow,head],X,(0,*q),34)

    def rosone(self):
        # Face up on the build plate. Standard quartz hardware fits behind
        # the disc. The pair of hands stays independently editable.
        self.shot=((0,0,3),91,-90,63)
        face=self.disc("Chapter disc",0,0,0,3.5,79,INK)
        self.cut(face,[self.pad(None,*xy(48,0,a),-1,6,31,6.5,3,a=a+.43)
                       for a in angles(24)],"Sunburst")
        self.cut(face,[self.pad(None,*xy(68,0,a),-1,6,11,4.8,2.1,a=a)
                       for a in angles(12)],"Register batons")
        for j,a in enumerate(angles(12,pi/2)):
            p=xy(68,0,a)
            self.pad(f"Index {j or 12}",*p,0,6,10.4,4.2,1.8,
                     HONEY if not j%3 else PEARL,a=a)
            self.resize("index_height",6)
        seat=self.disc("Quartz mount",0,0,-1,5,4.3)
        self.diameter("movement_bore",8.6)
        self.cut(face,[seat],"Center bushing")
        for label,a,length,z,bore,color,ratio in [
                ("Hour",radians(145),46,8,2.85,CORAL,1),
                ("Minute",radians(30),64,11,1.9,PEARL,12)]:
            center=(length-12)/2
            hand=self.pad(label,*xy(center,0,a),z,z+1.2,length+12,9,4.4,color,a=a)
            self.join(hand,[self.disc(None,0,0,z+.7,z+2.1,4.3)],"Thicken hub")
            arbor=self.disc(label+" arbor",0,0,z-1,z+3,bore)
            self.diameter(label.lower()+"_bore",2*bore)
            self.cut(hand,[arbor,
                           self.pad(None,*xy(length/2+3,0,a),z-1,z+2,length-17,4,1.9,a=a)],
                     "Spindle and skeleton")
            self.drive(label+" hand",None,Z,ratios=(-ratio,0,0))
            self.joints[-1]["bodies"]=[hand]
            self.joint=None

def build(number):
    design = Build(number)
    getattr(design, NAMES[number].split()[0].lower())()
    return design.package()


def filename(number):
    return f"{number} {NAMES[number]}.maccad"


if __name__=="__main__":
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument("directory",type=Path)
    cli.add_argument("models",type=int,nargs="*")
    args=cli.parse_args()
    for i in args.models or NAMES:
        data=build(i)
        out=args.directory/filename(i)
        out.mkdir(parents=True)
        (out/"manifest.json").write_text(json.dumps(data,separators=(",",":"),sort_keys=True,ensure_ascii=False)+"\n")
