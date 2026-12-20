#!/usr/bin/env python3
"""Create and exercise the Lucca open sump, its independent walls and face blends through MacCad MCP."""
import argparse
import json
from math import cos, pi, radians, sin
from pathlib import Path
from uuid import UUID

import nautilus
from nautilus import Nautilus, X, Z, angles, black, chrome, copper, gold, silver, steel, uid
from maccad_mcp import DocSession, EXAMPLES, expect_error, formula, near, param, temp_client

MODEL = "290 Lucca Oil Sump.maccad"
NS = UUID("202e535b-c9ab-47a7-b9fa-f4d4ff4681dd")


def build_stock(client, root):
    with DocSession.new(client) as session:
        s = session.edit
        s("set_parameters", parameters=[param("skin", 4), param("port_wall", 12), param("foot", 6)])
        plan, _ = session.run("create_sketch_geometry", name="Reservoir footprint", plane="XY", entities=[],
                              profiles=[dict(id="outline", shape="rectangle", anchor="center", x=0, y=0,
                                             width=132, height=86)])
        solid = s("extrude", sketch=plan["results"][0]["featureID"], distance=42, name="Aluminum casting")
        body = solid["bodies"][0]["id"]

        # A 6 mm blend at one end shifts the retained planar face centroid by 3 mm.
        def face(point):
            return session.call("get_topology", body=body, kind="face", space="authored", expectedCount=1,
                                filter=dict(surface="plane", nearPointMM=point, withinMM=3.05))["items"][0]["selector"]

        shell = s("shell", method="offset", name="Pump seat and heavy rear wall", thickness=4,
                  opening=dict(body=body, cap="end"), formulas=dict(thickness="skin"),
                  walls=[dict(face=dict(body=body, cap="start"), thickness="foot"),
                         dict(face=face([0, 43, 21]), thickness="port_wall"),
                         dict(face=face([-66, 0, 21]), thickness="skin + 6 mm")])
        near(shell["bodies"][0]["volumeMM3"], 132*86*42 - 118*70*36, .001)
        expect_error(lambda: s("edit_face", operation="faceBlend", support=face([0, 43, 21]),
                               tangentFace=face([0, -43, 21]), radius=6, preview=True), "sharing")
        for x in (66, -66):
            for y in (-43, 43):
                print("Corner", x, y, flush=True)
                picks = dict(operation="faceBlend", support=face([x, 0, 21]), tangentFace=face([0, y, 21]))
                if x == 66 and y == -43:
                    revision = session.revision
                    trial = s("edit_face", **picks, radius=6, preview=True)
                    assert session.revision == revision
                    near(trial["volumeChangeMM3"], -(1-pi/4)*6**2*42, .001)
                s("edit_face", **picks, radius=6)
        s("set_body", body=body, name="Lucca • open casting", appearance="turnedAluminum")
        path = root / "Case.maccad"
        session.save(path)
        return json.loads((path / "manifest.json").read_bytes())


