#!/usr/bin/env python3
"""Verify the native skeleton-to-cut-list workflow in a temporary MCP document."""
import argparse
import math
from pathlib import Path

from maccad_mcp import DocSession, EXAMPLES, expect_error, formula, temp_client


def set_length(s, name, length, **fields):
    s.run("edit_parameter", timeout=30, interval=0.03, name=name, formula=formula(f"{length} mm"), **fields)


def exercise(client, path):
    with DocSession.new(client) as s:
        set_length(s, "span", 90, action="create", kind="length")
        master = s.edit("sketch_3d", smooth=False, closed=True, name="Master",
                        stations=[dict(point=p) for p in [[0, 0, 0], [90, 0, 0], [90, 60, 0], [0, 60, 0]]],
                        coordinates=[dict(station=n, axis="x", formula="span") for n in (2, 3)])["featureID"]

        def pin(i):
            return dict(kind="fixed", stations=[i], pin=dict(source=master, station=i, translation=[0, 0, 10]))

        branch = s.edit("sketch_3d", smooth=False, constraints=[pin(1), pin(2)],
                        stations=[dict(point=[0, 0, 0]), dict(point=[1, 0, 0])])["featureID"]
        s.edit("spatial_loft", sources=[branch], profile="circle", width=4)
        rails = [dict(name=f"Rail {i+1}", profile="rectangle", width=10, height=20, wall=2,
                      startMiter=(i-1) % 4+1, endMiter=(i+2) % 4+1, to=(i+1) % 4+1,
                      **{"from": i+1}) for i in range(4)]
        predicted = s.edit("frame", source=master, members=rails, preview=True)
        assert not s.edit("frame")["members"]
        created = s.edit("frame", source=master, members=rails)
        assert math.isclose(predicted["totalBlankMM"], 340) and math.isclose(created["totalBlankMM"], 340)
        ids = [row["bodyID"] for row in created["members"]]
        thinner = dict(rails[0], featureID=created["members"][0]["featureID"], wall=1)
        changed = s.edit("frame", source=master, members=[thinner])["members"][0]
        assert changed["bodyID"] == ids[0] and changed["member"]["wall"] == 1
        expect_error(lambda: s.edit("sketch_3d", featureID=master, stationNumber=2, stationAction="remove"),
                     "renumber", message="Referenced station removed")
        set_length(s, "span", 120, action="set")
        revision = s.revision
        assert revision == s.reopen(path, compact=True)["revision"]
        final = s.edit("frame")
        assert [row["bodyID"] for row in final["members"]] == ids
        assert len(final["cutListCSV"].splitlines()) == 5 and math.isclose(final["totalBlankMM"], 400)
        assert s.edit("sketch_3d", featureID=branch)["stationsMM"][1] == [120, 0, 10]
        print("Master span 90 → 120 mm, four mitered blanks 340 → 400 mm, stable IDs and pinned sweep after reopen")


def leonardo(client, directory):
    source, = EXAMPLES.glob("276 Leonardo*.maccad")
    with DocSession.open_copy(client, source, directory) as s:
        assert not s.opened["rebuildIssues"], s.opened["rebuildIssues"]

        def inspect(half_span):
            rows = s.edit("frame")
            assert len(rows["members"]) == 164
            masters = {r["source"] for r in rows["members"]}
            tips = sorted(s.edit("sketch_3d", featureID=master)["stationsMM"][-1][0] for master in masters)
            assert tips == [-half_span, half_span], tips
            return [r["bodyID"] for r in rows["members"]], rows["totalBlankMM"]

        initial, old_total = inspect(680)
        set_length(s, "wing_span", 1440, action="set")
        changed, new_total = inspect(720)
        assert changed == initial and new_total > old_total
        assert not s.reopen(compact=True)["rebuildIssues"] and inspect(720) == (initial, new_total)
        print(f"Leonardo tips ±680 → ±720 mm, 164 blanks {old_total:.3f} → {new_total:.3f} mm after reopen")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    parser.add_argument("--leonardo", action="store_true", help="Also verify the wing span on a disposable Leonardo copy")
    args = parser.parse_args()
    with temp_client(args.executable, "--mcp-tools", "spatial,studies",
                     name="Frame exercise", timeout=60, isolate_home=True) as (session, directory):
        exercise(session, directory / "Test frame.maccad")
        if args.leonardo:
            leonardo(session, directory)
