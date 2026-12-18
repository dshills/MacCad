#!/usr/bin/env python3
"""Verify linkage, motion, clearance and a portable Imperial project via native MCP."""
import argparse
import json
import math
from pathlib import Path
import zipfile

from maccad_mcp import DocSession, EXAMPLES, check, temp_client


def verify(client, examples, temp):
    def heights(session, name):
        model = session.model()
        ids = {r["id"] for r in model["manifest"]["bodies"] if r["name"] == name}
        return {b["id"]: b["maximumMM"][2] for b in model["document"]["bodies"] if b["id"] in ids}

    with DocSession.open_copy(client, examples / "245 Imperial Turret.maccad", temp) as turret:
        def links():
            return turret.call("list_assembly_links")["items"]

        original = links()
        caps = heights(turret, "Cartridge · cap screw")
        check(len(caps) == 6, caps)
        check(len(original) == 6 and all(row["status"] == "closed" for row in original), "Expected offline links")
        assembly = turret.edit("check_assembly")
        check(assembly["complete"] and assembly["passed"] and assembly["bodyCount"] == 399, assembly)
        half = turret.edit("motor", action="show", fraction=0.5)["stages"]
        check(half[2]["phase"] == "driving" and math.isclose(half[2]["clearanceMM"], 0.4), half)
        check("track" not in turret.call("motor", action="status")["drive"]["stages"][2], "Expected geometric contact")
        expected = 30 - math.degrees(2 * math.asin(0.4 / 81))
        check(abs(half[2]["value"] + expected) < 1e-6 and abs(half[3]["value"] + 7.6) < 1e-6, half)
        end = turret.edit("motor", action="show", fraction=1)["stages"]
        check(abs(end[2]["value"] + 60) < 1e-6 and abs(end[3]["value"]) < 1e-6, end)
        turret.edit("motor", action="close")
        poses = turret.edit("motor", action="check", samples=61)["checks"]
        for row in poses:
            check(row["complete"] and not row["issueCount"] and not row["overlaps"], row)
        check(len(poses) == 61 and poses[0]["fraction"] == 0 and poses[-1]["fraction"] == 1, "Incomplete motion")
        print(f'{assembly["bodyCount"]} bodies, {assembly["scopePairCount"]} pairs, {len(poses)} sampled poses')

        with DocSession.open_copy(client, examples / "246 Imperial Cartridge.maccad", temp) as source:
            check(all(row["status"] == "current" for row in links()), "Source mismatch")
            parameters = source.manifest()["parameters"]
            next(p for p in parameters if p["name"] == "cap_height")["formula"]["text"] = "7.6 mm"
            source.edit("set_parameters", parameters=parameters)
            source.save()
            changed = links()
            check(all(row["status"] == "changed" for row in changed), "Not all stations detected the edit")
            result = turret.preview("edit_assembly_link", timeout=100, interval=0.1,
                                    action="refresh", source=changed[0]["source"])
            impact = result["results"][0]
            check(len(impact["featureIDs"]) == 6 and impact["clearancePassed"], impact)
            check(set(impact["reviewManufacturing"]) == set(caps), "Expected only the six changed caps in machining review")
            turret.apply(result)
            accepted = links()
            check(all(row["status"] == "current" for row in accepted), "Refresh missed a station")
            check([r["bodies"] for r in original] == [r["bodies"] for r in accepted], "Lost follower identities")
            raised = heights(turret, "Cartridge · cap screw")
            check(all(math.isclose(raised[key] - z, 2, abs_tol=1e-5) for key, z in caps.items()), raised)
            project = temp / "Assembly.zip"
            turret.edit("export_assembly_project", path=str(project))
            with zipfile.ZipFile(project) as package:
                files = package.namelist()
                check(package.testzip() is None and sum(n.endswith("manifest.json") for n in files) == 2, files)
                model = json.loads(package.read("Assembly.maccad/manifest.json"))
                check(len(model["payloads"]) == 41 and len(model["motorDrive"]["stages"]) == 4, "Duplicated payloads or lost drive")
            turret.undo()
            check(links() == changed, "Undo failed to restore every link")
            check(heights(turret, "Cartridge · cap screw") == caps, "Undo lost the original heights")
            turret.save()
            turret.close()
            stops = ["Limit 1 · stop", "Limit 2 · stop"]
            before = [heights(source, name) for name in stops]
            next(p for p in parameters if p["name"] == "stop_gap")["formula"]["text"] = "0.8 mm"
            client.call("set_parameters", **changed[0]["source"], parameters=parameters)
            for name, orig in zip(stops, before):
                after = heights(source, name)
                check(len(orig) == 1 and all(math.isclose(z - after[key], 0.4, abs_tol=1e-5)
                                             for key, z in orig.items()), name)
            source.save()
    print("Six stations refreshed, one source packaged, one undo restored all six.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    parser.add_argument("--examples", type=Path, default=EXAMPLES)
    args = parser.parse_args()
    with temp_client(args.executable, name="Imperial verification", timeout=900) as (client, temp):
        verify(client, args.examples, temp)
