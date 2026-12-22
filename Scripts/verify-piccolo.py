#!/usr/bin/env python3
"""MOD-73/75 · derive Piccolo's gait from two cut cams and exercise the hand controls."""
from pathlib import Path
from math import sin, cos, radians, pi, dist
import argparse
import json
from toymaker import Toy, enamel, uid, angles, Y, INK, TEAL, GOLD, MILK, RED, PINK, CORAL, SUN, JADE
from nautilus import Nautilus
from maccad_mcp import temp_client, DocSession, EXAMPLES, DEFAULT_APP, param, near, expect_error

MODEL = "321 Piccolo Walking Elephant.maccad"
DENIM, HAZE, LAVENDER, BLUSH, BERRY, APPLE = [
    enamel(c) for c in ("4072AC", "76B7D6", "8788DF", "F59EAD", "A42758", "ACD74D")
]

class Elephant(Toy):
    def __init__(self):
        super().__init__(321)
        self.joints = [{"bodies":[]} for _ in range(3)]

    def button(self, name, x, y, h, r, c, depth=1):
        return self.disc(name,x,h,y-depth,y,r,c,axis=Y)

    def star(self,x,y,h,r,c):
        p = [(x+s*cos(t),h+s*sin(t)) for i,t in enumerate(angles(10,pi/2)) for s in [r*.46 if i%2 else r]]
        self.poly("Star",p,y-1,y,c,Y)

    def stand(self):
        for z,w,d,h,c in [(-43,155,75,3,INK),(-40,159,79,1.5,GOLD),(-38.5,156,76,7,TEAL),
                          (-31.5,158,78,1.5,GOLD),(-30,155,75,2,MILK)]:
            self.pad("Plinth",0,0,z,z+h,w,d,9,c)
        for j in (-1,1):
            for k in (-1,1):
                x,y=59*j,24*k
                self.disc("Column",x,y,-28,44,2.9,GOLD)
                for z in (-28,39):
                    self.disc("Capital",x,y,z,z+5,6,RED)
                    self.disc("Capital trim",x,y,z+2,z+3,6.4,GOLD)
                self.egg("Finial",x,y,49,6,6,7,CORAL)
                self.egg("Ball",x,y,56,3,3,3,GOLD)
        for j in (-1,1):
            self.pad("Guide rail",j*38.5,0,38,42,65,60,6,TEAL)
            self.pad("Stage trim",j*39.25,0,42,43,66.5,62,7,GOLD)
        self.pad("Backstay",0,24,38,42,42,6,2,GOLD)
        for i in range(-6,7):
            self.button("Stud",i*10,-38,-35,1.9,SUN if i%2 else MILK)
        for j in (-1,1):
            x=47*j
            self.button("Badge",x,-24,4,19,TEAL,9)
            self.button("Border",x,-33,4,18.5,GOLD)
            self.button("Enamel",x,-34,4,16,BERRY)
            self.star(x,-35,4,13,MILK)
            for a in angles(12):
                self.button("Pearl",x+14*cos(a),-35,4+14*sin(a),.9,GOLD)
            self.disc("Strut",x,-28,-28,38,2.5,TEAL)
        self.joint=0
        self.button("Crank boss",0,-24,0,4,GOLD,6)
        self.pad("Winding lever",10,0,-33,-30,29,8,3.5,GOLD,Y)
        self.button("Bolt",0,-33,0,2.3,INK,2)
        self.button("Pin",20,-33,0,2,GOLD,16)
        self.egg("Handle",20,-46,0,5,9,5,RED)
        self.joint=None
        for j in (-1,1):
            self.pad("Pedestal",j*24,0,43,48,34,48,8,RED)
            self.pad("Piping",j*24.5,0,48,49.5,35,50,9,GOLD)
            self.pad("Deck",j*24.5,0,49.5,53,35,50,9,MILK)
        self.disc("Center brace",0,24,42,112,3,GOLD)
        self.stick("Saddle post",(0,24,102),(0,0,102),3,GOLD)
        for j in (-1,1):
            self.joint=1 if j<0 else 2
            # Roller centers at Z=11.5 and 31.5 in the native shaft frame.
            y=15-(11.5 if j<0 else 31.5)
            self.pad("Lifter arm",j*13,y,54.5,57.5,31,4,1.7,GOLD)
            self.pad("Walking beam",26*j,0,54.5,57.5,4,38,1.8,GOLD)
            for k in (-1,1):
                x=26*j
                self.egg("Foot",x,k*15,63,11,9,7,DENIM)
                self.egg("Leg",x,k*15,76,10,9,17,HAZE)
                self.disc("Anklet",x,k*15,67,69,10,GOLD)
                for i in (-1,0,1):
                    self.egg("Toenail",x+5*i,k*22,62,2.3,2,2.6,MILK)
        self.joint=None

    def piccolo(self):
        self.egg("Body",0,0,105,42,26,33,HAZE)
        self.egg("Back blanket",-5,0,123,31,26,19,BERRY)
        self.button("Saddle", -5,-23,117,19,GOLD,3)
        self.button("Embroidery",-5,-26,117,17,TEAL)
        self.star(-5,-27,117,12,SUN)
        for i in range(-2,3):
            x=-5+6*i
            self.egg("Fringe",x,-24,98+1.1*i*i,2.6,2,4.5,CORAL)
            self.egg("Tassel",x,-24,94+1.1*i*i,1.9,1.8,2.1,GOLD)
        self.loft("Tail",[(-37,0,111),(-47,0,107),(-57,0,91),(-59,0,83)],3,HAZE)
        self.egg("Tuft",-59,0,82,4,4,7,DENIM,6)
        self.egg("Head",38,0,126,31,25,31,HAZE)
        for j in (-1,1):
            self.egg("Fan ear",23,22*j,132,19,7,24,DENIM,-25)
            self.egg("Inside ear",23,27*j,132,15.3,4.5,19.5,BLUSH,-25)
        self.eye("Eye",52,-20,135,5)
        self.egg("Rosy cheek",49,-21,122,6,2.3,4,BLUSH)
        self.egg("Tusk",63,-10,114,3,3,10,MILK,-45)
        self.loft("Upturned trunk",[(56,0,123),(66,0,115),(68,0,99),(79,0,93),(91,0,100),(91,0,115)],18,HAZE,endScale=.64)
        self.egg("Snout",91,0,115,7,6,4,DENIM)
        for j in (-1,1):
            self.egg("Nostril",91+3*j,-2,117,2,2,1.6,INK)
        self.disc("Hat brim",37,0,152,155,18,GOLD)
        self.ring("Hat",155,173,14,RED,base=(37,0,0),endScale=.66)
        self.disc("Hat trim",37,0,156,159,14.3,TEAL)
        self.egg("Pom",37,0,175,5,5,5,SUN)
        self.button("Medallion",37,-11.5,165,4.1,GOLD,2.5)
        self.diameter("medallion_diameter",8.2)
        self.button("Center jewel",37,-14,165,2.5,JADE,2)
        self.loft("Butterfly stem",[(91,0,118),(96,0,129),(94,0,133)],.65,GOLD)
        for j in (-1,1):
            self.egg("Wing",94+j*6,0,137,4,2.3,8,PINK,j*42)
            self.egg("Wing",94+j*4,0,131,3,2.3,4,LAVENDER,j*55)
            self.egg("Eyespot",94+j*8,-2,139,1.8,1.1,2,SUN)
        self.egg("Butterfly",94,-1,134,1.4,1.5,5,INK)

    def views(self):
        settings=Nautilus.views(self)[0]["pose"]["studio"]
        settings.update(gradientStart="#061527",gradientEnd="#226287",gradientAngle=32,
                        lightRotation=-35,exposure=.20,occlusionRadiusMM=4,rimIntensity=170,
                        softboxShape="tall",softboxSize=115)
        def camera(name,center,h,yaw,pitch):
            return dict(id=uid(name),name=name,pose=dict(center=center,radius=h*3,scale=1/(3*1.14),
                        yaw=radians(yaw),pitch=radians(pitch),projection="perspective",studio=settings))
        return [camera("Piccolo",[9,-17,67],134,-66,13),camera("Follow the roller",[0,-20,7],47,-48,12),
                camera("Butterfly",[52,-21,128],60,-65,6)]

    def combine(self,base):
        self.stand()
        self.piccolo()
        m=self.package()
        # Rigid quarter turn of the generated stack. The guide sketches face
        # down after rotation, so start their +Z extrusion at the opposite end.
        for f in m["features"]:
            for station in f["parameters"].get("path",{}).get("_0",{}).get("stations",[]):
                station["point"]=list(station["point"])
                station["point"][1]-=15
        for f in base["features"][::2]:
            sk=f["parameters"]
            if f["inputs"][0]["plane"]=="XY":
                f["inputs"][0]["plane"]="XZ"
                sk["frame"]["yDirection"]=[0,0,1]
            else:
                f["inputs"][0]["plane"]="XY"
                sk["frame"]["yDirection"]=[0,1,0]
                sk["planeOffset"]=-sk["planeOffset"]-6
                for entity in sk["entities"]:
                    for key in ("start","end"):
                        entity[key][1]*=-1
        for j in base["compoundMotion"]["joints"]:
            j["axis"]=[0,0,1] if j["linear"] else [0,-1,0]
        for key in ("features","bodies"):
            m[key]=base[key]+m[key]
        for added,original in zip(self.joints,base["compoundMotion"]["joints"],strict=True):
            original["bodies"].extend(added["bodies"])
        m["compoundMotion"]=base["compoundMotion"]
        return m


