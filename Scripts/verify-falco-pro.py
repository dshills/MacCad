#!/usr/bin/env python3
"""MOD-111…116. Verify linked work, native shop sheets and reversible fits on disposable copies."""
import argparse
from copy import deepcopy
from pathlib import Path

from falco_pro import MODEL, setups
from maccad_mcp import DEFAULT_APP, EXAMPLES, DocSession, temp_client, near, param, decode_png


def catalog(client):
    with DocSession.new(client) as doc:
        for code in ("FP8","FS8","OR8","RC8"):
            plan=doc.edit("insert_mechanical_part",code=code,part="detailed",centerMM=[3,4,5],
                          axis="z",prefix="test",dimensions={},preview=True)
            ready=doc.wait_plan(plan)
            assert len(ready["bodies"])==1
            doc.cancel(ready)
            print(code,"ready")


def check(doc,out):
    assert not doc.opened["rebuildIssues"],doc.opened["rebuildIssues"]
    m=doc.manifest()
    ids={b["name"]:b["id"] for b in m["bodies"]}
    print(doc.opened["activeBodyCount"],"active bodies")
    rev=doc.revision
    focus=[b for k,b in ids.items() if k.endswith(("FP8 pin","sleeve","carrier","RC8 clip","FS8 spacer 1","FS8 spacer 2"))
           or "motor screw" in k or "skid screw" in k]
    report=doc.edit("check_assembly",bodyIDs=focus,limit=8)
    print(report["scopePairCount"],"pairs",[(o['names'],o['volumeMM3']) for o in report["overlaps"]])
    assert report["passed"]
    def motion(**args):
        return doc.edit("compound_motion",action="checkRotors",**args)
    sweep=motion(clearanceMM=2,endSteeringDegrees=90)["rotorCheck"]
    assert sweep["current"]["clear"] and sweep["sweep"]["status"]=="limit"
    for steer in range(0,91,15):
        parked=motion(steeringDegrees=steer,angleDegrees=0,checkSolids=True)["parked"]
        assert parked["passed"] and parked["complete"]
    print("7 parked rotor positions clear. Spinning boundary",sweep["sweep"]["clearThroughDegrees"])
    limits=[dict(pin=ids[k+" FP8 pin"],sleeve=ids[k+" sleeve"],pinToleranceMM=.01,boreToleranceMM=.01,
                 minimumEngagementMM=11,maximumPlayMM=.06,positionMM=.01)
            for k in ("Port fore","Port aft","Starboard fore","Starboard aft")]
    def review(**params):
        variation=dict(variation=[dict(name=k,value=v) for k,v in params.items()]) if params else {}
        return doc.edit("manufacturing_checks",action="review",process="cnc",fitOnly=True,fits=limits,**variation)
    initial=review()
    assert initial["acceptable"],initial
    for f in initial["fits"]:
        near(f["minimumRadialMM"],.01)
        near(f["maximumRadialMM"],.05)
        near(f["engagementMM"],11.9)
    trial=review(sleeve_bore=8.02)
    assert not trial["acceptable"] and len(trial["impact"])==4
    for f in trial["fits"]:
        near(f["minimumRadialMM"],-.01)
        near(f["suggestedBoreMM"],8.06)
    change=review(pin_diameter=8.01)
    assert not change["acceptable"] and change["designIssues"][0]["code"]=="designDiameter",change
    target=next(i for i in change["impact"] if i["body"]==limits[0]["pin"])
    assert target["shopDrawing"] and target["checkHolding"] and target["assemblyDrawing"]
    assert "Vettore · Finish journal" in target["operations"]
    print("Binding predicted. Changed pin flagged",target)
    pin,spacer,seat,socket=setups(ids)
    for setup in (pin,spacer,seat,socket):
        result=doc.edit("factory",action="study",setup=setup)
        print(setup["operations"][0]["name"],result["acceptable"],result["study"]["issues"])
        assert result["acceptable"],result["study"]["readings"]
    bad=deepcopy(spacer)
    bad["blank"]["minimumWallMM"]=3
    failure=doc.edit("factory",action="study",setup=bad)
    assert not failure["acceptable"] and failure["study"]["issues"][0]["code"]=="thinWall"
    contacts=doc.edit("factory",action="stockContacts",selected=[limits[0]["sleeve"]],
                      **{"from":0,"to":8,"samples":5})["stockContacts"]
    assert contacts["poses"]==5 and contacts["hits"][0]["overlapMM3"]>0
    assert all(h["seconds"]<3 for h in contacts["hits"]),contacts
    print("Stock contacts",contacts)
    assert target["inspection"]==["Pivot FP8 pin"]
    for definition in m["manufacturingDefinitions"]:
        rims=doc.edit("precision",body=definition["bodyID"])["rims"]
        assert any(r["id"]==definition["rim"] for r in rims)
        doc.edit("manufacturing_definition",action="inspect",definitionID=definition["id"])
    def solve(force):
        return doc.edit("structural",body=ids["Port fore carrier"],axis="x",fixed="max",
                        forceN=[0,0,-force],divisions=16,element="tetra4",material="aluminum")
    nominal=solve(4)
    increased=solve(5.2)
    near(increased["maxDisplacementMM"]/nominal["maxDisplacementMM"],1.3)
    print("Carrier screening, 4 N and 5.2 N",nominal["maxDisplacementMM"],increased["maxDisplacementMM"])
    if out:
        out.mkdir(parents=True,exist_ok=True)
        for v in m["savedCameraViews"]:
            if v["name"] in ("Falco Pro","Pivot","Stabilizer","Flight deck","Motor service","Service"):
                doc.call("saved_view",action="recall",viewID=v["id"])
                doc.call("export_image",subject="studio",resolution="hd",
                         path=str(out/(v["name"].replace(" ","")+".png")),overwrite=True)
        for k in ("FP8 pin","carrier","sleeve","FS8 spacer 1"):
            pdf=out/(k+".pdf")
            doc.edit("shop_drawing",action="export",body=ids["Port fore "+k],path=str(pdf),overwrite=True)
            assert pdf.read_bytes().startswith(b"%PDF")
        doc.edit("assembly_drawing",action="export",path=str(out/"assembly.pdf"),overwrite=True)
    assert doc.revision==rev
    # Review a planned correction at the same source revision as the failure.
    # set_parameters replaces the whole table, including blade and pin.

    doc.edit("set_parameters",parameters=[param("blade_radius",96),param("pin_diameter",8),param("sleeve_bore",8.02)])
    assert not review()["acceptable"]
    correction=review(sleeve_bore=trial["fits"][0]["suggestedBoreMM"])
    assert correction["acceptable"] and len(correction["impact"])==4
    doc.edit("set_parameters",parameters=[param("blade_radius",96),param("pin_diameter",8),param("sleeve_bore",8.06)])
    assert review()["acceptable"]
    assert not doc.reopen(compact=True)["rebuildIssues"]
    assert review()["acceptable"]
    print("Correction verified after save and reopen.")
    return (pin,spacer,seat,socket)


