#!/usr/bin/env python3
"""Run the Leonardo commissioning exercise against disposable root and spindle packages."""
from pathlib import Path
import argparse
import json
import shutil
import time
from uuid import uuid4

from maccad_mcp import DocSession, EXAMPLES, temp_client, formula

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("executable")
parser.add_argument("--examples", type=Path, default=EXAMPLES)
parser.add_argument("--renders", type=Path)
parser.add_argument("--drawings", type=Path)
parser.add_argument("--views", nargs="+")
parser.add_argument("--images-only", action="store_true")
parser.add_argument("--poses", action="store_true", help="Check four additional assembled positions from the saved drives")
args = parser.parse_args()
root = args.examples/"289 Leonardo Precision Tool Grinder.maccad"
spindle = args.examples/"291 Leonardo Wheel Spindle.maccad"
model = json.loads((root/"manifest.json").read_bytes())
def check_pose(client, directory, transforms):
    """Freeze the grinder's joint groups as components on a disposable copy."""
    path = directory / "Pose.maccad"
    shutil.copytree(root, path)
    manifest = path / "manifest.json"
    data = json.loads(manifest.read_bytes())
    features = {f["id"]: f for f in data["features"]}
    producers = {o["bodyId"]: f for f in features.values() for o in f["outputs"]}

    def place(feature, group):
        # The path and its loft belong to the same moving component.
        assert feature.get("componentId", group) == group
        feature["componentId"] = group
        for item in feature["inputs"]:
            if "featureId" in item:
                place(features[item["featureId"]], group)

    for joint in data.pop("compoundMotion")["joints"]:
        transform = transforms[joint["bodies"][0]]
        # The saved grinder only has single-axis rotation about the world
        # origin after composition. Do not interpret general axis angles as Euler angles.
        assert sum(abs(a) > 1e-10 for a in transform["rotation"]) <= 1
        assert (transform.get("pivot") or {}).get("point", [0, 0, 0]) == [0, 0, 0]
        placement = {key: transform[key] for key in ("translation", "rotation")}
        group = str(uuid4())
        data["components"].append(dict(id=group, name=joint["name"], placement=placement))
        for body in joint["bodies"]:
            assert transforms[body] == transform
            place(producers[body], group)
    manifest.write_text(json.dumps(data))
    with DocSession.open(client, path, compact=True) as posed:
        assert not posed.opened["rebuildIssues"], posed.opened["rebuildIssues"][:1]
        check = posed.edit("check_assembly", limit=5)
        count = len(data["bodies"])
        assert check["complete"] and check["passed"] and check["scopePairCount"] == count*(count-1)//2, check


