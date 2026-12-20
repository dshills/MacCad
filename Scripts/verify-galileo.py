#!/usr/bin/env python3
"""Create and inspect the Galileo reflector's eight saddle-ended truss members."""
import argparse
import csv
import json
from math import cos, sin, radians, hypot, pi
from pathlib import Path
from uuid import UUID

import nautilus
from nautilus import Nautilus, angles, uid, gold, silver, chrome, black, bronze, steel, X, Y, Z, add
from maccad_mcp import DocSession, EXAMPLES, formula, near, param, temp_client

MODEL = "286 Galileo Reflector.maccad"
NS = UUID("73aa4328-3933-48ea-96ac-705b78bfeb91")
ocean = dict(hex="#095470", metallic=.72, roughness=.22, texture="metallicFlake")
blue = dict(hex="#254163", metallic=.76, roughness=.18, texture="polished")
ice = dict(hex="#69B4DE", metallic=.90, roughness=.10, texture="polished")
red = dict(hex="#C54023", metallic=.65, roughness=.26)
axes = [(Z, Y), (Y, Z), ((0,0,-1), Y), ((0,-1,0), Z)]


def frame(client, directory):
    with DocSession.new(client) as s:
        s.edit("set_parameters", parameters=[param("brace_spread", 54),param("rail_od",24)])
        stations, links, members = [], [], []
        for i, (radial, tangent) in enumerate(axes):
            at = len(stations)
            def point(x, span):
                return add(add((x,0,0), radial, 100), tangent, span)

            for x in (-136, 136):
                stations.extend([point(x, -76), point(x, 76)])
                members.append(dict(name=f"Rail {i+1} • {x}", profile="circle", width=24, wall=2,
                                    to=len(stations), **{"from":len(stations)-1}))
            for side in (-1, 1):
                for x in (-136, 136):
                    wide = (x < 0) == (i % 2 == 0)
                    stations.append(point(x, (54 if wide else 12)*side))
                    if wide:
                        links.append(dict(station=len(stations), axis="y" if tangent == Y else "z",
                                          formula=("brace_spread" if side == 1 else "-brace_spread")))
                members.append(dict(name=f"Brace {i+1} • {side}", profile="circle", width=14, wall=1.5,
                                    to=len(stations), startSaddle=at+1, startStock=24, endSaddle=at+3, endStock=24,
                                    **{"from":len(stations)-1}))

        source = s.edit("sketch_3d", name="Optical cage", smooth=False,
                        stations=[dict(point=p) for p in stations], coordinates=links)["featureID"]
        for member in members:
            member["formulas"] = ({"width":"rail_od","wall":"(rail_od - 20 mm) / 2"} if member["name"].startswith("Rail") else
                                  {"startStock":"rail_od", "endStock":"rail_od"})
        options = dict(source=source, members=members)
        preview = s.edit("frame", preview=True, **options)
        assert not s.edit("frame")["members"]
        built = s.edit("frame", **options)
        near(preview["totalBlankMM"], built["totalBlankMM"])
        print("Frame",len(built["members"]),built["totalBlankMM"], flush=True)
        path = directory / "Cage.maccad"
        s.save(path)
        model = json.loads((path/"manifest.json").read_bytes())
        names = {row["bodyID"]: row["name"] for row in built["members"]}
        for b in model["bodies"]:
            b["name"] = names[b["id"]]
            b["appearance"] = "turnedAluminum" if b["name"].startswith("Brace") else "anodizedBlack"
        return model


