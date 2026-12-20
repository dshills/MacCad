#!/usr/bin/env python3
"""Exercise local project transactions on disposable Imperial source and parent packages."""
from pathlib import Path
import json
import math
import shutil
import sys
from maccad_mcp import DocSession, EXAMPLES, temp_client, expect_error, formula


def verify(client, root):
    with DocSession.open_copy(client, EXAMPLES / "01 First Plate.maccad", root) as plate:
        body = plate.manifest()["bodies"][0]["id"]
        plate.edit("shop_drawing", body=body, action="saveLayout")
        plate.save()
        folder = root / "Shop.maccadproject"
        files = plate.edit("project",action="issue",branch="Rev A",path=str(folder))["issue"]["files"]
        assert {Path(item["name"]).suffix for item in files} == {".csv",".pdf",".dxf"}
        for item in files:
            data = (folder/"Workshop"/item["name"]).read_bytes()
            if item["name"].endswith(".pdf"): assert data.startswith(b"%PDF-")
            if item["name"].endswith(".dxf"): assert b"ENTITIES" in data
        print("Parts list, saved drawing and DXF issued together.",flush=True)
    checkpoint = root / "Original.maccadproject"
    revised = root / "Six stations.maccadproject"
    with DocSession.open_copy(client, EXAMPLES / "245 Imperial Turret.maccad", root) as turret:
        def project(action, **kw):
            return turret.edit("project", action=action, **kw)

        def caps():
            data = turret.model()
            ids = {b["id"] for b in data["manifest"]["bodies"] if b["name"] == "Cartridge · cap screw"}
            return {b["id"]: b["maximumMM"][2] for b in data["document"]["bodies"] if b["id"] in ids}

        expect_error(lambda: project("inspect"), "Open linked design")
        with DocSession.open_copy(client, EXAMPLES / "246 Imperial Cartridge.maccad", root) as source:
            original = caps()
            assert len(original) == 6
            nodes = project("inspect")["members"]
            assert len(nodes) == 2 and nodes[0]["whereUsed"] == [nodes[1]["designID"]]
            assert len(nodes[1]["occurrences"]) == 6
            project("checkpoint", branch="baseline", path=str(checkpoint))
            expect_error(lambda: project("checkpoint", path=str(checkpoint)), "new project path")

            def edit(text):
                return dict(parameter="cap_height", formula=formula(text))

            def apply(p):
                assert p["ready"], p.get("issues")
                result = project("apply", proposalID=p["proposalID"])
                source.model()
                assert result["applied"]
                assert all(item["status"] == "current" for item in turret.call("list_assembly_links")["items"])

            axes = [dict(designID=nodes[0]["designID"],parameter=name,formulas=list(map(formula,values)))
                    for name,values in [("stop_gap",["0.45 mm","0.5 mm"]),("cap_height",["7.6 mm","8.6 mm"])]]
            grid = project("optimize",axes=axes,objective="fewestChanges")
            assert len(grid["ranking"]) == 4 and grid["ready"] and len(grid["changes"]) == 2, grid.get("ranking")
            assert grid["ranking"][0]["score"] == grid["ranking"][0]["changedRootBodies"]
            assert caps() == original
            project("cancel",proposalID=grid["proposalID"])
            expect_error(lambda: project("optimize",axes=axes+axes), "just one axis")
            print("Ranked four independent parameter combinations, rejected duplicate axes.",flush=True)
            choices = [dict(name=text, changes=[edit(text)]) for text in ("8.6 mm", "7.6 mm", "unknown_height")]
            plan = project("rank", alternatives=choices, images=True)
            assert plan["selected"] == "7.6 mm" and not plan["ranking"][-1]["ready"], plan["ranking"]
            assert all(len(i["images"]) == 2 for i in plan["members"])
            report = project("material",proposalID=plan["proposalID"],designID=nodes[-1]["designID"],
                             body=next(iter(original)),images=True)
            assert report["addedMM3"] > 0 and abs(report["addedMM3"]-report["netChangeMM3"]) < 1e-6
            assert report["removedMM3"] < 1e-6 and "imageUnavailable" not in report
            assert caps() == original
            assert all(row["delta"]["complete"] and row["delta"]["parts"] for row in plan["members"])
            assert nodes[0]["allConsumers"] == [nodes[-1]["designID"]]
            print("Ranked two designs and isolated invalid formula. Captured before and after.", flush=True)
            apply(plan)
            raised = caps()
            assert all(math.isclose(raised[k]-z, 2, abs_tol=1e-5) for k,z in original.items())
            project("checkpoint", path=str(revised), branch="tall")
            issued = root / "Issue.maccadproject"
            review = project("issue", path=str(issued), branch="Rev B")["issue"]
            contents = json.loads((issued/"Workshop"/"index.json").read_bytes())
            assert contents == review and len([f for f in contents["files"] if f["name"].endswith("parts.csv")]) == 2
            for output in contents["files"]:
                assert (issued/"Workshop"/output["name"]).stat().st_size == output["bytes"] > 0
            expect_error(lambda: project("issue",path=str(issued)), "new .maccadproject")
            revisions = project("history",folder=str(root),designID=nodes[0]["designID"])["history"]
            assert len(revisions) == 3 and any(r["issued"] for r in revisions)
            assert all(len(r["usedBy"]) == 1 for r in revisions)
            old = project("adopt",designID=nodes[0]["designID"],path=str(checkpoint))
            assert old["ready"] and all(r["changed"] for r in old["members"])
            assert caps() == raised
            apply(old)
            assert caps() == original
            apply(project("rollback"))
            assert caps() == raised
            apply(project("adopt",designID=nodes[0]["designID"],path=str(checkpoint)))
            assert caps() == original
            apply(project("restore", path=str(revised)))
            assert caps() == raised
            project("cancel", proposalID=project("restore", path=str(checkpoint))["proposalID"])
            assert caps() == raised
            print("Propagated +2 mm to six occurrences, rolled back and restored.", flush=True)
            stale = project("preview", changes=[edit("8.6 mm")])
            source.undo()
            expect_error(lambda: project("apply", proposalID=stale["proposalID"]), "changed")
            assert caps() == raised
            source.save()
            turret.save()
    broken = root / "Damaged.maccadproject"
    shutil.copytree(revised, broken)
    metadata = broken / "project.json"
    contents = json.loads(metadata.read_bytes())
    contents["members"][0]["revision"] += 1
    metadata.write_text(json.dumps(contents))
    expect_error(lambda: client.call("open_project", path=str(broken)), "changed")
    catalog = client.call("open_project", path=str(revised), mode="catalog")["project"]
    child, assembly = catalog["members"]
    assert assembly["sources"] == [child["designID"]] and assembly["triangles"] > 0
    light = client.call("open_project", path=str(revised), mode="lightweight")
    assert light["deferred"] == [child["designID"]] and len(light["members"]) == 1
    def update(action, **kw):
        return client.call("project", action=action, document=light["document"], revision=assembly["revision"], **kw)
    info = update("performance", minimumSizeMM=30)["display"]
    assert 0 < info["retainedTriangles"] < info["triangles"]
    expect_error(lambda: update("simplify", minimumSizeMM=1e7), "visible body")
    assert update("simplify", minimumSizeMM=30)["isolated"]
    assert not update("fullDetail")["isolated"]
    expect_error(lambda: update("resolve", designID=assembly["designID"]), "unresolved")
    resolved = update("resolve", designID=child["designID"])
    assert not resolved["deferred"] and resolved["resolved"][0]["designID"] == child["designID"]
    assert len(update("inspect")["members"]) == 2
    client.call("close_document", document=light["document"])
    client.call("close_document", document=resolved["resolved"][0]["document"])
    print("Lightweight root, detail filtering, selective load and graph verified.", flush=True)
    opened = client.call("open_project", path=str(revised))
    assert len(opened["members"]) == 2 and opened["project"]["branch"] == "tall"
    for row in reversed(opened["members"]):
        client.call("close_document", document=row["document"])
    print("Rejected stale transaction and damaged checkpoint, reopened branch.", flush=True)


if __name__ == "__main__":
    with temp_client(sys.argv[1], name="project", isolate_home=True) as (client, root):
        verify(client, root)
