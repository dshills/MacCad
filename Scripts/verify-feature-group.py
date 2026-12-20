#!/usr/bin/env python3
"""Rebuild the intermediate Spindle Cartridge flange using the Debug MCP host."""
import sys
from pathlib import Path

from maccad_mcp import DocSession, EXAMPLES, check, expect_error, temp_client


def main(executable):
    with temp_client(executable, name="feature-group", isolate_home=True) as (client, folder):
        check(client.call("list_library_parts")["temporary"], "Use a Debug build and with-maccad-scratch.py")
        with DocSession.open_copy(client, EXAMPLES / "16 Spindle Cartridge.maccad", folder) as source:
            before = source.manifest()
            features = before["features"]
            tip = next(row["id"] for row in features if row["name"] == "Flange Mounting Bolt Circle")
            expect_error(lambda: source.edit("save_library_part", name="Invalid", featureIDs=[tip, tip]), "distinct")
            expect_error(lambda: source.edit("save_library_part", name="Mixed", featureIDs=[tip], componentID="root"), "distinct")
            saved = source.edit("save_library_part", name="Housing blank", featureIDs=[tip])
            check(saved["features"] == [row["name"] for row in features[:3]], saved)
            check(saved["parameters"] == ["mounting_pcd"], saved)
            check(source.manifest() == before, "Source changed during capture")
            with DocSession.new(client) as target:
                preview = target.preview("insert_library_part", partID=saved["id"])
                check(not target.manifest()["features"], "Preview committed prematurely")
                target.apply(preview)
                inserted = target.manifest()
                check(len(inserted["bodies"]) == 1, inserted["bodies"])
                check(not ({row["id"] for row in features} & {row["id"] for row in inserted["features"]}), "Shared IDs")
                target.undo()
                check(not target.manifest()["features"], "Insertion should undo as one edit")
                target.redo()
                params = inserted["parameters"]
                params[0]["formula"]["text"] = "90 mm"
                target.edit("set_parameters", parameters=params)
                target.save(folder / "Replayed.maccad")
            with DocSession.open(client, folder / "Replayed.maccad") as reopened:
                edited = reopened.manifest()
                check(edited["parameters"][0]["formula"]["text"] == "90 mm", edited["parameters"])
                check(edited["features"][2]["parameters"]["pitchCircle"]["diameter"] == 90, edited["features"][2])
            check(source.manifest() == before, "Editing the group changed the source")
            print("Spindle housing replayed with three operations, eight flange holes, 88 to 90 mm PCD and one-step undo.")


if __name__ == "__main__":
    main(Path(sys.argv[1]))
