#!/usr/bin/env python3
"""Replace the Spindle Cartridge with a STEP round-trip, retaining assembly identities."""
import math
import sys
from pathlib import Path

from maccad_mcp import DocSession, EXAMPLES, check, expect_error, temp_client


def exercise(client, root):
    with (DocSession.open_copy(client, EXAMPLES / "16 Spindle Cartridge.maccad", root) as source,
          DocSession.new(client) as replacement, DocSession.new(client) as assembly):
        path = root / "Cartridge.step"
        source.call("export_model", path=str(path), format="step")
        replacement.edit("import_step", path=str(path))
        replacement.save(root / "Replacement.maccad")

        def ref(doc):
            return dict(document=doc.id, revision=doc.revision)

        tool = "edit_assembly_link"
        assembly.run(tool, action="insert", source=ref(source), name="Spindle", translationMM=[100, 0, 0])
        link, = assembly.call("list_assembly_links")["items"]
        args = dict(featureID=link["featureID"], source=ref(replacement))
        slots = assembly.edit(tool, action="repairCandidates", **args)["items"]
        check(len(slots) == 2 and not any(slot["preserved"] for slot in slots), slots)
        mapping = []
        for slot in slots:
            options = assembly.edit(tool, action="repairCandidates", bodyID=slot["localBodyID"], **args)
            best, other = options["items"]
            check(best["score"] < other["score"] and best["centerDistanceMM"] < 1e-4, options)
            check(abs(best["volumeChangePercent"]) < 0.01, best)
            mapping.append(dict(localBodyID=slot["localBodyID"], sourceBodyID=best["sourceBodyID"]))
        expect_error(lambda: assembly.edit(tool, action="repair", mapping=mapping[:1], **args), "Match every")
        plan = assembly.preview(tool, action="repair", mapping=mapping, **args)
        check(assembly.call("list_assembly_links")["items"] == [link], "Preview modified the accepted link")
        assembly.apply(plan)
        assembly.save(root / "Assembly.maccad")
        assembly.reopen(save=False)
        updated, = assembly.call("list_assembly_links")["items"]
        check(updated["sourceID"] != link["sourceID"], updated)
        check(updated["featureID"] == link["featureID"] and set(updated["bodies"]) == set(link["bodies"]), updated)
        check(dict(zip(updated["bodies"], updated["sourceBodies"])) ==
              {row["localBodyID"]: row["sourceBodyID"] for row in mapping}, updated)
        print("Spindle Cartridge · two new STEP source identities · incomplete map rejected · assembly IDs preserved on reopen")


def confirm_support(client, root):
    with DocSession.new(client) as stock, DocSession.new(client) as replacement, DocSession.new(client) as assembly:
        for doc, depth in [(stock, 4), (replacement, 7)]:
            profile = doc.edit("create_sketch", shape="rectangle", width=60, height=40, origin=[0, 0], plane="XY")
            doc.edit("extrude", sketch=profile["feature"]["id"], distance=depth)
            doc.save(root / f"Record-{depth}.maccad")
        tool = "edit_assembly_link"
        assembly.run(tool, action="insert", source=dict(document=stock.id, revision=stock.revision), name="Block")
        link, = assembly.call("list_assembly_links")["items"]
        local, = link["bodies"]
        face = assembly.call("get_topology", body=local, kind="face", space="authored", expectedCount=1,
                             filter=dict(surface="plane", nearPointMM=[30, 20, 4], withinMM=.001))["items"][0]["selector"]
        assembly.run("hole", diameter=6, placement=dict(type="face", face=face, origin="faceCentroid", center=[0, 0]),
                     depth=dict(type="throughAll"))
        args = dict(featureID=link["featureID"], source=dict(document=replacement.id, revision=replacement.revision))
        slot, = assembly.edit(tool, action="repairCandidates", **args)["items"]
        support, = slot["supports"]
        body, = assembly.edit(tool, action="repairCandidates", bodyID=local, **args)["items"]
        planes = assembly.edit(tool, action="repairCandidates", sourceBodyID=body["sourceBodyID"], **args)["items"]
        top = next(plane for plane in planes if plane["normal"][2] > .999)
        _, updated = assembly.run(tool, action="repair", mapping=[dict(localBodyID=local, sourceBodyID=body["sourceBodyID"])],
                                  supports=[dict(featureID=support["featureID"], input=support["input"], face=top["face"])], **args)
        check(math.isclose(updated["bodies"][0]["volumeMM3"], (60 * 40 - math.pi * 9) * 7), updated)
        assembly.save(root / "Repaired.maccad")
        print("Planar face · transferred a Ø6 through-hole from a 4 mm to a 7 mm plate")


if __name__ == "__main__":
    with temp_client(Path(sys.argv[1]), name="reference-repair", isolate_home=True) as (client, root):
        exercise(client, root)
        confirm_support(client, root)
