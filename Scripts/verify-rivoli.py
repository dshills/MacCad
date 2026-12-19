#!/usr/bin/env python3
"""Build Rivoli with native Shell features, then check a disposable copy through MCP."""
import argparse
import json
from math import sin, cos, radians, pi
from pathlib import Path
from uuid import UUID

import nautilus
from nautilus import Nautilus, angles, uid, gold, silver, steel, chrome, black, bronze, X, Z
from maccad_mcp import DocSession, EXAMPLES, formula, near, param, temp_client

MODEL = "285 Rivoli Tachometer.maccad"
NS = UUID("e5a44883-c28d-4340-8054-7da564b21ff0")


def build_cases(client, root):
    with DocSession.new(client) as s:
        s.edit("set_parameters", parameters=[param("case_wall", 4), param("lip_width", 1.4), param("lip_height", 2.4),
                                             param("side_gap", 0.2), param("tip_gap", 0.3)])
        for lid in (False, True):
            name = "Dial cover" if lid else "Instrument case"
            profile = dict(id="rim", shape="roundedRectangle", anchor="center", x=0, y=0, width=140, height=96, radius=14)
            plan, _ = s.run("create_sketch_geometry", name=name + " outline", plane="XY", offset=26 if lid else 0,
                            entities=[], profiles=[profile])
            stock = s.edit("extrude", sketch=plan["results"][0]["featureID"], distance=10 if lid else 26, name=name + " blank")
            bid = next(b["id"] for b in stock["bodies"] if b["featureID"] == stock["feature"]["id"])
            rim = dict(kind="groove" if lid else "lip", width=1.4, height=2.4)
            formulas = dict(thickness="case_wall", rimWidth="lip_width", rimHeight="lip_height")
            options = {}
            if lid:
                rim.update(clearance=0.2, endClearance=0.3)
                formulas.update(rimClearance="side_gap", rimEndClearance="tip_gap")
            else:
                options["mounts"] = dict(columns=2, rows=2, pitchX=112, pitchY=68, diameter=9, height=16,
                                         ribLength=3, pilotDiameter=3, pilotDepth=11)
            s.edit("shell", name=name + (" • Groove" if lid else " • Lip"), opening=dict(body=bid, cap="start" if lid else "end"),
                   thickness=4, floorThickness=3, rim=rim, formulas=formulas, **options)
            s.edit("set_body", body=bid, name=name, appearance="garnetMetallic" if lid else "cobaltMetallic")
            if lid:
                cap = s.call("get_topology", body=bid, kind="face", expectedCount=1,
                             filter=dict(surface="plane", nearPointMM=[0, 0, 36], withinMM=.001))["items"][0]["selector"]
                s.run("hole", name="Cover clearance • 4 places", diameter=3.4, depth=dict(type="throughAll"),
                      placement=dict(type="face", face=cap, origin="faceCentroid", center=[-56, -34]),
                      pattern=dict(type="rectangular", columns=2, rows=2, columnSpacing=112, rowSpacing=68))
            print("Formed", name, flush=True)
        path = root / "Shells.maccad"
        s.save(path)
        model = json.loads((path / "manifest.json").read_bytes())
        a, b = model["bodies"]
        relation = s.call("measure", kind="clearance", body=a["id"], otherBody=b["id"])
        print("Mating pair", relation, flush=True)
        near(relation["overlapMM3"], 0)
        near(relation["distanceMM"], 0)
        return model


DIAL = (-19, 0, 0)
ivory = dict(hex="#FFF0C8", metallic=.12, roughness=.42)
scarlet = dict(hex="#FF3024", metallic=.32, roughness=.22)
dial = dict(hex="#0D1A24", metallic=.35, roughness=.45)
honey = dict(hex="#FABA55", metallic=.82, roughness=.24, texture="polished")
mint = dict(hex="#71EDCE", metallic=.25, roughness=.26)