class Galileo(Nautilus):
    def views(self):
        studio = super().views()[0]["pose"]["studio"]
        studio.update(gradientStart="#070F1B", gradientEnd="#445E71", exposure=.32, environmentRotation=34,
                      lightRotation=-18, softboxSize=145, shadowSoftness=90)
        def view(name, center, half, yaw, pitch, **options):
            return dict(id=uid(name), name=name, pose=dict(center=center, radius=310, scale=half/(310*1.14),
                        yaw=radians(yaw), pitch=radians(pitch), projection="perspective", studio={**studio, **options}))
        return [view("Galileo", [4, 0, 0], 183, -52, 23),
                view("Saddles", [-121, -26, 96], 52, -58, 43),
                view("Secondary", [90, 0, 0], 144, -12, 7),
                view("Cell", [-95, 0, 16], 187, -153, 23),
                view("Fishmouth", [-125, -54, 115], 29, -104, 14, explodedPercent=100, lightRotation=54),
                view("Optical train", [0, 0, 0], 237, -53, 22, explodedPercent=100)]

    def cage(self):
        self.group = "Clamps"
        for i,(radial, tangent) in enumerate(axes):
            for x in (-136,136):
                p = add((x,0,0),radial,100)
                for sign in (-1,1):
                    label = f"Fitting {i+1} • {x} • {sign}"
                    axis = tuple(sign*v for v in tangent)
                    def ring(name, a, b, r, color, hole=0):
                        self.ring(label+" "+name, a,b,r,color,hole,axis,p)
                    ring("sleeve",27,39,14,ocean,12)
                    ring("ferrule",25,27,13.2,gold,12)
                    ring("collar",39,41,13.2,gold,12)
                    ring("insert",70,76,9.95,steel)
                    ring("cap",76,78,12.6,bronze)
                    ring("shoulder",78,79,10.5,black)
                    ring("lock",79,80,5.5,silver)
                    ring("socket",80,80.25,3.2,black)

    def front(self):
        self.group = "Front cell"
        def ring(name,a,b,r,finish,hole=0):
            self.ring(name,a,b,r,finish,hole,X)
        ring("Lens carrier",150,159,119,ocean,79)
        ring("Matte lip",149,150,86,black,79)
        ring("Outer bright band",153,155,120,gold,119)
        ring("Index band",159,162,117,black,103)
        ring("Bevel",162,164,116,bronze,113)
        ring("Recess",159,160,102,silver,96)
        ring("Light baffle",159,173,94,blue,84)
        ring("Baffle lip",173,175,94,gold,87)
        ring("Inner baffle",159,171,83,black,80)
        self.bolts("Cell screws",162,108,16,2.7,X,color=chrome)
        self.group = "Spider"
        ring("Spider seat",175,180,93,black,80)
        ring("Spider trim",180,181,93,silver,90)
        ring("Secondary",146,175,22,black)
        ring("Silvered optic",144,146,20,ice)
        ring("Collimation hub",175,180,23.9,ocean)
        for i,a in enumerate(angles(4,pi/4)):
            radial=(0,cos(a),sin(a))
            self.ring(f"Vane {i+1}",23.9,79.98,2.5,steel,axis=radial,base=(177.5,0,0),
                      profile="rectangle",up=X,height=1.4)
        ring("Adjuster flange",180,183,25,gold)
        ring("Adjuster",183,189,20,steel)
        ring("Adjuster trim",189,191,19,black)
        self.bolts("Collimation",191,13,3,3.4,X,color=gold)
        ring("Hub lock",191,194,7,red)
        ring("Hub button",194,195,5,chrome)
        self.bolts("Spider screws",180,85,8,2.5,X,color=gold)

    def rear(self):
        self.group = "Mirror cell"
        def ring(name,a,b,r,finish,hole=0):
            self.ring(name,a,b,r,finish,hole,X)
        ring("Mirror backplate",-163,-150,119,ocean,29)
        ring("Mirror seat",-150,-144,86,black,27)
        ring("Primary",-144,-130,85,chrome,26)
        ring("Optical coating",-130,-129,85,ice,26)
        ring("Mirror shield",-150,-127,87,bronze,86.25)
        ring("Edge mask",-127,-124,87,black,80)
        ring("Central baffle",-144,-16,25,black,21)
        for i in range(8):
            ring(f"Flare stop {i+1}",-123+14*i,-121+14*i,28,steel,25)
        ring("Light trap",-16,-12,27,gold,21)
        ring("Rim trim",-158,-155,120,gold,119)
        ring("Support",-168,-163,116,black,35)
        ring("Inlay",-169,-168,103,bronze,97)
        ring("Focus mount",-175,-168,48,ocean,27)
        ring("Compression band",-180,-175,45,gold,25)
        ring("Helical focuser",-208,-180,34,black,23)
        ring("Draw tube",-228,-208,28,chrome,22)
        ring("Eyepiece collar",-234,-228,32,ocean,21)
        ring("Rear optic",-234,-230,20.99,ice)
        ring("Bushing",-236,-234,31,gold,21)
        for i in range(10):
            ring(f"Focus rib {i+1}",-206+i*2.5,-204.8+i*2.5,36,silver,34)
        for j,a in enumerate(angles(3,pi/2)):
            p = (0,72*cos(a),72*sin(a))
            self.ring(f"Adjusting plate {j+1}",-172,-168,18,steel,axis=X,base=p)
            self.ring(f"Jack screw {j+1}",-183,-172,6,chrome,axis=X,base=p)
            self.ring(f"Knob {j+1}",-197,-183,15,bronze,axis=X,base=p)
            for k,q in enumerate(angles(20)):
                self.ring(f"Knurl {j+1}.{k+1}",-196,-184,1,black,axis=X,
                          base=add(p,(0,cos(q),sin(q)),16))
            self.ring(f"Index {j+1}",-199,-197,11,black,axis=X,base=p)
            self.ring(f"Knob center {j+1}",-200,-199,6,red,axis=X,base=p)
        for k,q in enumerate(angles(12)):
            p=(0,109*cos(q),109*sin(q))
            self.ring(f"Rear lock {k+1}",-171,-168,4,chrome,axis=X,base=p)
            self.ring(f"Rear socket {k+1}",-171.2,-171,2,black,axis=X,base=p)

    def assemble(self, model):
        self.cage()
        self.front()
        self.rear()
        self.groups["Upper braces"] = [b["id"] for b in model["bodies"] if b["name"].startswith("Brace 1 •")]
        self.explode = {"Upper braces":(Z,30), "Mirror cell":((-1,0,0),86),
                        "Front cell":(X,56), "Spider":(X,136)}
        self.groups.pop("Clamps")  # Stay on the fixed cage as the end cells separate.
        model["features"].extend(self.features)
        model["bodies"].extend(self.bodies)
        model.update(documentId=str(NS), savedCameraViews=self.views(), explodedView=self.package()["explodedView"])
        return model