def generate(client, folder, dest):
    with DocSession.new(client) as s:
        tracks=[dict(kind="disk",pitchRadiusMM=21,rollerRadiusMM=3.25,liftMM=8,
                     delay=t,rise=75,dwell=15,fall=80) for t in (0,180)]
        s.edit("design_cam",action="build",tracks=tracks)
        s.save(folder/"shaft.maccad")
        data=json.loads((s.path/"manifest.json").read_text())
    package=dest/MODEL
    package.mkdir(parents=True)
    (package/"manifest.json").write_text(json.dumps(Elephant().combine(data),ensure_ascii=False))
    return package


def check_contacts(package, samples):
    """Independently measure roller clearance on the document's cubic boundaries."""
    features = json.loads((package/"manifest.json").read_text())["features"]
    for index in range(2):
        cam = features[2+10*index]["parameters"]["entities"]
        roller = features[4+10*index]["parameters"]["entities"][0]
        points = []
        for arc in cam:
            if arc["kind"] != "spline":
                continue
            control = [arc[k] for k in ["start", "control1", "control2", "end"]]
            for k in range(100):
                u, v = k/100, 1-k/100
                weights = [v**3, 3*u*v*v, 3*u*u*v, u**3]
                points.append(tuple(sum(w*p[i] for p,w in zip(control,weights)) for i in range(2)))
        for frame in samples[::20]:
            follower = frame["followers"][index]
            angle = radians(frame["degrees"])
            h = roller["center"][1] + follower["liftMM"]
            center = h*sin(angle), h*cos(angle)
            nearest = min(dist(p,center) for p in points)
            near(nearest,roller["radius"],0.001)
    print("74 roller positions independently measured within 0.001 mm of tangent contact")


