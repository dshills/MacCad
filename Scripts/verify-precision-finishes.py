#!/usr/bin/env python3
"""MOD-82. Generate the two dial studies and exercise their saved finishes via local MCP."""
import argparse
import json
from math import cos, pi, radians, sin
from pathlib import Path

from maccad_mcp import DEFAULT_APP, DocSession, EXAMPLES, near, param, temp_client
from nautilus import Nautilus, Y, Z, angles, uid
from printable import xy
from toymaker import Toy

MODELS = {327: "Belladonna", 329: "Venezia"}
GOLD = "turnedBrass"
HONEY = "engineTurnedGold"
LIGHT = "polishedGold"
IVORY = "ceramicIvory"
BLUE = "midnightGlaze"
JADE = "emeraldGlaze"
NIGHT = "anodizedBlack"
STEEL = "satinSteel"
SILVER = "hairlineSilver"
WALNUT = "pianoWalnut"
RUBY = dict(hex="#C01C42", texture="glaze", metallic=.44, roughness=.18)
WINE = dict(hex="#741731", texture="glaze", metallic=.47, roughness=.30)
PEACH = dict(hex="#E89C71", texture="hairline", metallic=.92, roughness=.26)
INDIGO = dict(hex="#0A1835", texture="lacquer", metallic=.20, roughness=.24)
SKY = dict(hex="#20769B", texture="glaze", metallic=.50, roughness=.21)


