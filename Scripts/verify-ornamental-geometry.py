#!/usr/bin/env python3
"""MOD-79. Build two editable examples from actual MCP solids and verify disposable copies."""
import argparse
import json
from pathlib import Path
from math import pi, radians
from maccad_mcp import DEFAULT_APP, DocSession, EXAMPLES, expect_error, near, temp_client
from nautilus import Nautilus, uid, angles
from printable import xy
from toymaker import Toy

NAMES = {326: "Mandolina", 328: "Arabesque"}
TOOL = "ornamental_geometry"
GOLD, HONEY, LEMON = "turnedBrass", "engineTurnedGold", "polishedGold"
BLACK, STEEL, NIGHT = "anodizedBlack", "hairlineSilver", "midnightGlaze"
MOSS, WOOD = "emeraldGlaze", "pianoWalnut"
WINE = dict(hex="#A81A3C", texture="glaze", metallic=.45, roughness=.16)
IVORY = "ceramicIvory"
AQUA = dict(hex="#009C98", texture="glaze", metallic=.5, roughness=.16)
PLUM = dict(hex="#702F87", texture="glaze", metallic=.5, roughness=.16)


class Jewel(Toy):
    def views(self):
        dial = self.number == 326
        rig = Nautilus.views(self)[0]["pose"]["studio"]
        rig.update(gradientStart="#150F1E" if dial else "#0B1525",
                   gradientEnd="#493739" if dial else "#315064", gradientAngle=35,
                   exposure=.18, lightRotation=-34, rimIntensity=165, softboxShape="tall",
                   softboxSize=132, occlusionRadiusMM=2.2, showsGroundShadow=True)

        def camera(name, center, h, yaw, pitch, **lighting):
            return dict(id=uid(name),name=name,pose=dict(center=center,radius=h*3,
                        scale=1/(3*1.14),yaw=radians(yaw),pitch=radians(pitch),
                        projection="perspective",studio={**rig, **lighting}))

        return [camera(NAMES[self.number], [0, 0, 0] if dial else [0,-4,1], 45 if dial else 43, -55 if dial else -92, 49 if dial else 60),
                camera("Crown", [0,0,6] if dial else [0,-2,2], 51 if dial else 49, -90, 89),
                camera("Chasing", [0,-24,6 if dial else 2], 16, -68, 37, lightRotation=27)]

    def annulus(self, name, z, t, r, width, material):
        self.disc(name,0,0,z,t,r,material,r-width)

    def gem(self, name, x, y, z, r, material):
        self.disc(name+" bezel",x,y,z,z+.36*r,r,LEMON)
        self.egg(name,x,y,z+.4*r,.78*r,.78*r,.59*r,material)

    def compass(self, z, r, material):
        self.disc("Center",0,0,z,z+.8,r,material)
        self.annulus("Bezel",z+.8,z+1,r*.96,.3,GOLD)
        vertices = [xy(r*(.88 if i%2==0 else .36),0,t) for i,t in enumerate(angles(16))]
        self.poly("Eight rays",vertices,z+.8,z+1.13,LEMON)
        self.gem("Crown",0,0,z+1.13,r*.33,WINE if self.number==326 else AQUA)

    def mandolina(self):
        self.disc("Ebony foot",0,0,-6,-4,42,BLACK)
        self.disc("Lower band",0,0,-4,-3.3,44,LEMON)
        self.disc("Walnut rim",0,0,-3.3,-.8,44,WOOD)
        self.disc("Bed",0,0,-.8,0,44,NIGHT)
        for i,r in enumerate((43.9,42.5,37.5,36.9)):
            self.annulus("Turning",0,.28,r,.17 if i%2 else .45,GOLD)
        for i,t in enumerate(angles(96)):
            x,y = xy(40,0,t)
            if i%8==0:
                self.gem("Index jewel",x,y,0,2.18,WINE if i%24==0 else IVORY)
            elif i%8 not in (1,7):
                self.pad("Index",x,y,0,.25,3.6 if i%4==0 else 1.9,.52,.18,LEMON,a=t)
        self.disc("Shaft",0,0,0,9,3,STEEL)
        self.disc("Champlevé ground",0,0,9,9.6,20,WINE)
        self.annulus("Rose bezel",9.6,9.95,20,.48,GOLD)
        self.annulus("Rose fillet",9.6,9.75,18.9,.23,LEMON)
        for i,t in enumerate(angles(48)):
            x,y=xy(17.6,0,t)
            self.egg("Pearl",x,y,10,.62,.62,.51,IVORY if i%4 == 0 else GOLD)
        self.compass(10.8,6.4,NIGHT)

    def arabesque(self):
        self.annulus("Outer hoop",0,2.5,34,4,HONEY)
        self.annulus("Glaze",2.5,2.88,33.47,3,NIGHT)
        for r in (30.4,33.6):
            self.annulus("Bezel",2.5,3.08,r,.25,LEMON)
        for i,t in enumerate(angles(48)):
            x,y=xy(32,0,t)
            if i%4==0:
                self.gem("Turquoise",x,y,2.88,1.4,AQUA)
            else:
                self.pad("Marquise",x,y,2.88,3.28,2.8,1.3,.6,IVORY if i%2 else LEMON,a=t+pi/2)
        for i in range(2):
            self.annulus("Ribbon",2.5,2.95,13.99+i*8,.32,LEMON)
        self.compass(2.5,6,PLUM)
        self.disc("Bail",0,37.8,.3,2.2,4.4,GOLD,2.84)
        self.gem("Bail jewel",0,34.6,2.4,1.7,PLUM)
        for t in (0,pi/2,pi):
            self.gem("Turquoise",*xy(3.61,0,t,0,37.8),2.2,.72,AQUA)
        for i in range(11):
            t = -.75*pi + i*pi/20
            x,y=xy(34.55,0,t)
            self.disc("Mount",x,y,.4,2.2,1.35,LEMON)
            self.gem("Fringe",x,y,2.2,1.13,AQUA)
            length=10-abs(i-5)*1.25
            self.stick("Link",xy(35,0,t)+(1.2,),xy(36+length*.28,0,t)+(1.2,),.48,GOLD)
            self.loft("Drop", [xy(36+length*f,0,t)+(1.2,) for f in (.28,1)],
                      1.1,PLUM if i%2 else AQUA, endScale=2.1,
                      controls=[dict(fraction=.6,scale=3.0,twistDegrees=0)])
            self.egg("Dew",*xy(36+length,0,t),1.2,1.31,1.31,1.31,GOLD)

    def assemble(self, stock):
        self.features=stock["features"]
        self.bodies=stock["bodies"]
        if self.number==326:
            self.mandolina()
        else:
            self.arabesque()
        return self.package()

