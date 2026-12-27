#!/usr/bin/env python3
"""Galileo's headless design review. Run under Scripts/with-maccad-scratch.py."""
import argparse
import hashlib
import json
import math

from maccad_mcp import (DEFAULT_APP, EXAMPLES, PDF_SIGNATURE, DocSession, check,
                        decode_png, expect_error, find_example, formula, near, temp_client)


def concepts(doc):
    sizes = {"Expedition", "Deep sky", "Meridian", "Survey"}
    drivers = doc.edit("concept_studio", action="drivers")
    check(set(drivers["configurations"]) == sizes, "Missing Galileo sizes")
    revision = doc.revision
    comparison = doc.call_with_content("concept_studio", revision=revision, action="compare",
                                       rankBy="volume", palettes=False, includeImage=True)
    decode_png(comparison, strict=True)
    result = comparison["structuredContent"]
    check(result["source"] == "configurations" and result["panelCount"] == 5, "Expected original and four sizes")
    check(set(result["ranking"]) == {"Expedition","Survey"}, "Expected two passing options")
    volumes = {row["name"]: row["score"] for row in result["alternatives"]}
    check(result["ranking"] == sorted({"Expedition","Survey"}, key=lambda name: (volumes[name], name)), "Wrong volume ranking")
    refined = doc.edit("concept_studio", action="refine", name="Expedition", reviewID=result["reviewID"],
                       drivers=["shield_length"], spreadPercent=15, palettes=False, includeImage=False)
    for recipe, expected in zip(refined["recipes"], (44.2, 49.4, 54.6, 59.8), strict=True):
        dimensions = {d["name"]: d["value"] for d in recipe["dimensions"]}
        near(dimensions["shield_length"], expected)
        near(dimensions["pier_diameter"], 126)
    expect_error(lambda: doc.edit("concept_studio", action="preview", reviewID=result["reviewID"], name="Expedition"))
    plan = doc.preview("concept_studio", action="preview", name="Concept 1", reviewID=refined["reviewID"])
    doc.cancel(plan)
    check(doc.call("changes")["revision"] == revision, "A discarded preview modified Galileo")
    print("Concept Studio · 5 matched views, volume ranking, Expedition refinement, stale token and cancel passed.", flush=True)


def verify(doc, base, sheet, pilot, report=None):
    args = dict(body=base, path=str(sheet))
    if report:
        args["reportPath"] = str(report)
    inspection = doc.edit("verify_drawing", **args)
    check(inspection["sourceSHA256"] == hashlib.sha256(sheet.read_bytes()).hexdigest(), "Wrong PDF source")
    failed = int(pilot != 72)
    check([inspection[k] for k in ("pass", "mismatch", "unchecked")] == [5-failed, failed, 0],
          f"Unexpected drawing result: {inspection['rows']}")
    rows = {r["measurement"]: r for r in inspection["rows"]}
    check(set(rows) == {"x", "y", "z", "centerZ", "patternZ"}, "Wrong measurements bound")
    near(rows["centerZ"]["worstMM"], pilot)
    check(rows["centerZ"]["status"] == ("mismatch" if failed else "pass"), "Pilot verdict incorrect")
    check(rows["patternZ"]["count"] == 4, "Expected four mounting holes")
    if report:
        check(report.read_bytes().startswith(PDF_SIGNATURE), "Verification report was not a PDF")
    return inspection


