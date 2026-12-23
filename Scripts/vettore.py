#!/usr/bin/env python3
"""Rebuild Vettore's editable geometry and motion programs in a new directory.

Use python3 Scripts/vettore.py OUT [--models 347 348 ...]. Each model has one
named Stock component and a zero-travel assembly frame in millimetres.
Attach the manufacturing programs with Scripts/factory_programs.py OUT followed
by the same model numbers. Body and component IDs are deterministic.
"""
import argparse
import json
from math import sin, cos, pi
from pathlib import Path

from nautilus import uid, angles, add, vector, X, Y, Z, O, steel, chrome, silver, black
from torricelli import FRONT
from volta_cell import Volta, TITANIUM, LENS, SLATE, GRAPHITE, PEARL, BLUE, DOWN
from torricelli import TEAL, BRASS
from volta_cell import ORANGE

MODELS = {
    347: "Three Jaw Centering Chuck",
    348: "Adaptive Milling Vise",
    349: "Progressive Pocket Milling",
    350: "Twin Spindle Transfer",
    351: "Automatic Inspection Gauge",
    352: "Argento Lens Barrel",
    353: "Vettore Twin Spindle Turn Mill",
}
AZURE = dict(hex="#0674E3", metallic=.43, roughness=.23, texture="enamel")
RAW = dict(hex="#CDDCE7", metallic=.91, roughness=.29, texture="turned")
ICE = dict(hex="#E0FCFF", metallic=.08, roughness=.14)
DARK = dict(hex="#18212B", metallic=.50, roughness=.29)
PAD = dict(hex="#D2A058", metallic=.72, roughness=.30, texture="turned")
RUBY = dict(hex="#FF1540", metallic=.28, roughness=.145)