class Instrument(Toy):
    def views(self):
        pocket = self.number == 327
        rig = Nautilus.views(self)[0]["pose"]["studio"]
        rig.update(gradientStart="#110E16" if pocket else "#051526",
                   gradientEnd="#493645" if pocket else "#254653", gradientAngle=37,
                   exposure=.14, lightRotation=-31, rimIntensity=166,
                   softboxShape="tall", softboxSize=99, occlusionRadiusMM=2.5)

        def shot(name, center, half, yaw, tilt, **options):
            return dict(id=uid("view " + name), name=name, pose=dict(
                center=center, radius=half*3, scale=1/(3*1.14), yaw=radians(yaw),
                pitch=radians(tilt), projection="perspective", studio={**rig, **options}))

        if pocket:
            return [shot("Belladonna", [0, 3, 3], 33.5, -51, 36, lightRotation=5, exposure=.04,
                         rayTracing=True, reflectionShadows=True, softboxShape="strip", softboxSize=120),
                    shot("Petals", [0, 0, 10], 13, -104, 38, lightRotation=35),
                    shot("Dial", [0, 0, 6], 33, -90, 86),
                    shot("Hinge", [-14, 0, 24], 53.7, -45, 24, lightRotation=30, exposure=-.14,
                         rayTracing=True, reflectionShadows=True, softboxSize=120)]
        return [shot("Venezia", [0, -3, 5], 49, -111, 43, lightRotation=-105, exposure=.04,
                     rayTracing=True, reflectionShadows=True, softboxShape="strip", softboxSize=120),
                shot("Sunrise", [3, 0, 10], 20, -85, 27, lightRotation=23),
                shot("Compass", [0, 0, 8], 48, -90, 88),
                shot("Marquetry", [27, -25, 7], 11, -40, 24, lightRotation=60)]

    def band(self, title, radius, width, z, depth, finish):
        self.disc(title, 0, 0, z, z+depth, radius, finish, radius-width)

    def bead(self, x, y, z, r, finish):
        self.disc("Collet", x, y, z, z+.28, r, LIGHT)
        self.egg("Stone", x, y, z+.26, .76*r, .76*r, .61*r, finish)

    def sparkle(self, x, y, z, r, finish, points=4):
        self.poly("Star", [xy(d, 0, a, x, y) for j, a in enumerate(angles(2*points))
                           for d in [r if j%2 == 0 else .34*r]], z, z+.10, finish)

    def dial(self):
        self.disc("Ivory dial", 0, 0, 4, 5, 26.5, IVORY)
        self.band("Seconds", 22.6, .15, 5, .08, GOLD)
        for i, a in enumerate(angles(60)):
            x, y = xy(24, 0, a)
            self.pad("Index", x, y, 5, 5.25, 2.7 if i%5 == 0 else 1.15,
                     .92 if i%5 == 0 else .32, .12, BLUE if i%5 == 0 else GOLD, a=a)
        self.band("Chapter", 18.1, .3, 5, .09, PEACH)
        for i, a in enumerate(angles(12)):
            self.bead(*xy(20, 0, a), 5, .85, RUBY)
        self.band("Ivory chapter", 17.6, .12, 5, .1, GOLD)
        self.disc("Nocturne border", 0, -10, 5, 5.13, 6.6, GOLD)
        self.disc("Nocturne sky", 0, -10, 5.13, 5.19, 6.2, BLUE)
        self.disc("Moon", -.7, -10, 5.19, 5.29, 3.25, LIGHT)
        self.disc("Eclipse", .82, -9.4, 5.29, 5.38, 3.17, BLUE)
        for a in angles(10):
            self.sparkle(*xy(4.95,0,a,0,-10),5.19,.68,IVORY)
        # Applied hour batons and a group of twelve tiny gilt solar rays.
        for a in angles(12):
            self.pad("Hour", *xy(15.67,0,a), 5, 5.24, 2.26, .54, .20, GOLD, a=a)
            self.pad("Sunray", *xy(2.69,0,a,0,10), 5, 5.15, 1.62, .38, .14, PEACH, a=a)
        self.disc("Sun", 0, 10, 5, 5.3, 1.67, HONEY)
        for a, z, r, c in [(2.82, 5.56, 15, BLUE), (3.22, 6.03, 20, BLUE), (-1.75, 6.54, 21, RUBY)]:
            self.drive("Hand", None, Z, ratios=(-1/12 if r == 15 else -1 if r == 20 else -60, 0, 0))
            w = .98 if r < 21 else .31
            self.poly("Hand", [xy(u, v, a) for u, v in [(-4, 0), (1, -w), (r, 0), (1, w)]], z, z+.24, c)
            self.joint = None
        self.disc("Hand arbor", 0, 0, 5, 7.1, 1.9, LIGHT)
        self.disc("Arbor ruby", 0, 0, 7.1, 7.4, 1.12, RUBY)

    def belladonna(self):
        self.disc("Case back", 0, 0, 0, 4, 29, PEACH)
        self.band("Barrel", 29, 2.5, 4, 3.9, GOLD)
        self.band("Case waist", 29.4, .4, 2, 4, WINE)
        for z in (1.55, 6):
            self.band("Lip", 29.56, .56, z, .45, LIGHT)
        self.dial()
        # The winding crown, bow and three hinge barrels stay clear of the dial.
        self.disc("Stem", 0, 4.3, 28, 35, 1.7, STEEL, axis=Y)
        self.disc("Onion crown", 0, 4.3, 31, 34, 3.42, PEACH, axis=Y)
        for a in angles(32):
            self.disc("Crown flute", *xy(3.33, 0, a, 0, 4.3), 31.15, 33.85, .25, GOLD, axis=Y)
        self.disc("Pendant bow", 0, 40.05, 3.13, 5.47, 6.35, PEACH, 5.23)
        for y in (-7, 7):
            self.disc("Hinge barrel", -30, 8, y-2, y+2, 1.69, PEACH, .91, Y)
        self.disc("Hinge pin", -30, 8, -9.3, 9.3, .82, STEEL, axis=Y)
        # Machine actual blind petal recesses with 16 closed cutting profiles.
        lid = self.disc("Hunter cover", 0, 0, 8, 10.2, 28.85, HONEY)
        tools = []
        def petal(a, width, offset=0):
            shape = []
            for i in range(40):
                t = i*pi/20
                r = 14 - 8.1*cos(t)
                angle = a+.022*(r-6)+offset+width*sin(t)
                shape.append(xy(r, 0, angle))
            return shape
        for a in angles(16):
            tools.append(self.poly(None, petal(a, .153), 9.56, 11, NIGHT))
        self.cut(lid, tools, "Cut chrysanthemum · 0.64 mm")
        self.drive("Hunter cover", None, Y, (-30, 0, 8), (1, 0, 0))
        self.joints[-1].update(bodies=[lid], track=[dict(phase=t, value=v) for t,v in
                                                 [(0,0),(95,-108),(270,-108),(360,0)]])
        self.disc("Hinge sleeve", -30, 8, -4.85, 4.85, 1.66, GOLD, .94, Y)
        self.disc("Inner cartouche", 0,0,7.77,8,20.5,PEACH)
        self.disc("Cartouche enamel", 0,0,7.63,7.77,19.65,WINE)
        self.disc("Cartouche sun", 0,0,7.48,7.63,6,LIGHT)
        for a in angles(24):
            ray = [xy(u,v,a) for u,v in [(6.2,-.72),(6.2,.72),(16,0)]]
            self.poly("Cartouche rays", ray, 7.52,7.63,GOLD)
            self.disc("Pearl",*xy(17.5,0,a),7.48,7.63,.55, IVORY)
        self.band("Cover bezel", 28.94, .71, 10.2, .57, PEACH)
        self.band("Outer enamel", 28.23, 4.4, 10.2, .22, WINE)
        self.band("Inner bezel", 23.85, .52, 10.2, .45, LIGHT)
        for i,a in enumerate(angles(64)):
            if i%4 == 0:
                self.bead(*xy(25.91, 0, a), 10.42, 1.32, RUBY)
            elif i%2 == 0:
                self.sparkle(*xy(25.91, 0, a), 10.42, 1.5, LIGHT)
            else:
                self.disc("Pearling", *xy(25.91, 0, a), 10.42, 10.59, .47, IVORY)
        for i,a in enumerate(angles(16)):
            self.poly("Recessed enamel", petal(a, .134), 9.56, 9.99, RUBY if i%2==0 else WINE)
            self.poly("Gold vein", petal(a, .014), 9.99, 10.10, LIGHT)
            self.bead(*xy(21, 0, a+.13), 10.2, .84, BLUE)
        self.disc("Center chaton", 0, 0, 10.2, 10.78, 5.2, LIGHT)
        self.disc("Onyx inset", 0, 0, 10.78, 10.96, 4.76, NIGHT)
        self.ring("Ruby table", 10.96, 12.66, 3.25, RUBY, endScale=.35,
                  controls=[dict(fraction=t, scale=s, twistDegrees=0) for t,s in [(.28,.97),(.68,.8),(.93,.53)]])
        self.diameter("ruby_diameter", 6.5)
        for a in angles(12):
            self.disc("Claw", *xy(4.36, 0, a), 10.96, 11.38, .27, LIGHT)
        self.joint = None

    def venezia(self):
        self.pad("Lacquered walnut", 0, 0, 0, 2, 88, 88, 10, WALNUT)
        self.pad("Marquetry", 0, 0, 2, 2.45, 88.1, 88.1, 10, GOLD)
        self.pad("Compass bed", 0, 0, 2.45, 7.4, 88, 88, 10, WALNUT)
        for a in angles(4,pi/4):
            x,y = xy(50.25, 0, a)
            self.disc("Corner star", x, y, 7.4, 7.87, 4.75, GOLD)
            self.disc("Lapis", x, y, 7.87, 8, 4.03, BLUE)
            self.sparkle(x, y, 8, 3.7, LIGHT, 8)
            self.bead(x, y, 8.1, 1.45, JADE)
        self.disc("Compass body", 0, 0, 7.4, 9.3, 41.4, STEEL)
        self.band("Brass edge", 41.5, .57, 9.3, .72, LIGHT)
        self.band("Outer register", 40.93, 5.6, 9.3, .21, INDIGO)
        self.band("Gold chapter", 35.33, 1.32, 9.3, .53, GOLD)
        self.band("Thin rule", 33.99, .25, 9.3, .36, IVORY)
        self.disc("Lagoon enamel", 0, 0, 9.3, 9.6, 33.72, BLUE)
        for i,a in enumerate(angles(120)):
            major = i%5 == 0
            self.pad("Bearing mark", *xy(38, 0, a), 9.51, 9.83, 3.72 if major else 1.87,
                     .64 if major else .3, .12, LIGHT if major else IVORY, a=a)
        for i,a in enumerate(angles(24)):
            self.bead(*xy(34.66, 0, a), 9.83, .59, RUBY if i%6 == 0 else BLUE)
            self.sparkle(*xy(30.55, 0, a+pi/24), 9.6, 1.19, LIGHT)
        # An enamel wind rose, with independent light and dark facets.
        for i,a in enumerate(angles(16)):
            p = 32.1 if i%4 == 0 else 27.3 if i%2 == 0 else 22.15
            w = 3.26 if i%2 == 0 else 1.75
            for side,c in [(-1, LIGHT if i%2 == 0 else SILVER), (1, HONEY if i%2==0 else SKY)]:
                self.poly("Compass ray", [xy(u,v,a) for u,v in [(12,0),(16,w*side),(p,0)]],9.6,10.09,c)
            if i%2==0:
                self.poly("Inlay", [xy(u,v,a) for u,v in [(14,0),(16,2.15),(p-3,0),(16,-2.15)]],
                          10.09,10.31,RUBY if i==4 else JADE)
                self.disc("Stud", *xy(16, 0, a), 10.31,10.52,.74,LIGHT)
            self.bead(*xy(23.8 if i%2==0 else 21.7, 0, a+pi/16),9.6,1.10,IVORY)
        self.band("Medallion border", 12.76,.89, 9.6, 1.23, LIGHT)
        self.disc("Sea green",0,0,9.6,10.63,11.87,JADE)
        for a in angles(24):
            self.poly("Solar flare", [xy(u,v,a) for u,v in [(7.1,-.6),(7.1,.6),(10.9,.85)]],
                      10.63,10.89,HONEY)
        self.disc("Solar rim",0,0,10.63,11.09,7.3,LIGHT)
        self.disc("Solar face",0,0,11.09,11.62,6.25,HONEY)
        self.diameter("sun_diameter",12.5)
        self.bead(0,0,11.62,2.15,RUBY)


