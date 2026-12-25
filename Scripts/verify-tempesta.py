#!/usr/bin/env python3
"""Run the Tempesta exercises on an editable copy through native MacCad MCP."""
import argparse
import json
import math
from pathlib import Path
from maccad_mcp import DEFAULT_APP, DocSession, EXAMPLES, expect_error, near, param, temp_client
from tempesta import MODEL, PARAMS, RAKE, FRONT, PIVOT, add


def travel(doc):
    # MOD-143. Use the joint names, not incidental positions in the joint array.
    info = doc.edit("compound_motion", action="inspect")
    joints = {j["name"]:i for i,j in enumerate(info["joints"])}
    def sweep(a, b, **kw):
        return doc.edit("compound_motion",action="checkTravel",mountA=a,mountB=b,**kw)["travel"]
    def mount(name, point):
        return dict(joint=joints[name],pointMM=point)
    yoke = mount("Steering",add(FRONT,RAKE,480))
    fork = mount("Fork compression",FRONT)
    for steering,lean in [(0,0),(10,-24)]:
        report = sweep(yoke,fork,steeringDegrees=steering,pitchDegrees=lean,minMM=432,maxMM=480)
        assert report["passed"] and len(report["samples"])==73
        near(report["shortest"]["angleDegrees"],90)
        near(report["strokeMM"],48)
        near(report["shortest"]["distanceMM"],432)
    tight = sweep(yoke,fork,minMM=440)
    assert not tight["passed"] and tight["firstOutside"]["angleDegrees"]<90
    expect_error(lambda: sweep(yoke,yoke))
    expect_error(lambda: sweep(yoke,fork,travelSteps=361))
    top = (-143,0,749)
    bottom = (-315,0,450)
    shock = sweep(mount("Chassis lean",top),mount("Swingarm",bottom))
    theta = math.radians(4.5)
    x,y,z = (p-q for p,q in zip(bottom,PIVOT))
    end = add(PIVOT,(x*math.cos(theta)+z*math.sin(theta),y,z*math.cos(theta)-x*math.sin(theta)))
    near(shock["shortest"]["angleDegrees"],145)
    near(shock["strokeMM"],math.dist(top,bottom)-math.dist(top,end))
    state = doc.edit("compound_motion",action="show",angleDegrees=145,detail=True)
    assert len(state["transforms"])==state["movingBodies"]>500
    doc.edit("compound_motion",action="show",angleDegrees=90,pitchDegrees=-22,steeringDegrees=3)
    doc.edit("compound_motion",action="close")
    print("Fork stroke 48 mm, first short at",tight["firstOutside"],"rear shock stroke",shock["strokeMM"])


def fair(doc,feature):
    # MOD-141. The crown is driven on selected Z coordinates by tank_rise.
    def surface(**options):
        return doc.edit("surface",featureID=feature,**options)
    base = surface()["design"]["cage"]["poles"]
    revision = doc.revision
    assert len(base)==49
    op = dict(hold="G1",direction="both",iterations=8,maxDeviationMM=.5)
    preview = surface(fair=op,preview=True)
    report = preview["fairing"]
    print("Tank crown",report)
    assert report["movedPoles"]>0 and report["afterRMSPerMM"]<report["beforeRMSPerMM"]
    assert report["maxPoleMoveMM"]<=.500001 and report["sampledDeviationMM"]<=.500001
    assert surface()["design"]["cage"]["poles"]==base and revision==doc.revision
    applied = surface(fair=op,preview=False)["design"]["cage"]["poles"]
    assert applied==preview["design"]["cage"]["poles"] and applied!=base
    for i,(a,b) in enumerate(zip(base,applied)):
        if i//7 not in range(2,5) or i%7 not in range(2,5):
            assert a==b
        near(a[2],b[2])
    doc.undo()
    assert surface()["design"]["cage"]["poles"]==base
    doc.edit("set_parameters",parameters=[param(k,v) for k,v in dict(PARAMS,tank_rise=12).items()])
    changed = surface()["design"]["cage"]["poles"]
    near(changed[24][2]-base[24][2],12)
    doc.undo()
    assert surface()["design"]["cage"]["poles"]==base
    expect_error(lambda: surface(fair=dict(op,maxDeviationMM=-1),preview=True))


def hose(doc,feature):
    # MOD-142. An over-budget cut is advisory, and a preview must not change the saved stock.
    def route(**kw):
        return doc.edit("spatial_loft",featureID=feature,**kw)
    original = route()
    plan = original["linePlan"]
    print("Hose",plan["centerlineMM"],"cut",plan["cutMM"],"allowance left",plan["remainingMM"])
    assert plan["passed"] and "linePlanCSV" in original
    near(plan["cutMM"],math.ceil((plan["centerlineMM"]+25)/5)*5)
    short = dict(original["design"]["lineStock"],stockMM=plan["cutMM"]-5)
    for preview in (True,False):
        assert route()["linePlan"]==plan
        trial = route(lineStock=short,preview=preview)
        assert not trial["linePlan"]["passed"]
        near(trial["linePlan"]["remainingMM"],-5)
        near(trial["volumeMM3"],original["volumeMM3"])
    doc.reopen(compact=True)
    assert not route()["linePlan"]["passed"]
    route(lineStock=original["design"]["lineStock"],preview=False)
    assert route()["linePlan"]==plan


def verify(args):
    source = args.model/"manifest.json"
    raw = source.read_bytes()
    model = json.loads(raw)
    ids = {f["name"]:f["id"] for f in model["features"]}
    with temp_client(args.app,name="Tempesta",isolate_home=True,timeout=300) as (client,tmp):
        with DocSession.open_copy(client,args.model,tmp,compact=True) as doc:
            assert not doc.opened["rebuildIssues"],doc.opened["rebuildIssues"]
            count = len(doc.model()["document"]["bodies"])
            print(count,"active bodies",len(model["features"]),"features")
            travel(doc)
            fair(doc,ids["Tank crown"])
            hose(doc,ids["Front brake hose"])
            for name in ["Powertrain","Pit lane","Track"]:
                config = next(c for c in model["configurations"] if c["name"]==name)
                doc.run("preview_configuration",configurationID=config["id"],timeout=240)
                doc.reopen(compact=True)
                assert not doc.opened["rebuildIssues"],doc.opened["rebuildIssues"]
                size = len(doc.model()["document"]["bodies"])
                assert (size==count if name=="Track" else 0<size<count)
                print(name,size,"active bodies")
    assert source.read_bytes()==raw


if __name__=="__main__":
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument("app",nargs="?",type=Path,default=DEFAULT_APP)
    cli.add_argument("--model",type=Path,default=EXAMPLES/MODEL)
    verify(cli.parse_args())
