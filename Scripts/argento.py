#!/usr/bin/env python3
"""Construct Argento from editable spatial profiles, gears, finish options and motion tracks."""
from math import asin, cos, sin, radians, degrees, tau, pi, sqrt
from pathlib import Path
from uuid import UUID
import argparse
import json

import nautilus
from nautilus import X, Y, Z, O, angles, uid, gold, steel, chrome, black, silver, copper, rubber
from regulator import Regulator, radial, front

MODEL = "296 Argento Rangefinder.maccad"
NS = UUID("091a2960-c3d7-4c50-909b-890f90ac67cd")
titanium, trim, ivory, red = "brushedTitanium", "polishedGold", "ceramicIvory", "rossoMetallic"
pebble, slate = "blackLeather", "anodizedTitanium"
oxide = dict(hex="#15161A", metallic=.33, roughness=.38)
coating = dict(hex="#0D3950", metallic=.57, roughness=.14, texture="polished")
ink = dict(hex="#0A0A0C", metallic=.05, roughness=.62)
lens = (2, 32)
# Seven-segment figures plus a small, single-stroke typeface for the lens and name plate.
strokes = dict(a="02 22",b="22 21",c="21 20",d="20 00",e="00 01",f="01 02",g="01 21")
digits = ["abcdef", "bc", "abged", "abgcd", "fgbc", "afgcd", "afgcde", "abc", "abcdefg", "abcdfg"]
letters = dict(A="00 12 20,01 21",R="00 02 22 21 01,11 20",G="22 02 00 20 21 11",
               E="22 02 00 20,01 21",N="00 02 20 22",T="02 22,12 10",O="00 02 22 20 00",
               M="00 02 11 22 20",F="00 02 22,01 21",B="00 02 22 21 01,21 20 00",
               **{"/":"00 22"})


def rounded(w,h,r):
    return [(sx*(w/2-r)+r*cos(a),sy*(h/2-r)+r*sin(a))
            for k,(sx,sy) in enumerate([(1,1),(-1,1),(-1,-1),(1,-1)])
            for a in [pi/2*(k+j/9) for j in range(10)]]


def rot(a,x,z,center=lens):
    return center[0]+x*cos(a)+z*sin(a), center[1]+z*cos(a)-x*sin(a)


