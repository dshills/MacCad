#!/usr/bin/env python3
"""Exercise Make It Fit on First Plate in a disposable headless session."""
import argparse
from pathlib import Path
import xml.etree.ElementTree as ET

from maccad_mcp import DEFAULT_APP, DocSession, EXAMPLES, decode_png, temp_client


def check(client, directory, proofs):
    with DocSession.open_copy(client, EXAMPLES / "01 First Plate.maccad", directory, compact=False) as doc:
        body = doc.opened["bodies"][0]["id"]
        fit = dict(kind="split", body=body, widthMM=52, depthMM=52, heightMM=34,
                   marginMM=5, sizeMM=4, lengthMM=5, clearanceMM=0.25)
        profile = dict(width=52, depth=52, height=34, margin=5)
        old = doc.revision
        assert doc.edit("print_studio", action="plan", profile=profile)["blocked"]
        answer = doc.edit("maker_tools", action="suggest", **fit)
        assert answer["axis"] == "x" and answer["pieces"] == 2 and len(answer["seamsMM"]) == 1
        assert ET.fromstring(answer["assemblySVG"]).tag == "{http://www.w3.org/2000/svg}svg"
        assert old == doc.revision
        plan, _ = doc.run("maker_tools", action="preview", **fit)
        assert len(plan["bodies"]) == 2 and doc.revision != old
        for p in plan["bodies"]:
            assert abs(p["maximumMM"][0] - p["minimumMM"][0] - 32.5) < 0.0001
        doc.undo()
        assert not doc.edit("maker_tools", action="suggest", **fit).get("alreadyFits")
        doc.redo()
        opened = doc.reopen(compact=True)
        assert opened["activeBodyCount"] == 2 and not opened["rebuildIssues"]
        reviewed = doc.edit("print_studio", action="plan", profile=profile)
        assert not reviewed["blocked"], reviewed
        if proofs:
            png = decode_png(doc.call_with_content("print_studio", action="render", revision=doc.revision,
                                                   reviewID=reviewed["reviewID"], plate=1), strict=True)
            proofs.mkdir(parents=True, exist_ok=True)
            (proofs / "make-it-fit.svg").write_text(answer["assemblySVG"])
            (proofs / "make-it-fit-plate.png").write_bytes(png)
        print("First Plate 60 × 40 × 8 mm split into two 32.5 mm sections. SVG, preview, undo, redo, save, reopen and plate fit passed.")


def captive(client, directory):
    with DocSession.open_copy(client, EXAMPLES / "01 First Plate.maccad", directory,
                              name="Captive.maccad", compact=False) as doc:
        body = doc.opened["bodies"][0]["id"]
        for kind in ("hinge", "bearing"):
            plan, _ = doc.run("maker_tools", kind=kind, body=body, action="preview", clearanceMM=0.25)
            assert len(plan["bodies"]) == 2
            for gap in (0.2, 0.35):
                reviewed = doc.edit("print_studio", action="plan", profile=dict(clearance=gap), assembled=True)
                assert not reviewed["blocked"] and len(reviewed["report"]["placements"]) == 2, reviewed
                gaps = [f["value"] for f in reviewed["report"]["findings"] if f["kind"] == "clearance"]
                assert len(gaps) == int(gap > 0.25), gaps
                if gaps:
                    assert abs(gaps[0] - 0.25) < 0.0001
            doc.undo()
        doc.save()
        print("Captured hinge and bearing preserve 0.25 mm clearance in print-in-place planning.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", nargs="?", type=Path, default=DEFAULT_APP)
    parser.add_argument("--proofs", type=Path)
    args = parser.parse_args()
    with temp_client(args.executable, "--mcp-mode", "headless", "--mcp-tools", "printing",
                     isolate_home=True, name="Make It Fit") as (client, directory):
        check(client, directory, args.proofs)
        captive(client, directory)
