#!/usr/bin/env python3
"""Rebuild Falco's editable airframe, four nested shafts and pitch cradle."""
from math import cos, sin, radians, pi, hypot, degrees, atan2
from pathlib import Path
from uuid import UUID
import argparse
import json

import nautilus
from nautilus import Nautilus, uid, X, Y, Z, add, angles, copper, black, steel, silver, rubber
from argento import rounded

MODEL = "338 Falco.maccad"
NS = UUID("74184458-e11a-460c-800b-82f7a710c774")
pearl,carbon,ti,alloy="pearlWhite","carbonTwill","anodizedTitanium","brushedTitanium"
graphite=dict(hex="#222C35",roughness=.32,metallic=.44)
glass=dict(hex="#081625",roughness=.08,metallic=.78,texture="polished")
indigo=dict(hex="#203F78",roughness=.14,metallic=.62)
iris=dict(hex="#087C97",roughness=.14,metallic=.64)
orange=dict(hex="#FF5814",roughness=.23,metallic=.18)
ice=dict(hex="#5BF9FF",roughness=.14,metallic=.15)
front=(0,-1,0)


def controls(rows):
    return [dict(fraction=t,scale=w,heightScale=h,twistDegrees=angle,offset=[x,z])
            for t,w,h,angle,x,z in rows]