def build(client, folder, out, n):
    if n==326:
        params = [
            (12,30,4.3,3,3,0,0,HONEY),(12,29.5,4,3,3,3,120,MOSS),
            (12,29,4.6,3,3,6,240,GOLD),(8,13.5,2.7,0,.4,9.6,0,LEMON),
            (8,11,2.9,0,.4,10,180,NIGHT),(8,8.9,2,0,.4,10.4,0,HONEY)]
    else:
        params = [(12,30,0,6,2.5,0,0,HONEY)]
    with DocSession.new(client) as s:
        for lobes,radius,amp,bore,t,z,phase,material in params:
            result = s.edit(TOOL, action="build",kind="rosette" if n==326 else "lace",
                            lobes=lobes, radiusMM=radius, innerMM=bore, thicknessMM=t, phaseDegrees=phase,
                            amplitudeMM=amp, rows=3,fillPercent=82,offsetMM=z)
            assert result["committed"]
            s.edit("set_body",body=result["bodyID"],appearance=material)
        s.save(folder/f"Program {n}.maccad")
        model=Jewel(n).assemble(s.manifest())
        directory=out/f"{n} {NAMES[n]}.maccad"
        directory.mkdir()
        (directory/"manifest.json").write_text(json.dumps(model))
        return directory


def verify(client,folder,n,out):
    source=build(client,folder,out,n) if out else EXAMPLES/f"{n} {NAMES[n]}.maccad"
    with DocSession.open_copy(client,source,folder) as s:
        assert not s.opened["rebuildIssues"],s.opened["rebuildIssues"][:2]
        print(n,s.opened["activeBodyCount"],"solids")
        original = s.manifest()
        assert s.opened["activeBodyCount"] == len(original["bodies"])
        if out:
            for view in original["savedCameraViews"]:
                s.call("saved_view",action="recall",viewID=view["id"])
                path=out/f"{n}-{view['name'].lower()}.png"
                s.call("export_image",subject="studio",resolution="hd",path=str(path.resolve()))
        items = s.edit(TOOL, action="list")["ornaments"]
        assert len(items)==(6 if n==326 else 1)
        item = items[2 if n==326 else 0]
        old = s.revision
        params = dict(ornamentID=item["ornamentID"],lobes=16)
        preview = s.edit(TOOL, action="preview", **params)
        assert not preview["committed"] and s.revision == old
        revised = s.edit(TOOL, action="update", **params)
        assert item["bodyID"] == revised["bodyID"] == preview["bodyID"]
        assert revised["loops"]==(1 if n==326 else 48)
        near(preview["volumeMM3"],revised["volumeMM3"])
        expect_error(lambda:s.edit(TOOL,action="update",revision=old,**params))
        s.undo()
        assert s.edit(TOOL,action="list")["ornaments"]==items
        s.redo()
        assert not s.reopen(compact=True)["rebuildIssues"]
        assert s.manifest()["bodies"] == original["bodies"]
        check = s.edit(TOOL,action="analyze",ornamentID=item["ornamentID"])
        assert check["recipe"]["lobes"]==16 and check["loops"]==revised["loops"]
        print("16 lobes, update, stale rejection, undo, redo and reopen verified")


