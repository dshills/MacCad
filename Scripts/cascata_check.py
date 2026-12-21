"""Screen the proposed ball routes against actual exported triangle surfaces.

These discrete clearance probes do not evaluate gravity, inertia, bearing friction
or the timing of pocket pickup. Dimensions in mm. No Python CAD dependencies.
"""
from collections import defaultdict
from math import pi, cos, sin, dist, floor, sqrt
from struct import iter_unpack
from zipfile import ZipFile

from cascata import CX, TOWER


def route(outer):
    for i in range(35):
        yield (CX,16-i/2,30.1)
    for i in range(51):
        yield (CX,-3-i*.26,151-i*.066)
    for side in (-1,1):
        entry,exit,z=(141.7,134,120) if side<0 else (24,33,54)
        for i in range(1,65):
            a=pi*i/128
            yield (CX+27*(1-cos(a)),side*(16+27*sin(a)),entry+(exit-entry)*i/64+6)
        for x in range(-46,75):
            target=10 if outer else -10
            frac=min(1,max(0,(x-6)/32)) if side<0 else min(1,max(0,(x+35)/65))
            y=side*(43+frac*target)
            yield (x,y,exit+(z-exit)*(x+47)/121+6)
    r=53 if outer else 33
    for j in range(540):
        a=j*pi/180
        yield (TOWER+r*sin(a),-r*cos(a),126-22*j/180)


def transformed(p,t):
    if not t:
        return p
    x,y,z=p
    a,b,c=t["rotation"]
    y,z=y*cos(a)-z*sin(a),y*sin(a)+z*cos(a)
    x,z=x*cos(b)+z*sin(b),z*cos(b)-x*sin(b)
    x,y=x*cos(c)-y*sin(c),x*sin(c)+y*cos(c)
    return tuple(v+d for v,d in zip((x,y,z),t["translation"]))


def minus(p,q):
    return tuple(a-b for a,b in zip(p,q))


def dot(u,v):
    return sum(x*y for x,y in zip(u,v))


def distance(p,a,b,c):
    # Project to the triangle and test the three edges when outside.
    v,w,t=minus(b,a),minus(c,a),minus(p,a)
    vv,vw,ww=dot(v,v),dot(v,w),dot(w,w)
    tv,tw=dot(t,v),dot(t,w)
    det=vv*ww-vw*vw
    u=ww*tv-vw*tw
    s=vv*tw-vw*tv
    if det>0 and min(u,s)>=0 and u+s<=det:
        return sqrt(max(0,dot(t,t)-(u*tv+s*tw)/det))
    def segment(p,q,r):
        d,e=minus(p,q),minus(r,q)
        fraction=max(0,min(1,dot(d,e)/dot(e,e)))
        return dist(d,[v*fraction for v in e])
    return min(segment(p,a,b),segment(p,b,c),segment(p,c,a))


def probe(d,model,receipt,archive):
    # The hopper and diverter are hand operated. Use the actual transforms
    # from the drive preview. Hold a bucket at each port while a ball crosses.
    joints={j["name"]:j["bodies"] for j in model["compoundMotion"]["joints"]}
    names={b["id"]:b["name"] for b in model["bodies"]}
    state=d.edit("compound_motion",action="show",angleDegrees=270,detail=True)
    d.edit("compound_motion",action="close")
    t={row["body"]:row["transform"] for row in state["transforms"]}
    active=set(joints["Tip gate"]+joints["Choose a spiral"])
    buckets=defaultdict(list)
    def index(v):
        return floor(v/10)
    with ZipFile(archive) as z:
        assert len(z.namelist())==len(receipt["bodyIDs"])
        for bid,key in zip(receipt["bodyIDs"],z.namelist()):
            buf=z.read(key)
            for record in iter_unpack("<12fH",buf[84:]):
                for mode in ([True,False] if bid in joints["Choose a spiral"] else [None]):
                    transform=t[bid] if bid in active and mode is not True else None
                    triangle=[transformed(record[i:i+3],transform) for i in (3,6,9)]
                    ranges=[range(index(min(axis)-6.2),index(max(axis)+6.2)+1) for axis in zip(*triangle)]
                    item=(names[bid],mode,triangle)
                    for i in ranges[0]:
                        for j in ranges[1]:
                            for k in ranges[2]:
                                buckets[i,j,k].append(item)
    # Negative control. Ø12.5 should be blocked and the probes must find
    # the actual floor and blade geometry rather than empty space.
    for outer in [True,False]:
        least=(6.2,None,None)
        for count,p in enumerate(route(outer),1):
            for name,mode,triangle in buckets[tuple(map(index,p))]:
                if mode is not None and mode!=outer:
                    continue
                gap=distance(p,*triangle)
                if gap<least[0]:
                    least=(gap,name,p)
        assert 5.0 < least[0] < 6.2, least
        print("Grand" if outer else "Sprint",count,"samples, nearest surface",least)
