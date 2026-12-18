#!/usr/bin/env python3
"""Verify the native skeleton-to-cut-list workflow in a temporary MCP document."""
import argparse
import math
import os
from pathlib import Path
import sys
import tempfile
import time

from maccad_mcp import Client


def exercise(client, path):
    doc = client.call("new_document")
    document, revision = doc["id"], doc["revision"]

    def call(tool, **values):
        nonlocal revision
        result = client.call(tool, document=document, revision=revision, **values)
        if values.get("preview"):
            assert result["revision"] == revision
        revision = result["revision"]
        return result

    def span(length, **fields):
        nonlocal revision
        plan = client.call("edit_parameter", document=document, revision=revision, name="span",
                           formula=dict(text=f"{length} mm", lengthUnit="mm"), **fields)
        until = time.monotonic() + 30
        while time.monotonic() < until:
            state = client.call("plan_status", document=document)
            assert state["planId"] == plan["planId"]
            if state["status"] != "preparing":
                assert state["status"] == "ready", state
                revision = client.call("apply_plan", document=document, planId=plan["planId"])["revision"]
                return
            time.sleep(.03)
        raise TimeoutError("Parameter preview took too long")

    span(90, action="create", kind="length")
    master = call("sketch_3d", smooth=False, closed=True, name="Master",
                  stations=[dict(point=p) for p in [[0, 0, 0], [90, 0, 0], [90, 60, 0], [0, 60, 0]]],
                  coordinates=[dict(station=n, axis="x", formula="span") for n in (2, 3)])["featureID"]

    def pin(i):
        return dict(kind="fixed", stations=[i], pin=dict(source=master, station=i, translation=[0, 0, 10]))

    branch = call("sketch_3d", smooth=False, constraints=[pin(1), pin(2)],
                  stations=[dict(point=[0, 0, 0]), dict(point=[1, 0, 0])])["featureID"]
    call("spatial_loft", sources=[branch], profile="circle", width=4)
    rails = [dict(name=f"Rail {i+1}", profile="rectangle", width=10, height=20, wall=2,
                  startMiter=(i-1) % 4+1, endMiter=(i+2) % 4+1, to=(i+1) % 4+1,
                  **{"from": i+1}) for i in range(4)]
    predicted = call("frame", source=master, members=rails, preview=True)
    assert not call("frame")["members"]
    created = call("frame", source=master, members=rails)
    assert math.isclose(predicted["totalBlankMM"], 340)
    assert math.isclose(created["totalBlankMM"], 340)
    ids = [row["bodyID"] for row in created["members"]]
    row = created["members"][0]
    thinner = dict(rails[0], featureID=row["featureID"], wall=1)
    changed = call("frame", source=master, members=[thinner])["members"][0]
    assert changed["bodyID"] == ids[0] and changed["member"]["wall"] == 1
    try:
        call("sketch_3d", featureID=master, stationNumber=2, stationAction="remove")
    except RuntimeError as error:
        assert "renumber" in str(error), error
    else:
        raise AssertionError("Referenced station removed")
    span(120, action="set")
    client.call("save_document", document=document, path=str(path))
    client.call("close_document", document=document)
    opened = client.call("open_document", path=str(path), compact=True)
    document = opened["id"]
    assert revision == opened["revision"]
    final = call("frame")
    assert [row["bodyID"] for row in final["members"]] == ids
    assert len(final["cutListCSV"].splitlines()) == 5
    assert math.isclose(final["totalBlankMM"], 400)
    assert call("sketch_3d", featureID=branch)["stationsMM"][1] == [120, 0, 10]
    client.call("close_document", document=document)
    print("Master span 90 → 120 mm, four mitered blanks 340 → 400 mm, stable IDs and pinned sweep after reopen")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as directory:
        env = dict(os.environ, HOME=directory, CFFIXED_USER_HOME=directory, MACCAD_BACKGROUND_TESTS="1")
        with Client(str(args.executable.resolve()), sys.stderr, "--mcp-tools", "spatial,studies", env=env) as session:
            session.initialize("Frame exercise")
            exercise(session, Path(directory) / "Test frame.maccad")