class Shop(Volta):
    def __init__(self, model):
        super().__init__(model)
        self.axes = []
        self.slides = []
        self.steps = []
        self.obstacles = []
        self.values = {}
        self.tip = O

    def axis(self, name, direction, limits, pivot=O, spin=False, radius=0, group=None):
        self.axes.append((name, direction, limits, pivot, spin, radius, group or name))
        self.values[name] = 0

    def slide(self, name, direction, travel, parent=None):
        self.slides.append((name, direction, travel, parent))
        self.values[name] = 0

    def step(self, name, seconds, changes=None, *, carry=None, emit=None, wait=None):
        if changes:
            assert changes.keys() <= self.values.keys(), changes.keys()-self.values.keys()
            self.values.update(changes)
        step = dict(name=name, seconds=seconds, values=[self.values[a[0]] for a in self.axes],
                    slides=[self.values[s[0]] for s in self.slides])
        if carry is not None:
            step.update(load=0, carrier=carry)
        if emit:
            step["emit"] = emit
        if wait:
            step["waitFor"] = wait
        self.steps.append(step)

    def construct(self):
        if self.model in (350,352,353):
            from vettore_machine import machine
            machine(self)
        elif self.model == 347:
            self.scroll()
        elif self.model in (348,349):
            self.vise(self.model == 349)
        elif self.model == 351:
            self.gauge()
        result = self.package()
        del result["compoundMotion"]
        result["documentId"] = str(self.identity)
        result["components"] = [dict(name=n, id=uid("component "+n)) for n in ["Root", *self.groups]]
        owner = {bid:n for n,ids in self.groups.items() for bid in ids}
        by_id = {b["id"]:b for b in self.bodies}
        counts = {}
        for i,feature in enumerate(self.features):
            if not feature["outputs"]:
                continue
            bid = feature["outputs"][0]["bodyId"]
            component = uid("component "+owner[bid])
            name = feature["name"]
            counts[name] = counts.get(name,0)+1
            if counts[name] > 1:
                name += " · "+str(counts[name])
            feature.update(componentId=component, name=name)
            by_id[bid]["name"] = name
            self.features[i-1].update(componentId=component, name=name+" axis")
        groups = self.groups
        arm, links, slides = [], [], []
        for name,direction,(low,high),pivot,spin,radius,group in self.axes:
            arm.append(dict(name=name, pivot=pivot, axis=direction, lower=low, upper=high, radius=radius,
                            kind="revolute" if spin else "prismatic"))
            links.append(groups.get(group,[]))
        for name,direction,travel,parent in self.slides:
            slides.append(dict(name=name, bodies=groups[name], axis=direction, lower=0, upper=travel,
                               **({"parent":parent} if parent is not None else {})))
        assert len(groups["Stock"]) == 1
        result["robotCell"] = dict(arm=dict(joints=arm,toolTip=self.tip), links=links, slides=slides,
            loads=[dict(name="Stock",bodies=groups["Stock"],center=self.center)],
            routes=[], obstacles=self.obstacles, steps=self.steps)
        return result

    def cylinder(self, start=O, axis=Z):
        self.fixed("Stock",axis,94)
        self.ring("Barrel blank",0,50,30,RAW,23 if self.model in (352,353) else 0,axis, start)
        self.center = add(start,axis,25)

    def bearing(self, center, axis, compact=False):
        # The pilot and clearance bore continue through all concentric features.
        rows=[(-81,-69,83,black,34),(-69,-64,88,chrome,34),(-64,-59,89,AZURE,34),
              (-59,-14,88,steel,34),(-14,-12,87,black,34),(-12,-5,88,silver,34),
              (-5,-3,87,chrome,34),(-3,-2,84,TITANIUM,34),(-2,-1,73,black,34),
              (-1,0,72,steel,34)]
        self.discs("Scroll body",center,axis,rows)
        for r in [38,42,46,50,54,58,62,66]:
            self.ring("Concentric reference",0,.12,r,black,r-.4,axis,center)
        u = X if axis==Z else Y
        v = Y if axis==Z else Z
        for i,a in enumerate(angles(3,pi/2)):
            radial=tuple(x*cos(a)+y*sin(a) for x,y in zip(u,v))
            self.span("Jaw way",add(add(center,axis,-1),radial,35),add(add(center,axis,-1),radial,86),2,21,black,axis)
            for da in (-.41,.41):
                pos=add(add(center,u,60*cos(a+da)),v,60*sin(a+da))
                self.bolt(pos,axis,5)
            if not compact:
                pos=add(add(center,axis,-36),radial,87)
                self.discs("Key socket",pos,radial,[(0,2,13,black),(2,2.5,10,chrome)])
                self.ring("Square drive",2.5,2.8,6,black,axis=radial,base=pos,profile="polygon",
                          polygon=[(i*5,j*5) for i,j in ((1,1),(-1,1),(-1,-1),(1,-1))])
        self.ring("Bore liner",-81,-.5,34,black,32,axis,center)

    def jaw(self, center, axis, radial, gap, grip=14, detailed=True, recessed=False):
        # Machined jaw steps. The first step provides the clamping face.
        def portion(label, start, end, near, far, width, finish):
            p=add(center,axis,(max(near,.15)+far)/2)
            near=max(.15,near)
            self.span(label,add(p,radial,start),add(p,radial,end),far-near,width,finish,axis)
        # The pickup clears the threaded lip and the groove. Only 37.25–42.75 is gripped.
        pickup = recessed and axis == (-1,0,0)
        if pickup:
            grip = 12.75
        portion("Soft insert",gap,gap+6,7.25 if pickup else 0,grip,14,PAD)
        portion("Low shoe",gap+6,gap+20,0,grip,16,silver)
        # Keep the socket cap behind the grip plane on the turn-mill jaws so
        # the insert can retract radially past the shoulder after roughing.
        shoulder = grip-2.5 if recessed else grip+6
        portion("High shoe",gap+20,gap+38,0,shoulder,16,TITANIUM)
        portion("Slide lock",gap+38,gap+47,0,grip-.5 if recessed else grip+1,16,chrome)
        self.bolt(add(add(center,radial,gap+30),axis,shoulder),axis,4)
        if detailed:
            self.bolt(add(add(center,radial,gap+13),axis,grip),axis,3)
            for i in range(5):
                portion("Serration",gap+21+1.3*i,gap+21.5+1.3*i,grip+6,grip+6.2,16,black)

    def scroll(self):
        self.cylinder()
        self.fixed("Chuck",DOWN,90)
        self.bearing(O,Z)
        self.axis("Chuck",Z,(0,360),spin=True)
        for i,a in enumerate(angles(3,pi/2),1):
            name=f"Jaw {i}"
            direction=vector(a)
            self.fixed(name,direction,44)
            self.jaw(O,Z,direction,40)
            self.slide(name,vector(a+pi),16,0)
        self.tip=(0,0,25)
        self.step("Clamp",1,{a[0]:10 for a in self.slides},carry=0,emit="gripped")
        self.step("Hold",1.8,{"Chuck":120},wait="gripped",carry=-1)
        self.step("Release",1,{a[0]:0 for a in self.slides})
        self.shot("Center",(0,0,-16),123,-57,42)
        self.shot("Face",(0,0,0),100,-90,87)
        self.shot("Scroll",(0,0,-12),181,-66,33,explodedPercent=88)

    def vise(self, mill):
        self.fixed("Stock",Z,65)
        self.block("Plate blank",0,0,16,120,80,32,RAW)
        self.center=(0,0,16)
        self.fixed("Vise",DOWN,52)
        self.block("Vise base",0,0,-31,172,204,22,GRAPHITE,9)
        for side in [-1,1]:
            self.block("Guide key",side*30,0,-10,18,190,20,steel,1)
            self.block("Side wall",side*73,0,-10,20,190,20,AZURE,3)
            for i in range(4):
                self.block("Clamp foot",side*85,-81+i*54,-36,22,24,12,black,4)
                self.bolt((side*89,-81+i*54,-30),Z,5)
            self.block("Clamp end",0,side*91,-11,124,12,18,TITANIUM,2)
            for x in [-55,-27,27,55]:
                self.bolt((x,side*91,-2),Z,3)
        self.ring("Leadscrew",-110,88,8,steel,axis=Y,base=(0,0,-10))
        for i in range(-21,22):
            self.ring("Screw land",-1.2,1.2,9,chrome,axis=Y,base=(0,4*i,-10))
        self.discs("Screw dial",(0,-101,-10),FRONT,[(0,4,16,black),(4,9,14,chrome),(9,12,14,AZURE),(12,25,10,TITANIUM)])
        for a in angles(24):
            self.ring("Graduation",7,9,.42,black,axis=FRONT,base=(14*cos(a),-101,-10+14*sin(a)))
        if not mill:
            self.axis("Handle",Y,(-540,540),pivot=(0,0,-10),spin=True)
            self.fixed("Handle",FRONT,58)
            for a,b in ((-40,-10),(10,40)):
                self.ring("T bar",a,b,3,chrome,axis=X,base=(0,-120,-10))
            for s in [-1,1]:
                self.ring("Knob",38,48,5,GRAPHITE,axis=(s,0,0),base=(0,-120,-10))
        for i,s in enumerate([-1,1],1):
            name=f"Jaw {i}"
            self.fixed(name,(0,s,0),55)
            gap=40 if mill else 52
            self.block("Jaw carriage",0,s*(gap+16),10,140,24,20,TITANIUM,2)
            self.block("Parallel insert",0,s*(gap+2),10,136,4,20,PAD,.4)
            self.block("Jaw cap",0,s*(gap+19),20,139,16,1.2,chrome,1)
            for x in (-53,-32,32,53):
                self.bolt((x,s*(gap+19),20.6),Z,4)
            self.block("Center mark",0,s*(gap+12),20.8,1,12,.4,ORANGE)
            if not mill:
                self.slide(name,(0,-s,0),22)
        if mill:
            self.pocket()
        else:
            self.tip=(0,-120,-10)
            self.step("Clamp",1.4,{"Handle":-360,"Jaw 1":12,"Jaw 2":12},emit="seated")
            self.step("Hold",1,wait="seated")
            self.step("Release",1.4,{"Handle":0,"Jaw 1":0,"Jaw 2":0})
            self.shot("Vise",(0,-8,-5),145,-49,37)
            self.shot("Top",(0,-13,-6),134,-90,81)
            self.shot("Ways",(0,-13,-6),196,-47,39,explodedPercent=100)


    def pocket(self):
        self.fixed("Spindle",Z,55)
        self.tip=(-30,-14,56)
        self.axis("Traverse",X,(-56,130),pivot=(0,0,205))
        self.axis("Cross feed",Y,(-64,64),pivot=(0,0,167))
        self.axis("Spindle",Z,(-60,21),pivot=(-30,-14,160))
        self.axis("Tool index",Z,(0,180),pivot=(-11,-14,115),spin=True)
        self.discs("Milling quill",(-11,-14,0),Z,
                   [(163,169,29,steel),(169,173,28,BLUE),(173,196,25,PEARL),(196,212,23,black)])
        self.fixed("Tool index",Z,25)
        self.slide("Mill sleeve",Z,36,3)
        self.slide("Drill sleeve",DOWN,36,3)
        self.discs("Index head",(-11,-14,0),Z,[(152,160,33,GRAPHITE),(160,163,30,silver)])
        for x,t in [(-30,8),(8,4)]:
            self.discs("ER collet",(x,-14,0),Z,[(128,136,10,black,t+1),(136,144,11,chrome,t+1),(144,152,12,steel,t+1)])
            self.ring("Fixed sleeve",114,128,t+2,TITANIUM,t+1,base=(x,-14,0))
            self.fixed("Mill sleeve" if t==8 else "Drill sleeve",DOWN,30)
            z = 56 if t == 8 else 92
            self.ring("Retracting quill",z+36,z+59.5,t+.75,chrome,base=(x,-14,0))
            self.ring("Cutter" if t==8 else "Spot drill",z,z+36,t,BRASS,base=(x,-14,0))
            for k in angles(4 if t==8 else 2):
                pts=[(x+(t-.4)*cos(k+i*.4),-14+(t-.4)*sin(k+i*.4),z+.5+i*2.45) for i in range(11)]
                self.loft("Flute",pts,1.1,black)
            self.fixed("Tool index",Z,25)
        # Lift the mill and turn the second tool into position above the work.
        def move(label, target, sec):
            self.step(label,sec,dict(zip(("Traverse","Cross feed","Spindle"),
                                         [v-u for u,v in zip(self.tip,target)])))
        move("Approach",(-30,-14,32),.55)
        move("Plunge",(-30,-14,20),.75)
        for i,(x,y) in enumerate([(30,-14),(30,0),(-30,0),(-30,14),(30,14)]):
            move(("Bridge " if i%2 else "Rough ")+str(1+i//2),(x,y,20),.5 if i%2 else 1.2)
        move("Retract",(30,14,60),.6)
        self.step("Index drill",.85,{"Tool index":180,"Mill sleeve":36,"Drill sleeve":36})
        for i,(x,y) in enumerate([(48,28),(48,-28),(-48,-28),(-48,28)],1):
            move("Position "+str(i),(x,y,60),.65)
            move("Spot "+str(i),(x,y,32),.36)
            move("Drill "+str(i),(x,y,-1),.8)
            move("Lift "+str(i),(x,y,60),.47)
        move("Clear pocket",(82,34,70),.8)
        self.shot("Mill",(0,-9,66),180,-64,33)
        self.shot("Pocket",(0,0,39),93,-85,42)
        self.shot("Fixture",(0,-10,49),161,-129,46,explodedPercent=55)

    def gauge(self):
        self.cylinder()
        self.fixed("Inspection",DOWN,48)
        self.block("Granite plate",0,0,-33,242,196,34,GRAPHITE,13)
        self.block("Lapped surface",0,0,-15,242,196,2,TITANIUM,13)
        self.discs("Magnetic table",O,Z,[(-14,-10,53,black),(-10,-6,50,AZURE),(-6,0,45,silver)])
        for r in (34,40):
            self.ring("Reference",0,.1,r,black,r-.4)
        for x in [-99,99]:
            self.block("Linear guide",x,0,-9,32,183,10,steel,4)
            self.block("Guide strip",x,0,-3,14,167,2,chrome,1)
            for y in [-76,76]:
                self.bolt((x,y,-4),Z,4)
        for x in [-70,70]:
            for y in [-69,-37,0,37,69]:
                self.ring("Grid bore",-14,-13.8,4.2,black,base=(x,y,0))
        self.fixed("Bridge",Y,76)
        self.axis("Bridge",Y,(-40,40),pivot=(-99,0,141))
        self.axis("Carriage",X,(-46,46),pivot=(0,0,141))
        self.axis("Stylus",Z,(-46,7),pivot=(0,0,112))
        for s in [-1,1]:
            self.block("Bearing foot",99*s,28,6,39,61,16,black,4)
            self.block("Bearing belt",99*s,28,15,40,62,3,BLUE,4)
            self.column("Bridge leg",99*s,28,16.5,40,61,114,6,PEARL,.8)
            self.block("Bridge index",99*s,0,47,13,4,32,AZURE,3,True)
        self.block("Bridge cross member",0,54,145,230,38,30,PEARL,5,True)
        self.block("Optical scale",0,34,145,181,4,13,black,1)
        for i in range(49):
            self.block("Scale division",(i-24)*3.4,31.5,144,1,1,9 if i%4==0 else 4,silver)
        self.fixed("Carriage",X,63)
        for side in (-1,1):
            self.block("Carriage flank",side*20,0,154,14,60,66,SLATE,2)
            self.block("Quill guide",0,side*21.5,154,26,17,66,SLATE,1)
        self.ring("Bearing",121,187,13,chrome,12.2)
        self.block("Carriage lip",0,-32.5,155,48,5,56,PEARL,4,True)
        self.block("Probe panel",0,-35,155,39,3,43,LENS,3,True)
        self.block("Reading",0,-37,164,31,1,3,TEAL)
        self.sensors(-14,-37,147,FRONT)
        self.fixed("Stylus",Z,61)
        self.discs("Stylus",O,Z,[(77,94,1.4,chrome),(94,101,5,black),(101,108,8,TITANIUM),
            (108,110,8,TEAL),(110,120,11,black),(120,218,12,chrome),(218,226,11.95,BLUE)])
        # Balls are short circular frusta matching a 2 mm radius ruby.
        for i in range(-4,4):
            lower=75+2*sin(i*pi/8)
            upper=75+2*sin((i+1)*pi/8)
            r0=max(.1,2*cos(i*pi/8))
            self.ring("Ruby",lower,upper,r0,RUBY,base=O,endScale=max(.1,2*cos((i+1)*pi/8))/r0)
        self.tip=(0,0,75)
        def at(label,x,y,z,seconds=.5):
            self.step(label,seconds,{"Bridge":y,"Carriage":x,"Stylus":z-75})
        for i,x in enumerate([0,18],1):
            at("Top "+str(i),x,0,52,.8)
            at("Lift "+str(i),x,0,75)
        for label,x,y in [("East",1,0),("South",0,-1),("West",-1,0),("North",0,1)]:
            at("Above "+label,38*x,38*y,75)
            at("Descend "+label,38*x,38*y,32,.62)
            at(label,32*x,32*y,32,.4)
            at("Release "+label,38*x,38*y,32,.31)
            at("Clear "+label,38*x,38*y,75,.57)
        at("Home",0,0,75)
        self.shot("Probe",(0,0,81),186,-61,19)
        self.shot("Ruby",(0,0,51),57,-72,9)
        self.shot("Bridge",(0,0,75),220,-124,19,explodedPercent=65)


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory",type=Path)
    parser.add_argument("--models",nargs="+",type=int,choices=list(MODELS),default=list(MODELS))
    args=parser.parse_args()
    args.directory.mkdir(exist_ok=True)
    for n in args.models:
        pack=Shop(n).construct()
        path=args.directory/f"{n} {MODELS[n]}.maccad"
        path.mkdir()
        (path/"manifest.json").write_text(json.dumps(pack,sort_keys=True,separators=(",",":"),ensure_ascii=False)+"\n")
        print(path.name,len(pack["bodies"]),"solids",len(pack["robotCell"]["steps"]),"steps")


if __name__ == "__main__":
    main()
