#!/usr/bin/env python3
"""Generate the three editable Tempesta tabletop studies in a NEW directory."""
import argparse
import json
from math import atan2, cos, hypot, sin, pi, radians, sqrt
from pathlib import Path

from nautilus import Nautilus, X, Y, Z, angles, uid, steel, silver
from printable import Build

TITLES = {363: "Tempesta Suspension Demonstrator", 364: "Tempesta Brake Lever", 365: "Tempesta Phone Mount"}
RED = dict(hex="#E02C31", metallic=.18, roughness=.32)
INK = dict(hex="#1C2939", metallic=.18, roughness=.34)
SLATE = dict(hex="#49637A", metallic=.18, roughness=.37)
GOLD = dict(hex="#F7A632", metallic=.27, roughness=.34)
RUBY = dict(hex="#B61220", metallic=.78, roughness=.3, texture="anodized")
WIDTH = 80


def filename(n):
    return f"{n} {TITLES[n]}.maccad"


def arc(x, z, r, start, end, segments=12):
    for i in range(segments+1):
        a = radians(start+(end-start)*i/segments)
        yield x+r*cos(a), z+r*sin(a)


def sweep(a,b,c,d):
    """Cubic centerline span sampled as editable polygon stations."""
    for i in range(11):
        t = i/10
        yield tuple((1-t)**3*p + 3*t*(1-t)**2*q + 3*t*t*(1-t)*r + t**3*s
                    for p,q,r,s in zip(a,b,c,d))


def travel_slot():
    """29 mm guide radius, pin centers separated by 16 degrees."""
    tip = -30+29*cos(radians(16)), 42+29*sin(radians(16))
    return [*list(arc(-30,42,31.4,0,16))[:-1], *list(arc(*tip,2.4,16,196))[:-1],
            *list(arc(-30,42,26.6,16,0))[:-1], *list(arc(-1,42,2.4,180,360))[:-1]]


