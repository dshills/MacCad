#!/usr/bin/env python3
"""Restore First Plate's driving dimensions, then resize it through a new dimension."""
import math
import sys
from pathlib import Path

from maccad_mcp import DocSession, EXAMPLES, check, temp_client


def exercise(doc):
    feature = doc.manifest()["features"][0]
    sketch = feature["id"]

    def inspect(kind, **args):
        return doc.call("get_sketch", sketch=sketch, list=kind, **args)

    baseline = inspect("entities", expectedDegreesOfFreedom=0)["items"]
    trial = dict(id="parallel", type="parallel", references=[
        dict(entity=baseline[i]["id"], role="entity") for i in (0, 2)])
    conflict = inspect("conflict", trial=trial)
    check(conflict["minimalConflictFound"] and conflict["trialStatus"] == "Redundant constraints", conflict)
    check([c["type"] for c in conflict["items"]] == ["horizontal", "horizontal", "parallel"], conflict)
    check(conflict["items"][-1]["trial"], conflict)
    lengths = [item for item in inspect("constraints")["items"] if item["type"] == "length"]
    _, body = doc.run("edit_sketch_geometry", sketch=sketch, edits=[
        dict(type="removeConstraint", constraint=c["id"]) for c in lengths])
    axes = inspect("freedom", expectedDegreesOfFreedom=2)
    check(axes["total"] == 6 and axes["items"][0]["axes"] == ["x"], axes)
    preview = inspect("suggestions", limit=1, offset=1)
    check(preview["total"] == 2 and preview["items"][0]["value"] == 40, preview)
    revision = doc.revision
    plan = doc.preview("edit_sketch_geometry", sketch=sketch, edits=[dict(type="fullyDefine")])
    check(doc.revision == revision, plan)
    ids = plan["results"][0]["definedConstraintIDs"]
    check(len(ids) == 2, ids)
    doc.apply(plan)
    doc.reopen()
    check(inspect("entities", expectedDegreesOfFreedom=0)["items"] == baseline, "Plate moved during definition")
    _, changed = doc.run("edit_sketch_geometry", sketch=sketch, edits=[
        dict(type="setDimension", constraint=ids[0], field="scalar", value=72)])
    check(math.isclose(changed["bodies"][0]["volumeMM3"], body["bodies"][0]["volumeMM3"] * 1.2), changed)
    doc.save()
    print("First Plate · 3-constraint conflict · 2 → 0 DOF · unchanged after reopen · width 60 → 72 mm")


if __name__ == "__main__":
    with temp_client(Path(sys.argv[1]), name="sketch-definition", isolate_home=True) as (client, root):
        with DocSession.open_copy(client, EXAMPLES / "01 First Plate.maccad", root) as plate:
            exercise(plate)
