#!/usr/bin/env python3
"""Check removal, elapsed time, fixture warnings and native images via MCP on two disposable setups."""
import argparse
import math
from pathlib import Path
import shutil
import struct
import sys
import tempfile

from maccad_mcp import Client


def verify(client, example, process, temp, target):
    working = shutil.copytree(example, temp / example.name)
    doc = client.call("open_document", path=str(working), compact=True)
    handle = doc["id"]
    try:
        manifest = client.call("get_model", document=handle)["manifest"]
        body, = manifest["bodies"]
        args = dict(document=handle, revision=doc["revision"], body=body["id"])
        recognition = "recognize_turning" if process == "lathe" else "recognize_plate"
        shop = client.call(recognition, **args, readings=[])["shop"]

        def snapshot(t, **options):
            return client.call("simulate_stock", **args, process=process, fraction=t, **options)

        final = snapshot(1)
        assert final["sequence"] == [op["id"] for op in shop["operations"]]
        assert math.isclose(final["frame"]["removedMM3"], shop["removalMM3"])
        assert math.isclose(final["frame"]["remainingMM3"], shop["stockVolumeMM3"] - shop["removalMM3"])
        assert final["frame"]["excessMM3"] == 0
        assert snapshot(0)["frame"]["removedMM3"] == 0
        for bad in [dict(sequence=final["sequence"][:-1]), dict(sequence=[final["sequence"][0]] * len(final["sequence"]))]:
            try:
                snapshot(0.4, **bad)
            except RuntimeError as e:
                if "every operation ID" not in str(e):
                    raise
            else:
                raise AssertionError("Invalid sequence accepted")
        settings = dict(autoSequence=True, stockPitchMM=5)
        if process == "lathe":
            settings["noseRadiusMM"] = 0.6
        suggested = snapshot(1, **settings)
        proposal = suggested["plan"]
        assert suggested["sequence"] == proposal["suggestedSequence"]
        assert proposal["features"] and proposal["inspection"]
        assert 0 < proposal["utilizationPercent"] <= 100
        assert math.isclose(suggested["frame"]["remainingMM3"], final["frame"]["remainingMM3"])
        assert math.isclose(proposal["utilizationPercent"], 100 * suggested["frame"]["remainingMM3"] / suggested["frame"]["stockMM3"])
        machine = suggested["latheMachine" if process == "lathe" else "millMachine"]
        stock_keys = ("stockDiameterMM", "stockLengthMM") if process == "lathe" else ("stockXMM", "stockYMM", "stockZMM")
        assert all(machine[key] % 5 == 0 for key in stock_keys)
        opened = set()
        for feature in proposal["features"]:
            if process == "mill":
                if feature["kind"] in ("Counterbore", "Countersink"):
                    assert feature["group"] in opened
                else:
                    opened.add(feature["group"])
            assert math.isclose(feature["requiredReachMM"] + feature["reachMarginMM"], machine["reachMM"])
        first = proposal["inspection"][0]
        reading = dict(dimension=first["dimension"], actualMM=first["nominalMM"] + 0.1, lowerMM=-0.02, upperMM=0.02)
        pdf = target.with_suffix(".pdf")
        packet = snapshot(1, **settings, path=str(pdf))
        assert pdf.read_bytes().startswith(b"%PDF") and packet["pages"] >= 3
        failed = snapshot(1, **settings, readings=[reading], path=str(temp / "out-of-tolerance.pdf"), overwrite=True)
        assert failed["plan"]["inspection"][0]["results"][0]["passed"] is False
        assert failed["estimate"]["screening"] == "inspectionFailed"
        assert failed["pages"] == packet["pages"]
        print(example.stem, proposal["stock"], f"{proposal['utilizationPercent']:.1f}% yield",
              len(proposal["features"]), "features", len(proposal["inspection"]), "checks",
              failed["pages"], "sheets", first["dimension"], first["nominalMM"])
        for bad in [dict(sequence=suggested["sequence"], autoSequence=True), dict(stockPitchMM=0)]:
            try:
                snapshot(1, **bad)
            except RuntimeError as e:
                if "autoSequence" not in str(e) and "stock increment" not in str(e):
                    raise
            else:
                raise AssertionError("Invalid automated setup accepted")
        if process == "lathe":
            assert suggested["noseRadiusMM"] == 0.6
            checked = snapshot(0.6, chuckGripMM=70)
            assert any(c["obstacle"] == "Chuck jaws" for op in checked["steps"] for c in op["contacts"])
            selected = min((op for op in final["steps"] if op["operation"].startswith("Turn") and op["side"] != "Review"),
                           key=lambda op: abs((op["startSeconds"] + op["endSeconds"]) / 2 - final["frame"]["cycleSeconds"] * 0.60))
        else:
            machine = dict(final["millMachine"], jawHeightMM=60, holderMM=120)
            checked = snapshot(0.6, millMachine=machine)
            assert any(c["object"] == "Holder" for op in checked["steps"] for c in op["contacts"])
            selected = next(op for op in final["steps"] if op["stations"] >= 6 and op["operation"] == "Through bore")
        step_seconds = (selected["endSeconds"] - selected["startSeconds"]) / selected["stations"]
        station = int(selected["stations"] * 0.5)
        overhead = final["estimate"]["rates"]["secondsPerStation"]
        t = (selected["startSeconds"] + step_seconds * station + overhead + 0.6 * (step_seconds - overhead)) / final["frame"]["cycleSeconds"]
        data = snapshot(t, path=str(target))
        frame = data["frame"]
        assert frame["operationID"] == selected["id"] and frame["station"] == station + 1
        assert math.isclose(frame["cutFraction"], 0.6)
        assert struct.unpack(">II", target.read_bytes()[16:24]) == (1800, 900)
        assert manifest == client.call("get_model", document=handle)["manifest"]
        print(example.stem, f"step {selected['id']} at {t:.8f}, excess {frame['excessMM3']/1000:.3f} cm³, "
              f"cycle {frame['cycleSeconds']:.2f} s, {len(final['sequence'])} cuts")
    finally:
        client.call("close_document", document=handle)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    parser.add_argument("--frames", type=Path, help="New directory for PNG frames and setup PDFs")
    options = parser.parse_args()
    examples = Path(__file__).resolve().parents[1] / "Examples"
    with tempfile.TemporaryDirectory() as path:
        scratch = Path(path)
        destination = options.frames.resolve() if options.frames else scratch / "frames"
        destination.mkdir()
        for number, name, process, catalog in [(231, "proxima", "lathe", "turning"), (233, "chertan", "mill", "plate")]:
            example, = examples.glob(f"{number} *.maccad")
            with Client(str(options.executable.resolve()), sys.stderr, "--mcp-tools", catalog) as host:
                host.initialize("Stock simulation")
                verify(host, example, process, scratch, destination / f"{name}-stock.png")