with temp_client(args.executable, name="grinder", isolate_home=True) as (client, folder):
    start = time.perf_counter()
    with DocSession.open_copy(client, root, folder) as s:
        print("Opened",len(model["bodies"]),"in",round(time.perf_counter()-start,3),"s",flush=True)
        assert not s.opened["rebuildIssues"], str(s.opened["rebuildIssues"])[:500]
        if args.renders:
            args.renders.mkdir(exist_ok=True)
            for view in model["savedCameraViews"]:
                if args.views and view["name"] not in args.views: continue
                s.call("saved_view",action="recall",viewID=view["id"])
                path = folder/(view["name"]+".png")
                s.call("export_image",subject="studio",resolution="hd",path=str(path))
                shutil.copy2(path,args.renders/path.name)
                print(path.name,flush=True)
        if args.images_only: raise SystemExit
        stats = s.edit("project",action="performance",minimumSizeMM=15)["display"]
        print("Detail",stats["bodies"],stats["triangles"],"→",len(stats["retained"]),stats["retainedTriangles"],flush=True)
        assert stats["bodies"] == len(model["bodies"]) and stats["bodies"] > 1500
        assert s.edit("project",action="simplify",minimumSizeMM=15)["isolated"]
        assert not s.edit("project",action="fullDetail")["isolated"]
        check = s.edit("check_assembly",limit=5)
        assert check["complete"] and check["passed"], check
        print("Checked",check["scopePairCount"],"body pairs with no interference",flush=True)
        if args.drawings:
            args.drawings.mkdir(exist_ok=True)
            pdf = folder/"grinder.pdf"
            report = s.edit("assembly_drawing",action="export",path=str(pdf))
            print("Sheets",report["sheets"],report["issues"],flush=True)
            assert pdf.read_bytes().startswith(b"%PDF-") and report["sheets"] == 86 and not report["issues"]
            shutil.copy2(pdf,args.drawings/pdf.name)
        def pose(angle,travel,cross):
            response=s.edit("compound_motion",action="show",angleDegrees=angle,
                            steeringDegrees=travel,pitchDegrees=cross,detail=True)
            return {t["body"]:t["transform"] for t in response["transforms"]}

        def body(name):
            return next(b["id"] for b in model["bodies"] if b["name"]==name)
        rest = pose(0,0,0)
        for label,test in [("Vitrified wheel 1",(30,0,0)),("Cutter arbor",(0,90,0)),("Cross saddle",(0,0,40))]:
            assert rest[body(label)]!=pose(*test)[body(label)]
        if args.poses:
            for i, inputs in enumerate([(30,90,40), (45,-90,-40), (80,-180,45), (120,180,-65)]):
                check_pose(client, folder/f"sample-{i}", pose(*inputs))
                print("Verified assembled pose", inputs, flush=True)
        s.edit("compound_motion",action="close")
        print("Three inputs verified",flush=True)
        with DocSession.open_copy(client,spindle,folder) as child:
            if args.renders:
                child.call("saved_view",action="recall",viewID=child.manifest()["savedCameraViews"][-1]["id"])
                image = folder/"Duplex.png"
                child.call("export_image",subject="studio",resolution="hd",path=str(image))
                shutil.copy2(image,args.renders/image.name)
            nodes = s.edit("project",action="inspect")["members"]
            assert len(nodes)==2 and nodes[0]["document"]==child.id
            plan = s.edit("project",action="preview",changes=[dict(designID=nodes[0]["designID"],
                              parameter="bearing_width",formula=formula("22 mm"))])
            assert plan["ready"] and all(row["changed"] for row in plan["members"]), plan.get("issues")
            s.edit("project",action="apply",proposalID=plan["proposalID"])
            assert s.call("list_assembly_links")["items"][0]["status"]=="current"
            def span(session, suffix):
                data = session.model()
                ids = {b["id"] for b in data["manifest"]["bodies"] if b["name"].endswith(suffix)}
                hit, = [b for b in data["document"]["bodies"] if b["id"] in ids]
                return hit["maximumMM"][1]-hit["minimumMM"][1]
            for design in (child,s):
                assert abs(span(design,"Front outer race")-22)<.0001
                assert abs(span(design,"Rear bush")-12)<.0001
            check = child.edit("check_assembly")
            assert check["complete"] and check["passed"],check
            revised = s.edit("check_assembly",limit=5)
            assert revised["complete"] and revised["passed"] and revised["scopePairCount"] == len(model["bodies"])*(len(model["bodies"])-1)//2, revised
            print("Rechecked",revised["scopePairCount"],"pairs with the wider bearings",flush=True)
            if args.drawings:
                issue = folder/"Revised.maccadproject"
                package = s.edit("project",action="issue",branch="Wider bearings",path=str(issue))["issue"]
                assert package == json.loads((issue/"Workshop"/"index.json").read_bytes())
                outputs = [issue/"Workshop"/x["name"] for x in package["files"]]
                assert len([f for f in outputs if f.name.endswith("parts.csv")]) == 2
                revised_pdf, = [f for f in outputs if f.name.endswith("assembly.pdf")]
                assert revised_pdf.read_bytes().startswith(b"%PDF-")
                shutil.copy2(revised_pdf,args.drawings/"grinder-revised.pdf")
                print("Issued revised drawing and two parts lists",flush=True)
            child.save()
            s.save()
            print("Bearing edit refreshed the cartridge",flush=True)
