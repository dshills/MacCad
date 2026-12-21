#!/usr/bin/env python3
"""Check a disposable clock through MacCad's MCP server. Optionally render saved views."""
import argparse
import json
import math
from pathlib import Path
import shutil

from breguet import MODEL
from maccad_mcp import DEFAULT_APP, DocSession, EXAMPLES, check_joint_rotation, near, temp_client


def verify(s, model, out, folder, views):
    bodies = {b["name"]:b["id"] for b in model["bodies"]}
    assert len(bodies) == len(model["bodies"]) == s.opened["activeBodyCount"] and not s.opened["rebuildIssues"]
    print(len(bodies), "bodies,", s.opened["featureCount"], "features", flush=True)
    def render(name):
        if out:
            path = folder / (name+".png")
            s.call("export_image", subject="studio", resolution="hd", path=str(path))
            shutil.copy2(path, out / path.name)

    def recall(view):
        s.call("saved_view", action="recall", viewID=view["id"])

    if out:
        out.mkdir(exist_ok=True, parents=True)
        for view in model["savedCameraViews"]:
            if not views or view["name"] in views:
                recall(view)
                render(view["name"])
    recall(model["savedCameraViews"][0])

    # Cross-check the nominal report against the solid kernel at rest and
    # the actual playhead below. A static gap alone cannot prove a mesh.
    def inspect(*pair):
        previous=s.revision
        args={"gearIDs":[bodies[name] for name in pair]} if pair else {}
        report=s.edit("compound_motion",action="checkGears",**args)["gearCheck"]
        assert previous==s.revision
        return report

    report=inspect()
    assert len(report["pairs"])==7 and not report["skipped"] and not report["unpaired"], report
    for row in report["pairs"]:
        assert not row["issues"],row
        fit=s.call("measure",kind="clearance",body=row["first"],otherBody=row["second"])
        near(fit["overlapMM3"],0)
        assert fit["distanceMM"]>0,fit
    rate=1
    for a,b,distance in [("Centre wheel","Third pinion",45),("Third wheel","Fourth pinion",50),
                         ("Fourth wheel","Reversing pinion",30),("Reversing pinion","Carriage pinion",15)]:
        row,=inspect(a,b)["pairs"]
        near(row["centerMM"],distance)
        near(row["faceOverlapMM"],3.6)
        near(row["actualRatio"],row["expectedRatio"])
        rate*=row["actualRatio"]
    near(rate,60)
    print("Seven gear pairs checked at rest. The carriage turns 60 times per minute-hand turn.", flush=True)

    # Check motion from actual composed world transforms including the
    # oscillating balance and Earth’s satellite on their moving parents.
    def pose(angle, moon=0, sky=0):
        state=s.edit("compound_motion", action="show", angleDegrees=angle, steeringDegrees=moon,
                     pitchDegrees=sky, detail=True)
        assert state["movingBodies"] == len(state["transforms"])
        return {x["body"]:x["transform"]["rotation"] for x in state["transforms"]}

    for angle in (15, 90, 360, -45):
        rotations=pose(angle)
        for name,ratio in [("Centre wheel",1/60),("Third pinion",-1/12),("Fourth pinion",1/3),
                           ("Reversing pinion",-1),("Carriage pinion",1),("Hour shaft",1/720),
                           ("Minute shaft",1/60),("Second pointer",1),("Ratchet",-.5),("Moon 1",1/8)]:
            check_joint_rotation(rotations[bodies[name]],(0,1,0),angle*ratio)
        check_joint_rotation(rotations[bodies["Balance wheel"]],(0,1,0),angle+112*math.sin(math.radians(6*angle)))
        check_joint_rotation(rotations[bodies["Satellite"]],(0,0,1),angle*(.25+2.72))
        assert bodies["Rear crystal"] not in rotations
    rotations=pose(0,90,20)
    check_joint_rotation(rotations[bodies["Moon 1"]],(0,1,0),90)
    check_joint_rotation(rotations[bodies["Earth"]],(0,0,1),20)
    check_joint_rotation(rotations[bodies["Minute shaft"]],(0,1,0),0)
    render("Lunar eclipse")
    s.edit("compound_motion",action="close")
    print(len(rotations), "animated bodies. Hands, train, winding, balance, lunar and orbital motion verified.",flush=True)

    joints=s.edit("compound_motion",action="inspect")["joints"]
    next(j for j in joints if j["name"]=="Reverser")["ratios"][0]=1
    s.edit("compound_motion",action="save",joints=joints)
    broken=inspect()
    assert sum(bool(row["issues"]) for row in broken["pairs"])==2
    s.undo()
    assert inspect()==report
    print("Reversed idler diagnosed on both sides. Undo restored the train.",flush=True)

    def heights():
        return {b["id"]: b["maximumMM"][2] for b in s.model()["document"]["bodies"]}
    before=heights()
    configs=s.call("list_configurations")["configurations"]
    assert [v["name"] for v in configs] == ["Versailles","Observatoire"]
    s.run("preview_configuration", configurationID=configs[1]["id"], timeout=240)
    assert not s.reopen(compact=True)["rebuildIssues"]
    after=heights()
    for name in ("Sun","Mars","Earth","Satellite","Mercury","Venus"):
        near(after[bodies[name]]-before[bodies[name]],22)
    for name in ("Earth arm","Chapter ring 5","Plinth step 2"):
        near(after[bodies[name]],before[bodies[name]])
    changed=json.loads((s.path/"manifest.json").read_bytes())
    assert next(b for b in changed["bodies"] if b["name"]=="Plinth step 2")["appearance"]=="mahogany"
    assert next(p for p in changed["parameters"] if p["name"]=="wheel_spokes")["formula"]["text"]=="7"
    recall(model["savedCameraViews"][0])
    render("Observatoire")
    print("Observatoire raised six globes 22 mm, retained the arm heights and survived save/reopen.")


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable",nargs="?",default=DEFAULT_APP)
    parser.add_argument("--model",type=Path,default=EXAMPLES / MODEL)
    parser.add_argument("--renders",type=Path)
    parser.add_argument("--views",nargs="+")
    args=parser.parse_args()
    manifest=(args.model/"manifest.json").read_bytes()
    with temp_client(args.executable,name="Breguet",isolate_home=True) as (client,folder):
        with DocSession.open_copy(client,args.model,folder) as doc:
            verify(doc,json.loads(manifest),args.renders,folder,args.views)
    assert (args.model/"manifest.json").read_bytes()==manifest
