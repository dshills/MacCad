#!/usr/bin/env python3
"""Exercise every Stradivari station on a disposable copy through MacCad MCP."""
import argparse
import json
import shutil
from math import cos, sin, isclose
from pathlib import Path

from maccad_mcp import DocSession, EXAMPLES, formula, temp_client
from stradivari import MODEL


def verify(app, source, output, views, drawings):
    output.mkdir(exist_ok=True)
    data = json.loads((source / "manifest.json").read_text())
    with temp_client(app, name="stradivari", isolate_home=True) as (client, folder), \
            DocSession.open_copy(client,source,folder) as s:
        print("Opened",s.opened["activeBodyCount"],str(s.opened.get("rebuildIssues"))[:310])
        assert s.opened["activeBodyCount"] == len(data["bodies"]) and not s.opened["rebuildIssues"]
        for view in data["savedCameraViews"][:views]:
            s.call("saved_view",action="recall",viewID=view["id"])
            s.call("export_image", subject="studio",resolution="hd",overwrite=True,path=str(output/(view["name"]+".png")))
            print(view["name"])
        if drawings:
            layout = dict(title="Stradivari 24", number="ATC-292", organization="MacCad", axis="y", stationMM=65,
                          additionalSections=[dict(id="C", axis="x", stationMM=285),
                                              dict(id="E", axis="z", stationMM=417)])
            plan = s.edit("assembly_drawing",action="save",layout=layout)
            assert not plan["issues"], plan["issues"]
            print("Assembly layout",plan["sheets"])
            s.save()
            shutil.copytree(s.path,output/MODEL)
            report = s.edit("assembly_drawing",action="export",path=str(output/"292-stradivari.pdf"))
            print("Drawing",report["sheets"],len(report["sections"]))
            assert len(report["sections"]) == 3 and not report["issues"]
        rig = data["compoundMotion"]["joints"]
        for j in rig:
            if j.get("parent") is None:
                j.pop("parent",None)
        tools = [j["bodies"][0] for j in rig if "pickup" in j]
        assert len(tools) == 24
        assert s.edit("compound_motion",action="save",joints=rig,preview=True)["preview"]
        def pose(phase, steer):
            info = s.edit("compound_motion",action="show",angleDegrees=phase,steeringDegrees=steer,detail=True)
            return {t["body"]:t["transform"] for t in info["transforms"]}
        for i, tool in enumerate(tools):
            steer = -15*i if i<=12 else (24-i)*15
            t = pose(60,steer)
            for j, other in enumerate(tools):
                assert t[other]["translation"][2] == (-200 if i==j else 0), (i,j)
            tr = pose(180,steer)[tool]
            angle = tr["rotation"][2]
            x,y,_ = next(j["pivot"] for j in rig if tool in j["bodies"])
            tx,ty,tz = tr["translation"]
            assert abs(tx+x*cos(angle)-y*sin(angle)-285)<1e-5 and abs(ty+x*sin(angle)+y*cos(angle)-65)<1e-5 and tz==0
        for phase,z in [(0,0),(20,0),(40,-100),(90,-200),(120,-200),(160,0),(240,-200),(300,-200),(360,0)]:
            t = pose(phase,0)[tools[0]]
            assert isclose(t["translation"][2],z)
        print("24 selected, 24 exchanged, two strokes and return checked")
        s.edit("compound_motion",action="close")
        plan = s.edit("project",action="regress",changes=[dict(parameter="gauge",formula=formula("42 mm"))])
        print("Gauge search",[(v["value"],v["passed"]) for v in plan["regression"]["trials"]])
        assert not plan["targetPassed"] and plan["ready"], str(plan)[:500]
        assert plan["regression"]["trials"][0]["passed"]
        assert max(t["value"] for t in plan["regression"]["trials"] if t["passed"]) == 40
        s.edit("project",action="cancel",proposalID=plan["proposalID"])
        plan = s.edit("project",action="regress",changes=[dict(parameter="gauge",formula=formula("39 mm"))])
        assert plan["targetPassed"] and plan["ready"]
        print("Modified bodies",plan["regression"]["trials"][1]["changedBodies"])
        assert plan["regression"]["trials"][1]["changedBodies"] >= 99
        s.edit("project",action="apply",proposalID=plan["proposalID"])
        s.reopen(compact=True)
        assert s.opened["activeBodyCount"] == len(data["bodies"]) and not s.opened["rebuildIssues"]
        print("Regenerated at 39 mm")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app")
    parser.add_argument("output",type=Path)
    parser.add_argument("--model",type=Path,default=EXAMPLES / MODEL)
    parser.add_argument("--views",type=int,default=0)
    parser.add_argument("--drawings",action="store_true")
    args = parser.parse_args()
    verify(args.app, args.model.resolve(), args.output.resolve(),args.views,args.drawings)
