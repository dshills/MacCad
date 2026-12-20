#!/usr/bin/env python3
"""Build Volta and compare its neutral pattern with an independent cone calculation."""
import argparse
import json
from math import radians, cos, sin, pi, hypot
from pathlib import Path
from uuid import UUID

import nautilus
from nautilus import Nautilus, uid, angles, gold, silver, chrome, steel, black, copper, bronze, X, Y, Z
from maccad_mcp import DocSession, EXAMPLES, param, temp_client, formula, near

MODEL = "288 Volta Nozzle.maccad"
NS = UUID("8fc4c67a-f3ff-4903-8055-3771841b8e12")
midnight = dict(hex="#18283D",metallic=.62,roughness=.18,texture="polished")
blue = dict(hex="#106EB6",metallic=.65,roughness=.24,texture="metallicFlake")
iron = dict(hex="#47647C",metallic=.8,roughness=.33,texture="turned")
red = dict(hex="#D53121",metallic=.5,roughness=.22,texture="metallicFlake")
clay = dict(hex="#EB713D",metallic=.88,roughness=.2,texture="polished")


def polar(r, a, z):
    return (r*cos(a), r*sin(a), z)


def roll(client, root):
    with DocSession.new(client) as s:
        # The aperture is an angle. A second setting gives a complete turn.
        s.edit("set_parameters",parameters=[param("skin_sweep",275,kind="angle")])
        source = s.edit("sketch_3d",name="Nozzle axis",smooth=False,
                        stations=[dict(point=[0,0,0]),dict(point=[0,0,180])])["featureID"]
        shape = {"from":1,"to":2,"startDiameter":240,"endDiameter":88,"thickness":2,
                 "kFactor":0.45,"sweepDegrees":275,"seamDegrees":0}
        args = dict(source=source,name="Expansion liner",sheet=shape,formulas={"sweepDegrees":"skin_sweep"})
        preview = s.edit("rolled_sheet",preview=True,**args)
        record = s.edit("rolled_sheet",**args)
        assert preview["development"]==record["development"]
        path = root / "Roll.maccad"
        s.save(path)
        m=json.loads((path/"manifest.json").read_bytes())
        m["bodies"][0].update(name="Expansion liner",appearance=iron)
        return m


