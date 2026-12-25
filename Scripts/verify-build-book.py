#!/usr/bin/env python3
"""DRAW-23. Exercise the illustrated book, native STEP handoff and a stale export on a copy."""
import argparse
import csv
import io
import json
from pathlib import Path
from zipfile import ZipFile

from maccad_mcp import DEFAULT_APP, DocSession, EXAMPLES, expect_error, param, temp_client


def check(client, scratch, source, output):
    required = {"maccad_" + x for x in ["build_book", "generate_build_book", "prepare_manufacturing", "export_build_book"]}
    assert required <= client.tool_names()
    with DocSession.open_copy(client, source, scratch, name="367 Officina Flywheel.maccad") as doc:
        assert not doc.opened["rebuildIssues"]
        first = doc.call("build_book", templateItems=[4])
        guide = first["guide"]
        assert guide["quantity"] == len({i for step in guide["steps"] for i in step["members"]}) == 6
        assert [s["label"] for s in guide["steps"]] == ["Base", "M6 axle", "Lower washer", "Rotor", "Top washer", "Locknut"]
        assert guide["steps"][3]["items"] == [4]
        assert any("10 mm wrench" in s for s in guide["tools"])
        assert guide["workshop"]["massGrams"] > 0
        print("Build Book", guide["revision"], guide["sequence"], guide["workshop"]["state"], guide["steps"][3])
        identity = dict(knownRevision=guide["revision"], knownDocumentID=guide["documentID"])
        assert not doc.call("build_book", **identity)["stale"]
        expect_error(lambda: doc.call("build_book", templateItems=[123]))
        pdf = scratch / "Book.pdf"
        result = doc.edit("generate_build_book", path=str(pdf), templateItems=[4])
        assert pdf.read_bytes().startswith(b"%PDF") and result["pageCount"] >= 11
        expect_error(lambda: doc.edit("generate_build_book", path=str(pdf)))
        expect_error(lambda: doc.edit("generate_build_book", path=str(scratch / "Wrong.zip")))
        path = scratch / "Kit.zip"
        report = doc.edit("prepare_manufacturing", path=str(path), templateItems=[4])
        with ZipFile(path) as z:
            assert z.testzip() is None and z.namelist() == report["files"] == first["packageFiles"]
            assert z.read("Assembly.step").startswith(b"ISO-10303-21")
            assert z.read("Build Book.pdf").startswith(b"%PDF")
            assert json.loads(z.read("Guide.json")) == guide
            rows = list(csv.DictReader(io.StringIO(z.read("Buy.csv").decode())))
            assert sum(int(row["quantity"]) for row in rows) == 4
            assert next(row for row in rows if row["code"] == "M6-W")["quantity"] == "2"
            assert "Cut.csv" not in z.namelist()
        print("Manufacturing package", report["pageCount"], "pages", report["files"])
        doc.edit("set_parameters", parameters=[param("rim_diameter", 76), param("port_diameter", 12)])
        after = doc.call("build_book", **identity)
        assert after["stale"] and after["guide"]["workshop"]["massGrams"] > guide["workshop"]["massGrams"]
        new_pdf = scratch / "Modified.pdf"
        expect_error(lambda: doc.call("export_build_book", revision=guide["revision"], path=str(new_pdf)))
        assert not new_pdf.exists()
        doc.edit("export_build_book", path=str(new_pdf), templateItems=[4])
        assert new_pdf.read_bytes().startswith(b"%PDF")
        print("Edited port", guide["workshop"]["massGrams"], "→", after["guide"]["workshop"]["massGrams"], "g")
        doc.save()
        if output:
            with output.open("xb") as dst:
                dst.write(pdf.read_bytes())


def check_workshop(client, scratch, source):
    with DocSession.open_copy(client, source, scratch) as doc:
        book = doc.call("build_book")
        guide = book["guide"]
        assert guide["quantity"] == doc.opened["activeBodyCount"]
        assert guide["quantity"] == len({i for step in guide["steps"] for i in step["members"]})
        assert "Cut.csv" in book["packageFiles"]
        assert any(r.get("lengthMM") == 520 for r in book["rows"])
        assert guide["unassigned"] == 0
        assert any(r.get("name") == "Printed Officina nameplate" and r["quantity"] == 1 for r in book["rows"])
        output = scratch / "Shop.pdf"
        report = doc.edit("generate_build_book", path=str(output))
        assert output.read_bytes().startswith(b"%PDF") and report["pageCount"] > len(guide["steps"])
        print("Full workshop", guide["quantity"], "bodies", len(guide["steps"]), "steps", report["pageCount"], "pages")


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--app", type=Path, default=DEFAULT_APP)
    cli.add_argument("--model", type=Path, default=EXAMPLES / "367 Officina Flywheel.maccad")
    cli.add_argument("--workshop", type=Path, help="Exercise the full Officina workshop on a disposable copy too")
    cli.add_argument("--book", type=Path, help="Keep the original book at a new .pdf path")
    args = cli.parse_args()
    if args.book and args.book.suffix.lower() != ".pdf":
        cli.error("Choose a new .pdf path")
    with temp_client(args.app, "--mcp-mode", "headless", name="BuildBook", isolate_home=True) as (client, scratch):
        if args.workshop:
            check_workshop(client, scratch, args.workshop)
        check(client, scratch, args.model, args.book)