class Argento(Regulator):
    def fixed(self,name):
        self.group,self.joint=name,None

    def track(self,name,keys,axis=Y,pivot=lens,parent=None,linear=False):
        if len(pivot)==2:
            pivot=(pivot[0],0,pivot[1])
        index=self.drive(name,parent,axis,pivot,(1,0,0),slide=linear)
        self.joints[index]["track"]=[dict(phase=a,value=v) for a,v in [(0,0),*keys,(360,keys[-1][1] if not linear and keys[-1][1]%360==0 else 0)]]
        return index

    def poly(self,name,points,start,end,material,vertical=False):
        # On +Y the transverse axis points downwards.
        profile=[(x,z if vertical else -z) for x,z in points]
        self.ring(name,start,end,1,material,axis=Z if vertical else Y,
                  profile="polygon",polygon=profile,up=X)

    def rect(self,name,p,w,h,r,start,end,c,vertical=False,bevel=0):
        pts=rounded(w,h,r)
        keys={}
        if bevel:
            s=1-bevel*2/w
            pts=[(x*s,y*s) for x,y in pts]
            keys["controls"]=[dict(fraction=t,scale=1/s,twistDegrees=0)
                              for t in (bevel/(end-start),1-bevel/(end-start))]
            keys["ruled"]=True
        x,z=p
        self.ring(name,start,end,w/2,c,axis=Z if vertical else Y,
                  base=(x,z,0) if vertical else (x,0,z),
                  profile="polygon",polygon=[(a,b if vertical else -b) for a,b in pts],up=X,**keys)

    def text(self,name,string,p,y,h,color,*,angle=0,radius=0,top=False,reverse=False):
        pitch=.84*h
        for j,char in enumerate(string):
            if char==" ": continue
            offset=(j-(len(string)-1)*.5)*pitch
            a=angle+((-offset if reverse else offset)/radius if radius else 0)
            segments=[strokes[i] for i in digits[int(char)]] if char.isnumeric() else letters[char].split(",")
            def xy(t):
                x=(int(t[0])-1)*h*.29
                z=(int(t[1])-1)*h*.5
                return rot(a,-x if reverse else x+(0 if radius else offset),radius-z if reverse else radius+z,p)
            n=0
            for line in segments:
                nodes=line.split()
                for m,k in zip(nodes,nodes[1:]):
                    n+=1
                    u,v=xy(m),xy(k)
                    title=f"{name} · {j+1}{char}.{n}"
                    if top:
                        self.loft(title,[(*u,y),(*v,y)],h*.112,color)
                    else:
                        self.rod(title,u,v,y,h*.112,color)

    def fastener(self,name,p,y,r,top=False,a=0,raised=False):
        axis=Z if top else front
        base=(p[0],p[1],0) if top else (p[0],0,p[1])
        self.ring(name+" seat",y,y+.15,r,black,axis=axis,base=base)
        self.ring(name+" head",y+.15,y+.48,r*.78,chrome,axis=axis,base=base,endScale=.9)
        u,v=[rot(a,t*r*.6,0,p) for t in (-1,1)]
        if top:
            z=y+.48+(.09*r if raised else 0)
            self.loft(name+" slot",[(*u,z),(*v,z)],.18*r,ink)
        else:
            self.rod(name+" slot",u,v,-y-.48,.18*r,ink)

    def housing(self):
        self.fixed("Chassis")
        for name,z,t,w,h,r,c,b in [
            ("Base shoe",0,1.4,136,34,14,black,.35),("Sole plate",1.4,6,138,36,15,titanium,.55),
            ("Lower welt",6,6.7,138.3,36.3,15,chrome,0),("Lower black seam",6.7,7.2,138,36,15,black,0),
            ("Upper black seam",60.8,61.3,138,36,15,black,0),("Upper welt",61.3,62,138.3,36.3,15,chrome,0)]:
            self.rect(name,(0,0),w,h,r,z,t,c,True,b)
        # A two-piece front casting and two wrapped panels leave a round, open optical port.
        for side in (-1,1):
            for component,y,d,c in [("Casting",-16.9,2.2,black),("Morocco",-18,1.1,pebble)]:
                half=[(54*side,z) for z in [7.2,60.8]]+[(2,60.8)]
                half+=[rot(0,side*18.4*sin(t),18.4*cos(t)) for t in (i*pi/30 for i in range(31))]
                half+=[(2,7.2)]
                self.poly(f"{component} {'left' if side<0 else 'right'}",half,y,y+d,c)
            # Curved coverings leave room for removable spool cassettes.
            outer=[(side*(54+15*cos(a)),3*(1 if a>=0 else -1)+15*sin(a)) for a in
                   [pi*(k-12)/24 for k in range(13)]+[pi*k/24 for k in range(13)]]
            inner=[(side*(54+13*cos(a)),3*(1 if a>0 else -1)+13*sin(a)) for a in
                   [pi*(k-12)/24 for k in range(13)]+[pi*k/24 for k in range(13)]]
            self.poly(f"Wrapped grip {side}",outer[:12]+[(69*side,-3)]+outer[13:]+
                      list(reversed(inner[:13]+[(67*side,3)]+inner[14:])),7.2,60.8,pebble,True)
            # Narrow saddle stitches run along both edges of the leather.
            for row,z in enumerate((8.9,59.1)):
                for j in range(16):
                    x=side*(12+2.65*j)
                    self.rod(f"Saddle stitch {side}.{row}.{j+1}",(x-1,z),(x+1,z),-18.04,.24,steel)
            self.ring(f"Lug ferrule {side}",68.6,71,3.4,titanium,axis=(side,0,0),base=(0,0,52))
            self.disk(f"Strap eye {side}",(73*side,52),-1.6,3.8,chrome,2.45,d=3.2)
            for i,z in enumerate([11,56]):
                self.fastener(f"Body screw {side}.{i}",(51*side,z),18,1.35,a=side*.64)
        self.fixed("Film back")
        self.rect("Pressure shoe",(0,33),49,30,1.6,12.3,14.7,steel)
        self.box("Door",0,15.6,7.2,108,1.8,53.6,black)
        self.box("Rear grip",0,17.25,7.2,108,1.5,53.6,pebble)
        for i,(r,y,c) in enumerate([(13,18,titanium),(12,19,black),(10,20,slate),(8,21,chrome)]):
            self.disk(f"Film reminder {i}",(0,34),y,r,c,d=1)
        for j,a in enumerate(angles(24)):
            self.rod(f"ASA index {j}",radial(a,9,(0,34)),radial(a,9.65,(0,34)),21,.28,ivory)
        self.fixed("Rangefinder")
        self.rect("Top shell",(0,0),138,36,15,62,79,titanium,True,.6)
        self.rect("Crown lip",(0,0),136,34,14,79,79.65,chrome,True)
        self.rect("Crown",(0,0),135.8,33.8,14,79.65,80.3,titanium,True)
        for i,(x,w,h) in enumerate([(-49,12,10),(21,14,10),(43,20,13)]):
            for k,(inset,y,t,finish) in enumerate([(0,-18.8,-18,chrome),(.55,-19.5,-18.8,black),
                    (1.3,-19.65,-19.5,slate),(1.65,-19.8,-19.65,coating if i!=1 else ivory),
                    (1.9,-20.2,-19.8,"glass" if i!=1 else "frostedGlass")]):
                self.rect(f"Finder {i+1} · {k+1}",(x,70.7),w-2*inset,h-2*inset,1.95-.55*inset,y,t,finish)
            if i==1:
                for j in range(-5,6):
                    self.rod(f"Bright frame diffuser {j}",(x+j*.85,68.1),(x+j*.85,73.3),-20.21,.17,silver)
            else:
                self.rod(f"Finder glint {i}",(x-w/2+3,69.8),(x-w/2+4.5,72.8),-20.24,.23,"acrylic")
        self.rect("Eyepiece surround",(43,70),22,14,3,18,20,black)
        self.rect("Eyepiece",(43,70),18,11,2.4,20,21.3,coating)
        self.text("Maker","ARGENTO",(-15,71.4),-18.08,4.7,black)
        self.rod("Signature rule",(-28.2,66.6),(-1.8,66.6),-18.08,.29,chrome)
        for j,(r,y,d,c) in enumerate([(4.8,-18.45,.45,chrome),(4.2,-18.8,.35,red)]):
            self.disk(f"Seal {j}",(5,71),y,r,c,d=d)
        self.text("Seal letter","A",(5,71),-18.9,4.1,ivory)
        self.fixed("Self timer")
        p=(-40,31)
        for j,(r,y,d,c) in enumerate([(6,-19,1,titanium),(5,-20,1,black),(4.5,-21,1,chrome)]):
            self.disk(f"Escutcheon {j}",p,y,r,c,d=d)
        self.poly("Timer lever",[(-44,30),(-36,30),(-34,43),(-39,44)],-22,-21,titanium)
        self.fastener("Timer screw",p,22,2.2,a=.54)
        for j in range(5):
            self.rod(f"Timer rib {j}",(-39,39+j*.8),(-35,38.2+j*.8),-22,.32,steel)
        self.disk("Sync terminal",(42,47),-20,4,titanium,d=2)
        self.disk("Sync socket",(42,47),-20.5,2.8,black,d=.5)
        self.disk("PC contact",(42,47),-21,1.3,gold,d=.5)
        self.disk("Release collar",(39,26),-20,5,black,d=2)
        self.disk("Release button",(39,26),-22,4,chrome,d=2,endScale=1.12)

    def transport(self):
        self.fixed("Transport")
        for i,z in enumerate([18,46]):
            self.box(f"Film guide {i}",0,10.8,z,48,2,1.4,chrome)
            self.box(f"Gate ledge {i}",0,4,z,47,11,2,black)
        for sign in (-1,1):
            self.box(f"Gate rail {sign}",2+sign*20,4,20,2.8,12,26,black)
        # Represent the continuous web between the two perforation margins.
        # The sprocket barrel kisses the emulsion side at Y = 11.93. Keep
        # the gear center distance constant and rephase for the oblique mesh.
        self.box("Film plane",0,12,17.75,80,.14,30,ink)
        offset=12-.14/2-6
        axes=[(-52,0),(40-sqrt(12**2-offset**2),offset),(40,0),(52,0)]
        for i,(x,y) in enumerate(axes):
            p=(x,y,0)
            self.track(["Supply","Sprocket","Idler","Take-up"][i],[(250,0),(320,-360 if i in (0,2) else 360)],
                       axis=Z,pivot=p)
            if i:
                phase=[0,-2*asin(offset/12),pi/24,0][i]
                self.gear(["","Sprocket gear","Winding idler","Take-up gear"][i],24,.5,2,4,(x,y,54),
                          gold if i!=2 else steel,phase=phase)
                self.features[-2]["parameters"]["toothThinning"]=.04
            self.ring(f"Transport spindle {i}",52.5 if i==2 else 8,56.2,2,chrome,base=p)
            if i==3:
                teeth=[rot(a+phase,0,r,(x,0)) for a in angles(18)
                       for phase,r in [(0,6.2),(.03,7.6),(.08,7.6)]]
                self.poly("Take-up ratchet",teeth,59,60.5,gold,True)
            if i==2: continue
            r=6 if i==1 else 12
            for k,(z,t,size,c) in enumerate([(9,13,r*.63,gold),(13,14,r+.8,chrome),(14,51,r,black),
                                              (51,52,r+.8,chrome),(52,54,r*.63,gold)]):
                self.ring(f"Spool {i} · {k}",z,t,size,c,2,base=p)
            if i==1:
                for j,a in enumerate(angles(8)):
                    for k,z in enumerate([16,48.1]):
                        self.ring(f"Drive tooth {j} · {k}",z,z+1.5,.375,steel,base=(x+6.375*cos(a),y+6.375*sin(a),0))
        self.fixed("Transport")
        self.poly("Return pawl",[(41,9),(48,8),(52,7.8),(52,9.2),(41,11)],59.2,60.5,steel,True)
        self.ring("Pawl spring pin",58,59.2,.85,gold,base=(42,9.8,0))
        self.box("Transport bridge",40,3,56.2,34,16,1.8,titanium)
        for i,(x,y) in enumerate(axes[1:]):
            self.ring(f"Bearing {i}",58,59,4,gold,2,base=(x,y,0))
            if i<2: self.fastener(f"Cap {i}",(x,y),59,2,True,a=.35*i,raised=True)

    def controls(self):
        self.fixed("Deck")
        # Cold shoe, open on the operator's side.
        self.box("Accessory bed",0,3,80.3,23,17,1,black)
        for s in [-1,1]:
            self.box(f"Shoe rail {s}",10*s,3,81.3,2.5,17,1.7,chrome)
            self.box(f"Shoe keeper {s}",9*s,3,83,4.5,17,1.2,titanium)
            self.box(f"Shoe spring {s}",5*s,3,81.3,1.5,14,.4,gold)
        self.ring("Flash insulator",81.3,81.6,3.1,slate,base=(0,3,0))
        self.ring("Flash contact",81.6,82,2,gold,base=(0,3,0))
        for j,p in enumerate([(-52,-2),(-25,1),(51,1)]):
            name=["Rewind","Speed","Counter"][j]
            x,y=p
            r=[11,10,9.5][j]
            self.fixed("Deck")
            self.ring(name+" base",80.3,81.3,r+.65,black,base=(x,y,0))
            self.ring(name+" bezel",81.3,82,r+.45,chrome,base=(x,y,0))
            if j==2:
                self.track("Winding lever",[(240,0),(306,-97),(317,-97)],axis=Z,pivot=(x,y,0))
                relief=[radial(radians(-120+5*i),7.65,p) for i in range(27)]
                self.poly("Winding arm",[(42,2),(43,-4),*relief,(45,13),(17,15),(16,11),(40,8)],82,84,titanium,True)
                self.rect("Thumb pad",(24,13),17,5,1.7,84,86,black,True)
                for k in range(14):
                    self.loft(f"Thumb flute {k}",[(18+k,11,86.18),(18+k,15,86.18)],.36,slate)
                self.joint=None
            if j==0:
                self.track("Rewind crank",[(250,0),(320,-360)],axis=Z,pivot=(x,y,0))
            for i,(lo,hi,rad,c) in enumerate([(82,84,.78*r,black),(84,84.5,r,chrome),(84.5,88,r,titanium),
                                               (88,88.6,r,chrome),(88.6,88.9,r-.6,black if j else titanium)]):
                self.ring(f"{name} step {i}",lo,hi,rad,c,base=(x,y,0))
            for k,a in enumerate(angles(48)):
                self.ring(f"{name} flute {k}",84.58,87.92,.29,steel,base=(*radial(a,r,p),0))
            if j==0:
                self.rect("Rewind pocket",p,17,5.8,2.5,88.9,89.1,black,True)
                self.rect("Folding crank",p,16.5,5.4,2.3,89.1,89.7,titanium,True)
                self.ring("Crank tip",89.7,90.6,2.2,slate,base=(x-5,y,0))
                self.fastener("Crank pivot",(x+5,y),89.7,1.5,True)
            else:
                if j==2:
                    self.track("Frame index",[(250,0),(320,360)],axis=Z,pivot=(x,y,0))
                for k,a in enumerate(angles(12)):
                    t=("B","1","2","4","8","15","30","60","125","250","500","1000")[k] if j==1 else str(k*3)
                    self.text(f"{name} index {k}",t,p,88.96,1.23 if len(t)>2 else 1.65,ivory if k else red,angle=a,radius=r-2.4,top=True)
                self.ring(name+" register",88.9,89.1,r-4.2,chrome,r-4.55,base=(x,y,0))
                self.fastener(name+" center",p,88.9,3.1,True,a=-.35)
        self.fixed("Deck")
        for j,p in enumerate([(-37,10),(37,8),(10,-10),(-12,-10)]):
            self.fastener(f"Deck screw {j}",p,80.3,1.55,True,a=.56*j)
        p=(28,-5,0)
        self.ring("Release guard",80.3,83.2,8.7,titanium,6.6,base=p)
        self.ring("Release liner",80.3,83.4,6.6,black,6,base=p)
        self.track("Release",[(145,0),(170,-1.9),(205,-1.9),(225,0)],Z,p,linear=True)
        self.ring("Release stem",82.4,85,5.8,chrome,base=p)
        self.ring("Shutter release",85,85.6,5.8,red,base=p,endScale=.94)
        self.ring("Cable socket",85.6,85.75,1.75,black,base=p)

    def helix(self,inner):
        # The 15-start helicoid has 2 mm pitch and 30 mm lead. The inner
        # flights ride on the cell, the outer flights turn with the collar.
        r,start,end=(23.34,-39,-27.6) if inner else (23.66,-38.55,-33.55)
        for j,a in enumerate(angles(15,0 if inner else pi/15)):
            path=[]
            for k in range(19):
                y=start+(end-start)*k/18
                x,z=radial(a+tau*y/30,r,lens)
                path.append((x,y,z))
            self.loft(f"{'Male' if inner else 'Female'} flight {j+1}",path,.84,gold if inner else steel)

    def optics(self):
        self.fixed("Bayonet")
        for i,(y,t,r,s,c) in enumerate([(-20,-18,29.8,18.4,titanium),(-20.6,-20,29,18.4,chrome),
                (-22,-20.6,26,18.4,black),(-23,-22,27,18.4,titanium),(-27,-23,27,24,black),
                (-28,-27,27.2,24,chrome),(-32,-28,27,24,black),(-33,-32,27.3,24,trim)]):
            self.disk(f"Bayonet {i}",lens,y,r,c,s,d=t-y)
        for j,a in enumerate(angles(8,pi/8)):
            self.fastener(f"Mount screw {j}",radial(a,28.1,lens),20.6,.83,a=a)
        self.disk("Mount dot",radial(0,28.1,lens),-20.94,.87,red,d=.34)
        self.fixed("Focus")
        self.track("Focus helicoid",[(70,72),(240,72),(335,0)])
        self.disk("Focus ring",lens,-39,27.4,black,24,d=6)
        self.helix(False)
        for i,y in enumerate([-39.4,-33.5]):
            self.disk(f"Focus welt {i}",lens,y,27.65,chrome,24,d=.4)
        for i,a in enumerate(angles(96)):
            self.disk(f"Focus flute {i}",radial(a,27.46,lens),-38.75,.43,slate,d=4.96)
        self.disk("Focus index",radial(0,26.4,lens),-39.7,.88,red,d=.3)
        for j,x in enumerate(range(-3,4)):
            a=x*.173
            self.rod(f"Range index {j}",radial(a,26.7,lens),radial(a,27.33,lens),-39.42,.15,ink)
        self.fixed("Optical cell")
        self.travel=self.track("Front cell",[(70,-6),(240,-6),(335,0)],linear=True)
        self.helix(True)
        for i,(y,t,r,s,c) in enumerate([(-44,-27,23,21.8,black),(-40.6,-39.7,26,23,titanium),
                 (-41.6,-40.6,25.8,23,black),(-42.4,-41.6,25.8,23,trim),
                 (-44,-42.4,25.8,23,black),(-49,-48.3,25.6,21.8,chrome),(-52,-49,25.8,21.8,black),
                 (-52.6,-52,26.2,21.8,trim),(-56,-52.6,26,21.8,black),(-56.8,-56,26.3,21.8,chrome),
                 (-57.5,-56.8,26,21.8,black)]):
            self.disk(f"Optical cell {i}",lens,y,r,c,s,d=t-y)
        for j in range(4):
            self.disk(f"Light trap {j}",lens,-55.7+j*.69,26.24,oxide,26,d=.29)
        for k,a in enumerate(angles(48)):
            u=radial(a,25.80,lens)
            self.disk(f"Stop mark {k}",u,-51.82,.12 if k%4 else .21,ivory,d=1 if k%4 else 2.6)
        self.group="Diaphragm"
        self.track("Stop ring",[(75,0),(145,42),(215,42),(278,0)],parent=self.travel)
        self.disk("Stop selector",lens,-48.3,26.15,black,21.8,d=4.3)
        for i,a in enumerate(angles(72)):
            self.disk(f"Aperture flute {i}",radial(a,26.2,lens),-48.1,.46,slate,d=3.8)
        self.joint=self.travel
        self.group="Front bezel"
        start=len(self.features)
        self.disk("Hood",lens,-62,26.3,black,24,d=4.5)
        self.disk("Hood lip",lens,-62.5,26.4,chrome,24,d=.5)
        for f in self.features[start:]:
            if "path" not in f["parameters"]: continue
            for i,station in enumerate(f["parameters"]["path"]["_0"]["stations"]):
                if station["point"][1] <= -62:
                    f.setdefault("expressions",[]).append(dict(field=dict(stationCoordinate={"_0":i+1,"_1":1}),
                       formula=dict(text=f"{station['point'][1]+4.5} mm - hood_depth",lengthUnit="mm",
                                    parameterBindings={"hood_depth":uid("hood_depth")})))
        for i,(r,s,y,c) in enumerate([(24,23.4,-60.45,chrome),(23.4,17.5,-60.15,black),(17.5,17,-60.2,trim),
                                       (17,16,-59.8,ink),(16,15.6,-59.55,slate),(15.6,15,-59.25,ink),
                                       (15,14.5,-58.9,black),(14.5,14,-58.5,oxide),(14,13.5,-58,black)]):
            self.disk(f"Name ring {i}",lens,y,r,c,s,d=-57.5-y)
        self.text("Optic maker","ARGENTO",lens,-60.22,2.45,ivory,radius=20.5)
        self.text("Optic type","F/2   42 MM",lens,-60.22,2,ivory,radius=20.5,angle=pi,reverse=True)
        for j,s in enumerate([-1,1]):
            self.disk(f"Lens ruby {j}",radial(s*pi/2,20.5,lens),-60.36,.86,red,d=.21)
            self.disk(f"Ruby ferrule {j}",radial(s*pi/2,20.5,lens),-60.4,1.06,trim,.86,d=.25)
        self.group="Glass"
        for i,(y,t,r) in enumerate([(-57.4,-54,13.5),(-51,-48,12),(-29,-26,12)]):
            self.disk(f"Element {i+1}",lens,y,r*.2,"glass",d=t-y,ruled=True,
                      controls=[dict(fraction=f,scale=k,twistDegrees=0) for f,k in
                                [(.1,2.8),(.25,4.1),(.44,4.97),(.56,4.97),(.75,4.1),(.9,2.8)]])
            self.disk(f"Cell seat {i+1}",lens,y,21.7,oxide,r,d=t-y)
            self.disk(f"Blue coating {i+1}",lens,y-.12,r+1.2,coating,r,d=.12)
        self.fixed("Film gate")
        self.disk("Light well",lens,-24,18,ink,12,d=22)
        self.disk("Rear achromat",lens,-16,12,"glass",d=4)
        self.disk("Shutter well",lens,-6,12,ink,d=.55)
        self.leaves(False)
        self.leaves(True)

    def leaves(self,shutter):
        # A rotating straight edge tangent to the aperture. The offset is
        # R sin(alpha - rotation), so the 42 mm lens closes from f/2 to f/16.
        name="Shutter" if shutter else "Iris"
        self.group=name
        y=-37 if shutter else -43
        count=6 if shutter else 12
        radius=18.6
        px=-sqrt(radius**2-10.5**2)
        angle=degrees(asin(10.5/radius)-asin((-0.35 if shutter else 42/32)/radius))
        keys=([(145,0),(170,angle),(185,0),(200,angle),(222,angle),(245,0)]
              if shutter else [(75,0),(145,angle),(215,angle),(278,0)])
        self.joint=self.travel
        self.disk(name+" race",lens,y+2.2,21.8,black,13,d=1)
        for j,a in enumerate(angles(count)):
            pivot=rot(a,px,10.5)
            self.joint=self.travel
            self.disk(f"{name} pivot {j+1}",pivot,y+1.9,.72,gold,d=.3)
            self.track(f"{name} leaf {j+1}",keys,pivot=pivot,parent=self.travel)
            blade=[(-15.8,10.5),(15.6,10.5),(16.3,11),(15,13),(12,15.3),
                   (7,18),(1,19.3),(-5,19.1),(-10,17.5),(-14,15),(-16.4,12)]
            self.poly(f"{name} blade {j+1}",[rot(a,*p) for p in blade],y+j*.15,y+j*.15+.11,
                      steel if shutter else (slate if j%2 else titanium))

    def views(self):
        studio=super().views()[0]["pose"]["studio"]
        studio.update(gradientStart="#090B11",gradientEnd="#465164",exposure=.36,
                      showsGroundShadow=True,lightRotation=22,occlusionRadiusMM=3.8,environmentRotation=24)
        def shot(name,center,h,yaw,pitch,**settings):
            return dict(name=name,id=uid("view "+name),pose=dict(center=center,radius=122,scale=h/(122*1.14),
                        yaw=radians(yaw),pitch=radians(pitch),projection="perspective",studio={**studio,**settings}))
        return [shot("Argento",[0,-15,38],67,-62,17),
                shot("Optics",[2,-58,32],40,-90,0),
                shot("Release",[23,0,78],27,-59,55),
                shot("Atelier",[0,-54,51],116,-42,21,explodedPercent=100),
                shot("Helicoid",[0,-60,31],39,-23,19,explodedPercent=48),
                shot("Gate",[0,2,36],61,115,8),
                shot("Portrait",[0,-14,44],51,-90,0)]

    def construct(self):
        self.housing()
        self.transport()
        self.controls()
        self.optics()
        self.explode={"Film back":(Y,104),"Transport":(Y,55),"Rangefinder":(Z,26),
                      "Deck":(Z,54),"Bayonet":(front,13),"Focus":(front,32),"Optical cell":(front,72),
                      "Shutter":(front,43),"Iris":(front,59),"Diaphragm":(front,90),"Front bezel":(front,135),
                      "Glass":(front,117),"Chassis":(X,1),"Self timer":(front,11),"Film gate":(Y,17)}
        model=self.package()
        def cid(group):
            return uid("component · "+group)
        model["components"]=[dict(id=cid(k),name=k) for k in ["Root",*self.groups]]
        owners={bid:cid(name) for name,ids in self.groups.items() for bid in ids}
        for i,f in enumerate(self.features):
            if f["outputs"]:
                owner=owners[f["outputs"][0]["bodyId"]]
                f["componentId"]=owner
                if i and not self.features[i-1]["outputs"]:
                    self.features[i-1]["componentId"]=owner
        model.update(documentId=str(NS),parameterIdentities={"hood_depth":uid("hood_depth")},
                     parameters=[dict(name="hood_depth",kind="length",formula=dict(text="4.5 mm",lengthUnit="mm"))])
        model["configurations"]=[]
        for label,body,grip,logo in (("Argento",titanium,pebble,black),("Notte",black,pebble,ivory),
                                     ("Cognac","brushedBronze","leather",black)):
            options=[]
            for b in self.bodies:
                if b["name"].startswith("Maker "): finish=logo
                elif b["appearance"]==pebble: finish=grip
                elif b["appearance"]==titanium and not b["name"].startswith("Iris"): finish=body
                else:continue
                options.append(dict(kind="finish",target=b["id"],value=finish))
            assert len(options)<=128
            overrides=[dict(parameterId=uid("hood_depth"),parameterName="hood_depth",bindings={},
                            formula=dict(text="4.5 mm",lengthUnit="mm"))]
            model["configurations"].append(dict(id=uid(label),name=label,overrides=overrides,options=options))
        return model


if __name__=="__main__":
    arg=argparse.ArgumentParser(description=__doc__)
    arg.add_argument("output",type=Path)
    out=arg.parse_args().output
    nautilus.NAMESPACE=NS
    model=Argento().construct()
    out.mkdir()
    (out/"manifest.json").write_text(json.dumps(model,ensure_ascii=False,separators=(",",":"),sort_keys=True)+"\n")
    print(len(model["bodies"]), "bodies",len(model["features"]),"features")
