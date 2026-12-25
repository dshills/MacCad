#!/usr/bin/env python3
"""Verify selective checkpoint opening, a bounded repair, and shared arrays through stdio MCP."""
import sys

from maccad_mcp import DocSession, expect_error, find_example, formula, temp_client


def check_linked(client, folder):
    path = folder/"Plate.maccadproject"
    with DocSession.open_copy(client,find_example("233"),folder) as plate, \
            DocSession.open_copy(client,find_example("234"),folder) as adapter:
        source = plate.manifest()["documentId"]
        adapter.edit("project",action="checkpoint",path=str(path),branch="pin fit")
    open_args = dict(path=str(path),mode="lightweight",designIDs=[source])
    result = client.call("open_project",**open_args)
    assert not result["deferred"] and len(result["members"]) == 2
    root = next(m for m in result["members"] if m["document"] == result["document"])
    s = DocSession(client,dict(id=root["document"],revision=root["revision"]))
    change = dict(designID=source,parameter="pitch_diameter_1",formula=formula("76 mm"))
    for n in [-1,9]:
        expect_error(lambda: s.edit("project",action="regress",changes=[change],refinements=n))
    plan = s.edit("project",action="regress",changes=[change],images=True)
    assert not plan["targetPassed"] and plan["ready"]
    trials = plan["regression"]["trials"]
    assert trials[0]["passed"] and not trials[1]["passed"] and len(trials[1]["issues"]) == 2
    assert len(plan["members"]) == 2 and all(m["changed"] for m in plan["members"])
    print("Linked proposal",plan["changes"],[(v["value"],v["passed"]) for v in trials])
    applied = s.edit("project",action="apply",proposalID=plan["proposalID"])
    assert applied["applied"] and all(m["revision"] > next(x["revision"] for x in result["members"]
             if x["designID"] == m["designID"]) for m in applied["members"])
    for m in applied["members"]:
        doc = DocSession(client,dict(id=m["document"],revision=m["revision"]))
        doc.save(folder / ("edited-" + m["designID"] + ".maccad"))
        doc.close()


def check_rotary(client, folder):
    with DocSession.open_copy(client,find_example("01"),folder) as s:
        body = s.manifest()["bodies"][0]["id"]
        s.edit("set_procurement", firstMember=body, procurement=dict(code="PLATE", source="buy", unitPrice=12.50))
        grid = dict(bodies=[body], name="Plate", columns=6, rows=1, columnMM=0, rowMM=0, centerMM=[-120,0,0])
        plan = s.edit("project",action="array",grid=grid)
        assert plan["ready"]
        s.edit("project",action="apply",proposalID=plan["proposalID"])
        s.reopen(compact=True)
        preview = s.edit("project",action="regress",changes=[dict(parameter="plate_thickness",formula=formula("12 mm"))])
        assert preview["targetPassed"] and preview["regression"]["trials"][-1]["changedBodies"] == 6
        s.edit("project",action="apply",proposalID=preview["proposalID"])
        s.reopen(compact=True)
        costs = s.edit("project",action="performance")["display"]
        assert costs["components"] == 6 and costs["sharedOccurrences"] == 5
        array_path = s.path
        print("Six placed plates rebuilt from one resized source")

    with DocSession.new(client) as destination:
        def positions(response):
            return sorted(tuple(round(x, 6) for x in body["minimumMM"]) for body in response["insertedBodies"])

        preview = destination.edit("insert_reusable_part", path=str(array_path), preview=True)
        applied = destination.edit("insert_reusable_part", path=str(array_path))
        assert len(set(positions(applied))) == 6 and positions(applied) == positions(preview)
        destination.undo()
        assert not destination.manifest()["bodies"]
        destination.redo()
        destination.reopen(folder / "Reused.maccad", compact=True)
        display = destination.edit("project", action="performance")["display"]
        assert display["sharedOccurrences"] == 5
        order = destination.call("procurement")
        assert order["complete"] and order["unassignedQuantity"] == 0
        assert order["rows"][0]["quantity"] == 6 and order["pricedSubtotalUSD"] == 75
        print("Reused six rotary stations, five shared occurrences, $75 order after Undo, Redo and reopen")


if __name__ == "__main__":
    with temp_client(sys.argv[1],name="regression",isolate_home=True) as (client,root):
        tools = client.request("tools/list")["result"]["tools"]
        print("MCP tools",len(tools))
        check_linked(client,root)
        check_rotary(client,root)
