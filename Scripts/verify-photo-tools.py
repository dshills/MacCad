#!/usr/bin/env python3
"""MOD-129…134. Exercise the headless photo workflow through MCP in disposable documents."""
import argparse
import math
from pathlib import Path
from statistics import median
from time import perf_counter

from maccad_mcp import (DEFAULT_APP, EXAMPLES, PDF_SIGNATURE, PNG_SIGNATURE, DocSession,
                        decode_png, expect_error, near, temp_client)


TARGET = EXAMPLES / "references/359-galileo-plate.png"
MODEL = EXAMPLES / "359 Galileo Ground Glass.maccad"
ADAPTER = "083f2a89-06bc-56d1-94e1-0df58e8a9d60"
REFERENCE = "949979ef-a903-5c5f-b764-0bafdc7a8933"
PHOTO, TRACE = "photo_reference", "photo_trace"


def calibrate(doc):
    inspected = doc.call_with_content(PHOTO, action="inspect", path=str(TARGET), includeImage=True)
    assert decode_png(inspected, strict=True)
    size = inspected["structuredContent"]
    assert (size["width"], size["height"]) == (1200, 960)
    xy = doc.edit(PHOTO, action="import", name="Front", path=str(TARGET), plane="XY",
                  points=[[0, 0], [1200, 0], [1200, 960], [0, 960]], widthMM=120, heightMM=96,
                  originMM=[-60, 48, 0])["referenceID"]
    xz = doc.edit(PHOTO, action="import", name="Side", path=str(TARGET), plane="XZ",
                  points=[[0, 0], [1200, 0]], widthMM=120)["referenceID"]
    doc.edit(PHOTO, action="align", referenceID=xz, pixel=[600, 480], originMM=[0, 0, 0])
    doc.edit(PHOTO, action="update", referenceID=xz, visible=False, opacity=0.3)
    point, = doc.call(PHOTO, action="map", referenceID=xz, points=[[200, 180]])["worldMM"]
    near(math.dist(point, [-40, 0, 30]), 0)
    # A real pixel above the perspective horizon has no position on this plane.
    doc.edit(PHOTO, action="update", referenceID=xz, widthMM=120, heightMM=96,
             points=[[500, 480], [700, 480], [1200, 960], [0, 960]])
    expect_error(lambda: doc.call(PHOTO, action="map", referenceID=xz, points=[[600, 100]]), "horizon")
    doc.undo()
    return xy, xz


def measurements(doc, xy):
    name = "Mount pitch"
    measure = dict(action="measure", name=name, uncertaintyMM=0.1)
    doc.edit(PHOTO, source="photo", referenceID=xy, points=[[200, 180], [1000, 180]], **measure)
    gauge = doc.edit(PHOTO, source="caliper", valueMM=80, **measure)
    assert [m["source"] for m in gauge["resolved"] if m["preferred"]] == ["caliper"]
    conflict = doc.edit(PHOTO, source="known", valueMM=81, **measure)
    assert len(conflict["resolved"]) == 3 and all(m["conflict"] and not m["preferred"] for m in conflict["resolved"])
    doc.edit(PHOTO, action="removeMeasurement", measurementID=conflict["measurementID"])
    expect_error(lambda: doc.edit(PHOTO, action="remove", referenceID=xy))
    changed = doc.edit(PHOTO, action="update", referenceID=xy, widthMM=123)
    assert all(m["conflict"] for m in changed["resolved"])
    doc.undo()
    readings = doc.call(PHOTO, action="status")["resolved"]
    assert len(readings) == 2 and all(not m["conflict"] for m in readings)
    for reading in readings:
        near(reading["valueMM"], 80)
    print("Photo and caliper pitch 80 mm. Conflicts, recalibration, linked removal guard and undo passed.")


def wire(doc, xy, xz):
    def station(u, v, z):
        return [dict(referenceID=xy, pixel=[u, v]), dict(referenceID=xz, pixel=[u, z])]

    stations = [station(200, 180, 480), station(1000, 180, 430), station(1000, 780, 380)]
    fit = doc.call(PHOTO, action="landmark", samples=stations[1])["landmark"]
    near(math.dist(fit["point"], [40, 30, 5]), 0)
    near(fit["maxErrorMM"], 0)
    bad = station(200, 180, 480)
    bad[1]["pixel"][0] += 30
    expect_error(lambda: doc.edit(PHOTO, action="wire", stations=[bad, *stations[1:]]), "disagree")
    original = doc.revision
    review = doc.edit(PHOTO, action="wire", stations=stations, closed=True)
    assert review["preview"] and original == doc.revision
    built = doc.edit(PHOTO, action="wire", stations=stations, closed=True, preview=False)
    assert [f["id"] for f in doc.manifest()["features"]] == [built["featureID"]]
    doc.undo()
    assert not doc.manifest()["features"]
    doc.edit(PHOTO, action="remove", referenceID=xz)
    print("Three landmarks, inconsistent views rejected, closed 3D wire preview, apply and undo passed.")


