#!/usr/bin/env python3
"""Verify linkage, motion, clearance and a portable Imperial project via native MCP."""
import argparse
import json
import math
from pathlib import Path
import shutil
import sys
import tempfile
import time
import zipfile

from maccad_mcp import Client


def check(condition, message):
    if not condition:
        raise RuntimeError(message)


def verify(client, examples, temp):
    def open_copy(name):
        package = shutil.copytree(examples / name, temp / name)
        return client.call("open_document", path=str(package), compact=True)

    turret = open_copy("245 Imperial Turret.maccad")
    target = dict(document=turret["id"], revision=turret["revision"])

    def call(tool, **kw):
        return client.call(tool, document=target["document"], **kw)

    def links():
        return call("list_assembly_links")["items"]

    def heights(document, name):
        model = client.call("get_model", document=document)
        ids = {r["id"] for r in model["manifest"]["bodies"] if r["name"] == name}
        return {b["id"]: b["maximumMM"][2] for b in model["document"]["bodies"] if b["id"] in ids}

    original = links()
    caps = heights(turret["id"], "Cartridge · cap screw")
    check(len(caps) == 6, caps)
    check(len(original) == 6 and all(row["status"] == "closed" for row in original), "Expected offline links")
    assembly = client.call("check_assembly", **target)
    check(assembly["complete"] and assembly["passed"] and assembly["bodyCount"] == 399, assembly)
    half = client.call("motor", action="show", fraction=0.5, **target)["stages"]
    check(half[2]["phase"] == "driving" and math.isclose(half[2]["clearanceMM"], 0.4), half)
    check("track" not in call("motor", action="status")["drive"]["stages"][2], "Expected geometric contact")
    expected = 30 - math.degrees(2 * math.asin(0.4 / 81))
    check(abs(half[2]["value"] + expected) < 1e-6 and abs(half[3]["value"] + 7.6) < 1e-6, half)
    end = client.call("motor", action="show", fraction=1, **target)["stages"]
    check(abs(end[2]["value"] + 60) < 1e-6 and abs(end[3]["value"]) < 1e-6, end)
    client.call("motor", action="close", **target)
    poses = client.call("motor", action="check", samples=61, **target)["checks"]
    for row in poses:
        check(row["complete"] and not row["issueCount"] and not row["overlaps"], row)
    check(len(poses) == 61 and poses[0]["fraction"] == 0 and poses[-1]["fraction"] == 1, "Incomplete motion")
    print(f'{assembly["bodyCount"]} bodies, {assembly["scopePairCount"]} pairs, {len(poses)} sampled poses')

    source = open_copy("246 Imperial Cartridge.maccad")
    check(all(row["status"] == "current" for row in links()), "Source mismatch")
    parameters = client.call("get_model", document=source["id"])["manifest"]["parameters"]
    next(p for p in parameters if p["name"] == "cap_height")["formula"]["text"] = "7.6 mm"
    client.call("set_parameters", document=source["id"], revision=source["revision"], parameters=parameters)
    client.call("save_document", document=source["id"])
    changed = links()
    check(all(row["status"] == "changed" for row in changed), "Not all stations detected the edit")
    plan = client.call("edit_assembly_link", action="refresh", source=changed[0]["source"], **target)
    deadline = time.monotonic() + 100
    while time.monotonic() < deadline:
        result = call("plan_status")
        check(result["planId"] == plan["planId"], "Plan replaced")
        if result["status"] != "preparing":
            break
        time.sleep(0.1)
    check(result["status"] == "ready", result.get("message", result["status"]))
    impact = result["results"][0]
    check(len(impact["featureIDs"]) == 6 and impact["clearancePassed"], impact)
    check(set(impact["reviewManufacturing"]) == set(caps), "Expected only the six changed caps in machining review")
    target["revision"] = call("apply_plan", planId=plan["planId"])["revision"]
    accepted = links()
    check(all(row["status"] == "current" for row in accepted), "Refresh missed a station")
    check([r["bodies"] for r in original] == [r["bodies"] for r in accepted], "Lost follower identities")
    raised = heights(turret["id"], "Cartridge · cap screw")
    check(all(math.isclose(raised[key] - z, 2, abs_tol=1e-5) for key, z in caps.items()), raised)
    project = temp / "Assembly.zip"
    client.call("export_assembly_project", path=str(project), **target)
    with zipfile.ZipFile(project) as package:
        files = package.namelist()
        check(package.testzip() is None and sum(n.endswith("manifest.json") for n in files) == 2, files)
        model = json.loads(package.read("Assembly.maccad/manifest.json"))
        check(len(model["payloads"]) == 41 and len(model["motorDrive"]["stages"]) == 4, "Duplicated payloads or lost drive")
    client.call("history", action="undo", **target)
    check(links() == changed, "Undo failed to restore every link")
    check(heights(turret["id"], "Cartridge · cap screw") == caps, "Undo lost the original heights")
    call("save_document")
    call("close_document")
    stops = ["Limit 1 · stop", "Limit 2 · stop"]
    before = [heights(source["id"], name) for name in stops]
    next(p for p in parameters if p["name"] == "stop_gap")["formula"]["text"] = "0.8 mm"
    client.call("set_parameters", **changed[0]["source"], parameters=parameters)
    for name, original in zip(stops, before):
        after = heights(source["id"], name)
        check(len(original) == 1 and all(math.isclose(z - after[key], 0.4, abs_tol=1e-5)
                                         for key, z in original.items()), name)
    client.call("save_document", document=source["id"])
    client.call("close_document", document=source["id"])
    print("Six stations refreshed, one source packaged, one undo restored all six.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    parser.add_argument("--examples", type=Path, default=Path(__file__).resolve().parents[1] / "Examples")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as temp, Client(str(args.executable.resolve()), sys.stderr, timeout=900) as client:
        client.initialize("Imperial verification")
        verify(client, args.examples, Path(temp))
