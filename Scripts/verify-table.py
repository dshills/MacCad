#!/usr/bin/env python3
"""Exercise the design table and check the rebuilt part on disk."""
import sys
from maccad_mcp import DocSession, EXAMPLES, formula, temp_client

with temp_client(sys.argv[1], name="design-table", isolate_home=True) as (client, root):
    with DocSession.open_copy(client, EXAMPLES / "01 First Plate.maccad", root) as s:
        body = s.manifest()["bodies"][0]["id"]
        rows = [dict(name=name, values=[dict(parameter="plate_thickness", formula=formula(f"{depth} mm"))],
                     options=[dict(kind="finish", target=body, value=finish),
                              dict(kind="density", target=body, value=density)])
                for name, depth, finish, density in [("Light", 8, "turnedAluminum", "2700"),
                                                     ("Heavy", 12, "turnedBrass", "8500")]]
        s.run("edit_configuration", rows=rows)
        s.reopen()
        saved = s.call("list_configurations")["configurations"]
        ids = [r["id"] for r in saved]
        assert len(ids) == 2 and all(len(r["options"]) == 2 for r in saved)
        comparison = s.edit("compare_configurations", configurationIDs=ids)
        assert all(r.get("bodies") for r in comparison["rows"]), comparison
        s.run("preview_configuration", configurationID=ids[1])
        s.reopen()
        model = s.model()
        plate, = model["document"]["bodies"]
        assert abs(plate["maximumMM"][2] - plate["minimumMM"][2] - 12) < 1e-5
        assert model["manifest"]["bodies"][0]["appearance"] == "turnedBrass"
        print("Design table verified: 8 and 12 mm, applied and reopened brass plate.")
