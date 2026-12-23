#!/usr/bin/env python3
"""MOD-120/121 · Exercise the motion MCP catalog in a temporary home."""
from pathlib import Path
import argparse
import csv
from maccad_mcp import DEFAULT_APP, DocSession, temp_client


def run(app):
    with temp_client(app, "--mcp-tools", "motion", name="Purchasing", isolate_home=True) as (client, tmp):
        with DocSession.new(client) as doc:
            for i, (code, x) in enumerate([("CAST100", 0), ("CAST100", 200), ("T40", 400)]):
                variant = {"lengthMM": 725} if code == "T40" else {}
                proposal = doc.edit("insert_standard_part", code=code, dimensions=variant, preview=True,
                                    centerMM=[x, 0, 0], axis="z", prefix=f"stock{i}")
                doc.apply(doc.wait_plan(proposal))
            report = doc.call("procurement")
            assert report["complete"] and report["unassignedQuantity"] == 0, report
            stock = {r["part"]["code"]: r for r in report["rows"]}
            assert len(report["rows"]) == 2 and stock["T40"]["lengthMM"] == 725, report
            caster = stock["CAST100"]
            assert caster["quantity"] == 2 and len(caster["memberIDs"]) > 2
            assert report["unpricedPurchases"] == 2
            price = dict(caster["part"], unitPrice=35.25, manufacturer="Sample Works",
                         partNumber="Example 01", supplierURL="https://example.com/parts/01")
            args = dict(firstMember=caster["memberIDs"][0], procurement=price)
            previous = doc.revision
            updated = doc.edit("set_procurement", **args)
            assert updated["pricedSubtotalUSD"] == 70.5 and updated["unpricedPurchases"] == 0, updated
            try:
                doc.edit("set_procurement", **args, revision=previous)
            except RuntimeError as error:
                assert "revision" in str(error).lower(), error
            else:
                raise AssertionError("A stale purchase edit was accepted")
            doc.save(tmp / "Order.maccad")
            doc.reopen(save=False)
            report = doc.call("procurement")
            assert report["pricedSubtotalUSD"] == 70.5 and len(report["rows"]) == 2
            for category, code in (("buy", "CAST100"), ("cut", "T40")):
                path = tmp / f"{category}.csv"
                result = doc.edit("export_procurement_csv", scope=category, path=str(path))
                assert result["rowCount"] == 1
                with path.open(newline="") as stream:
                    row, = csv.DictReader(stream)
                assert row["code"] == code
                if category == "buy":
                    assert float(row["subtotal_usd"]) == 70.5 and row["quantity"] == "2"
                else:
                    assert float(row["total_length_mm"]) == 725
            print("Two grouped casters, 725 mm rail, price, stale revision, save/reopen and both CSV exports passed.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=DEFAULT_APP)
    run(parser.parse_args().app)
