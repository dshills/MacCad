"""Verify face finishes with a real editor document, stdio and a fresh reopen."""
import sys
from maccad_mcp import DEFAULT_APP, DocSession, decode_png, expect_error, temp_client

with temp_client(sys.argv[1] if len(sys.argv)>1 else DEFAULT_APP, "--mcp-mode", "headless", name="Material Library", isolate_home=True) as (client, folder):
    with DocSession.new(client, template="Parametric Box") as doc:
        # UI-34. Realism remains selectable without a window or an attached drawable.
        assert doc.call("set_view", modelLighting="realism")["modelLighting"] == "realism"
        assert doc.call("studio", action="status")["viewportSamples"] == 0
        # UI-35. A material sheet is a read-only request.
        revision = doc.revision
        result = doc.call_with_content("studio", action="materials", materialQuery="leather", includeImage=True)
        decode_png(result, strict=True)
        assert doc.manifest()["revision"] == revision
        materials = result["structuredContent"]["materials"]
        assert {"leather", "blackLeather", "stitchedLeather"} <= {entry["appearance"] for entry in materials}
        body = doc.opened["bodies"][0]["id"]
        faces = doc.call("get_topology", body=body, kind="face")["items"]
        face = next(f["reference"] for f in faces if f.get("reference"))
        def edit(**args):
            return doc.edit("set_body", body=body, **args)
        def record():
            return next(b for b in doc.manifest()["bodies"] if b["id"] == body)
        walnut = dict(hex="#64372B", roughness=0.46, metallic=0, texture="wood",
                      grainAngleDegrees=37, grainScale=1.2, reflectivity=0.55)
        edit(customFinish=walnut)
        expect_error(lambda: edit(faceReference="not-a-face", appearance="steel"))
        expect_error(lambda: edit(faceReference=face, appearance="glass"))
        edit(faceReference=face, appearance="polishedGold")
        saved = record()
        assert saved["appearance"] == walnut and saved["faceFinishes"] == {face:"polishedGold"},saved
        doc.undo()
        assert not record().get("faceFinishes")
        doc.redo()
        doc.reopen(folder/"Coated.maccad")
        assert record()==saved
        edit(faceReference=face, clearFaceFinish=True)
        assert not record().get("faceFinishes")
        edit(customFinish=dict(walnut, opacity=0.65))
        assert record()["appearance"]["opacity"]==0.65
        doc.save()
        print("Custom material, face reference, rejection, undo, redo, save/reopen and removal verified.")
