#!/usr/bin/env python3
"""Build the Brunel shop crane with editable open frame sections and a moving trolley."""
import argparse
import json
from math import cos, sin, pi, radians
from pathlib import Path
from uuid import UUID

import nautilus
from nautilus import Nautilus, angles, uid, gold, silver, chrome, bronze, steel, black, rubber, X, Y, Z
from maccad_mcp import DocSession, EXAMPLES, formula, near, param, temp_client

MODEL = "287 Brunel Shop Crane.maccad"
NS = UUID("a4f5395e-9058-4369-8241-84274e9ca5a9")
safety = dict(hex="#FFAD16", metallic=.42, roughness=.3)
ink = dict(hex="#12273A", metallic=.66, roughness=.28)
scarlet = dict(hex="#DD3523", metallic=.48, roughness=.24)
gray = dict(hex="#435D76", metallic=.68, roughness=.29)


def add_plates(s, master):
    plates = []
    for label,corner,arm in [("West",6,18),("East",18,6)]:
        plate = dict(corner=corner, armA=arm, armB=corner-1, legA=128,legB=112,thickness=9,
                     insetB=3.5,relief=12,tipClip=8,holeDiameter=42)
        args = dict(source=master,name=label+" web plate",plate=plate)
        preview = s.edit("gusset",preview=True,**args)["gussets"][0]
        actual = s.edit("gusset",**args)["gussets"][0]
        assert actual["layout"]==preview["layout"]
        plates.append(actual)
    return plates


def frame(client, root):
    with DocSession.new(client) as s:
        stations, members, colors = [], [], {}
        def member(name, profile, a, b, width, height, web, flange, color, **opts):
            stations.extend((a, b))
            colors[name] = color
            members.append(dict(name=name, profile=profile, to=len(stations), width=width, height=height,
                                wall=web, flangeThickness=flange, **{"from":len(stations)-1}, **opts))

        member("Runway", "iBeam", [-520,0,535], [520,0,535], 76,94,6,9,safety)
        for x in (-425,425):
            member(f"Foot {x}", "channel", [x,-230,60], [x,230,60],112,52,7,8,ink)
            foot = len(stations)
            member(f"Column {x}", "iBeam", [x,0,86], [x,0,488],80,86,7,10,safety,rollDegrees=90)
            column = len(stations)
            for y in (-200,200):
                member(f"Knee {x} • {y}", "angle", [x,y,60], [x,0,360],50,36,5,6,gray,
                       startButt=foot,startStock=52,endButt=column,endStock=86)
            stop = 355 if x > 0 else -355
            for y in (-19,19):
                member(f"Stop {stop} • {y}", "tee", [stop,y-14,522], [stop,y+14,522],36,50,7,6,ink,rollDegrees=180)
        s.edit("set_parameters",parameters=[param("rail_end",520)])
        refs = [dict(station=1,axis="x",formula="-rail_end"),dict(station=2,axis="x",formula="rail_end")]
        master = s.edit("sketch_3d",name="Portal",smooth=False,stations=[dict(point=p) for p in stations],
                        coordinates=refs)["featureID"]
        preview = s.edit("frame",source=master,members=members,preview=True)
        actual = s.edit("frame",source=master,members=members)
        near(preview["totalBlankMM"],actual["totalBlankMM"])
        print("Portal",len(actual["members"]),actual["totalBlankMM"],flush=True)
        plates = add_plates(s, master)
        path = root / "Portal.maccad"
        s.save(path)
        model = json.loads((path/"manifest.json").read_bytes())
        names = {row["bodyID"]:row["name"] for row in actual["members"]}
        for plate in plates:
            names[plate["bodyID"]] = plate["name"]
            colors[plate["name"]] = scarlet
        for b in model["bodies"]:
            b.update(name=names[b["id"]],appearance=colors[names[b["id"]]])
        return model


