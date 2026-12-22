#!/usr/bin/env python3
"""MOD-90. Measure the folding rotor envelopes and edit all eight blade spans on a copy."""
import argparse
import math
from pathlib import Path
from falco import MODEL
from maccad_mcp import DEFAULT_APP, EXAMPLES, DocSession, temp_client, near, expect_error, param, check_joint_rotation


def verify(s, out):
    assert not s.opened["rebuildIssues"] and s.opened["activeBodyCount"]==379
    views={v["name"]:v["id"] for v in s.manifest()["savedCameraViews"]}
    def render(view, label=None):
        if out:
            if view!="Transit":s.call("saved_view",action="recall",viewID=views[view])
            s.call("export_image",subject="studio",resolution="uhd" if view=="Falco" else "hd",
                   path=str(out/((label or view)+".png")),overwrite=True)
    def drive(action,**kw):
        return s.edit("compound_motion",action=action,**kw)
    def check(**kw):
        return drive("checkRotors",clearanceMM=2,**kw)["rotorCheck"]

    rev=s.revision
    joints=drive("inspect")["joints"]
    report=check(endSteeringDegrees=90)
    reading=report["current"]
    sweep=report["sweep"]
    print("Home",reading["pairs"][0],"uniform margin",reading["extraRadiusMM"])
    print("Sweep",sweep["status"],sweep["clearThroughDegrees"],sweep["limitingPose"]["steerDegrees"])
    assert len(reading["pairs"])==6 and reading["clear"] and sweep["status"]=="limit"
    assert sweep["intervalDegrees"] <= .001
    assert check(endSteeringDegrees=sweep["clearThroughDegrees"])["sweep"]["status"]=="clear"
    assert not check(steeringDegrees=sweep["limitingPose"]["steerDegrees"])["current"]["clear"]
    assert check(growthMM=10)["current"]["clear"]
    assert not check(growthMM=12)["current"]["clear"]
    assert len(check(rotorIndices=[4,6])["current"]["pairs"])==1
    for kwargs in [dict(rotorIndices=[0,2]),dict(rotorIndices=[4,4]),dict(growthMM=-1),dict(endSteeringDegrees=181)]:
        expect_error(lambda:check(**kwargs))
    expect_error(lambda:drive("show",growthMM=2))
    for steer in range(0,91,15):
        parked=drive("checkRotors",steeringDegrees=steer,angleDegrees=0,checkSolids=True)["parked"]
        assert parked["passed"] and parked["complete"],parked
    collision=drive("checkRotors",steeringDegrees=90,angleDegrees=20,checkSolids=True)["parked"]
    assert collision["complete"] and not collision["passed"] and collision["overlapCount"]==2
    assert all(o["volumeMM3"]>0 for o in collision["overlaps"])
    expect_error(lambda:drive("checkRotors",growthMM=2,checkSolids=True))
    expect_error(lambda:drive("checkRotors",angleDegrees=30))
    print("Seven parked folds passed. Detected both contacts with a 20 degree drive offset.")
    assert s.revision==rev and not drive("inspect")["active"]
    for view in ("Falco","Optics","Horizon","Outrunner","Plan","Service"):
        render(view)
    if out:s.call("saved_view",action="recall",viewID=views["Transit"])
    for angle,steer,pitch in [(37,0,-20),(0,90,0),(120,45,25)]:
        state=drive("show",angleDegrees=angle,steeringDegrees=steer,pitchDegrees=pitch,detail=True)
        transforms={row["body"]:row["transform"] for row in state["transforms"]}
        reading=check()["current"]
        for disc in reading["discs"]:
            rotor=joints[disc["joint"]]
            transform=transforms[rotor["bodies"][0]]
            x,y,_=rotor["pivot"]
            a=transform["rotation"][2]
            t=transform["translation"]
            near(x*math.cos(a)-y*math.sin(a)+t[0],disc["centerMM"][0])
            near(x*math.sin(a)+y*math.cos(a)+t[1],disc["centerMM"][1])
        outer=transforms[joints[0]["bodies"][0]]
        check_joint_rotation(outer["rotation"],(1,0,0),12*math.sin(math.radians(angle)))
        correction=transforms[joints[1]["bodies"][0]]
        check_joint_rotation(correction["rotation"],(1,0,0),0)
        camera=transforms[joints[2]["bodies"][0]]
        check_joint_rotation(camera["rotation"],(1,0,0),-pitch)
        if steer==90:render("Transit")
    drive("close")
    assert s.revision==rev
    print("Four shafts agree with the native hinge transforms. Camera pitch and inspection verified.")
    s.edit("set_parameters",parameters=[param("blade_radius",108)])
    altered=check()["current"]
    assert not altered["clear"]
    assert all(108 < d["radiusMM"] < 109 for d in altered["discs"])
    print("108 mm",altered["pairs"][0])
    s.undo()
    assert check()["current"]["clear"]
    for config in s.call("list_configurations")["configurations"]:
        if config["name"]=="Glacier":continue
        s.run("preview_configuration",configurationID=config["id"])
        assert not s.reopen(compact=True)["rebuildIssues"]
        radius={"Carbon":100,"Corsa":90}[config["name"]]
        for d in check()["current"]["discs"]:
            assert radius < d["radiusMM"] < radius+1
        render("Falco",config["name"])
    print("Linked span, undo, finishes and reopen passed.")


if __name__=="__main__":
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument("app",nargs="?",default=DEFAULT_APP)
    cli.add_argument("--model",type=Path,default=EXAMPLES/MODEL)
    cli.add_argument("--renders",type=Path)
    args=cli.parse_args()
    if args.renders:args.renders=args.renders.resolve();args.renders.mkdir(parents=True,exist_ok=True)
    with temp_client(args.app,"--mcp-tools","motion",name="Falco",isolate_home=True,timeout=180) as (client,tmp):
        with DocSession.open_copy(client,args.model,tmp) as doc:
            verify(doc,args.renders)
