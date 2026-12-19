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


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    parser.add_argument("--image", type=Path)
    args = parser.parse_args()
    with temp_client(args.executable, name="assembly-context", isolate_home=True) as (client, root):
        imperial(client, root, args.image)