class Volta(Nautilus):
    def views(self):
        studio = super().views()[0]["pose"]["studio"]
        studio.update(gradientStart="#040918",gradientEnd="#365371",exposure=.45,lightRotation=-38,
                      environmentRotation=58,softboxSize=116,shadowSoftness=74)
        def view(name,center,half,yaw,pitch,**opts):
            return dict(id=uid(name),name=name,pose=dict(center=center,radius=295,scale=half/(295*1.14),
                        yaw=radians(yaw),pitch=radians(pitch),projection="perspective",studio={**studio,**opts}))
        return [view("Volta",[0,0,150],217,-61,15),
                view("Copper",[0,0,155],212,-130,-17,environmentRotation=119),
                view("Throat",[0,0,85],206,-47,-60,exposure=.7),
                view("Injector",[0,0,275],120,-69,32),
                view("Seam",[55,-42,100],114,-31,7,exposure=.64),
                view("Service",[0,0,179],316,-56,14,explodedPercent=100)]

    def downward(self, name, z, radius, count, size, offset=0):
        for index,a in enumerate(angles(count,offset)):
            p=polar(radius,a,z)
            self.ring(f"{name} {index}",-size,0,size,gold,base=p,
                      profile="polygon",polygon=[[size*cos(q),size*sin(q)] for q in angles(6,a)])
            self.ring(f"{name} recess {index}",-size-.1,-size,size*.46,black,base=p)

    def jacket(self):
        self.group="Exit ring"
        for label,start,end,r,material,inside in [
                ("Exit lip",-15,-12,132,chrome,120),("Thermal break",-12,-10,130,black,120),
                ("Collector",-10,-3,139,midnight,120),("Collector rim",-3,0,138,steel,120),
                ("Tracer band",-9,-6,140,bronze,139)]:
            self.ring(label,start,end,r,material,inside)
        self.downward("Lip screw",-15,126,24,2.8,pi/24)
        self.group="Coolant lines"
        for i in range(32):
            a=radians(5+8.5*i)
            name=f"Channel {i+1:02}"
            p=polar(127.5,a,1.5)
            q=polar(127.5-178*76/180,a,179.5)
            self.loft(name,[p,q],6.8,clay if i%4 else copper,wall=1.15)
        self.group="Exit ring"
        for i in range(8):
            a=radians(283+i*10)
            self.ring(f"Inspection stud {i}",0,3,3,chrome,axis=Z,base=polar(131,a,0))
            self.ring(f"Inspection stud socket {i}",3,3.2,1.25,black,axis=Z,base=polar(131,a,0))
        self.group="Throat"
        for j,(z,h,r,finish) in enumerate([(181,185,60,steel),(185,190,62,midnight),(190,193,59,gold),
            (193,195,57,black),(195,215,52,iron),(215,218,57,black),(218,221,64,chrome),
            (221,225,68,midnight),(225,228,70,gold),(228,232,71,steel)]):
            self.ring(f"Throat collar {j+1}",z,h,r,finish,44)
        for i,a in enumerate(angles(20)):
            base=polar(56,a,0)
            self.ring(f"Throat stud {i}",195,215,2.9,chrome,base=base)
        self.downward("Throat clamp",232,75,16,2.7)

    def head(self):
        self.group="Combustor"
        for j,(z,h,r,finish,inner) in enumerate([
            (232,235,79,iron,44),(235,239,80,chrome,44),(239,241,73,black,44),
            (241,284,69,midnight,44),(284,286,74,black,44),(286,290,80,chrome,44),
            (290,293,82,blue,44),(293,297,83,iron,44),(297,299,70,black,44),
            (299,305,67,steel,44),(305,308,62,bronze,44),(308,311,57,midnight,0)]):
            self.ring(f"Head spool {j+1}",z,h,r,finish,inner)
        for i,a in enumerate(angles(24,pi/24)):
            if abs(sin(a))<.42:
                continue
            at=polar(73,a,0)
            self.ring(f"Tie rod {i}",241,284,2.75,chrome,base=at)
            for z in (241,279):
                self.ring(f"Tie collar {i} {z}",z,z+5,3.65,bronze,2.75,base=at)
        self.bolts("Head bolt",297,76,24,3.45,color=gold)
        for i,(r,n) in enumerate([(0,1),(12,6),(23,12),(34,18)]):
            for j,a in enumerate(angles(n,i*pi/12)):
                self.ring(f"Injector {i} {j}",304,308,4,bronze,2.3,base=polar(r,a,0))
        for j,(z,h,r,f) in enumerate([(311,315,42,chrome),(315,318,36,midnight),
                                      (318,333,27,clay),(333,336,31,black),(336,341,36,steel)]):
            self.ring(f"Inlet {j}",z,h,r,f,19)
        self.bolts("Crown",311,49,12,3,color=gold)
        self.bolts("Feed socket",341,29,10,3,color=gold)
        self.ring("Feed bead",341,344,23,bronze,19)
        for j in range(4):
            self.ring(f"Inlet rib {j}",319+3.5*j,321+3.5*j,29,chrome,27)


    def ports(self):
        for sign,paint,label in [(1,blue,"Azure"),(-1,red,"Vermilion")]:
            self.group=label
            axis=(sign,0,0)
            at=(0,0,262)
            for j,(start,end,r,finish) in enumerate([
                    (69,80,17,steel),(80,84,20,black),(84,104,26,paint),(104,108,27,gold),
                    (108,112,25,midnight),(112,136,22,steel),(136,138,24,black),(138,142,27,paint),
                    (142,146,29,chrome),(146,149,20,black),(149,157,17,bronze),(157,159,20,paint)]):
                self.ring(f"{label} housing {j}",start,end,r,finish,12,axis,at)
            for i in range(5):
                self.ring(f"{label} fin {i}",114+i*4,116+i*4,25,chrome,22,axis,at)
            self.bolts(label+" lock",146,24,10,2.5,axis,at,color=gold,washers=False)
            for i,delta in enumerate([-6,6]):
                base=(sign*(94+delta),0,262)
                self.ring(label+f" tap {i}",26,30,4,chrome,axis=(0,-1,0),base=base)
                self.ring(label+f" tap bezel {i}",30,32,4.3,gold,axis=(0,-1,0),base=base)
                self.ring(label+f" tap insert {i}",32,32.3,3,black,axis=(0,-1,0),base=base)
            # Service return from the side port to the manifold.
            self.loft(label+" return",[(94*sign,0,235.5),(94*sign,0,220),(94*sign,0,211),(86*sign,0,194),
                  (78*sign,0,188),(70*sign,0,188),(62.4*sign,0,188)],8.4,clay,wall=1.4)

    def assemble(self, m):
        self.jacket()
        self.head()
        self.ports()
        self.explode={"Exit ring":((0,0,-1),86),"Coolant lines":((0,0,1),30),
                      "Throat":(Z,85),"Combustor":(Z,123),"Azure":(X,127),"Vermilion":((-1,0,0),127)}
        m["features"].extend(self.features)
        m["bodies"].extend(self.bodies)
        m.update(documentId=str(NS),savedCameraViews=self.views(),explodedView=self.package()["explodedView"])
        return m