def machines(client,tmp,programs,out):
    """Repeat the material/probe operations on machine copies, without reusing
    unrelated motion, fixture contacts or Falco's CAD endpoint checks."""
    pin,spacer,seat,socket=programs
    jobs=[(353,"Barrel blank",[-180,-380,780],[1,0,0],[0,0,1],[("fp8",pin)]),
          (339,"Billet",[219,0,0],[1,0,0],[0,0,1],[("fs8",spacer)]),
          (294,"Forging 1",[735,65,169],[0,0,1],[1,0,0],[("seat",seat),("socket",socket)])]
    for number,name,origin,axis,radial,passes in jobs:
        path=next(EXAMPLES.glob(f"{number} *.maccad"))
        with DocSession.open_copy(client,path,tmp) as doc:
            assert not doc.opened["rebuildIssues"]
            body=next(b["id"] for b in doc.manifest()["bodies"] if b["name"]==name)
            for label,program in passes:
                job=deepcopy(program)
                job.update(body=body,origin=origin,axis=axis,radial=radial)
                for op in job["operations"]:
                    op.pop("verifyEndDiameter",None)
                doc.edit("factory",action="save",setup=job)
                result=doc.edit("factory",action="study")
                assert result["acceptable"],result["study"]
                stock=doc.edit("factory",action="seek",seconds=result["duration"])
                near(stock["remainingMM3"],result["study"]["remainingMM3"])
                assert stock["removedMM3"]>0
                stl=(out or tmp)/f"{label}.stl"
                doc.edit("factory",action="export",path=str(stl),overwrite=True)
                assert stl.stat().st_size>84
                doc.edit("factory",action="close")
                print(number,label,round(stock["remainingMM3"],4),"cubic mm")
            doc.save()



if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app",type=Path,default=DEFAULT_APP)
    parser.add_argument("--model",type=Path,default=EXAMPLES/MODEL)
    parser.add_argument("--output",type=Path)
    args=parser.parse_args()
    with temp_client(args.app,name="Falco Pro",isolate_home=True) as (client,tmp):
        decode_png(client.call_with_content('examples',action='read',example=355,image=True),strict=True)
        catalog(client)
        with DocSession.open_copy(client,args.model.resolve(),tmp) as doc:
            out=args.output.resolve() if args.output else None
            programs=check(doc,out)
        machines(client,tmp,programs,out)