def trace_modes(doc, xy):
    def trace(action, **kwargs):
        return doc.edit(TRACE, action=action, referenceID=xy, **kwargs)

    fitted = trace("analyze", includePoints=True)["loops"]
    assert [item["kind"] for item in fitted] == ["roundedRectangle"] * 2 + ["circle"] * 4
    assert all(item["pointsMM"] and item["errorMM"] < 0.1 for item in fitted)
    near(fitted[0]["radiusMM"], 8, 0.1)
    near(fitted[1]["radiusMM"], 2, 0.1)
    cropped = trace("analyze", minimumPixel=[150, 130], maximumPixel=[250, 230], dark=False)
    assert cropped["count"] == 1
    near(cropped["loops"][0]["radiusMM"], 2, 0.03)
    expect_error(lambda: trace("create", mode="ring", indices=[0, 1]), "one contour")
    expect_error(lambda: trace("create", mode="plate", indices=[0], revision=doc.revision + 1))
    for mode in ("sketch", "plate", "ring", "caseShell", "pocket", "adapter"):
        count = 1 if mode == "sketch" else 3 if mode in ("caseShell", "pocket") else 2
        indices = [0] if mode in ("ring", "caseShell", "pocket") else list(range(6))
        args = dict(mode=mode, indices=indices, depthMM=5, wallMM=2, clearanceMM=0.25, floorMM=1.5)
        original = doc.revision
        preview = trace("create", **args)
        assert preview["preview"] and preview["revision"] == original
        assert not doc.manifest()["features"]
        built = trace("create", preview=False, **args)
        assert len(built["featureIDs"]) == count and built["featureNames"] == preview["featureNames"]
        model = doc.model()
        assert [f["id"] for f in model["manifest"]["features"]] == built["featureIDs"]
        assert len(model["document"]["bodies"]) == int(mode != "sketch")
        assert [item["state"] for item in model["featureStates"]] == ["Valid"] * count
        doc.undo()
        assert not doc.manifest()["features"]
        print(mode, "→", ", ".join(preview["featureNames"]), "→ one undo")


def benchmark_galileo(doc):
    """Report latency independently of acceptance. Leave the model untouched."""
    revision = doc.revision
    first_proof = None
    for label, action, count, arguments in (
        ("Trace", "analyze", 5, {}),
        ("Adapter", "compare", 5, dict(bodyIDs=[ADAPTER])),
        ("Adapter + PNG", "compare", 3, dict(bodyIDs=[ADAPTER], includeImage=True)),
        ("Plate preview", "create", 3, dict(mode="plate", preview=True)),
    ):
        times = []
        for _ in range(count + 1):
            start = perf_counter()
            reply = doc.edit(TRACE, action=action, referenceID=REFERENCE, **arguments)
            times.append((perf_counter() - start) * 1000)
            assert reply["revision"] == revision
            if action == "compare":
                if first_proof is None:
                    first_proof = reply["comparison"]
                assert reply["comparison"] == first_proof
        print(f"{label} first {times[0]:.2f} ms, median of {count} repeats {median(times[1:]):.2f} ms")


def compare_galileo(client, directory, source, benchmark):
    with DocSession.open_copy(client, source, directory) as doc:
        assert not doc.opened["rebuildIssues"]
        state = doc.call(PHOTO, action="status")
        assert REFERENCE in {r["id"] for r in state["references"]}
        if benchmark:
            benchmark_galileo(doc)
        args = dict(referenceID=REFERENCE, bodyIDs=[ADAPTER], resolution=1200, revision=doc.revision)
        expect_error(lambda: doc.call(TRACE, action="compare", edgeToleranceMM=-1, **args), "tolerance")
        result = doc.call_with_content(TRACE, action="compare", includeImage=True, **args)
        png = decode_png(result, strict=True)
        summary = result["structuredContent"]["comparison"]
        print("Galileo adapter", summary)
        assert summary["overlapFraction"] > 0.99 and summary["rmsEdgeErrorMM"] < 0.2
        for action, suffix, signature in [("overlay", ".png", PNG_SIGNATURE), ("template", ".pdf", PDF_SIGNATURE)]:
            path = directory / ("Galileo" + suffix)
            exported = doc.call(TRACE, action=action, path=str(path), **args)
            assert exported["comparison"] == summary and exported["revision"] == state["revision"]
            data = path.read_bytes()
            assert data.startswith(signature) and len(data) > 1024
            if action == "overlay":
                assert data == png
            print(action, len(data), "bytes")

        # Deliberate 2 mm translation. Both sides must change and undo must restore the pixels.
        doc.edit(PHOTO, action="update", referenceID=REFERENCE, originMM=[-58,48,0])
        args["revision"] = doc.revision
        shifted = doc.call_with_content(TRACE, action="compare", includeImage=True, **args)
        difference = shifted["structuredContent"]["comparison"]
        near(difference["maximumEdgeErrorMM"], 2, tolerance=difference["stepMM"])
        assert min(difference["extraMM2"], difference["missingMM2"]) > 220
        assert decode_png(shifted, strict=True) != png
        doc.undo()
        args["revision"] = doc.revision
        restored = doc.call_with_content(TRACE, action="compare", includeImage=True, **args)
        assert decode_png(restored, strict=True) == png
        doc.save()
        print("2 mm shift detected. Undo restored the exact original overlay.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", nargs="?", type=Path, default=DEFAULT_APP)
    parser.add_argument("--model", type=Path, default=MODEL)
    parser.add_argument("--benchmark", action="store_true", help="Time repeated calls on the same Galileo snapshot")
    options = parser.parse_args()
    with temp_client(options.app, "--mcp-mode", "headless", "--mcp-tools", "spatial",
                     name="Galileo photo tools", isolate_home=True) as (host, folder):
        assert {"maccad_" + tool for tool in (PHOTO, TRACE)} <= host.tool_names()
        with DocSession.new(host) as session:
            front, side = calibrate(session)
            measurements(session, front)
            wire(session, front, side)
            session.reopen(folder / "References.maccad")
            assert len(session.call(PHOTO, action="status")["resolved"]) == 2
            trace_modes(session, front)
            session.save()
        compare_galileo(host, folder, options.model.resolve(), options.benchmark)