def generate(n, root):
    part = Instrument(n)
    getattr(part, MODELS[n].lower())()
    target = root/f"{n} {MODELS[n]}.maccad"
    target.mkdir(parents=True)
    (target/'manifest.json').write_text(json.dumps(part.package()))
    return target


def verify(s, n, renders):
    assert not s.opened["rebuildIssues"], s.opened["rebuildIssues"][:3]
    print(n, s.opened["activeBodyCount"], "active solids")
    model = s.manifest()
    if renders:
        renders.mkdir(parents=True, exist_ok=True)
        for v in model["savedCameraViews"]:
            s.call("saved_view",action="recall",viewID=v["id"])
            opened = v["name"] in ("Dial","Hinge")
            if opened:
                s.edit("compound_motion",action="show",angleDegrees=150)
            path = renders/f"{n}-{v['name'].lower()}.png"
            s.call("export_image",subject="studio",resolution="hd",path=str(path.resolve()),overwrite=True)
            print(path)
            if opened:
                s.edit("compound_motion",action="close")
    if n == 327:
        assert any(f["type"]=="boolean" and len(f["inputs"])==17 for f in model["features"])
        pose=s.edit("compound_motion", action="show", angleDegrees=150, detail=True)
        cover=next(b["id"] for b in model["bodies"] if b["name"]=="Hunter cover")
        rotation=next(t["transform"]["rotation"] for t in pose["transforms"] if t["body"]==cover)
        near(rotation[1],radians(-108))
        s.edit("compound_motion", action="close")
        key, title, value = "ruby_diameter","Ruby table",5.0
    else:
        key, title, value = "sun_diameter","Solar face",10.0
    target = next(b["id"] for b in model["bodies"] if b["name"]==title)
    s.edit("set_parameters",parameters=[param(key,value)])
    s.edit("set_body",body=target,appearance="hairlineSilver")
    assert not s.reopen(compact=True)["rebuildIssues"]
    measure = next(b for b in s.model()["document"]["bodies"] if b["id"]==target)
    near(measure["maximumMM"][0] - measure["minimumMM"][0],value,.01)
    def appearance():
        return next(b["appearance"] for b in s.manifest()["bodies"] if b["id"]==target)
    assert appearance()=="hairlineSilver"
    color = dict(hex="#B5BCC6",texture="satin",grainAngleDegrees=36,grainScale=1.8,roughness=.32,metallic=.93)
    s.edit("set_body",body=target,customFinish=color)
    assert appearance()==color
    s.undo()
    assert appearance()=="hairlineSilver"
    s.redo()
    assert not s.reopen(compact=True)["rebuildIssues"]
    assert appearance()==color
    print(n,key,value,"mm, precision preset, custom grain, undo and reopen passed")


if __name__=="__main__":
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument("app",nargs="?",default=DEFAULT_APP)
    cli.add_argument("--out",type=Path)
    cli.add_argument("--only",type=int,choices=MODELS)
    cli.add_argument("--renders",type=Path)
    args=cli.parse_args()
    with temp_client(args.app,"--mcp-tools","motion,studio",name="Precision finishes",
                     isolate_home=True,timeout=240) as (client, folder):
        for number,name in MODELS.items():
            if args.only and number!=args.only:
                continue
            package = generate(number,args.out) if args.out else EXAMPLES/f"{number} {name}.maccad"
            with DocSession.open_copy(client,package,folder) as session:
                verify(session,number,args.renders)