class Workshop(Build):
    def package(self):
        model = super().package()
        if self.number == 364:
            model["shopDrawings"] = [dict(bodyId=next(iter(self.live)),sectionFraction=.5,
                centerMarks=True,hiddenEdges=True,isometricView=True,sectionAxis="z",
                holeTable=dict(view="top",datum="lowerLeft",order="xThenY",ordinates="both"))]
            return model
        model["assemblyDrawing"] = dict(title=TITLES[self.number],number=f"TW-{self.number}",
            axis="y",fraction=.5,stationMM=0,organization="MacCad · Bench study",offsets={},
            drawnBy="",checkedBy="",revisions=[])
        groups = {}
        def displacement(name):
            if self.number == 365:
                if "jaw" in name:
                    return Z, 28
                if "screw" in name or "washer 1" in name:
                    return (0,0,-1), 28
                return (Z,0) if name=="Deck" else (Z,58)
            if name == "Plinth":
                return (0,0,-1), 18
            if name == "Tower":
                return Y,0
            if name=="Axle locknut":
                return (0,-1,0),10
            if "locknut" in name or name in {"Pivot washer 3","Lower washer 1","Guide washer 2"}:
                return Y,20
            if name=="Swingarm" or name in {"Axle washer 3","Axle washer 2"}:
                return (0,-1,0),18
            if name in {"Upper anchor","Lower anchor","Pivot washer 1"}:
                return (0,-1,0),36
            if name=="Wheel" or name=="Axle washer 1":
                return (0,-1,0),46
            return (0,-1,0),67 if "screw" in name else 6
        for body in self.bodies:
            if body["id"] in self.live:
                axis,length = displacement(body["name"])
                name = body["name"]
                groups[name] = dict(name=name,id=uid("explode "+name),bodyIds=[body["id"]],
                                    direction=axis,distance=length)
        model["explodedView"] = dict(groups=list(groups.values()))
        bench = model["savedCameraViews"][0]["pose"]
        c, az, radius = ((0,-35,28),-46,325) if self.number==363 else ((0,0,14),-61,385)
        pose = dict(bench, center=c, yaw=radians(az), pitch=radians(27), radius=radius,
                    studio=dict(bench["studio"], explodedPercent=100))
        model["savedCameraViews"].append(dict(id=uid("view Parts"),name="Parts",pose=pose))
        return model

    def views(self):
        studio = Nautilus.views(self)[0]["pose"]["studio"]
        studio.update(gradientStart="#08111C", gradientEnd="#465A6F", exposure=.33,
                      lightRotation=-25, occlusionRadiusMM=5, gradientAngle=38,
                      softboxShape="tall", softboxSize=140, rimIntensity=165)
        center, half, yaw, pitch = self.shot
        def view(name, az, el):
            return dict(id=uid("view "+name), name=name, pose=dict(center=center,
                        radius=half*3, scale=1/(3*1.14), yaw=radians(az),
                        pitch=radians(el), projection="perspective", studio=studio))
        return [view("Bench",yaw,pitch), view("Reverse",yaw+180,pitch),
                view("Layout",-90,0 if self.number==363 else 89)]

    def fastener(self, name, x, v, seat, washers, rear, axis=Y):
        """M4 x 30, socket cap + plain shank envelope + flat washers + prevailing nut."""
        def round_part(t, a, b, r, color, bore=0):
            return self.disc(name+" "+t,x,v,a,b,r,color,bore,axis)
        def hexagon(t, a, b, flats):
            p = [(x+flats/sqrt(3)*cos(q),v+flats/sqrt(3)*sin(q)) for q in angles(6,pi/6)]
            return self.poly(t,p,a,b,steel,axis)
        shaft = round_part("screw",seat-.3,seat+30,2,steel)
        self.join(shaft,[self.disc(None,x,v,seat-4,seat,3.5,axis=axis)],name+" cap")
        self.cut(shaft,[hexagon(None,seat-5,seat-2,3)],name+" hex drive")
        for j, pos in enumerate(washers):
            round_part(f"washer {j+1}",pos,pos+.8,4,silver,2.15)
        nut = hexagon(name+" locknut",rear,rear+5,7)
        self.cut(nut,[self.disc(None,x,v,rear-1,rear+6,2.05,axis=axis)],name+" nut bore")

    def anchor(self, name, z, end):
        peg = self.disc(name+" anchor",-1,z,-15,end,4.25,GOLD,2.25,Y)
        self.join(peg,[self.disc(None,-1,z,-15,-13.5,6,GOLD,2.25,Y)],name+" band keeper")

    def suspension(self):
        self.shot = ((0,-3,35),80,-62,22)
        base = self.pad("Plinth",0,-5,0,6,158,74,11,INK)
        self.cut(base,[self.pad(None,x,4,-1,7,20.4,8.4,.25) for x in (-51,9)],"Pair of sockets")
        self.cut(base,[self.pad(None,x,y,-1,7,w,9,4.4) for x,y,w in
                       [(-27,-28,68),(45,-28,40),(-27,20,68),(45,20,40)]],"Foot relief")
        frame = self.poly("Tower",[(-68,6),(-61,6),(-61,.4),(-41,.4),(-41,6),(-1,6),
                                  (-1,.4),(19,.4),(19,6),(23,6),(23,15),(12,55),
                                  (3,66),(-8,69),(-43,57),(-68,17)],0,8,SLATE,Y)
        self.cut(frame,[self.disc(None,x,z,-2,10,2.25,axis=Y) for x,z in [(-30,42),(-1,16)]],
                 "Pivot and return")
        self.cut(frame,[self.poly(None,travel_slot(),-1,9,axis=Y),
                        self.pad(None,-23,20,-1,9,24,13,5,axis=Y),
                        self.pad(None,-46,23,-1,9,8,21,3,axis=Y,a=radians(-32))],
                 "Travel limit and webs")
        self.anchor("Lower",16,0)
        self.fastener("Lower",-1,16,-15,[8],8.8)
        self.fastener("Pivot",-30,42,-10.8,[-10.8,-.8,8],8.8)
        # Bodies from this point on rotate together. The rear wheel can spin on its own bolt.
        fixed = set(self.live)
        arm = self.poly("Swingarm",[(-63,37),(-60,34),(-30,32),(27,35),(42,35),
                                   (47,39),(47,45),(42,49),(27,49),(-30,52),(-60,50),(-63,47)],
                        -10,-1,RED,Y)
        self.cut(arm,[self.disc(None,x,42,-12,1,2.25,axis=Y) for x in (-30,-1,40)],
                 "Arm pivots")
        self.cut(arm,[self.pad(None,x,42,-12,1,w,6,2.75,axis=Y)
                      for x,w in [(-47,14),(-15,15),(19,24)]],"Lighten arm")
        self.anchor("Upper",42,-10)
        self.fastener("Guide",-1,42,-15,[-.8,8],8.8)
        wheel = self.disc("Wheel",40,42,-23,-11,32,INK,2.25,Y)
        windows = []
        for a in angles(8):
            shape = [(40+r*cos(a+radians(q)),42+r*sin(a+radians(q)))
                     for r,q in ((10,0),(10,17),(23,30),(24,29),(24,2),(22,0))]
            windows.append(self.poly(None,shape,-24,-10,axis=Y))
        self.cut(wheel,windows,"Eight swept spokes")
        bores = []
        for a in angles(8):
            bores.append(self.disc(None,40+28*cos(a),42+28*sin(a),-24,-10,1.65,axis=Y))
            self.diameter("rim_drill",3.3)
        self.cut(wheel,bores,"Balance circle")
        self.fastener("Axle",40,42,-23.8,[-23.8,-11,-1],-.2)
        self.swing("Bump travel",[i for i in self.live if i not in fixed],Y,(-30,0,42),-16)

    def lever(self):
        self.shot = ((61,-6,4),72,-76,56)
        pivot = list(arc(0,0,14,45,315,18))
        nose = list(arc(133,-23,9,-120,120,16))
        outline = [*pivot[:-1],*sweep(pivot[-1],(24,0),(88,-21),(107,-25)),
                   *list(sweep((107,-25),(118,-27.3),(122,-27),nose[0]))[1:],
                   *nose[1:-1],*list(sweep(nose[-1],(108,-25),(48,15),pivot[0]))[:-1]]
        bar = self.poly("Bench lever",outline,0,8,RUBY)
        # Datum sketch + through holes preserve the tool diameters and centering
        # references used by the native drawing's ordinate table.
        holes = [("Inner relief",22,1,10),("Middle relief",39,0,8.5),("Outer relief",54,-3,7),
                 ("End eye",133,-23,6),("Pivot",0,0,6.4)]
        def frame(z):
            return dict(xDirection=X,yDirection=Y,origin=(0,0,z))
        index = self.feature("Bore centers","sketch",dict(planeOffset=8,frame=frame(0),
                     constraints=[],entities=[dict(kind="point",position=[x,y],construction=False,id=uid(n))
                                              for n,x,y,_ in holes]))
        self.features[-1]["inputs"] = [dict(kind="datum",role="support",plane="XY")]
        for n,x,y,d in holes:
            fid = self.feature(n,"hole",dict(center=[0,0],sketchCenters=[uid(n)],diameter=d,
                               entrance="standard",frame=frame(8),depthKind="throughAll",sketchDirection="reverse"))
            self.features[-1].update(inputs=[dict(kind="body",role="target",bodyId=bar,featureId=self.live[bar]),
                                     dict(kind="feature",role="profile",featureId=index)],
                                     outputs=[dict(bodyId=bar,provenanceKey="target/"+bar,disposition="update")])
            self.live[bar] = fid
        self.gauges["pivot_bore"] = 6.4
        self.features[-1]["expressions"] = [dict(field=dict(diameter={}),formula=dict(
            text="pivot_bore",lengthUnit="mm",parameterBindings={"pivot_bore":uid("pivot_bore")}))]
        # Two true cylindrical ends, 32 × 11 mm between centers. The rectangular
        # tool starts and ends inside the caps, making a 5 mm cutter path.
        ends = [(71,-8.5),(103,-19.5)]
        cut = self.disc(None,*ends[0],6,10,2.5)
        a = atan2(-11,32)
        w = hypot(32,11)
        mid = [(87+u*cos(a)-v*sin(a),-14+u*sin(a)+v*cos(a))
               for u,v in [(-w/2,-2.5),(w/2,-2.5),(w/2,2.5),(-w/2,2.5)]]
        self.join(cut,[self.poly(None,mid,6,10),self.disc(None,*ends[1],6,10,2.5)],"Mill path")
        self.cut(bar,[cut],"Finger recess")

    def phone(self):
        self.shot = ((0,0,7),99,-58,42)
        deck = self.pad("Deck",0,0,0,7,150,146,14,INK)
        self.join(deck,[self.disc(None,x,y,-12,1,7) for x in (-63,63) for y in (-61,61)],
                  "Integral feet")
        self.cut(deck,[self.pad(None,52*s,y,-1,8,18,4.6,2.2) for s in (-1,1) for y in (-33,33)],
                 "Four sliding slots")
        self.cut(deck,[self.pad(None,x,0,-1,9,11,84,5) for x in (-20,0,20)]+
                 [self.pad(None,0,y,-1,9,26,32,6) for y in (-74,74)],"Cooling and cable relief")
        self.gauges["jaw_gap"] = WIDTH
        for sign,name in ((-1,"Left"),(1,"Right")):
            # Shift the start and end stations of every path on this side by
            # half the gap change. Bores, hardware and jaw travel as one unit.
            begin = len(self.features)
            jaw = self.poly(name+" jaw",[(sign*x,z) for x,z in
                            [(40,7),(61,7),(61,23),(36,23),(36,20),(40,20)]],
                            -53,53,RED,Y)
            self.cut(jaw,[self.disc(None,sign*52,y,5,26,2.25) for y in (-33,33)],
                     name+" jaw bores")
            self.cut(jaw,[self.pad(None,sign*51,0,6,24,8,40,3.9)],name+" release grip")
            for y,label in ((-33,"A"),(33,"B")):
                self.fastener(name+" "+label,sign*52,y,-.8,[-.8,23],23.8,Z)
            for f in self.features[begin:]:
                if "path" not in f["parameters"]:
                    continue
                f["expressions"] = []
                for i, p in enumerate(f["parameters"]["path"]["_0"]["stations"],1):
                    rest = p["point"][0]-sign*WIDTH/2
                    text = f"{rest} mm {'+' if sign==1 else '-'} jaw_gap / 2"
                    f["expressions"].append(dict(field=dict(stationCoordinate={"_0":i,"_1":0}),
                        formula=dict(lengthUnit="mm",parameterBindings={"jaw_gap":uid("jaw_gap")},text=text)))


def build(number):
    study = Workshop(number)
    {363:study.suspension,364:study.lever,365:study.phone}[number]()
    return study.package()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder",type=Path)
    out = parser.parse_args().folder
    out.mkdir(parents=True)
    for number in TITLES:
        folder = out / filename(number)
        folder.mkdir()
        (folder/"manifest.json").write_text(json.dumps(build(number),indent=2)+"\n")