class Falco(Nautilus):
    hingeX = 34

    def pad(self,name,x,y,z,w,d,h,r,c,a=0):
        self.loft(name,[(x,y,z),(x,y,z+h)],w,c,"polygon",polygon=rounded(w,d,r),up=(cos(a),sin(a),0))

    def shell(self):
        self.group="Airframe"
        # Front, shoulders and tail use independent chord and height schedules.
        for name,z,w,h,c in [("Keel",4,51,24,carbon),("Waist",15,55,18,graphite),
                             ("Seam",23,55,6,black),("Canopy",28,56,20,pearl)]:
            self.loft(name,[(0,-79,z),(0,88,z)],w,c,"ellipse",height=h,up=X,
                      controls=controls([(.028,1.11,1.12,0,0,-1),(.18,1.35,1.42,0,0,-4),
                        (.48,1.3,1.57,0,0,-6),(.76,1.14,1.27,0,0,-4),
                        (.94,1.02,1.14,0,0,-1)]),endScale=.8,endHeightScale=.77)
        for s in (-1,1):
            self.loft("Intake",[(s*23,-59,37.6),(s*21,66,35)],8,ti,"ellipse",height=5,up=X,
                      controls=controls([(.22,1.48,1.34,0,s*1,-4),(.63,1.31,1.22,0,s*1,-4)]),endScale=.43)
            for j in range(8):
                self.pad("Louver",s*(23.6-j*.08),-35+j*4.1,43.8+j*.07,7,2.2,1.0,.9,black,s*.28)
            for k,r,c in [(0,9,graphite),(2,7,alloy),(2.5,6.5,black),(3,5.8,glass),(3.4,3.1,iris),(3.6,2.5,glass)]:
                self.ring("Stereo vision",k,k+.45,r,c,axis=front,base=(s*17,-80.1,22))
            self.pad("Navigation strip",s*31,26,27,3.8,29,2,1.65,orange,-s*.088)
            self.pad("Skid",s*26,53,-36,6,32,3,2,rubber)
            self.loft("Aft leg",[(s*26,49,-33),(s*23,36,9)],10,ti,"ellipse",height=6,up=Y,endScale=1.88)
        self.pad("Pack frame",0,10,37,37,93,10,8,ti)
        self.pad("Battery seal",0,10,46,37,92,3,8,black)
        self.pad("Flight pack",0,10,48,35,90,2.8,7,pearl)
        self.pad("Charge display",0,33,50.8,19,6,.45,2,graphite)
        for i in range(4):
            self.pad("Charge segment",-6+i*4,33,51.25,2.7,2,.3,.48,ice)
        self.ring("Power",50.8,51.5,5.6,black,base=(0,19,0))
        self.ring("Power halo",51.5,51.66,4.1,ice,3.65,base=(0,19,0))
        for i in range(3):
            self.pad("Flight stripes",(i-1)*5,-14,50.8,3,17-3*i,.23,.72,orange if i==2 else ti,-.42)
        self.loft("Visor",[(0,-80,22),(0,-67,22)],52,black,"polygon",polygon=rounded(52,19,.5+8),up=X,endScale=1.16)
        self.loft("Chin",[(0,-78,7),(0,-41,9)],47,ti,"ellipse",height=13,up=X,endScale=1.25)

    def camera(self):
        self.group="Pitch cradle"
        center=(0,-67,-12)
        for s in (-1,1):
            self.loft("Yoke",[(s*24,-67,-12),(s*24,-53,9)],18,ti,"ellipse",height=6,up=Y)
            for r,a,b,c in [(11,20,26,black),(9,26,28,orange),(7.3,28,29,ti),(3,29,29.4,alloy)]:
                self.ring("Pitch servo",a,b,r,c,axis=(s,0,0),base=center)
        # Drive a marked pitch disturbance and its opposite correction. The
        # optical axis then follows the pitch command independently of Drive.
        disturbance=self.drive("Pitch disturbance",None,X,center,ratios=(1,0,0))
        self.joints[disturbance]["swing"]=12
        for s in (-1,1):
            self.ring("Outer race",29.5,30.5,10,ti,7,axis=(s,0,0),base=center)
            self.ring("Disturbance mark",30.5,30.8,1.15,orange,axis=(s,0,0),base=add(center,Z,8.5))
        correction=self.drive("Horizon correction",disturbance,X,center,ratios=(-1,0,0))
        self.joints[correction]["swing"]=12
        for s in (-1,1):
            self.ring("Stabilizer",29.5,30.5,6.7,alloy,axis=(s,0,0),base=center)
            self.ring("Level mark",30.5,30.8,1.1,ice,axis=(s,0,0),base=add(center,Z,5.15))
        self.group="Imaging"
        self.drive("Camera pitch",correction,X,center,ratios=(0,0,-1))
        self.loft("Gimbal camera",[(0,-49,-12),(0,-81,-12)],40,graphite,"polygon",up=X,
                  polygon=rounded(40,35,9),controls=controls([(.24,1,1,0,0,0),(.88,1,1,0,0,0)]),endScale=.95)
        for j,(a,b,r,i,c) in enumerate([(14,16,17,0,black),(16,18,16.3,0,alloy),(18,25,16,0,ti),
                (25,26.6,16.3,0,orange),(26.6,30,16,0,black),(30,31,15.4,13.2,alloy),
                (30,31.4,13.2,10,ti),(30,30.35,10,0,iris),(30.35,30.55,9.3,0,glass),
                (30.55,30.75,7.6,0,indigo),(30.75,30.95,6.4,0,glass),(30.95,31,3.1,0,iris),
                (31,31.1,2.5,0,glass)]):
            self.ring(f"Lens {j+1}",a,b,r,c,i,front,center)
        for a in angles(40):
            self.ring("Grip",19,24.7,.49,black,axis=front,base=(16*cos(a),-67,16*sin(a)-12))
        for a in angles(12):
            self.ring("Aperture index",31.4,31.55,.4,pearl,axis=front,base=(11.7*cos(a),-67,11.7*sin(a)-12))

    def pod(self,s,f):
        side=("Port" if s<0 else "Starboard")+(" fore" if f<0 else " aft")
        pivot=(s*self.hingeX,f*48,10)
        motor=(s*(137 if f<0 else 132),f*109,10)
        length=hypot(motor[0]-pivot[0],61)
        a=atan2(61,abs(motor[0]-pivot[0]))
        axis=(s*cos(a),f*sin(a),0)
        lateral=(-axis[1],axis[0],0)
        fold=s*((57 if f<0 else 77)-f*degrees(a))
        self.group=side
        self.explode[side]=(axis,63)
        arm=self.drive(side+" hinge",None,Z,pivot,(0,fold/90,0))
        self.loft(side+" spar",[pivot,motor],27,carbon,"ellipse",height=16,up=lateral,
                  controls=controls([(.28,.81,.78,0,0,1),(.73,.59,.6,0,0,1)]),endScale=.82)
        for j,(p,q,w,h,c) in enumerate([(4,32,28,17,pearl),(32,35,23.5,14,orange),
                                       (length-30,length-26,15,11,orange),(length-26,length,16,12,ti)]):
            self.loft("Socket", [add(pivot,axis,p),add(pivot,axis,q)],w,c,"ellipse",height=h,
                      up=lateral,endScale=.83 if j==0 else 1.12 if j==3 else 1)
        self.loft("Spar cap",[add(add(pivot,axis,34),Z,7.2),add(add(motor,axis,-29),Z,5.8)],
                  7,ti,"ellipse",height=1.75,up=lateral,endScale=.67)
        for z,h,r,c in [(-11,21,14,ti),(10,1,13,orange),(11,2,11,black),(13,1,7,alloy),(14,.6,4,ti)]:
            self.ring("Hinge",z,z+h,r,c,base=pivot)
        for z,h,r,c in [(-13,3,12,black),(-10,2,15,orange),(-8,13,17,graphite),(5,1,17,black),
                        (6,2,15,alloy),(8,9,11,black)]:
            self.ring("Motor mount",z,z+h,r,c,base=motor)
        for t in angles(12):
            self.ring("Winding",8,17,2.98,copper,axis=Z,base=add(motor,(cos(t),sin(t),0),12))
        if f<0:
            self.loft("Fore leg",[add(motor,Z,-12),add(add(motor,Z,-43),Y,-9)],13,ti,"ellipse",height=8,up=X,endScale=.68)
            self.pad("Toe",motor[0],motor[1]-8,-36,12,23,4,5,rubber)
        self.group=side+" rotor"
        self.explode[self.group]=(Z,62)
        handed=s*f
        clock=s*(13 if f<0 else 40)
        self.drive(self.group,arm,Z,motor,(handed,(90*s-fold-clock)/90,0))
        for z,h,r,i,c in [(17,2,16.6,0,black),(19,1,16.6,0,orange),(20,5,16,0,ti),
                         (25,1.5,14,0,black),(26.5,3,9,0,alloy),(29.5,6,10,0,black),
                         (35.5,1,9,0,orange),(36.5,1,8,0,ti),(37.5,1,4,0,alloy)]:
            self.ring("Bell",z,z+h,r,c,i,base=motor)
        for t in angles(12):
            self.pad("Cooling slot",motor[0]+12*cos(t),motor[1]+12*sin(t),36.45,3,1.25,.25,.48,alloy,t+.35)
        for t in angles(3):
            self.ring("Lock",37.5,38.3,1.14,black,base=add(motor,(cos(t),sin(t),0),6))
        # Clock both blades along the parked aircraft at 90 degrees of fold.
        for j in range(2):
            phi=radians(clock)+j*pi
            radial=(cos(phi),sin(phi),0)
            tangent=(-sin(phi),cos(phi),0)
            base=add(motor,Z,32.4)
            rows=[(7.2,9,4,23,0),(17,15,3.3,21,-.8),(34,21,2.6,16,-2),
                  (58,22,2,11,-1),(77,17.5,1.55,8,1.8),(88,13,1.28,6,4.5),
                  (91,11,1.18,5,5.6),(94,8,1.03,4,7),(96,2.6,.67,3,8.8)]
            for lo,hi,c,title in [(0,5,graphite,"Foil"),(5,6,orange,"Tip band"),(6,8,carbon,"Tip")]:
                r,w,h,angle,start=rows[lo]
                end,ew,eh,twist,sweep=rows[hi]
                up=add([k*cos(radians(angle)) for k in tangent],Z,handed*sin(radians(angle)))
                def offset(y,tilt):
                    return [handed*(y-start)*cos(radians(tilt)),-(y-start)*sin(radians(tilt))]
                origin=add(base,tangent,handed*start)
                keys=[((u-r)/(end-r),cw/w,ch/h,handed*(b-angle),*offset(y,b))
                      for u,cw,ch,b,y in rows[lo+1:hi]]
                self.loft(f"{side} {title} {j+1}",[add(origin,radial,r),add(origin,radial,end)],w,c,
                          "ellipse",height=h,up=up,controls=controls(keys),endOffset=offset(sweep,twist),
                          endScale=ew/w,endHeightScale=eh/h,twist=handed*(twist-angle))
                # Stretch the main span and carry the band and tip along without
                # changing their cross sections or their shared station planes.
                path=self.features[-2]
                for k,station in enumerate(path["parameters"]["path"]["_0"]["stations"]):
                    if lo==0 and k==0:
                        continue
                    for dim in (0,1):
                        pos=station["point"][dim]
                        path.setdefault("expressions",[]).append(dict(
                            field=dict(stationCoordinate={"_0":k+1,"_1":dim}),
                            formula=dict(text=f"{pos:.9f} mm + (blade_radius - 96 mm) * ({radial[dim]:.12f})",
                                         lengthUnit="mm",parameterBindings={"blade_radius":uid("blade_radius")})))
        self.joint=None

    def views(self):
        studio=super().views()[0]["pose"]["studio"]
        studio.update(gradientStart="#060C17",gradientEnd="#486376",gradientAngle=37,lightRotation=-23,
                      keyIntensity=140,fillIntensity=80,rimIntensity=176,softboxSize=142,environmentRotation=45,
                      exposure=.81,occlusionRadiusMM=7,rayTracing=True,softboxShape="tall",softboxLift=14)
        def shot(name,center,h,yaw,pitch,**kw):
            return dict(name=name,id=uid("view "+name),pose=dict(center=center,radius=310,scale=h/(310*1.14),
                        yaw=radians(yaw),pitch=radians(pitch),projection="perspective",studio={**studio,**kw}))
        return [shot("Falco",[0,0,13],178,-66,30),
                shot("Optics",[0,-71,-2],47,-70,4),
                shot("Horizon",[24,-67,-12],34,-43,-6),
                shot("Outrunner",[-137,-109,26],54,-56,29),
                shot("Plan",[0,0,18],226,-90,89.9),
                shot("Service",[0,0,25],230,-63,29,explodedPercent=100),
                shot("Transit",[0,40,15],198,-59,42)]

    def construct(self):
        self.explode={"Airframe":(Z,3),"Imaging":(front,82),"Pitch cradle":((0,0,-1),32)}
        self.shell()
        self.camera()
        for f in (-1,1):
            for s in (-1,1):
                self.pod(s,f)
        model=self.package()
        model["documentId"]=str(NS)
        def cid(name):return uid("component "+name)
        model["components"]=[dict(id=cid(k),name=k) for k in ["Root",*self.groups]]
        owners={bid:cid(name) for name,ids in self.groups.items() for bid in ids}
        for i,f in enumerate(self.features):
            if f["outputs"]:
                owner=owners[f["outputs"][0]["bodyId"]]
                f["componentId"]=self.features[i-1]["componentId"]=owner
        model["parameterIdentities"]={"blade_radius":uid("blade_radius")}
        model["parameters"]=[dict(name="blade_radius",kind="length",formula=dict(text="96 mm",lengthUnit="mm"))]
        model["configurations"]=[]
        for label,shell,radius in [("Glacier",pearl,96),("Carbon","carbonTwill",100),("Corsa","rossoMetallic",90)]:
            opts=[dict(kind="finish",target=b["id"],value=shell)
                  for b in self.bodies if b["appearance"] ==pearl]
            override=dict(parameterId=uid("blade_radius"),parameterName="blade_radius",bindings={},
                          formula=dict(text=f"{radius} mm",lengthUnit="mm"))
            model["configurations"].append(dict(id=uid(label),name=label,options=opts,overrides=[override]))
        # Keep member picks unambiguous in the tree and in a headless session.
        counts={}
        for b,f,g in zip(self.bodies,self.features[1::2],self.features[::2]):
            name=b["name"]
            counts[name]=counts.get(name,0)+1
            if counts[name]>1:
                b["name"]=f["name"]=f"{name} · {counts[name]}"
                g["name"]=b["name"]+" axis"
        return model


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output",type=Path)
    output=parser.parse_args().output
    nautilus.NAMESPACE=NS
    model=Falco().construct()
    output.mkdir()
    (output/"manifest.json").write_text(json.dumps(model,ensure_ascii=False,separators=(",",":"),sort_keys=True)+"\n")
    print(len(model["bodies"]),"bodies",len(model["features"]),"features")
