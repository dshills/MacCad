#!/usr/bin/env python3
"""Exercise Meridian's ordered PDF and BOM package on a disposable native document."""
import csv
import io
import json
import sys
from zipfile import ZipFile

from maccad_mcp import DocSession, find_example, temp_client


def verify(client, folder):
    with DocSession.open_copy(client, find_example("18"), folder) as doc:
        original = doc.call("list_configurations")
        selected = original["configurations"][::-1]
        ids = [item["id"] for item in selected]
        path = folder / "Meridian.zip"
        result = doc.edit("export_configuration_drawings", configurationIDs=ids, path=str(path))
        assert result["drawingCount"] == result["bomCount"] == len(selected) == 2
        assert doc.call("list_configurations") == original
        with ZipFile(path) as archive:
            assert archive.testzip() is None
            rows = json.loads(archive.read("manifest.json"))["configurations"]
            assert [row["configurationId"] for row in rows] == ids
            totals = []
            for row in rows:
                assert row["pages"] >= 2 and archive.read(row["drawing"]).startswith(b"%PDF")
                bom = list(csv.DictReader(io.StringIO(archive.read(row["bom"]).decode())))
                assert sum(int(item["quantity"]) for item in bom) == row["quantity"]
                total = sum(int(item["quantity"]) * float(item["unit_volume_mm3"]) for item in bom)
                totals.append(total)
                print(row["name"], row["pages"], "pages,", row["quantity"], "parts,", round(total, 2), "mm³")
            assert totals[0] != totals[1], "The two guard configurations should have different volumes."


if __name__ == "__main__":
    with temp_client(sys.argv[1], name="configuration-drawings", isolate_home=True) as (client, folder):
        verify(client, folder)