def exercise(s,out,root):
    assert not s.opened["rebuildIssues"],s.opened["rebuildIssues"][:3]
    m=s.manifest()
    print(len(m["bodies"]),"bodies",len(m["features"]),"features",flush=True)
    if out:
        out.mkdir(parents=True,exist_ok=True)
        for view in m["savedCameraViews"]:
            s.call("saved_view",action="recall",viewID=view["id"])
            title=view["name"].lower().replace(" ","-")
            s.call("export_image",subject="studio",resolution="hd",path=str(out/f"288-{title}.png"),overwrite=True)
        s.call("saved_view",action="recall",viewID=m["savedCameraViews"][0]["id"])
    def check(deg):
        record=s.edit("rolled_sheet",featureID=m["features"][1]["id"])
        layout=record["development"]
        l=hypot(76,180)
        near(layout["slantMM"],l)
        near(layout["sectorDegrees"],deg*76/l)
        for key,r in [("startLengthMM",120),("endLengthMM",44)]:
            near(layout[key],radians(deg)*(r+0.9*180/l))
        model=s.model()
        v=next(b["volumeMM3"] for b in model["document"]["bodies"] if b["id"]==record["bodyID"])
        near(v,layout["volumeMM3"],1e-4)
        for ext in ("dxf","pdf"):
            f=(out or root)/f"288-liner-{deg}.{ext}"
            s.edit("rolled_sheet",featureID=record["featureID"],path=str(f),overwrite=True)
            if ext=="pdf":
                assert f.read_bytes().startswith(b"%PDF-")
            else:
                codes=f.read_text().splitlines()
                assert codes.count("ARC")==2 and codes.count("LINE")==2
                arcs=[]
                for i,code in enumerate(codes):
                    if code=="ARC":
                        fields=dict(zip(codes[i+1:i+23:2],codes[i+2:i+23:2]))
                        arcs.append(float(fields["40"])*radians((float(fields["51"])-float(fields["50"]))%360))
                near(max(arcs),layout["startLengthMM"])
                near(min(arcs),layout["endLengthMM"])
        fit=s.edit("check_assembly")
        print(deg,layout["startLengthMM"],layout["sectorDegrees"],v,fit["scopePairCount"],fit["overlapCount"],flush=True)
        assert fit["complete"] and fit["passed"], [(row["names"],row["volumeMM3"]) for row in fit["overlaps"][:18]]
        return record
    first=check(275)
    s.run("edit_parameter",action="set",name="skin_sweep",formula=formula("360 deg"))
    assert not s.reopen(compact=True)["rebuildIssues"]
    last=check(360)
    if out:
        s.call("saved_view",action="recall",viewID=m["savedCameraViews"][0]["id"])
        s.call("export_image",subject="studio",resolution="hd",path=str(out/"288-closed.png"),overwrite=True)
    assert first["bodyID"]==last["bodyID"]
    candidate=s.edit("rolled_sheet",featureID=last["featureID"],source=last["source"],preview=True,
                     sheet=dict(last["sheet"],kFactor=.5))
    near(candidate["development"]["volumeMM3"],last["development"]["volumeMM3"])
    assert candidate["development"]["areaMM2"]>last["development"]["areaMM2"]
    assert s.edit("rolled_sheet",featureID=last["featureID"])==last


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable")
    parser.add_argument("--build",type=Path)
    parser.add_argument("--output",type=Path)
    args=parser.parse_args()
    nautilus.NAMESPACE=NS
    with temp_client(args.executable,name="Volta",isolate_home=True) as (client,root):
        if args.build:
            package=args.build/MODEL
            package.mkdir(parents=True)
            model=Volta().assemble(roll(client,root))
            (package/"manifest.json").write_text(json.dumps(model,ensure_ascii=False,sort_keys=True,separators=(",",":"))+"\n")
        with DocSession.open_copy(client,(args.build or EXAMPLES)/MODEL,root) as s:
            exercise(s,args.output,root)
