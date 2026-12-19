#!/usr/bin/env python3
"""Reimport a mounting plate as history-free STEP and resize one recognized bore."""
import sys
from maccad_mcp import DocSession, EXAMPLES, expect_error, temp_client

with temp_client(sys.argv[1], name="features", isolate_home=True) as (client, root):
    step = str(root / "plate.step")
    with DocSession.open_copy(client, EXAMPLES / "02 Counterbored Mounting Plate.maccad", root) as src:
        src.call("export_model", format="step", path=step)
    with DocSession.new(client) as s:
        body = s.edit("import_step", path=step)["bodies"][0]["id"]
        faces = s.call("recognize_features", body=body, kind="bore")
        print([(r["familyCount"], r["radiusMM"], r["depthMM"]) for r in faces["items"]])
        assert faces["count"] >= 2
        smallest = min(faces["items"], key=lambda r: r["radiusMM"])
        assert smallest["familyCount"] > 1
        wanted = smallest["radiusMM"] + 0.2
        edit = dict(operation="diameter", support=smallest["selector"], diameter=wanted*2)
        s.edit("edit_face", preview=True, **edit)
        s.edit("edit_face", **edit)
        expect_error(lambda: s.edit("edit_face", **edit))
        s.save(root / "updated.maccad")
        s.reopen()
        updated = s.call("recognize_features", body=body, kind="bore")
        assert updated["count"] == faces["count"]
        assert sum(abs(r["radiusMM"] - wanted) < 1e-6 for r in updated["items"]) == 1
        print("One imported bore enlarged by 0.4 mm, stale selector rejected and STEP edit reopened.")