class Rivoli(Nautilus):
    def views(self):
        studio = super().views()[0]["pose"]["studio"]
        studio.update(gradientStart="#09111B", gradientEnd="#405466", exposure=.25,
                      environmentRotation=25, lightRotation=18, shadowSoftness=82, softboxSize=138)

        def view(name, center, half, yaw, pitch, **options):
            return dict(id=uid(name), name=name, pose=dict(center=center, radius=152, scale=half/(152*1.14),
                        yaw=radians(yaw), pitch=radians(pitch), projection="perspective", studio={**studio, **options}))

        return [view("Redline", [0, 0, 17], 71, -68, 48),
                view("Instrument panel", [0, 0, 22], 58, -90, 82),
                view("Locating lip", [0, 0, 34], 106, -67, 33, explodedPercent=100),
                view("Groove", [0, 0, 26], 103, -115, -32, explodedPercent=100, showsGroundShadow=False)]

    def bar(self, name, x, y, z, w, d, h, color, angle=0):
        self.ring(name, 0, h, w/2, color, base=(x, y, z), profile="rectangle", height=d,
                  up=(cos(angle), sin(angle), 0))

    def digit(self, title, n, x, y, z, color, scale=1):
        if n == 1:
            self.bar(title, x, y, z, .52*scale, 4*scale, .16, color)
            return
        parts = ("abcdef", "bc", "abged", "abgcd", "fgbc", "afgcd", "afgecd", "abc", "abcdefg", "afgbcd")
        bars = [(0,2,2,.42),(1.12,1,.42,1.54),(1.12,-1,.42,1.54),(0,-2,2,.42),
                (-1.12,-1,.42,1.54),(-1.12,1,.42,1.54),(0,0,2,.42)]
        for c in parts[n]:
            dx, dy, w, d = bars[ord(c)-97]
            self.bar(title+" "+c, x+scale*dx, y+scale*dy, z, w*scale, d*scale, .16, color)

    def gauge(self):
        self.group = "Dial cover"
        def ring(label, lo, hi, outer, color, inner=0):
            self.ring(label, lo, hi, outer, color, inner, base=DIAL)
        ring("Gauge foot", 36, 37.6, 40, black)
        ring("Outer bezel", 37.6, 40, 39.2, gold, 36)
        ring("Knurled ring", 40, 42.8, 38.6, black, 36)
        ring("Bright edge", 42.8, 43.2, 38.2, honey, 36.9)
        ring("Silver reveal", 42.45, 42.8, 36, silver, 35.4)
        ring("Dial", 37.6, 40.9, 35.98, dial)
        ring("Scale border", 40.9, 41, 34, honey, 33.8)
        ring("Inner track", 40.9, 41, 20.2, gold, 20)
        for i in range(51):
            a = radians(225 - i*5.4)
            major = i % 5 == 0
            r = 30.7 if major else 32
            color = scarlet if i >= 40 else ivory
            self.bar(f"Graduation {i:02}", -19 + r*cos(a), r*sin(a), 40.9, 4.8 if major else 2.2,
                     1.02 if major else .46, .3, color, a)
            if major:
                x, y = -19 + 24.9*cos(a), 24.9*sin(a)
                if i == 50:
                    self.digit("Ten", 1, x-1.75, y, 40.9, color, 1.12)
                    x += 1.1
                self.digit(f"Index {i//5}", (i//5)%10, x, y, 40.9, color, 1.12)
        self.group = "Indicator"
        ring("Bearing", 40.9, 41.6, 6, black)
        ring("Pivot collar", 41.6, 42.5, 5, gold)
        a = radians(44.1)
        needle = [[x*cos(a)-y*sin(a), x*sin(a)+y*cos(a)] for x,y in
                  [(-11,-2.3),(0,-1.4),(32,-.25),(32,.25),(0,1.4),(-11,2.3)]]
        self.ring("Pointer", 42.5, 43.2, 32, scarlet, base=DIAL, profile="polygon", polygon=needle, up=X)
        ring("Cap", 43.2, 44.7, 4.5, black)
        ring("Ruby seat", 44.7, 45.1, 3, honey)
        ring("Ruby", 45.1, 45.6, 2.1, "garnetMetallic")


    def controls(self):
        self.group = "Dial cover"
        for i, (x, y) in enumerate([(-56, 34), (56, 34), (-56, -34), (56, -34)]):
            self.group = "Cover screws"
            self.ring(f"Shank {i+1}", 10, 36.6, 1.47, steel, base=(x,y,0))
            self.ring(f"Washer {i+1}", 36, 36.6, 4, black, 1.7, base=(x,y,0))
            self.ring(f"Fastener {i+1}", 36.6, 38.2, 3, chrome, base=(x,y,0))
            self.bar(f"Driver slot {i+1}", x, y, 38.2, 4.4, .75, .12, black, .2+i*.7)

        self.group = "Dial cover"
        self.bar("Display trim", 42.5, 19, 36, 41, 20, .8, gold)
        self.bar("Counter window", 42.5, 19, 36.8, 39.5, 18.5, .55, black)
        self.bar("Counter face", 42.5, 19, 37.35, 36.5, 15.5, .25, dial)
        for i, n in enumerate([6,7,0,0]):
            self.digit(f"Counter {i}", n, 30.5+8*i, 19, 37.6, mint, 2.25)
        for i, col in enumerate([mint, honey, scarlet]):
            p = (33+8*i, 3, 0)
            self.ring(f"Tell-tale seat {i+1}", 36, 36.7, 2.4, black, base=p)
            self.ring(f"Tell-tale {i+1}", 36.7, 37.85, 1.8, col, base=p, endScale=.75)

        k = (40, -20, 0)
        self.ring("Selector trim", 36, 36.7, 16.4, honey, base=k)
        self.ring("Selector track", 36.7, 37.9, 15.8, black, base=k)
        self.ring("Selector foot", 37.9, 39.5, 11, steel, base=k)
        self.ring("Selector grip", 39.5, 47.5, 10.7, gold, base=k)
        self.ring("Selector cap", 47.5, 48.1, 10.1, chrome, base=k)
        self.ring("Selector button", 48.1, 49, 8.6, black, base=k)
        self.bar("Selector line", 40, -14.7, 49, .85, 5, .1, ivory)
        for i, a in enumerate(angles(30)):
            self.bar(f"Grip flute {i+1}", k[0]+11.08*cos(a), k[1]+11.08*sin(a), 39.5, .7, 1, 8, bronze, a)
        for i, a in enumerate(angles(16)):
            self.bar(f"Selector tick {i+1}", k[0]+13.5*cos(a), k[1]+13.5*sin(a), 37.9,
                     2.8, .85, .17, scarlet if i == 4 else ivory, a)
        for i in range(3):
            self.bar(f"Speed stripe {i+1}", -26.5 + 7.5*i, -13, 40.9, 5, 3, .18, [mint, ivory, scarlet][i], .2)

    def assemble(self, model):
        case, cover = model["bodies"]
        self.groups["Base"] = [case["id"]]
        self.groups["Dial cover"] = [cover["id"]]
        self.gauge()
        self.controls()
        self.explode={"Base": ((0,0,-1), 30), "Dial cover": (Z, 37), "Cover screws": (Z, 64)}
        self.groups["Dial cover"].extend(self.groups.pop("Indicator"))
        model["features"].extend(self.features)
        model["bodies"].extend(self.bodies)
        model.update(documentId=str(NS), savedCameraViews=self.views(), explodedView=self.package()["explodedView"])
        return model


def exercise(s, root, out):
    assert not s.opened["rebuildIssues"], s.opened["rebuildIssues"][:3]
    manifest = s.manifest()
    ids = [b["id"] for b in manifest["bodies"][:2]]
    print(len(manifest["bodies"]), "bodies", len(manifest["features"]), "features", flush=True)
    if out:
        out.mkdir(parents=True, exist_ok=True)
        for view in manifest["savedCameraViews"]:
            s.call("saved_view", action="recall", viewID=view["id"])
            name = view["name"].lower().replace(" ", "-")
            s.call("export_image", subject="studio", resolution="hd", path=str(out / f"285-{name}.png"), overwrite=True)
    def fit():
        result = s.call("measure", kind="clearance", body=ids[0], otherBody=ids[1])
        near(result["overlapMM3"], 0)
        near(result["distanceMM"], 0)
    fit()
    assembly = s.edit("check_assembly")
    print("Assembly", assembly["scopePairCount"], "pairs", assembly["overlapCount"], "overlaps", flush=True)
    assert assembly["complete"] and assembly["passed"], assembly["overlaps"][:3]
    shanks = [b["id"] for b in manifest["bodies"] if b["name"].startswith("Shank ")]
    holes = s.edit("check_clearances", bodyIDs=shanks, againstBodyIDs=ids)
    assert holes["passed"] and len(holes["items"]) == 8, holes
    for pair, distance in zip(holes["items"], [0.03]*4 + [0.23]*4, strict=True):
        near(pair["distanceMM"], distance)
    before = {b["id"]: b["volumeMM3"] for b in s.model()["document"]["bodies"]}
    s.run("edit_parameter", action="set", name="lip_width", formula=formula("1.8 mm"))
    assert not s.reopen(compact=True)["rebuildIssues"]
    fit()
    assert s.edit("check_assembly")["passed"]
    after = {b["id"]: b["volumeMM3"] for b in s.model()["document"]["bodies"]}
    perimeter = 2 * (140 + 96 - 4 * 14) + 2 * pi * 12
    for bid, gain in zip(ids, [2.4, -2.7]):
        delta = after[bid] - before[bid]
        assert abs(delta - perimeter * 0.4 * gain) < 0.001, delta
        print("Volume change", delta)
    export = s.edit("export_print", action="write", bodies=ids, mode="3mf", plate=dict(width=220, depth=220, height=90),
                    path=str(root / "Case.3mf"))
    assert len(export["placements"]) == 2
    print("Rivoli fit, shared lip edit, reopen and separate plate passed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable")
    parser.add_argument("--build", type=Path)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    nautilus.NAMESPACE = NS
    with temp_client(args.executable, name="Rivoli", isolate_home=True) as (client, root):
        if args.build:
            package = args.build / MODEL
            package.mkdir(parents=True)
            model = Rivoli().assemble(build_cases(client, root))
            (package / "manifest.json").write_text(json.dumps(model, ensure_ascii=False, sort_keys=True, separators=(",", ":"))+"\n")
        with DocSession.open_copy(client, (args.build or EXAMPLES) / MODEL, root) as s:
            exercise(s, root, args.output)
