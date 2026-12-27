"""SCR-01..06. Run against a local MacCad.app. Only disposable copies are modified."""
from pathlib import Path
import maccad as cad
import sys
from maccad_mcp import DocSession, check, expect_error, temp_client

example = Path(__file__).resolve().parents[1] / "Examples/384 Fabrica.maccad"
tool = "script_studio"
script_source = """from maccad import *
@feature("Bush")
def bush(bore=10):
    Cylinder(24, 20, bore=bore, name="Bush")
bush()"""


def inspect(doc):
    survey = doc.edit("check_assembly", limit=20)
    check(survey["complete"] and not survey["overlapCount"], str(survey)[:400])
    print("Complete static assembly check, zero overlaps", flush=True)


def exercise(client, folder):
    check("maccad_script_studio" in client.tool_names(), "Missing script catalog")
    with DocSession.open_copy(client, example, folder) as doc:
        check(not doc.opened["rebuildIssues"], "Initial rebuild failed")
        original = doc.edit(tool, action="document")
        check(original["source"] == (example.parent / "scripts/384-fabrica.py").read_text(), "Generator drift")
        print("Opened", doc.opened["activeBodyCount"], "active bodies", flush=True)
        inspect(doc)
        args = dict(action="preview", values=[dict(name="centers", value=900), dict(name="finish", value=2)])
        preview = doc.call_with_content(tool, revision=doc.revision, includeImage=True, **args)
        review = preview["structuredContent"]
        print(review["status"], flush=True)
        check(review["canApply"] and len(review["controls"]) == 12, str(review)[:320])
        check(len([i for i in preview["content"] if i["type"] == "image"]) == 2, "Missing comparison")
        revision = doc.revision
        doc.edit(tool, action="apply", reviewID=review["reviewID"])
        check(doc.revision == revision + 1, "Expected one undo step")
        expect_error(lambda: doc.call(tool, action="apply", reviewID=review["reviewID"], revision=revision))
        inspect(doc)
        result = doc.reopen(compact=True)
        check(not result["rebuildIssues"], "Reopen failed")
        saved = doc.edit(tool, action="document")
        check(saved["values"] == {"centers": 900, "finish": 2}, "Inputs lost")
        print("Reopened", result["activeBodyCount"], "active bodies with", saved["values"], flush=True)
    with DocSession.new(client) as doc:
        script = script_source
        doc.edit(tool, action="install", name="Turning bush", source=script)
        loaded = doc.edit(tool, action="load", name="Turning bush")
        check(loaded["source"] == script, "Tool source changed")
        doc.edit(tool, action="remove", name="Turning bush")
        proposal = doc.edit(tool, action="preview")
        check(proposal["canApply"], str(proposal)[:400])
        key = proposal["controls"][0]["name"]
        rows = doc.edit(tool, action="study", driver=key, samples=[8,10,12])["samples"]
        check(all(row["valid"] for row in rows), str(rows))
        best = min(rows, key=lambda row: row["summary"]["volumeMM3"])
        check(best["value"] == 12, "Expected the largest bore to use least stock")
        proposal = doc.edit(tool, action="preview", values=[dict(name=key, value=best["value"])])
        doc.edit(tool, action="apply", reviewID=proposal["reviewID"])
        path = folder / "Bush.maccad"
        doc.save(path)
        job = doc.edit(tool, action="batch", files=[str(path)], destination=str(folder),
                       formats=["step", "stl", "pdf", "png", "report"])["results"][0]
        check(job["success"] and len(job["outputs"]) == 5, str(job))
        for output in job["outputs"]:
            check(Path(output).stat().st_size > 0, output)
        print("Selected 12 mm bore by volume. Verified all five exports.")


if __name__ == "__main__":
    with temp_client(sys.argv[1], "--mcp-mode", "headless", name="Fabrica", isolate_home=True) as session:
        exercise(*session)
    import tempfile
    with tempfile.TemporaryDirectory() as work, cad.document(app=sys.argv[1]) as doc:
        root = Path(work)
        doc.preview(script_source)
        rows = doc.study("bore", [8, 10, 12])
        best = min((r for r in rows if r["valid"]), key=lambda row: row["summary"]["volumeMM3"])
        doc.apply(doc.preview(bore=best["value"]))
        doc.export(root / "Bush.step")
        doc.save(root / "Bush.maccad")
        check((root / "Bush.step").stat().st_size and (root / "Bush.maccad/manifest.json").exists(), "Missing output")
        print("Python session exported STEP and editable package")
