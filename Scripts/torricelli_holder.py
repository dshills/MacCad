"""T16 cartridge for Torricelli. All dimensions are mm in machine coordinates."""
from math import cos, sin, radians, sqrt
from nautilus import X, Z, angles, uid, steel
from maccad_mcp import param

SHIM = "tool_shim"
LIFT = "clamp_lift"
PULL = "tool_pull"
CLAMPS = (-123, -98, -73)
BOLTS = (-111, -85)
OUTLINE = [(178,-130), (194,-130), (194,-34), (185.8,-24.5), (184.2,-24.5), (178,-34)]
POST = dict(hex="#14222C", metallic=.47, roughness=.34)
SLIDE = dict(hex="#204963", metallic=.53, roughness=.30)
CARBIDE = dict(hex="#ECA641", metallic=.77, roughness=.25)
GUNMETAL = dict(hex="#4E5D65", metallic=.61, roughness=.31)
OXIDE = dict(hex="#222E39", metallic=.7, roughness=.25)


def build(s):
    """Use native booleans for every pocket, clamp bore and socket."""
    s.holderCutters = set()
    s.holderParameters = [param(SHIM, 1), param(LIFT, 0), param(PULL, 0)]
    live = {}
    shim = lift = pull = False

    def finish(stations=(0,1)):
        b = s.bodies[-1]["id"]
        live[b] = s.features[-1]["id"]
        if shim or lift or pull:
            path = s.features[-2]
            points = path["parameters"]["path"]["_0"]["stations"]
            path["expressions"] = []
            def bind(i,coord,keys,text):
                path["expressions"].append(dict(field=dict(stationCoordinate={"_0":i+1, "_1":coord}),
                    formula=dict(lengthUnit="mm", parameterBindings={k:uid(k) for k in keys},text=text)))
            z_keys = ([SHIM] if shim else []) + ([LIFT] if lift else [])
            if z_keys:
                for i in stations:
                    bind(i,2,z_keys," + ".join(z_keys)+f" + ({points[i]['point'][2]-int(shim):.5f} mm)")
            if pull:
                for i,p in enumerate(points):
                    bind(i,0,[PULL],f"{p['point'][0]} mm - {PULL}")
        return b

    def modify(label, target, *tools, op="cut"):
        fid = s.feature(label, "boolean", dict(operation=op))
        s.features[-1].update(
            inputs=[dict(kind="body", role="target" if k==0 else "tool", bodyId=b,
                         featureId=live[b]) for k,b in enumerate([target,*tools])],
            outputs=[dict(bodyId=target, disposition="update", provenanceKey="target/"+target)])
        live[target] = fid
        s.holderCutters.update(tools)

    def axial(name, x, y, z, start, end, radius, material=steel, axis=Z, **kw):
        s.ring(name, start, end, radius, material, axis=axis, base=(x,y,z), **kw)
        return finish()

    def socket(name, x, y, z, start, end, across, axis=Z):
        r = across / sqrt(3)
        return axial(name, x,y,z,start,end,r,axis=axis,profile="polygon",
                     polygon=[(r*cos(a),r*sin(a)) for a in angles(6)],up=X if axis==Z else Z)

    s.block("Quick change post",237,-96,4,75,72,61,POST,6)
    post = finish()
    modify("M8 post threads",post,*[
        axial("Post tap envelope",0,y,10,199,222,4,axis=X) for y in BOLTS])

    s.group = "T16 carrier"
    s.explode[s.group] = ((-1,0,0),90)
    s.block("T16 carrier",186,-96,-4,27,82,44,SLIDE)
    carrier = finish()
    s.block("Mill open tool slot",183,-96,-8,22,84,18,steel)
    modify("Mill 18 high slot",carrier,finish())
    modify("M8 clamp threads",carrier,*[
        axial("Clamp tap envelope",186,y,0,0,19,4) for y in CLAMPS])
    for y in BOLTS:
        modify("Mount through bore",carrier,axial("Bolt clearance",0,y,10,172,200,4.5,axis=X))
        modify("Socket recess",carrier,axial("Head clearance",0,y,10,172,181,7,axis=X))
        bolt = axial("Carrier bolt",0,y,10,173,181,6.5,OXIDE,X)
        modify("Mount screw shank",bolt,axial("M8 shank",0,y,10,180.8,216,3.99,axis=X),op="union")
        modify("6 AF drive",bolt,socket("Drive mill",0,y,10,172,177,6,X))
    lift = True
    for y in CLAMPS:
        nut = axial("Jam nut",186,y,0,18,22,7.5,steel,profile="polygon",
                    polygon=[(13*cos(a)/sqrt(3),13*sin(a)/sqrt(3)) for a in angles(6)],up=X)
        modify("Nut thread",nut,axial("Nut tap envelope",186,y,0,17,23,4))
    shim = True
    for y in CLAMPS:
        stud = axial("M8 clamp",186,y,0,-1,24,3.99,OXIDE)
        modify("4 AF socket",stud,socket("Hex broach",186,y,0,18,25,4))

    s.group = "T16 tool"
    s.explode[s.group] = ((-1,0,0),146)
    lift = False
    pull = True
    s.block("Setting shim",186,-92,-16.5,16,76,1,"turnedBrass")
    finish((1,))
    # The seat height is 12.5 above the foot. The back of the insert
    # registers against the step. The swept nose clears the stock.
    bar = axial("Tool holder",0,0,0,-16,-1,8,GUNMETAL,profile="polygon",polygon=OUTLINE,up=X)
    s.block("Open seat mill",185,-25,-1.5,24,12,4,steel)
    modify("Grind insert seat",bar,finish())
    modify("M2.5 insert thread",bar,axial("Retainer tap envelope",185,-28,0,-17,-3,1.25))

    s.group = "T16 cutting edge"
    s.explode[s.group] = (Z,62)
    # The back flank stays vertical. Scale from the rear datum so the
    # front cutting edges overhang the body. Rounded 60 degree nose.
    def triangle():
        pts = []
        for x,y,a in [(0,8.84,30), (-8.52/sqrt(3),.16,150), (8.52/sqrt(3),.16,270)]:
            for j in range(9):
                t = radians(a+15*j)
                pts.append((x+.16*cos(t),y+.16*sin(t)))
        return pts

    insert = axial("Carbide insert",185,-31,0,-3.5,0,5,CARBIDE,profile="polygon",
                   polygon=[(.91*x,.91*y) for x,y in triangle()],endScale=1/.91,up=X,ruled=True)
    modify("Insert clearance",insert,axial("Lock clearance",185,-28,0,-4,1,1.4))
    modify("Retainer pocket",insert,axial("Lock counterbore",185,-28,0,-1.5,1,2.3))
    # A shallow, pressed recess leaves a positive cutting land and three
    # uninterrupted flats around the recessed cap.
    modify("Chipbreaker",insert,axial("Rake relief",185,-28,0,-.2,.1,5,
        profile="polygon",polygon=[(.83*x,.83*(y-3)) for x,y in triangle()],
        endScale=1.15,up=X,ruled=True))
    screw = axial("Insert lock",185,-28,0,-1.5,-.24,2.2,OXIDE)
    modify("Lock screw shank",screw,axial("M2.5 shank",185,-28,0,-9.5,-1.3,1.24),op="union")
    modify("Insert drive",screw,socket("Lock broach",185,-28,0,-1.15,.2,1.5))
    s.tools.extend(b for b in live if b not in s.holderCutters)
