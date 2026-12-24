#!/usr/bin/env python3
"""MOD-43, MOD-127. Exercise manufacturing checks through MCP on disposable enclosure and clamp copies."""
import sys

from maccad_mcp import DocSession, check, find_example, near, param, temp_client


def review(doc, **args):
    revision = doc.revision
    result = doc.edit("manufacturing_checks", action="review", process="cnc", **args)["manufacturing"]
    check(doc.revision == revision, "Read-only manufacturing review edited the document")
    check(result["complete"], result["incompleteReasons"])
    check(all(f["nextStep"] for f in result["findings"]), "Missing advice")
    return result["findings"]


if __name__ == "__main__":
    with temp_client(sys.argv[1], name="Manufacturing checks", isolate_home=True) as (client, folder):
        with DocSession.open_copy(client, find_example("04"), folder) as doc:
            walls = [f for f in review(doc, minimumWallMM=4) if f["kind"] == "thinWall"]
            check(len(walls) == 1, walls)
            near(walls[0]["measuredValue"], 3)
            check(not any(f["kind"] == "thinWall" for f in review(doc, minimumWallMM=3)), "Threshold includes equality")
            updated = [param("wall_thickness", 4) if p["name"] == "wall_thickness" else p for p in doc.manifest()["parameters"]]
            doc.edit("set_parameters", parameters=updated)
            check(not any(f["kind"] == "thinWall" for f in review(doc, minimumWallMM=4)), "Rebuilt shell was not remeasured")
            doc.save()
            print("Rounded Aluminum Enclosure · 3 mm shell detected and rechecked")
        with DocSession.open_copy(client, find_example("191"), folder) as doc:
            def empty_seats():
                return [f for f in review(doc) if f["kind"] == "missingFastener"]

            features = {f["name"]: f["id"] for f in doc.manifest()["features"]}
            check(not empty_seats(), "False missing fastener with all four bolts present")
            doc.edit("edit_feature", action="suppress", featureID=features["Slide far"])
            missing = empty_seats()
            check(len(missing) == 1 and missing[0]["featureID"] == features["Slide holes"], missing)
            check(len(missing[0]["positions"]) == len(missing[0]["pointsMM"]) == 1, missing)
            revision = doc.revision
            trial = doc.edit("engineering_review", process="cnc", variation=[dict(name="station", value=38)])
            for key, expected_x in (("beforeManufacturing", 22), ("manufacturing", 38)):
                screen = trial[key]
                check(screen["complete"], screen["incompleteReasons"])
                seat, = [f for f in screen["findings"] if f["kind"] == "missingFastener"]
                check(seat["featureID"] == features["Slide holes"], "Wrong seat")
                near(seat["pointsMM"][0][0], expected_x)
            check(doc.revision == revision, "Preview moved the actual slide")
            doc.undo()
            check(not empty_seats(), "Undo did not restore the fourth fastener")
            doc.save()
            print("Alphecca Sliding Clamp · empty seat detected at", missing[0]["pointsMM"][0], "mm · undo restored fit")
