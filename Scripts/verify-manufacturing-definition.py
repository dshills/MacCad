#!/usr/bin/env python3
"""Exercise live 3D definitions, tolerance propagation and semantic JSON via native MCP."""
import json
import math
import sys
from pathlib import Path

from maccad_mcp import DocSession, check, decode_png, expect_error, find_example, formula, near, temp_client


TOOL = "manufacturing_definition"


def plate(doc, root, image):
    body = doc.model()["document"]["bodies"][0]["id"]
    refs = doc.edit("precision", body=body)
    rim = next(r for r in refs["rims"] if r["centerMM"] == [12, 12, 0] and math.isclose(r["diameterMM"], 5.2))
    frame = [next(p["id"] for p in refs["planes"] if p["direction"][axis] < -.999) for axis in (2, 0, 1)]
    args = dict(body=body, name="Pilot bore", rim=rim["id"], datums=frame, toleranceMM=.03, control="position",
                condition="hole", deviationsMM=[0, .035], raMicrometers=.8)
    before = doc.revision
    doc.edit(TOOL, action="preview", **args)
    expect_error(lambda: doc.edit(TOOL, action="save", **(args | dict(datums=frame[:2] + frame[:1]))))
    check(doc.revision == before and not doc.edit(TOOL, action="list")["items"], "Preview or failed save changed model")
    entry = doc.edit(TOOL, action="save", **args)["item"]
    identity = entry["definition"]["id"]
    near(entry["limitsMM"][1], 5.235)
    expect_error(lambda: doc.edit(TOOL, action="remove", definitionID=identity, revision=before))
    updated = doc.edit(TOOL, action="save", definitionID=identity, **(args | dict(raMicrometers=1.6)))["item"]
    check(updated["definition"]["id"] == identity and updated["definition"]["raMicrometers"] == 1.6, updated)
    doc.edit(TOOL, action="save", definitionID=identity, **args)
    doc.run("edit_parameter", action="set", name="bore_diameter", formula=formula("6 mm"))
    doc.reopen()
    result = doc.call_with_content(TOOL, action="inspect", revision=doc.revision, definitionID=identity,
                                   image=True, angleDegrees=32)
    png = decode_png(result, strict=True)
    if image:
        Path(image).write_bytes(png)
    current = result["structuredContent"]["item"]
    near(current["limitsMM"][0], 6)
    near(current["limitsMM"][1], 6.035)
    near(current["virtualConditionDiameterMM"], 5.97)
    check(len(current["datums"]) == 3 and current["definition"] == entry["definition"], current)
    path = root / "Plate-PMI.json"
    package = doc.edit(TOOL, action="export", path=str(path))["package"]
    check(package["items"] == [current] and json.loads(path.read_text()) == package, package)
    expect_error(lambda: doc.edit(TOOL, action="export", path=str(path)))
    step = root / "Annotated.step"
    receipt = doc.edit(TOOL, action="export", path=str(step))["verifiedAP242"]
    check(receipt == dict(bodies=1, definitions=1, bytes=step.stat().st_size), receipt)
    with DocSession.new(doc.client) as target:
        target.edit("import_step", path=str(step))
        records = target.edit(TOOL, action="list")["items"]
        check(len(records) == 1, records)
        restored = target.edit(TOOL, action="inspect", definitionID=records[0]["id"])["item"]
        for key in ["nominalMM", "limitsMM"]:
            for a, b in zip(restored[key], current[key], strict=True):
                near(a, b)
        near(restored["virtualConditionDiameterMM"], current["virtualConditionDiameterMM"])
        for key in ["name", "control", "condition", "raMicrometers", "toleranceMM", "deviationsMM"]:
            check(restored["definition"][key] == current["definition"][key], restored)
        target.undo()
        check(not target.edit(TOOL, action="list")["items"], "Undo left dangling PMI")
        target.redo()
        check(target.edit(TOOL, action="list")["items"] == records, "Redo changed PMI")
        target.reopen(root / "Restored.maccad")
        check(target.edit(TOOL, action="list")["items"] == records, "Reopen changed PMI")
    doc.edit(TOOL, action="remove", definitionID=identity)
    doc.reopen()
    check(not doc.edit(TOOL, action="list")["items"], "Removed definition persisted")
    print("Counterbored plate · Ø5.2 → Ø6.000–6.035 · virtual Ø5.970 · datums A/B/C, Ra and identity retained")


def spindle(doc):
    specs = [("Ground spindle", "shaft", [-.02, 0]), ("Front inner race", "hole", [0, .015])]
    ids = []
    for name, condition, deviations in specs:
        body = next(b["id"] for b in doc.manifest()["bodies"] if b["name"] == name)
        rims = doc.edit("precision", body=body)["rims"]
        rim = next(r for r in rims if math.isclose(r["diameterMM"], 28) and r["centerMM"][1] < 0)
        value = doc.edit(TOOL, action="save", name=name, body=body, rim=rim["id"], deviationsMM=deviations,
                         raMicrometers=.4, control="perpendicularity", toleranceMM=.005, condition=condition)
        ids.append(value["item"]["definition"]["id"])
    step = doc.path.parent / "Spindle-PMI.step"
    result = doc.edit(TOOL, action="export", path=str(step))
    check(result["verifiedAP242"]["definitions"] == 2, result)
    with DocSession.new(doc.client) as target:
        target.edit("import_step", path=str(step))
        entries = target.edit(TOOL, action="list")["items"]
        check(len(entries) == 2, entries)
        restored = target.edit(TOOL, action="inspect", definitionID=entries[0]["id"], mateID=entries[1]["id"])
        near(restored["fit"]["virtualClearanceMM"], -.01)
        target.save(step.with_suffix(".maccad"))
    doc.reopen()
    fit = doc.edit(TOOL, action="inspect", definitionID=ids[0], mateID=ids[1])["fit"]
    near(fit["diametralClearanceMM"][0], 0)
    near(fit["diametralClearanceMM"][1], .035)
    near(fit["virtualClearanceMM"], -.01)
    print("Wheel spindle · Ø28 shaft and front race · size clearance 0–35 µm · virtual overlap 10 µm")


if __name__ == "__main__":
    with temp_client(sys.argv[1], name="3D definition", isolate_home=True) as (client, folder):
        with DocSession.open_copy(client, find_example("02"), folder) as copy:
            plate(copy, folder, sys.argv[2] if len(sys.argv) > 2 else None)
        with DocSession.open_copy(client, find_example("291"), folder) as copy:
            spindle(copy)