class Brunel(Nautilus):
    def views(self):
        studio = super().views()[0]["pose"]["studio"]
        studio.update(gradientStart="#0C1D2C",gradientEnd="#557189",exposure=.33,lightRotation=-42,
                      environmentRotation=45,softboxSize=132,shadowSoftness=85)
        def view(name,center,half,yaw,pitch,**opts):
            return dict(id=uid(name),name=name,pose=dict(center=center,radius=728,scale=half/(728*1.14),
                        yaw=radians(yaw),pitch=radians(pitch),projection="perspective",studio={**studio,**opts}))
        return [view("Brunel",[0,0,255],436,-68,16),
                view("Hoist",[0,0,430],176,-62,17),
                view("Sections",[434,0,502],140,-23,22),
                view("Knee",[425,-82,145],196,-35,11),
                view("Hook",[0,0,178],112,-74,17),
                view("Gusset",[365,0,447],104,-129,-12,exposure=.72,lightRotation=36)]

    def box(self,name,x,y,z,w,d,h,color):
        self.ring(name,z,z+h,w/2,color,axis=Z,base=(x,y,0),profile="rectangle",height=d,up=X)

    def base(self):
        for x in (-425,425):
            for y in (-199,199):
                p=(x,y,0)
                name=f"Pad {x} {y}"
                self.ring(name+" shoe",0,9,29,rubber,base=p)
                self.ring(name+" plate",9,15,27,silver,base=p)
                self.ring(name+" collar",15,18,21,ink,base=p)
                self.ring(name+" adjuster",18,30,13,chrome,base=p)
                self.ring(name+" nut",30,34,20,gold,base=p,profile="polygon",
                          polygon=[[20*cos(q),20*sin(q)] for q in angles(6)])
                self.box(name+" end",x,216*(1 if y>0 else -1),86,85,22,3,safety)
                for v in (-30,30):
                    self.ring(name+f" bolt {v}",89,94,6,steel,base=(x+v,216*(1 if y>0 else -1),0))
                    self.ring(name+f" head {v}",94,94.5,3,black,base=(x+v,216*(1 if y>0 else -1),0))
            for sign in (-1,1):
                for j,z in enumerate([126,156,407,438,468]):
                    a=(0,sign,0)
                    for v in (-26,26):
                        name=f"Stud {x}.{sign}.{j}.{v}"
                        self.ring(name,43,46,5.2,chrome,axis=a,base=(x+v,0,z))
                        self.ring(name+" drive",46,46.2,2.8,ink,axis=a,base=(x+v,0,z))
            side = 1 if x>0 else -1
            for y in (-19,19):
                stop=(side*355,y,522)
                self.ring(f"Stop pad {x} {y}",3.5,9,12,scarlet,axis=(-side,0,0),base=stop)
                self.ring(f"Bumper {x} {y}",9,12,10,rubber,axis=(-side,0,0),base=stop)
                for dx in (-11,11):
                    self.ring(f"Anchor {x} {y} {dx}",503,507,4.5,steel,base=(side*355+dx,y,0))
                self.ring(f"Tie {x} {y}",582,584,7,black,base=(x,y,0))
                self.ring(f"Stud {x} {y}",584,590,5.5,chrome,base=(x,y,0))
            for i in range(8):
                self.box(f"Warning {x} {i}",side*(366+19*i),-3.3,521,11,0.6,26,black)
                self.box(f"Signal {x} {i}",side*(366+19*i),-3.8,521,11,0.4,4,scarlet)

    def trolley(self):
        carriage = self.drive("Travel",None,X,ratios=(1,0,0),slide=True)
        self.joints[carriage]["swing"]=138
        self.box("Trolley bridge",0,0,416,154,80,28,ink)
        for side in (-1,1):
            axis=(0,side,0)
            def face(name,x,z,lo,hi,r,color,bore=0):
                self.ring(name+" "+str(side),lo,hi,r,color,bore,axis,(x,0,z))

            self.box(f"Cheek {side}",0,45*side,416,154,10,138,gray)
            self.box(f"Guard {side}",0,52*side,420,146,4,28,safety)
            for i in range(-3,4):
                profile=[[-12,-14],[-1,-14],[12,14],[1,14]]
                self.ring(f"Chevron {side} • {i}",54,54.4,16,black,axis=axis,base=(i*19,0,434),
                          profile="polygon",polygon=profile,up=X)
            face("Pinion housing",0,484,50,56,33,ink)
            face("Hub",0,484,56,59,29,bronze)
            face("Face",0,484,59,62,25,safety)
            face("Adjuster",0,484,62,65,14,ink)
            face("Socket",0,484,65,67,10,chrome)
            for i,q in enumerate(angles(6)):
                face(f"Hub screw {i}",20*cos(q),484+20*sin(q),62,64,2.4,black)
            for x in (-47,47):
                p=(x,0,521)
                self.joint=self.drive(f"Roller {x} • {side}",carriage,Y,p,(1,0,0))
                self.joints[self.joint]["swing"]=138*180/(pi*24)
                face(f"Tread {x}",x,521,7,33,24,steel)
                face(f"Axle {x}",x,521,33,40,9,chrome)
                face(f"Wheel cap {x}",x,521,50,53,22,black)
                face(f"Wheel rim {x}",x,521,53,57,19,silver)
                face(f"Wheel boss {x}",x,521,57,63,12,ink)
                face(f"Hex {x}",x,521,63,65,8,gold)
                for j,q in enumerate(angles(6)):
                    face(f"Spoke {x} {j}",x+15*cos(q),521+15*sin(q),57,57.4,2.1,black)
                face(f"Index mark {x}",x+4,521,65,65.4,2.2,scarlet)
                self.joint=carriage
        self.ring("Lower block",391,416,48,safety)
        self.ring("Chain brake",384,391,40,black)
        self.ring("Lower flange",378,384,44,steel)
        self.ring("Boss",370,378,27,gold)
        self.ring("Chain seat",364,370,15,ink)
        for i in range(9):
            self.ring(f"Link {i+1}",-2,2,12,chrome if i%2 else steel,9.5,X if i%2 else Y,(0,0,352-17*i))
        self.ring("Hook seat",198,204,16,black)
        self.ring("Swivel",190,198,20,gold)
        self.ring("Keeper",182,190,15,ink)
        self.ring("Shank",165,182,9,steel)
        self.drive("Hook swivel",carriage,Z,(0,0,165),(0,1,0))
        bow=[[-10,0],[-10,-17]]
        for k in range(28):
            a=radians(140+k*228/27)
            bow.append([28*cos(a),-48+28*sin(a)])
        bow.extend([[26,-40],[22,-43]])
        for k in range(22):
            a=radians(351-k*211/21)
            bow.append([16*cos(a),-48+16*sin(a)])
        bow.extend([[10,-21],[10,0]])
        self.ring("Throat",-10,10,40,scarlet,axis=(0,-1,0),base=(0,0,165),profile="polygon",up=X,polygon=bow)
        for sign in (-1,1):
            self.ring(f"Latch pin {sign}",10,12,4,steel,axis=(0,sign,0),base=(0,0,150))

    def assemble(self,model):
        self.base()
        self.trolley()
        model["bodies"].extend(self.bodies)
        model["features"].extend(self.features)
        model.update(documentId=str(NS),savedCameraViews=self.views(),compoundMotion=dict(joints=self.joints))
        return model