def profiles(client,folder):
    for kind in ("guilloche","relief","knurl"):
        with DocSession.new(client) as s:
            rev=s.revision
            expect_error(lambda:s.edit(TOOL,action="build",kind=kind,lobes=48,rows=10))
            assert s.revision==rev
            result=s.edit(TOOL,action="build",kind=kind)
            assert result["committed"]
            assert (result["volumeMM3"] < pi*900*3)==(kind=="guilloche")
            print(kind,result["volumeMM3"],"mm³")
            s.save(folder/f"{kind}.maccad")
    with DocSession.new(client) as s:
        cam = s.edit(TOOL,action="build",kind="rosette",plane="XZ",xMM=14,offsetMM=7,
                     innerMM=0,lobes=6,thicknessMM=2)
        args = dict(support=dict(body=cam["bodyID"],cap="end"),kind="guilloche",lobes=6,
                    rows=1,innerMM=3,amplitudeMM=1,radiusMM=15,depthMM=.4)
        old = s.revision
        expect_error(lambda:s.edit(TOOL,action="build",**args,xMM=60))
        raised = s.edit(TOOL,action="preview",**{**args,"kind":"relief"})
        near(raised["volumeMM3"],cam["volumeMM3"]+.4*raised["patternAreaMM2"])
        assert old==s.revision
        cut = s.edit(TOOL,action="build",**args)
        assert cut["bodyID"]==cam["bodyID"]
        near(cut["volumeMM3"], cam["volumeMM3"]-.4*cut["patternAreaMM2"])
        result = s.edit(TOOL,action="update",ornamentID=cut["ornamentID"],depthMM=.8)
        near(result["volumeMM3"], cam["volumeMM3"]-.8*cut["patternAreaMM2"])
        print("Offset XZ face, rejected breakout and depth update verified")
        s.save(folder/"Cap.maccad")


if __name__=="__main__":
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument("app",nargs="?",default=DEFAULT_APP)
    cli.add_argument("--out",type=Path)
    args=cli.parse_args()
    if args.out:
        args.out.mkdir(parents=True)
    with temp_client(args.app,"--mcp-tools","motion,studio",name="Ornaments",isolate_home=True,timeout=300) as (client,folder):
        for n in NAMES:
            verify(client,folder,n,args.out)
        profiles(client,folder)
