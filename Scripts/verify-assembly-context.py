#!/usr/bin/env python3
"""Exercise Edit in Context through MacCad on disposable linked designs."""
import argparse
import time
from pathlib import Path

from maccad_mcp import DocSession, EXAMPLES, check, expect_error, temp_client


TOOL = "edit_assembly_link"


def begin(parent, source, link):
    parent.edit(TOOL, action="beginContext", featureID=link["featureID"], source=link["source"])
    deadline = time.monotonic() + 60
    while time.monotonic() < deadline:
        status = source.edit(TOOL, action="inspectContext")
        if status["status"] == "ready":
            return status
        time.sleep(.05)
    raise TimeoutError("Assembly neighbors did not load")


def imperial(client, root, image):
    with (DocSession.open_copy(client, EXAMPLES / "245 Imperial Turret.maccad", root) as turret,
          DocSession.open_copy(client, EXAMPLES / "246 Imperial Cartridge.maccad", root) as cartridge):
        links = turret.call("list_assembly_links")["items"]
        link = links[0]
        before = cartridge.model()
        status = begin(turret, cartridge, link)
        neighbors = status["neighbors"]
        check(status["visible"] and neighbors and status["parent"] == turret.id, status)
        check(cartridge.model()["manifest"] == before["manifest"], "Opening the context modified the source")
        check(not cartridge.edit(TOOL, action="showContext", visible=False)["visible"], "Could not hide neighbors")
        cartridge.edit(TOOL, action="showContext", visible=True, focus=True)
        if image:
            cartridge.call("export_image", subject="viewport", resolution="hd", path=str(image.resolve()), overwrite=True)
        parameters = before["manifest"]["parameters"]
        next(p for p in parameters if p["name"] == "cap_height")["formula"]["text"] = "7.6 mm"
        cartridge.edit("set_parameters", parameters=parameters)
        check(cartridge.edit(TOOL, action="inspectContext")["status"] == "ready", "Lost context after editing")
        cartridge.edit(TOOL, action="closeContext")
        cartridge.save()
        plan, = cartridge.edit(TOOL, action="refreshParents")["plans"]
        result = turret.wait_plan(plan)
        impact = result["results"][0]
        check(len(impact["featureIDs"]) == len(links) and impact["clearancePassed"], impact)
        turret.apply(result)
        check(all(x["status"] == "current" for x in turret.call("list_assembly_links")["items"]), "Parent out of date")
        turret.save()
        print(f'Imperial · {len(neighbors)} ghost neighbors · {len(links)} occurrences refreshed with clearance verified')


def stack(client, root):
    with (DocSession.open_copy(client, EXAMPLES / "01 First Plate.maccad", root) as base,
          DocSession.open_copy(client, EXAMPLES / "02 Counterbored Mounting Plate.maccad", root) as cover):
        base.apply(base.preview(TOOL, action="insert", source=dict(document=cover.id, revision=cover.revision),
                                name="Cover", translationMM=[55, 0, 12], rotationDegrees=[0, 0, 90]))
        base.save()
        ids = [b["id"] for b in base.manifest()["bodies"]]
        check(len(ids) == 2, ids)
        drill = dict(bodies=ids, pointMM=[25, 25, 60], axis=[0, 0, 1], diameterMM=5)
        expect_error(lambda: base.edit("project", action="drill", stack=dict(drill, pointMM=[58, 25, 60])))
        plan = base.edit("project", action="drill", stack=drill)
        check(plan["ready"], plan)
        base.edit("project", action="apply", proposalID=plan["proposalID"])
        for doc in [base, cover]:
            check(any(f["name"] == "Stack Drill" and f["type"] == "hole" for f in doc.manifest()["features"]),
                  "Expected an independently editable through hole")
            doc.save()
        check(base.call("list_assembly_links")["items"][0]["status"] == "current", "Cover was not refreshed")
        print("Stack · 5 mm through both a local plate and a rotated linked cover · missed drill rejected")


def references(client, root):
    with (DocSession.open_copy(client, EXAMPLES / "01 First Plate.maccad", root, "Reference.maccad") as base,
          DocSession.open_copy(client, EXAMPLES / "02 Counterbored Mounting Plate.maccad", root, "Source.maccad") as cover):
        base.apply(base.preview(TOOL, action="insert", source=dict(document=cover.id, revision=cover.revision),
                                name="Cover", translationMM=[0, 0, 18]))
        base.save()
        link, = base.call("list_assembly_links")["items"]
        status = begin(base, cover, link)
        neighbor, = status["neighbors"]
        shape = dict(bodyID=neighbor["bodyID"])
        choices = cover.edit(TOOL, action="inspectContext", **shape)
        for face in choices["planarFaces"]:
            proposal = cover.preview(TOOL, action="projectContext", plane="XY", face=face, status=None, **shape)
            if proposal["status"] == "ready":
                cover.apply(proposal)
                break
        else:
            raise RuntimeError("Missing XY face")
        projected, = cover.edit(TOOL, action="inspectContext")["references"]
        proposal = cover.preview(TOOL, action="extrudeToContext", sketchID=projected["featureID"], face=face,
                                 clearanceMM=0.25, **shape)
        cover.apply(proposal)
        refs = cover.edit(TOOL, action="inspectContext")["references"]
        check(len(refs) == 2, refs)
        cover.edit(TOOL, action="closeContext")
        cover.reopen()
        plan, = cover.edit(TOOL, action="refreshParents")["plans"]
        base.apply(base.wait_plan(plan))
        link, = base.call("list_assembly_links")["items"]
        begin(base, cover, link)
        base.apply(base.preview("place_component", componentID=link["componentID"], translationMM=[3, 4, 20]))
        expect_error(lambda: cover.edit(TOOL, action="inspectContext"), "changed")
        cover.edit(TOOL, action="closeContext")
        base.save()
        link, = base.call("list_assembly_links")["items"]
        updated = begin(base, cover, link)
        check(len(updated["references"]) == 2, "References disappeared after saving and reopening")
        stop, = [r for r in refs if r["kind"] == "stop"]
        def outline():
            return next(f["parameters"]["entities"] for f in cover.manifest()["features"] if f["id"] == projected["featureID"])

        old_outline = outline()
        cover.apply(cover.preview(TOOL, action="refreshContext", featureID=projected["featureID"]))
        for before, after in zip(old_outline, outline(), strict=True):
            check(before["id"] == after["id"], "Lost the projected sketch identity")
            for axis, delta in enumerate([3, 4]):
                check(abs(before["start"][axis] - after["start"][axis] - delta) < 1e-6, "Projected boundary did not move")

        def depth():
            return next(f["parameters"]["distance"] for f in cover.manifest()["features"] if f["id"] == stop["featureID"])
        old = depth()
        cover.apply(cover.preview(TOOL, action="refreshContext", featureID=stop["featureID"]))
        check(abs(depth() - old - 2) < 1e-6, "Stop did not follow the 2 mm change")
        cover.edit(TOOL, action="closeContext")
        cover.save()
        print("References · captured a face boundary, saved and reopened, then refreshed the boundary and stop after a 3, 4, 2 mm move")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    parser.add_argument("--image", type=Path)
    args = parser.parse_args()
    with temp_client(args.executable, name="assembly-context", isolate_home=True) as (client, root):
        imperial(client, root, args.image)
        stack(client, root)
        references(client, root)