def exercise(s,out,root):
    assert not s.opened["rebuildIssues"],s.opened["rebuildIssues"][:3]
    m=s.manifest()
    print(len(m["bodies"]),"bodies",len(m["features"]),"features",flush=True)
    if out:
        out.mkdir(parents=True,exist_ok=True)
        for view in m["savedCameraViews"]:
            s.call("saved_view",action="recall",viewID=view["id"])
            name=view["name"].lower().replace(" ","-")
            s.call("export_image",subject="studio",resolution="hd",path=str(out/f"287-{name}.png"),overwrite=True)
    for degrees,delta in [(90,138),(270,-138)]:
        motion=s.edit("compound_motion",action="show",angleDegrees=degrees,steeringDegrees=20,detail=True)
        bridge=next(b["id"] for b in m["bodies"] if b["name"]=="Trolley bridge")
        p=next(t for t in motion["transforms"] if t["body"].lower()==bridge)["transform"]
        near(p["translation"][0],delta)
        print("Travel",degrees,p["translation"],flush=True)
    s.edit("compound_motion",action="close")

    def read(span):
        plates=s.edit("gusset")["gussets"]
        assert len(plates)==2
        for i,p in enumerate(plates):
            near(p["layout"]["angleDegrees"],90)
            assert p["layout"]["edgeClearanceMM"] > 10
            target=(out or root)/f"287-plate-{i}-{span}.dxf"
            reply=s.edit("gusset",featureID=p["featureID"],path=str(target),overwrite=True)
            assert reply["gussets"]==[p]
            drawing=target.read_text().splitlines()
            assert drawing.count("LINE")==6 and drawing.count("CIRCLE")==1
            for support in ["Runway","Column 425" if i else "Column -425"]:
                body=next(b["id"] for b in m["bodies"] if b["name"]==support)
                fit=s.call("measure",kind="clearance",body=p["bodyID"],otherBody=body)
                near(fit["overlapMM3"],0)
                near(fit["distanceMM"],0)
        cut=s.edit("frame")
        rows=cut["members"]
        assert len(rows)==13 and {r["member"]["profile"] for r in rows}=={"angle","channel","tee","iBeam"}
        near(rows[0]["cut"]["blankMM"],span)
        model=s.model()
        volume=next(b["volumeMM3"] for b in model["document"]["bodies"] if b["id"]==rows[0]["bodyID"])
        near(volume,span*(76*18+76*6))
        fit=s.edit("check_assembly")
        print("Assembly",span,cut["totalBlankMM"],fit["scopePairCount"],fit["overlapCount"],flush=True)
        assert fit["complete"] and fit["passed"],fit["overlaps"][:6]
        return [r["bodyID"] for r in rows+plates]
    original=read(1040)
    s.run("edit_parameter",action="set",name="rail_end",formula=formula("580 mm"))
    assert not s.reopen(compact=True)["rebuildIssues"]
    assert original==read(1160)
    p=s.edit("gusset")["gussets"][1]
    smaller=dict(p["plate"],holeDiameter=30)
    args=dict(featureID=p["featureID"],source=p["source"],plate=smaller)
    preview=s.edit("gusset",preview=True,**args)["gussets"][0]
    assert s.edit("gusset")["gussets"][1]==p
    saved=s.edit("gusset",**args)["gussets"][0]
    near(saved["layout"]["areaMM2"]-p["layout"]["areaMM2"],pi*(21**2-15**2))
    assert preview==saved and saved["bodyID"]==p["bodyID"]
    assert not s.reopen(compact=True)["rebuildIssues"]
    assert s.edit("gusset")["gussets"][1]==saved
    print("Gusset edge clearance",p["layout"]["edgeClearanceMM"],"to",saved["layout"]["edgeClearanceMM"],flush=True)


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable")
    parser.add_argument("--build",type=Path)
    parser.add_argument("--output",type=Path)
    args=parser.parse_args()
    nautilus.NAMESPACE=NS
    with temp_client(args.executable,name="Brunel",isolate_home=True) as (client,root):
        if args.build:
            package=args.build/MODEL
            package.mkdir(parents=True)
            model=Brunel().assemble(frame(client,root))
            (package/"manifest.json").write_text(json.dumps(model,ensure_ascii=False,sort_keys=True,separators=(",",":"))+"\n")
        with DocSession.open_copy(client,(args.build or EXAMPLES)/MODEL,root) as s:
            exercise(s,args.output,root)
