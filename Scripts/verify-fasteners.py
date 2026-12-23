"""MOD-119. Exercise the documented plate workflow through a disposable MCP host."""

import argparse
import json

from maccad_mcp import DEFAULT_APP, DocSession, REPO, expect_error, near, temp_client


def verify(doc, folder):
    guide = (REPO / "docs/mcp.md").read_text()
    steps = json.loads(guide.split("#### Fit a socket head", 1)[1].split("```json", 1)[1].split("```", 1)[0])
    assert steps[-1]["command"] == "maccad_socket_head_fastener"
    plan, _ = doc.run(steps=steps[:-1])
    plate = plan["results"][1]["bodyID"]
    edge = doc.call("get_topology", body=plate, space="authored", kind="edge", expectedCount=1,
                    filter=dict(radiusMM=3.3, nearPointMM=[0, 0, 0], withinMM=0.001))
    options = dict(seat=edge["items"][0]["selector"], nut=True, matching=True)
    revision = doc.revision
    report = doc.edit("place_fasteners", **options)
    assert doc.revision == revision and report["count"] == 2 and report["size"] == "m6", report
    near(report["radialClearanceMM"], 0.3)
    near(report["measuredGripMM"], 4)
    near(report["suggestedLengthMM"], 12)
    expect_error(lambda: doc.edit("place_fasteners", lengthMM=8, **options), "at least")
    bad = doc.preview("place_fasteners", status="failed", washer=True, preview=True, **options)
    assert "overlap" in bad["message"].lower(), bad
    assert len(doc.manifest()["bodies"]) == 1
    preview = doc.preview("place_fasteners", size="m6", preview=True, **options)
    assert doc.edit("check_assembly", planId=preview["planId"])["passed"]
    doc.apply(preview)
    expect_error(lambda: doc.edit("place_fasteners", revision=revision, **options))
    doc.undo()
    assert len(doc.manifest()["bodies"]) == 1
    doc.redo()
    opened = doc.reopen(folder / "Counterbores.maccad", compact=True)
    assert not opened["rebuildIssues"] and opened["activeBodyCount"] == 5, opened
    assert doc.edit("check_assembly")["passed"]
    purchased = [row for row in doc.call("procurement")["rows"] if row.get("part")]
    assert sorted((row["part"]["code"], row["quantity"]) for row in purchased) == [("NUT-M6", 2), ("SHCS-M6", 2)], purchased
    print("Two M6 × 12 mm screws and two nuts. Washer interference rejected. Undo, redo, reopen, fit and purchase list passed.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", nargs="?", default=DEFAULT_APP)
    with temp_client(parser.parse_args().app, "--mcp-mode", "headless", name="Fastener placement",
                     isolate_home=True) as (client, scratch):
        with DocSession.new(client) as session:
            verify(session, scratch)