class Lucca(Nautilus):
    def views(self):
        studio = super().views()[0]["pose"]["studio"]
        studio.update(gradientStart="#081221", gradientEnd="#3B4B57", exposure=.24,
                      environmentRotation=32, lightRotation=22, shadowSoftness=78, softboxSize=123)

        def view(name, center, half, yaw, pitch, **options):
            return dict(id=uid(name), name=name, pose=dict(center=center, radius=145, scale=half/(145*1.14),
                        yaw=radians(yaw), pitch=radians(pitch), projection="perspective", studio={**studio, **options}))

        return [view("Twin strainers", [0, 0, 18], 77, -60, 47, lightRotation=-12),
                view("Port wall", [0, 0, 25], 57, -90, 85),
                view("Lift out", [0, 0, 37], 96, -66, 28, lightRotation=-10, explodedPercent=100)]

    def strainer(self, x, name):
        self.group = name
        center = (x, -5, 0)
        for title, a, b, radius, inner, color in [
                ("Foot", 6, 9, 23, 0, black), ("Lower race", 9, 11, 23, 16, gold),
                ("Filter", 9, 34, 15.8, 13, steel), ("Collar", 34, 37, 23, 13, gold),
                ("Lip", 37, 38, 22, 13, chrome), ("Bore liner", 10, 38, 13, 11.5, black)]:
            self.ring(name+" "+title, a, b, radius, color, inner, base=center)
        for i, angle in enumerate(angles(36)):
            point = (x+18.7*cos(angle), -5+18.7*sin(angle), 0)
            self.ring(f"{name} vane {i+1:02}", 11, 34, 2.65, copper, base=point, profile="rectangle",
                      height=1.35, up=(cos(angle+.24), sin(angle+.24), 0))
        self.bolts(name+" cap screw", 38, 17.5, 8, 1.8, base=center, color=chrome)
        self.ring(name+" suction", 9, 33, 9.6, gold, 7.5, base=center)
        self.ring(name+" seat", 33, 34, 9.6, chrome, 7.5, base=center)
        self.ring(name+" shadow", 9, 9.2, 7.5, black, base=center)

    def assembly(self, m):
        self.groups["Reservoir"] = [m["bodies"][0]["id"]]
        m["bodies"][0]["appearance"] = dict(hex="#1D5A61", metallic=.55, roughness=.27, texture="metallicFlake")
        self.strainer(-25, "Supply")
        self.strainer(31, "Return")
        self.group = "Reservoir"
        for i in range(2):
            for j, sign in enumerate([-1, 1]):
                x = 3 + sign * 28
                y = 37 if i else -34
                title = f"Plug {2*i+j+1}"
                start = 42 if i else 6
                self.ring(title+" gasket", start, start+.8, 4.5, black, base=(x,y,0))
                self.ring(title, start+.8, start+4, 4, gold, base=(x,y,0), profile="polygon",
                          polygon=[[4*cos(q),4*sin(q)] for q in angles(6)])
                self.ring(title+" socket", start+4, start+4.1, 1.85, black, base=(x,y,0))
        for group, center in enumerate((-41, 0, 41)):
            for i in range(11):
                x = center + (i-5)*2.9
                h = 28 - 0.35*(i-5)**2
                self.loft(f"Cooling fin {group+1}.{i+1}", [(x,-43,21),(x,-47,21)], 1.5, steel, "rectangle", height=h, up=X)
        for i, x in enumerate((-20.5, 20.5)):
            for j, z in enumerate((9, 33)):
                name = f"Front plug {i+1}.{j+1}"
                self.ring(name+" washer", 0, .9, 4.3, black, axis=(0,-1,0), base=(x,-43,z))
                self.ring(name, .9, 3, 3.5, gold, axis=(0,-1,0), base=(x,-43,z),
                          profile="polygon", polygon=[[3.5*cos(q),3.5*sin(q)] for q in angles(6)])
        self.explode = {"Reservoir": ((0,0,-1), 12), "Supply": (Z, 28), "Return": (Z, 54)}
        m["features"].extend(self.features)
        m["bodies"].extend(self.bodies)
        m.update(documentId=str(NS), savedCameraViews=self.views(), explodedView=self.package()["explodedView"])
        return m