def exercise(client, folder, model, reference):
    # Use disposable copies of both inputs, including the negative overwrite test.
    sheet = folder / reference.name
    sheet.write_bytes(reference.read_bytes())
    with DocSession.open_copy(client, model, folder) as doc:
        manifest = json.loads((doc.path / "manifest.json").read_text())
        base, = [b["id"] for b in manifest["bodies"] if b["name"] == "Observatory base"]
        start = doc.call("changes")
        cursor = dict(sessionID=start["sessionID"], sinceRevision=start["revision"])
        concepts(doc)
        before = verify(doc, base, sheet, 72)
        row = next(r["row"] for r in before["rows"] if r["measurement"] == "centerZ")
        args = dict(body=base, path=str(sheet), bindings=[dict(row=row, measurement="none")])
        expect_error(lambda: doc.edit("verify_drawing", **args, sourceSHA256="0"*64), "sourceSHA256")
        unknown = doc.edit("verify_drawing", **args, sourceSHA256=before["sourceSHA256"])
        check(unknown["unchecked"] == 1 and unknown["pass"] == 4, "An unassigned row passed")
        expect_error(lambda: doc.edit("verify_drawing", path=str(sheet), body=base, reportPath=str(sheet),
                                      overwrite=True), "different PDF")
        check(sheet.read_bytes() == reference.read_bytes(), "Input PDF changed")

        note = doc.edit("preserve_intent", action="add", body=base, note="Keep all four mounting holes at Ø11.")
        journal = doc.call("changes", **cursor)
        check(not journal["changes"] and journal["preservationNotes"][0]["noteID"] == note["noteID"],
              "Saving an intent note created an edit or lost the note")
        doc.run("edit_parameter", action="set", name="pilot_diameter", formula=formula("72.5 mm"))
        journal = doc.call("changes", **cursor)
        check(not journal["gap"] and journal["revision"] > start["revision"], "A revision was missed")
        entry, = journal["changes"]
        check(entry["origin"] == "mcp" and any(d["kind"] == "parameter" and d["name"] == "pilot_diameter"
                                                and "72.5" in d["after"] for d in entry["details"]), "Missing pilot edit")
        check(journal["preservationNotes"][0]["missingTarget"] is False, "Intent target was lost")
        verify(doc, base, sheet, 72.5, folder / "pilot-report.pdf")
        print("Drawing verification · five passes, manual unassignment, one pilot mismatch, measured PDF and intent passed.", flush=True)

        saved = doc.edit("save_revision", sourceRevision=start["revision"], name="Galileo • original pilot")
        compare = doc.call_with_content("compare_revisions", revision=doc.revision,
                                        fromRevision=start["revision"], includeImages=True)
        data = compare["structuredContent"]
        images = [i for i in compare["content"] if i.get("type") == "image"]
        check(data["imageOrder"] == ["from", "to"] and len(images) == 2, "Missing matched history views")
        for image in images:
            decode_png(dict(content=[image]), strict=True)
        change, = data["comparison"]["changes"]
        check(change["id"].lower() == base.lower(), "Unexpected body changed")
        near(change["volumeChangeMM3"], -math.pi * 22 * (72.5**2 - 72**2) / 4)
        branch = doc.edit("save_revision", sourceRevision=doc.revision, name="Galileo • pilot experiment",
                          parentID=saved["snapshotID"], rationale="Compare a 72.5 mm register.")
        delta = doc.edit("compare_revisions", fromSnapshotID=saved["snapshotID"], toSnapshotID=branch["snapshotID"])
        check(delta["comparison"]["changes"][0]["id"].lower() == base.lower(), "Snapshot comparison lost the change")
        with DocSession(client, doc.edit("restore_snapshot_copy", snapshotID=saved["snapshotID"])) as copy:
            restored = copy.call("changes")
            check(restored["documentID"] != start["documentID"], "Restore reused the source identity")
            expect_error(lambda: copy.call("changes", **cursor), "session", case_sensitive=False)
            verify(copy, base, sheet, 72)
            copy.save(folder / "Restored.maccad")
        verify(doc, base, sheet, 72.5)
        doc.edit("preserve_intent", action="remove", noteID=note["noteID"])
        check(not doc.call("changes")["preservationNotes"], "Removed note survived")
        doc.save()
        print("Visual history · matched PNGs, measured stock loss, snapshots, branch and independent restore passed.", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", nargs="?", default=DEFAULT_APP)
    parser.add_argument("--example", default="383")
    args = parser.parse_args()
    model = find_example(args.example)
    original = (model / "manifest.json").read_bytes()
    with temp_client(args.app, "--mcp-mode", "headless", name="Galileo review",
                     isolate_home=True, timeout=600) as (client, tmp):
        exercise(client, tmp, model, EXAMPLES / "drawings/383-observatory-base.pdf")
    check(original == (model / "manifest.json").read_bytes(), "Original example changed")
