#!/usr/bin/env python3
"""Build the Argento accessory variant from the saved camera and Vettore setup."""
import argparse
import hashlib
import json
from math import radians, tau
from pathlib import Path
from uuid import UUID, uuid5

from argento import MODEL as CAMERA, champagne, lens
from maccad_mcp import EXAMPLES

MODEL = "354 Argento Close Focus Shade.maccad"
BARREL = "353 Vettore Twin Spindle Turn Mill.maccad"
NS = UUID("460b013a-fc30-49be-be21-070538caacec")


def uid(label):
    return str(uuid5(NS, label))


def sleeve(setup):
    """One axial section of the turned part, from the rear shoulder forward.

    Show the thread as annular grooves. These use the same root, flats and
    flank widths as FactoryStock.profile, without the circumferential lead.
    The Digital Factory export remains the source for the helical mesh.
    """
    cuts = {op["name"]: op["cut"] for op in setup["operations"] if "cut" in op}
    face = cuts["Face"]["end"][2]
    bore, outside, groove, lip = (cuts[k]["end"][0] for k in ("Bore", "Turn", "Groove", "Lip"))
    a,b = sorted(cuts["Groove"][k][2] for k in ("start","end"))
    thread = cuts["Thread"]
    c,d = sorted(thread[k][2] for k in ("start","end"))
    pitch = thread["pitch"]
    root = lip - thread["depth"]
    turns = round((d-c)/pitch)
    if not (cuts["Finish"]["end"][0] == outside and c == cuts["Lip"]["end"][2]
            and 0 < a < b-.5 and b < c < d < face and d == c + turns*pitch
            and bore < root < lip <= outside and bore < groove < outside-.25):
        raise ValueError("Expected Vettore's cylindrical shade with a separate band groove and whole thread turns")
    points = [(bore,0),(outside,0),(outside,a),(groove,a),(groove,b),(outside,b),
              (outside,c),(root,c)]
    for i in range(turns):
        points.extend((r,c+(i+f)*pitch) for r,f in
                      ((root,.0625),(lip,.4375),(lip,.5625),(root,.9375)))
    # The last root flat ends at the start of the full-diameter front land.
    points.extend([(root,d),(lip,d),(lip,face),(bore,face)])
    return points


