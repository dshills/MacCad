#!/usr/bin/env python3
"""Regroup an Imperial cartridge pair, lift both, then adjust one local position."""
import csv
from pathlib import Path
import sys

from maccad_mcp import DocSession, find_example, step, temp_client


def components(session):
    return {row["name"]: row for row in session.call("list_components")["components"]}


def verify(client, folder):
    with DocSession.open_copy(client, find_example("245"), folder) as doc:
        original = components(doc)
        before = doc.call("parts_list")
        first, second = [original[f"Cartridge {i}"]["id"] for i in (1, 2)]
        plan = doc.preview(steps=[
            step("create_component", "pair", name="Service Pair"),
            step("nest_component", componentID=first, parentID="$pair"),
            step("nest_component", componentID=second, parentID="$pair"),
            step("place_component", componentID="$pair", translationMM=[0, 0, 20])
        ])
        assert components(doc) == original
        doc.apply(plan)
        lifted = components(doc)
        pair = lifted["Service Pair"]
        assert pair["childIDs"] == [first, second]
        nested = doc.call("parts_list")
        rows = nested["rows"]
        assert nested["totalQuantity"] == before["totalQuantity"]
        assert abs(nested["totalVolumeMM3"] - before["totalVolumeMM3"]) < 1e-5
        assert len({r["assemblyItem"] for r in rows}) == len(rows)
        assert {r["componentID"] for r in rows if r["assemblyPath"][:1] == ["Service Pair"]} == {first, second}
        path = folder / "Nested.csv"
        doc.edit("export_parts_list_csv", path=str(path))
        with path.open(encoding="utf-8", newline="") as stream:
            lines = list(csv.DictReader(stream))
        for item, (row, line) in enumerate(zip(rows, lines, strict=True), 1):
            assert item == row["item"] == int(line["item"])
            assert row["assemblyItem"] == line["assembly_item"]
            assert " / ".join(row["assemblyPath"]) == line["assembly_path"]
            assert row["quantity"] == int(line["quantity"])
        print(f'Nested BOM · {len(rows)} numbered rows, {nested["totalQuantity"]} occurrences · CSV and MCP agree')
        for i in range(1, 7):
            row = lifted[f"Cartridge {i}"]
            assert row["translationMM"] == [0, 0, 68 if i <= 2 else 48]
            assert row["localTranslationMM"] == [0, 0, 48]
        if len(sys.argv) > 2:
            doc.call("export_image", subject="viewport", path=str(Path(sys.argv[2]).resolve()), overwrite=True)
        doc.run("place_component", componentID=first, space="parent", translationMM=[0, 0, 58])
        doc.run("nest_component", componentID=pair["id"], mode="rigid")
        doc.reopen(compact=True)
        saved = components(doc)
        assert saved["Cartridge 1"]["translationMM"] == [0, 0, 78]
        assert saved["Cartridge 2"]["translationMM"] == [0, 0, 68]
        assert saved["Service Pair"]["mode"] == "rigid"
        doc.run("nest_component", componentID=pair["id"], mode="flexible")
        doc.run("nest_component", componentID=first, parentID="root")
        assert components(doc)["Cartridge 1"]["localTranslationMM"] == [0, 0, 78]
        doc.undo()
        assert components(doc)["Cartridge 1"]["localTranslationMM"] == [0, 0, 58]
        doc.save()
        print("Imperial verified. Lifted two cartridges to Z68. Four stayed at Z48. Local edit, rigid reopen and undo passed.")


if __name__ == "__main__":
    with temp_client(sys.argv[1], name="hierarchy", isolate_home=True) as (client, folder):
        verify(client, folder)