def verify(s, output):
    assert not s.opened["rebuildIssues"], s.opened["rebuildIssues"][:2]
    manifest = s.manifest()
    case = manifest["bodies"][0]["id"]
    blends = [f for f in manifest["features"] if f["type"] == "localFace"]
    assert len(blends) == 4

    def volume():
        return next(b["volumeMM3"] for b in s.model()["document"]["bodies"] if b["id"] == case)

    before = volume()
    near(before, 132*86*42 - 118*70*36 - 4*(1-pi/4)*6**2*42, .001)
    check = s.edit("check_assembly")
    assert check["complete"] and check["passed"], check["overlaps"][:3]
    if output:
        output.mkdir(exist_ok=True, parents=True)
        for i, view in enumerate(manifest["savedCameraViews"]):
            s.call("saved_view", action="recall", viewID=view["id"])
            s.call("export_image", subject="studio", resolution="hd", path=str(output / f"290-lucca-{i}.png"), overwrite=True)
    s.run("edit_parameter", action="set", name="port_wall", formula=formula("16 mm"))
    assert not s.reopen(compact=True)["rebuildIssues"]
    near(volume() - before, 118 * 4 * 36, .001)
    assert s.edit("check_assembly")["passed"]
    adjusted = s.edit("edit_face", featureID=blends[-1]["id"], radius=5)
    near(adjusted["volumeMM3"] - before, 118 * 4 * 36 + 11 * 42 * (1-pi/4), .001)
    assert not s.reopen(compact=True)["rebuildIssues"]
    near(volume(), adjusted["volumeMM3"], .001)
    # The new rear wall and the floor now have a straight common edge of 118 mm.
    def support(point):
        faces = s.call("get_topology", body=case, kind="face", space="authored", expectedCount=1,
                       filter=dict(surface="plane", nearPointMM=point, withinMM=.05))
        return faces["items"][0]["selector"]

    corner = dict(operation="curvatureBlend", support=support([3, -6, 6]), tangentFace=support([-56, -6, 24]))
    revision = s.revision
    trial = s.edit("edit_face", preview=True, setback=3, **corner)
    assert s.revision == revision
    near(trial["volumeChangeMM3"], 66*9*151/720, .001)
    blend = s.edit("edit_face", setback=3, **corner)
    changed = s.edit("edit_face", featureID=blend["featureID"], setback=4)
    near(changed["volumeChangeMM3"], 66*16*151/720, .001)
    assert s.edit("check_assembly")["passed"]
    s.undo()
    s.undo()
    near(volume(), adjusted["volumeMM3"], .001)
    print("Curvature blend 3 → 4 mm, checked volume and clearance.")

    supports = dict(operation="ribs", support=support([3, -6, 6]), tangentFace=support([3, 27, 24]))
    layout = dict(reach=5, rise=22, thickness=3, count=6)
    revision = s.revision
    trial = s.edit("edit_face", preview=True, ribs=layout, **supports)
    assert s.revision == revision
    near(trial["volumeChangeMM3"], 990, .001)
    formed = s.edit("edit_face", ribs=layout, **supports)
    assert formed["ribs"] == layout and s.edit("check_assembly")["passed"]
    if output:
        s.call("saved_view", action="recall", viewID=manifest["savedCameraViews"][2]["id"])
        s.call("export_image", subject="studio", resolution="hd", path=str(output / "290-ribs.png"), overwrite=True)
    altered = s.edit("edit_face", featureID=formed["featureID"], ribs=dict(layout, count=4))
    near(altered["volumeChangeMM3"], 660, .001)
    assert not s.reopen(compact=True)["rebuildIssues"]
    near(volume(), adjusted["volumeMM3"] + 660, .001)
    print("Corner ribs 6 → 4, 990 → 660 mm³ of reinforcement.")
    print("Lucca 12 → 16 mm, 16992 mm³ added. Reopen, interference and Face Blend R6 → R5 passed.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable")
    parser.add_argument("--build", type=Path)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    nautilus.NAMESPACE = NS
    with temp_client(args.executable, name="Lucca", isolate_home=True) as (client, root):
        if args.build:
            package = args.build / MODEL
            package.mkdir(parents=True)
            model = Lucca().assembly(build_stock(client, root))
            (package / "manifest.json").write_text(json.dumps(model, ensure_ascii=False, sort_keys=True, separators=(",", ":"))+"\n")
        with DocSession.open_copy(client, (args.build or EXAMPLES) / MODEL, root) as copy:
            verify(copy, args.output)