def verify(s,out,render_only):
    assert not s.opened["rebuildIssues"],s.opened["rebuildIssues"][:3]
    print(s.opened["activeBodyCount"], "bodies")
    if out:
        out.mkdir(parents=True,exist_ok=True)
        for view in s.manifest()["savedCameraViews"]:
            s.call("saved_view",action="recall",viewID=view["id"])
            target=out/("321-"+view["name"].lower().replace(" ","-")+".png")
            s.call("export_image",subject="studio",resolution="hd",path=str(target.resolve()),overwrite=True)
            print(view["name"])
    if render_only:
        return
    def drive(action="analyze",**kw):
        return s.edit("drive_playground",action=action,**kw)
    s.call("studio",action="model")
    before=s.revision
    r=drive("show",handleDegrees=[80],detail=True)
    assert r["profileCount"]==2 and r["active"] and "firstStop" not in r
    near(r["pose"]["followers"][0]["liftMM"],7.96)
    near(r["pose"]["followers"][1]["liftMM"],-.04)
    assert r["follower"]==1 and len(r["trace"]["samples"])==721
    near(r["trace"]["samples"][160]["point"][2],28.96)
    near(drive("show",handleDegrees=[260],follower=2,detail=True)["trace"]["samples"][520]["point"][2],28.96)
    assert drive("inspect")["follower"]==2
    expect_error(lambda:drive(follower=3))
    expect_error(lambda:s.call("drive_playground",action="close",revision=before+1))
    near(drive("inspect")["pose"]["degrees"],260)
    assert len(r["samples"])==721
    check_contacts(s.path,r["samples"])
    model=json.loads((s.path/"manifest.json").read_text())
    joints=model["compoundMotion"]["joints"]
    transforms={p["body"]:p["transform"] for p in r["transforms"]}
    for joint, position in zip(joints[1:], [7.96,-0.04], strict=True):
        for body in joint["bodies"]:
            near(transforms[body]["translation"][2],position)
    print("Shaft torque",r["peakTorqueNM"])
    assert not drive("close")["active"]
    fast=drive(rpm=600,massKG=.5,preloadN=0,springNPerMM=.01)
    assert any("lost contact" in x["message"] for x in fast["events"])
    wound=drive(device="spring",handleDegrees=[360],windDegrees=180,stiffnessNMPerRad=.01)
    assert wound["note"]=="Wind the spring" and wound["pose"]["degrees"]<180
    near(drive(device="ratchet",handleDegrees=[74,0])["pose"]["degrees"],60)
    near(drive(device="escapement",handleDegrees=[29,33])["pose"]["degrees"],30)
    assert drive(device="clutch",torqueLimitNM=0,handleDegrees=[180])["note"]=="Clutch slipping"
    bound=drive(travelLimitMM=4,handleDegrees=[90])
    assert bound["pose"]["degrees"]<45 and bound["note"]=="Travel stop"
    assert s.revision==before
    s.edit("set_parameters",parameters=[param("medallion_diameter",10)])
    assert not s.reopen(compact=True)["rebuildIssues"]
    medal, = [f["outputs"][0]["bodyId"] for f in model["features"] if f.get("expressions")]
    body, = [b for b in s.model()["document"]["bodies"] if b["id"]==medal]
    near(body["maximumMM"][0]-body["minimumMM"][0],10,.01)
    near(drive(handleDegrees=[260])["pose"]["followers"][1]["liftMM"],7.96)
    print("Contact, inertia, spring, devices, travel stop and medallion edit verified")


if __name__=="__main__":
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("app",nargs="?",default=DEFAULT_APP)
    p.add_argument("--generate",type=Path)
    p.add_argument("--renders",type=Path)
    p.add_argument("--render-only",action="store_true")
    a=p.parse_args()
    with temp_client(a.app,name="Piccolo",isolate_home=True,timeout=180) as (client,folder):
        package=generate(client,folder,a.generate) if a.generate else EXAMPLES/MODEL
        with DocSession.open_copy(client,package,folder) as s:
            verify(s,a.renders,a.render_only)
