"""Recombine Argento housing finishes and hood geometry on an isolated MCP copy."""
import sys
from maccad_mcp import DEFAULT_APP, DocSession, decode_png, expect_error, find_example, temp_client

with temp_client(sys.argv[1] if len(sys.argv) > 1 else DEFAULT_APP, "--mcp-mode", "headless",
                 name="Argento branches", isolate_home=True) as (client, folder):
    with DocSession.open_copy(client, find_example("296"), folder) as doc:
        original = doc.manifest()
        ids = {b["name"]: b["id"] for b in original["bodies"]}
        top = ids["Top shell"]
        options = [
            dict(name="Long hood", dimensions=[dict(name="hood_depth", value=9.5)]),
            dict(name="Bronze", finishes=[dict(bodies=[top], appearance="brushedBronze")]),
            dict(name="No such driver", dimensions=[dict(name="missing", value=2)]),
        ]
        comparison = doc.edit("design_options", alternatives=options, includeImage=False)
        assert [r["eligible"] for r in comparison["alternatives"]] == [True, True, False], comparison
        token = comparison["reviewID"]
        expect_error(lambda: doc.edit("design_options", reviewID=token,
                                       branches=[dict(name="Blocked", dimensionsFrom="No such driver")]))
        mix = dict(name="Special", dimensionsFrom="Long hood", finishesFrom="Bronze", onlyBodies=[top])
        image = doc.call_with_content("design_options", revision=doc.revision, reviewID=token, branches=[mix],
                                      yawDegrees=22, pitchDegrees=5)
        decode_png(image,strict=True)
        result = image["structuredContent"]
        assert result["panelCount"] == 2 and result["alternatives"][0]["eligible"],result
        assert result["recipes"][0]["dimensions"] == options[0]["dimensions"]
        assert doc.manifest() == original
        expect_error(lambda: doc.edit("design_options",reviewID=token,name="Bronze"))
        plan = doc.preview("design_options", reviewID=result["reviewID"], name="Special")
        doc.apply(plan)
        edited = doc.manifest()
        assert next(b for b in edited["bodies"] if b["id"] == top)["appearance"] == "brushedBronze"
        assert edited["parameters"] != original["parameters"]
        doc.undo()
        restored = doc.manifest()
        assert restored["parameters"] == original["parameters"] and restored["bodies"] == original["bodies"]
        doc.save()
        print("Argento comparison, blocked branch, synchronized camera, selective adoption, stale token and undo verified.")