def exercise(s, out, root):
    assert not s.opened["rebuildIssues"], s.opened["rebuildIssues"][:3]
    manifest=s.manifest()
    print(len(manifest["bodies"]), "bodies",len(manifest["features"]), "features",flush=True)
    if out:
        out.mkdir(parents=True,exist_ok=True)
        for view in manifest["savedCameraViews"]:
            s.call("saved_view", action="recall",viewID=view["id"])
            name=view["name"].lower().replace(" ","-")
            s.call("export_image",subject="studio",resolution="hd",path=str(out/f"286-{name}.png"),overwrite=True)
    def check(spread, diameter=24):
        tag = spread if diameter == 24 else f"{spread}-od{diameter}"
        rows = s.edit("frame")
        piece = rows["members"][2]
        setup = dict(stockMM=1050, kerfMM=2, trimMM=8, reuseMM=100, source=piece["source"])
        run = s.edit("frame_stock", **setup)
        plan = run["plan"]
        assert run["barCount"] == (4 if spread == 54 and diameter == 24 else 5) == plan["lowerBound"]
        assert len(plan["sections"]) == 2 and plan["minimumProven"]
        if spread == 61 and diameter == 24:
            assert s.edit("frame_stock", **dict(setup,stockMM=1052))["barCount"] == 4
        near(plan["blankMM"] + plan["wasteMM"] + plan["reusableMM"], 1050*run["barCount"])
        for ext in ("pdf","csv"):
            target = (out or root) / f"286-stock-{tag}.{ext}"
            result = s.edit("frame_stock", **setup, path=str(target), overwrite=True)
            assert result["plan"] == plan
            if ext == "pdf":
                assert target.read_bytes().startswith(b"%PDF-")
            else:
                placements = list(csv.DictReader(target.read_text().splitlines()))
                assert sorted(r["Feature ID"] for r in placements) == sorted(r["featureID"] for r in rows["members"])
        print(f'{spread} mm spread • {run["barCount"]} bars • {plan["reusableMM"]} mm recovered', flush=True)
        for ext in ("csv", "svg", "pdf"):
            target = (out or root) / f"286-brace-{tag}.{ext}"
            proof = s.edit("export_tube_pattern", featureID=piece["featureID"], path=str(target), overwrite=True)
            near(proof["blankMM"], piece["cut"]["blankMM"])
            near(proof["wrapMM"], 14*pi)
            if ext == "pdf":
                assert proof["pages"] == 1 and target.read_bytes().startswith(b"%PDF-")
            elif ext == "svg":
                assert "<polygon" in target.read_text()
            else:
                samples = list(csv.DictReader(target.read_text().splitlines()))
                assert samples[0]["Start_from_left_mm"] == samples[-1]["Start_from_left_mm"]
                near(float(samples[-1]["Wrap_mm"]), 14*pi)
                near(min(float(p["Start_from_left_mm"]) for p in samples), 0)
                near(max(float(p["End_from_left_mm"]) for p in samples), proof["blankMM"])
        assert "Saddle to" in rows["cutListCSV"] and len(rows["members"]) == 16
        for index in range(0,16,4):
            a,b,c,d=rows["members"][index:index+4]
            for rail in [a,b]:
                assert rail["formulas"] == {"width":"rail_od","wall":"(rail_od - 20 mm) / 2"}
                near(rail["member"]["width"],diameter)
                near(rail["member"]["wall"],(diameter-20)/2)
            for brace in [c,d]:
                assert brace["formulas"] == {"startStock":"rail_od","endStock":"rail_od"}
                near(brace["member"]["startStock"],diameter)
                near(brace["member"]["endStock"],diameter)
                expected=(272-diameter)*hypot(272,spread-12)/272
                near(brace["cut"]["lengthMM"],expected)
                for rail in [a,b]:
                    fit=s.call("measure",kind="clearance",body=brace["bodyID"],otherBody=rail["bodyID"])
                    near(fit["overlapMM3"],0)
                    near(fit["distanceMM"],0)
        assembly=s.edit("check_assembly")
        print(tag,rows["totalBlankMM"],"mm, first brace",c["cut"]["blankMM"], "mm, assembly",
              assembly["scopePairCount"],"pairs",assembly["overlapCount"],"overlaps",flush=True)
        assert assembly["complete"] and assembly["passed"], assembly["overlaps"][:4]
        return [r["bodyID"] for r in rows["members"]]
    before=check(54)
    s.run("edit_parameter",action="set",name="brace_spread",formula=formula("61 mm"))
    assert not s.reopen(compact=True)["rebuildIssues"]
    assert check(61)==before
    s.run("edit_parameter",action="set",name="rail_od",formula=formula("22 mm"))
    assert not s.reopen(compact=True)["rebuildIssues"]
    assert check(61,22)==before
    old = s.edit("frame")["members"][2]
    change = dict(source=old["source"],members=[dict(old["member"],featureID=old["featureID"])])
    assert s.edit("frame",preview=True,**change)["members"][0]["formulas"] == old["formulas"]
    change["members"][0]["formulas"] = {}
    assert not s.edit("frame",preview=True,**change)["members"][0]["formulas"]
    assert s.edit("frame")["members"][2]["formulas"] == old["formulas"]


if __name__ == "__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable")
    parser.add_argument("--build",type=Path)
    parser.add_argument("--output",type=Path)
    args=parser.parse_args()
    nautilus.NAMESPACE=NS
    with temp_client(args.executable,name="Galileo",isolate_home=True) as (client,root):
        if args.build:
            package=args.build/MODEL
            package.mkdir(parents=True)
            result=Galileo().assemble(frame(client,root))
            (package/"manifest.json").write_text(json.dumps(result,ensure_ascii=False,sort_keys=True,separators=(",",":"))+"\n")
        with DocSession.open_copy(client,(args.build or EXAMPLES)/MODEL,root) as s:
            exercise(s,args.output,root)
