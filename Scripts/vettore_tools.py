"""Indexable tools in the local frame of each Vettore turret station.

Lengths in mm. At index, p(255) is the external cutting point. The internal
tool projects 70 mm past that plane and cuts on the opposite side of its bar.
"""
from math import atan2, cos, pi, radians, sin, tan

from nautilus import X, add, angles, silver
from torricelli import TITANIUM

STONE = dict(hex="#39434B", metallic=.8, roughness=.25)
GUN = dict(hex="#545D65", metallic=.76, roughness=.28)
TOOL = dict(hex="#2F3942", metallic=.64, roughness=.34)
INK = dict(hex="#0B1014", metallic=.41, roughness=.36)
EDGE = dict(hex="#FFDF88", metallic=.86, roughness=.21)
GOLD = dict(hex="#D99B36", metallic=.78, roughness=.29)
HONEY = dict(hex="#BB7620", metallic=.74, roughness=.32)


def fillet(points, radius):
    """Round a convex counterclockwise insert blank, including its nose."""
    outline = []
    for i, (x,y) in enumerate(points):
        last, nxt = points[i-1], points[(i+1)%len(points)]
        start = atan2(last[0]-x, y-last[1])
        sweep = (atan2(x-nxt[0], nxt[1]-y)-start) % (2*pi)
        d = radius/cos(sweep/2)
        cx,cy = x-d*cos(start+sweep/2), y-d*sin(start+sweep/2)
        for j in range(10):
            a = start+sweep*j/9
            outline.append((cx+radius*cos(a),cy+radius*sin(a)))
    return outline


def tool(s, p, tangent, index):
    # The active edge remains on spindle center. Reverse the hand on the
    # counterspindle holder. The bore tool approaches the ID from below.
    internal = index == 2
    hand = -1 if index == 6 else 1
    normal = tuple(-a for a in tangent)

    def point(u,v,t):
        return p(255+v if internal else 255-v, u-70 if internal else hand*u, -t)

    def shape(name,poly,t0,t1,color,scale=1,center=None):
        u,v = center or [sum(t[i] for t in poly)/len(poly) for i in (0,1)]
        points = [(hand*(x-u), (v-y if internal else y-v)) for x,y in poly]
        s.loft(name,[point(u,v,t0),point(u,v,t1)],20,color,"polygon",
               polygon=points,up=X,endScale=scale,ruled=True)

    def disc(name,u,v,r,t0,t1,color,inner=0,scale=1):
        s.ring(name,0,t1-t0,r,color,inner,normal,point(u,v,t0),endScale=scale)

    def screw(label,x,y,t,r):
        disc(label+" recess",x,y,r*1.16,t,t+.06,INK)
        disc(label+" rim",x,y,r,t+.06,t+.185,GUN,scale=.93)
        disc(label+" face",x,y,r*.93,t+.185,t+.225,STONE)
        lobes = [(x+r*(.474+.085*cos(6*q))*cos(q), y+r*(.474+.085*cos(6*q))*sin(q))
                 for q in angles(48)]
        shape(label+" six lobe drive",lobes,t+.225,t+.255,INK)

    if internal:
        # Offset 8 mm inward. At the programmed 24 mm cut the Ø12 shank
        # reaches radius 22, leaving 1 mm inside a Ø46 entry bore.
        s.span("Boring holder",p(167),p(251),18,21,TOOL,X)
        s.span("Boring head",p(251),p(268),18,22,GUN,X)
        s.ring("Boring bar",0,51,6,TITANIUM,axis=X,base=p(263,-60))
        shape("Boring seat",[(1,2),(10,3),(10,13),(3,13),(1,10)],-4,-2.4,TOOL)
        shape("Boring neck",[(6,4),(10,3),(10,13),(6,13)],-2.4,4,TOOL)
        shape("Boring insert",[(0,0),(5.8,2.6),(2.1,6)],-2.4,0,GOLD)
        screw("Boring lock",2.65,2.9,0,.95)
        return

    relief = index in (3,5)
    s.span("Tool shank",point(21,88,0),point(21,27,0),16,18,TOOL,X)
    hull = [(2.3,4.1),(5.2,4.1),(21,7),(28.5,12.3),(30,14.6),(30,26),(29,27),(13,27),(6,20.4),(3.4,15)]
    if relief:
        hull[:2] = [(-1.6,5),(2,5)]
    shape("Forged tool head",hull,-12.4,-5.25,TOOL)
    shape("Head cheek",[(11.85,17.4),(15,9.9),(21,7),(28.5,12.3),(30,14.6),(30,26),(29,27),
                        (13,27),(11.85,22)],-5.25,6.8,TOOL)
    shape("Chamfered cheek",[(12.65,17.9),(15.5,11),(21,8),(28,13),(29,15),(29,25.4),(28.3,26),
                             (13.5,26),(12.65,21.7)],6.8,7.38,GUN,.92)
    screw("Head lock",21,20,7.38,3.05)
    disc("Coolant ferrule",15.9,17,1.48,7.38,7.82,silver,1.07)
    disc("Coolant port",15.9,17,1.06,7.38,7.43,INK)
    if index == 3:
        # A narrow relief blade can traverse the groove without the head rubbing.
        shape("Grooving blade",[(-.7,3),(.7,3),(3,9),(7,15),(4,16),(-.7,8)],-5.25,0,GUN)
        shape("Grooving insert",[(-.75,0),(.75,0),(.61,4),(-.61,4)],0,.6,GOLD)
        shape("Groove edge",[(-.75,0),(.75,0),(.73,.3),(-.73,.3)],.6,.64,EDGE)
        return
    if index == 5:
        half = 6*tan(pi/6)
        poly = fillet([(-half,6),(0,0),(half,6)],.075)
        x,y = 0,4
        screw_radius = .95
    else:
        # Ø9.525 inscribed circle, 55° diamond, R0.4 honed nose.
        side = 9.525/sin(radians(55))
        u,v = [(side*cos(radians(q)),side*sin(radians(q))) for q in (29,84)]
        poly = fillet([(0,0),u,(u[0]+v[0],u[1]+v[1]),v],.4)
        x,y = (u[0]+v[0])/2,(u[1]+v[1])/2
        screw_radius = 1.92
    dx,dy = (0 if relief else min(a for a,b in poly)), min(b for a,b in poly)
    x,y = x-dx,y-dy

    def tile(name,t0,t1,color,lower,upper):
        shape(name,[(x+lower*(a-dx-x),y+lower*(b-dy-y)) for a,b in poly],
              t0,t1,color,upper/lower,(x,y))

    tile("Carbide shim",-5.25,-3.97,GUN,.668,.692)
    tile("Positive relief flank",-3.97,-.24,GOLD,.90,.994)
    tile("Honed cutting edge",-.24,0,EDGE,.994,1)
    tile("Chipbreaker valley",0,.04,HONEY,.935,.924)
    tile("Rake land",.04,.32,GOLD,.766,.695)
    tile("Pressed island",.32,.35,EDGE,.695,.665)
    disc("Screw counterbore",x,y,screw_radius*1.4,.35,.39,HONEY)
    disc("Screw countersink",x,y,screw_radius*1.25,.39,.55,EDGE,scale=.91)
    screw("Insert lock",x,y,.55,screw_radius)
