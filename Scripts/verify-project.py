#!/usr/bin/env python3
"""Exercise local project transactions on disposable Imperial source and parent packages."""
from pathlib import Path
import json
import math
import shutil
import sys
from maccad_mcp import DocSession, EXAMPLES, temp_client, expect_error, formula


def verify(client, root):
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

            choices = [dict(name=text, changes=[edit(text)]) for text in ("8.6 mm", "7.6 mm", "unknown_height")]
            plan = project("rank", alternatives=choices, images=True)
            assert plan["selected"] == "7.6 mm" and not plan["ranking"][-1]["ready"], plan["ranking"]
            assert all(len(i["images"]) == 2 for i in plan["members"])
            assert caps() == original
            print("Ranked two designs and isolated invalid formula. Captured before and after.", flush=True)
            apply(plan)
            raised = caps()
            assert all(math.isclose(raised[k]-z, 2, abs_tol=1e-5) for k,z in original.items())
            project("checkpoint", path=str(revised), branch="tall")
            apply(project("rollback"))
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
    opened = client.call("open_project", path=str(revised))
    assert len(opened["members"]) == 2 and opened["project"]["branch"] == "tall"
    for row in reversed(opened["members"]):
        client.call("close_document", document=row["document"])
    print("Rejected stale transaction and damaged checkpoint, reopened branch.", flush=True)


if __name__ == "__main__":
    with temp_client(sys.argv[1], name="project", isolate_home=True) as (client, root):
        verify(client, root)
