#!/usr/bin/env python3
"""MOD-117/118/120/121. Exercise catalog, actual kernel previews and saved procurement in a disposable MCP session."""

import argparse
import math

from maccad_mcp import DEFAULT_APP, DocSession, temp_client


def exercise(client, folder, exhaustive, levels, codes, shard):
    first = client.call("standard_parts", limit=100)
    items = first["items"]
    while len(items) < first["total"]:
        page = client.call("standard_parts", offset=len(items), limit=100)
        assert page["items"], "catalog pagination stalled"
        items.extend(page["items"])
    by_code = {item["code"]: item for item in items}
    assert len(by_code) == len(items)
    assert {item["category"] for item in items} == set(first["categories"])
    assert client.call("standard_parts", query="M6 socket")["total"] >= 1
    assert client.call("standard_parts", shelf="favorites", code="T40", favorite=True)["total"] == 1
    assert client.call("standard_parts", shelf="favorites", code="T40", favorite=False)["total"] == 0
    assert client.call("standard_parts", shelf="recent", clearRecent=True)["total"] == 0
    print(f"{len(items)} stock entries, {len(first['categories'])} categories")
    sample = {"SHCS-M6", "WASHER-M6", "NUT-M6", "HEX-M6", "TNUT-M6", "STUD-M6", "BUTTON-M6", "CSK-M6",
              "6205", "RCH", "RB", "OC", "SHOULDER-M6", "LOCKWASHER-M6", "SET-M6",
              "T40", "CAST100", "FOOT40", "SLIDE450", "PULL128", "HINGE80", "LOCK300", "FAN40"}
    assert sample <= by_code.keys(), sample - by_code.keys()
    if codes:
        assert set(codes) <= by_code.keys(), set(codes) - by_code.keys()
    selection = set(codes) if codes else by_code.keys() if exhaustive else sample
    if shard:
        index, count = shard
        if not 1 <= index <= count:
            raise ValueError("Use a one-based shard index and a positive shard count")
        selection = [item["code"] for item in items if item["code"] in selection][index - 1::count]
    failures = []
    with DocSession.new(client) as doc:
        attempts = 0
        next_progress = 25
        for item in items:
            code = item["code"]
            if code not in selection:
                continue
            for detail in item["details"]:
                if levels and detail not in levels:
                    continue
                attempts += 1
                try:
                    plan = doc.edit("insert_standard_part", code=code, detail=detail, axis="x",
                                    centerMM=[3, 4, 5], preview=True)
                    doc.wait_plan(plan, compact=True, interval=0.01)
                except RuntimeError as error:
                    failures.append((code, detail))
                    print("FAILED", code, detail, str(error)[:390])
                else:
                    doc.apply(plan)
                    try:
                        result = doc.call("procurement")
                        rows = result["rows"]
                        if (result["unassignedQuantity"] or len(rows) != 1 or rows[0]["quantity"] != 1
                                or rows[0].get("part", {}).get("code") != code):
                            failures.append((code, detail))
                            print("FAILED", code, detail, "unexpected procurement", str(rows)[:280])
                    finally:
                        doc.undo()
            if attempts >= next_progress:
                print(attempts, code)
                next_progress += 25
        assert attempts > 0
        print(f"{attempts-len(failures)} of {attempts} kernel previews, purchases and undo cycles passed")
        examples = [
            ("SHCS-M6", {"finish": "brass", "dimensions": {"lengthMM": 18}}),
            ("SHCS-M6", {"finish": "stainless", "dimensions": {"lengthMM": 18}}),
            ("6205", {}), ("RCH", {}),
            ("T40", {"axis": "y", "dimensions": {"lengthMM": 725}}),
            ("CAST100", {}), ("CAST100", {}),
        ]
        for i, (code, settings) in enumerate(examples):
            plan = doc.edit("insert_standard_part", code=code, centerMM=[(i-4) * 150, 0, 0], preview=True, **settings)
            doc.apply(doc.wait_plan(plan, compact=True))
        recent = client.call("standard_parts", shelf="recent")["items"]
        assert [item["code"] for item in recent[:2]] == ["CAST100", "T40"]
        path = folder / "Hardware.maccad"
        doc.save(path)
    with DocSession.open(client, path) as reopened:
        report = reopened.call("procurement")
        assert not report["unassignedQuantity"], report
        rows = {row["part"]["code"]: row for row in report["rows"]}
        assert len(report["rows"]) == 6 and rows["CAST100"]["quantity"] == 2, report
        finishes = {row["part"]["material"] for row in report["rows"] if row["part"]["code"] == "SHCS-M6"}
        assert finishes == {"Brass", "Stainless steel"}, report
        for code in ("RCH", "6205"):
            assert rows[code]["quantity"] == 1 and len(rows[code]["memberIDs"]) > 3, report
        assert math.isclose(rows["T40"]["lengthMM"], 725, abs_tol=0.001), report
        print("Reopened two finishes, a bearing, a roller chain, two complete casters and a 725 mm extrusion.")
    if failures:
        raise RuntimeError(f"{len(failures)} failed previews: {failures}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", default=DEFAULT_APP)
    parser.add_argument("--all", action="store_true", help="Test every stock entry at every advertised detail level")
    parser.add_argument("--level", action="append", choices=["lightweight", "detailed", "manufacturing"])
    parser.add_argument("--code", action="append", help="Exercise one or more specific catalog entries")
    parser.add_argument("--shard", type=int, nargs=2, metavar=("INDEX", "COUNT"),
                        help="Test a one-based partition of the selected codes in a separate process")
    options = parser.parse_args()
    with temp_client(options.app, name="Standard Parts", isolate_home=True) as (mcp, tmp):
        exercise(mcp, tmp, options.all, options.level, options.code, options.shard)
