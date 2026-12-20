#!/usr/bin/env python3
"""Regroup an Imperial cartridge pair, lift both, then adjust one local position."""
from pathlib import Path
import sys

from maccad_mcp import DocSession, find_example, step, temp_client


def components(session):
    return {row["name"]: row for row in session.call("list_components")["components"]}


def verify(client, folder):
    with DocSession.open_copy(client, find_example("245"), folder) as doc:
        original = components(doc)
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