def construct(setup=None):
    original = json.loads((EXAMPLES/CAMERA/"manifest.json").read_bytes())
    if setup is None:
        setup = json.loads((EXAMPLES/BARREL/"manifest.json").read_bytes())["factory"]
    turned = sleeve(setup)
    original["documentId"] = str(NS)
    identities = original["parameterIdentities"]
    for name,value in (("pilot_diameter",47.9),("shade_lift",0)):
        identities[name] = uid(name)
        original["parameters"].append(dict(name=name,kind="length",formula=dict(text=f"{value} mm",lengthUnit="mm")))

    # Replace the thin front lip and its three face inlays. Keep the original
    # hood, bezel and all optics. The shade rides the existing Front cell.
    def replaced(item):
        return item["name"].startswith(("Hood lip","Hood pinstripe"))
    removed = {b["id"] for b in original["bodies"] if replaced(b)}
    assert len(removed) == 4
    for key in ("features","bodies"):
        original[key] = [x for x in original[key] if not replaced(x)]
    groups = original["explodedView"]["groups"]
    bezel = next(g for g in groups if g["name"]=="Front bezel")
    joint = next(j for j in original["compoundMotion"]["joints"] if j["name"]=="Front cell")
    for members in (joint["bodies"],bezel["bodyIds"]):
        members[:] = [v for v in members if v not in removed]

    def formula(text,*names):
        return dict(text=text,lengthUnit="mm",parameterBindings={k:identities[k] for k in names})

    def turn(name,profile,finish,pilot=False,angle=tau):
        component, sketch, solid, body = [uid(name+k) for k in (" owner"," sketch"," revolve"," solid")]
        original["components"].append(dict(id=component,name=name))
        original["bodies"].append(dict(id=body,name=name,appearance=finish,visible=True))
        original["sketchVisibility"][sketch] = False
        groups.append(dict(id=uid(name+" explode"),name=name,bodyIds=[body],direction=[0,-1,0],
                           distance=146 if pilot else 182))
        joint["bodies"].append(body)
        entities, constraints, dims = [], [], []
        for i,p in enumerate(profile):
            edge = uid(f"{name} edge {i}")
            nxt = uid(f"{name} edge {(i+1)%len(profile)}")
            entities.append(dict(id=edge,kind="line",start=p,end=profile[(i+1)%len(profile)],construction=False))
            constraints.append(dict(id=uid(edge+" join"),kind="coincident",
                                    refs=[dict(entityId=edge,role="end"),dict(entityId=nxt,role="start")]))
            if pilot:
                fixed = uid(edge+" anchor")
                constraints.append(dict(id=fixed,kind="fixPoint",value=p,refs=[dict(entityId=edge,role="start")]))
                if i in (3,4):
                    field = dict(sketchDimension={"_0":dict(coordinate={"_0":fixed,"_1":0})})
                    dims.append(dict(field=field,formula=formula("pilot_diameter / 2","pilot_diameter")))
        # Native revolutions identify the outer contour by sorted entity IDs.
        contour = ",".join(sorted(e["id"] for e in entities))
        key = "profile/"+hashlib.sha256(contour.encode()).hexdigest()
        def feature(kind,fid,title,params,inputs,outputs,bindings=None):
            feature = dict(type=kind,id=fid,name=title,parameters=params,inputs=inputs,outputs=outputs,
                           enabled=True,componentId=component)
            if bindings:
                feature["expressions"] = bindings
            original["features"].append(feature)
        frame = dict(origin=[0,0,0],xDirection=[1,0,0],yDirection=[0,1,0])
        feature("sketch",sketch,name+" section",dict(frame=frame,entities=entities,constraints=constraints),[dict(kind="datum",plane="XY",role="support")],[],dims)
        feature("revolve",solid,name,dict(mode="newBody",axis="sketchY",angle=angle),
                [dict(kind="feature",role="profile",featureId=sketch)],
                [dict(bodyId=body,provenanceKey=key,disposition="create")])
        offset = formula("-58 mm - hood_depth","hood_depth") if pilot else formula("-58 mm - hood_depth - shade_lift","hood_depth","shade_lift")
        feature("transform",uid(name+" mount"),"Seat "+name,dict(rotation=[tau/2,0,0],translation=[lens[0],-62.5,lens[1]]),
                [dict(kind="body",role="target",bodyId=body,featureId=solid)],
                [dict(bodyId=body,disposition="update",provenanceKey="target/"+body)],
                [dict(field=dict(translation={"_0":1}),formula=offset)])

    # Pilot and shoulder are machined in one piece. The nominal 0.05 mm
    # radial bond line is left empty for direct clearance measurements.
    turn("Shade pilot",[(22.8,-.5),(27.4,-.5),(27.4,0),(23.95,0),(23.95,6),(22.8,6)],
         "polishedGold",pilot=True)
    turn("Shade barrel",turned,dict(hex="#334352",metallic=.79,roughness=.29,texture="turned"))
    # A separate split identification band sits below the outer diameter.
    # Its two edges clear the groove walls by 0.1 mm.
    (root,a),(_,b) = turned[3:5]
    crest = turned[1][0]-.1
    turn("Shade band",[(root,a+.1),(crest-.15,a+.1),(crest,a+.25),
                       (crest,b-.25),(crest-.15,b-.1),(root,b-.1)],champagne,angle=radians(350))
    views = original["savedCameraViews"]
    for name,center,scale,yaw,pitch in [
        ("Axial fit",[2,-76,34],44,-11,9),
        ("Thread detail",[2,-102,41],34,-42,25),
        ("Close focus",[0,-39,37],74,-66,14)]:
        pose = dict(views[0]["pose"],center=center,scale=scale/(122*1.14),yaw=radians(yaw),pitch=radians(pitch))
        views.insert(0,dict(id=uid(name),name=name,pose=pose))
    return original


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output",type=Path)
    parser.add_argument("--inspect",type=Path,help="JSON result of maccad_factory inspect with detail=true")
    args = parser.parse_args()
    folder = args.output
    doc = construct(json.loads(args.inspect.read_bytes())["setup"] if args.inspect else None)
    folder.mkdir()
    (folder/"manifest.json").write_text(json.dumps(doc,ensure_ascii=False,separators=(",",":"),sort_keys=True)+"\n")
    print(len(doc["bodies"]),"bodies",len(doc["features"]),"features")
