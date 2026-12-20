#!/usr/bin/env python3
"""Replace the Spindle Cartridge with a STEP round-trip, retaining assembly identities."""
import math
import sys
from pathlib import Path

from maccad_mcp import DocSession, EXAMPLES, check, expect_error, formula, temp_client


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
            check(slot["suggestedSourceBodyID"] == best["sourceBodyID"], slot)
            mapping.append(dict(localBodyID=slot["localBodyID"], sourceBodyID=slot["suggestedSourceBodyID"]))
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


def resized_support(client, root):
    with (DocSession.open_copy(client, EXAMPLES / "01 First Plate.maccad", root) as stock,
          DocSession.new(client) as assembly):
        tool = "edit_assembly_link"
        assembly.run(tool, action="insert", source=dict(document=stock.id, revision=stock.revision), name="Plate")
        link, = assembly.call("list_assembly_links")["items"]
        local, = link["bodies"]
        face = assembly.call("get_topology", body=local, kind="face", space="authored", expectedCount=1,
                             filter=dict(surface="plane", nearPointMM=[30, 20, 8], withinMM=.001))["items"][0]["selector"]
        assembly.run("hole", diameter=6, placement=dict(type="face", face=face, origin="faceCentroid", center=[0, 0]),
                     depth=dict(type="throughAll"))
        for height in (14, 10):
            stock.run("edit_parameter", action="set", name="plate_thickness", formula=formula(f"{height} mm"))
            stock.save()
            args = dict(featureID=link["featureID"], source=dict(document=stock.id, revision=stock.revision))
            slot, = assembly.edit(tool, action="repairCandidates", **args)["items"]
            support, = slot["supports"]
            check(.8 <= support["confidence"] <= 1 and support["kind"] == "face", support)
            planes = assembly.edit(tool, action="repairCandidates", sourceBodyID=slot["priorSourceBodyID"], **args)["items"]
            top, = [plane for plane in planes if plane["normal"][2] > .999]
            check(support["suggestedOrdinal"] == top["face"], support)
            before = assembly.revision
            plan = assembly.preview(tool, action="repair", autoMatch=True, **args)
            check(assembly.revision == before, "Preview changed assembly")
            assembly.apply(plan)
            assembly.save(root / "Drilled.maccad")
            assembly.reopen(save=False)
            body, = assembly.model()["document"]["bodies"]
            check(body["id"] == local and math.isclose(body["volumeMM3"], (2400 - math.pi * 9) * height), body)
        print("First Plate · Ø6 through-hole on +Z accepted at 8 → 14 → 10 mm through two automatic repair previews and reopens")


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
        check(support["kind"] == "face" and slot["dependencies"], slot)
        for kind, count in (("edge", 12), ("vertex", 8)):
            choices = assembly.edit(tool, action="repairCandidates", sourceBodyID=body["sourceBodyID"], topology=kind, **args)
            check(choices["total"] == count and all(kind in candidate for candidate in choices["items"]), choices)
        planes = assembly.edit(tool, action="repairCandidates", sourceBodyID=body["sourceBodyID"], **args)["items"]
        top = next(plane for plane in planes if plane["normal"][2] > .999)
        _, updated = assembly.run(tool, action="repair", mapping=[dict(localBodyID=local, sourceBodyID=body["sourceBodyID"])],
                                  supports=[dict(featureID=support["featureID"], input=support["input"], face=top["face"])], **args)
        check(math.isclose(updated["bodies"][0]["volumeMM3"], (60 * 40 - math.pi * 9) * 7), updated)
        assembly.save(root / "Repaired.maccad")
        print("Planar face · transferred a Ø6 through-hole from a 4 mm to a 7 mm plate")


def resize_set(client, root):
    with DocSession.new(client) as block, DocSession.new(client) as kit, DocSession.new(client) as machine:
        def add(doc, x, thickness):
            profile = doc.edit("create_sketch", shape="rectangle", width=60, height=40, origin=[x, 0], plane="XY")
            doc.edit("extrude", sketch=profile["feature"]["id"], distance=thickness)

        def ref(doc):
            return dict(document=doc.id, revision=doc.revision)

        add(block, 0, 4)
        add(kit, 0, 4)
        add(kit, 80, 9)
        block.save(root / "Bracket.maccad")
        kit.save(root / "Kit.maccad")
        tool = "edit_assembly_link"
        machine.run(tool, action="insert", source=ref(block), name="Bracket")
        link, = machine.call("list_assembly_links")["items"]
        body, = link["bodies"]
        for source in (kit, block):
            args = dict(featureID=link["featureID"], source=ref(source))
            review = machine.edit(tool, action="repairCandidates", **args)
            grow = source is kit
            check((review["addedCount"], review["retireCount"]) == ((1, 0) if grow else (0, 1)), review)
            args["mapping"] = [dict(localBodyID=item["localBodyID"], sourceBodyID=item["suggestedSourceBodyID"])
                               for item in review["items"] if "suggestedSourceBodyID" in item]
            check(len(args["mapping"]) == 1 and args["mapping"][0]["localBodyID"] == body, args)
            if not grow:
                expect_error(lambda: machine.edit(tool, action="repair", **args), "Match every")
                args["retire"] = [item["localBodyID"] for item in review["items"] if item["localBodyID"] != body]
            plan, accepted = machine.run(tool, action="repair", **args)
            check(len(accepted["bodies"]) == (2 if grow else 1), plan)
        machine.save(root / "Bracket-assembly.maccad")
        machine.reopen(save=False)
        result, = machine.call("list_assembly_links")["items"]
        check(result["bodies"] == [body] and result["sourceID"] == link["sourceID"], result)
        print("Bracket kit · 1 → 2 → 1 solids · original ID held through additions, explicit retirement and reopen")


def native_batch(client, root):
    with DocSession.open_copy(client, EXAMPLES / "02 Counterbored Mounting Plate.maccad", root) as plate:
        tool = "reference_repair"
        row, = plate.edit(tool, action="audit")["items"]
        args = dict(featureID=row["featureID"], input=row["input"])
        blank, = plate.edit(tool, action="targets", **args)["items"]
        faces = plate.edit(tool, action="targets", bodyID=blank["bodyID"], **args)["items"]
        bottom = next(face for face in faces if face["normal"][2] < -0.999)
        change = dict(**args, bodyID=blank["bodyID"], producerID=blank["producerID"],
                      ordinal=bottom["ordinal"], shared=True)
        before = plate.revision
        plan = plate.preview(tool, action="batch", changes=[change])
        check(plate.revision == before, "Preview changed source")
        plate.apply(plan)
        plate.save()
        plate.reopen(save=False)
        updated, = plate.edit(tool, action="audit")["items"]
        check(updated["featureID"] == row["featureID"] and updated["reference"] != row["reference"]
              and "featureIssue" not in updated, updated)
        print("Four counterbores · moved the shared seat to the underside and reopened the native model")


if __name__ == "__main__":
    with temp_client(Path(sys.argv[1]), name="reference-repair", isolate_home=True) as (client, root):
        exercise(client, root)
        resized_support(client, root)
        confirm_support(client, root)
        resize_set(client, root)
        native_batch(client, root)
