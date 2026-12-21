#!/usr/bin/env python3
"""Compare end-to-end, headless 1080p MCP still exports on one Mac.

Each observation includes renderer setup, Metal work, readback, PNG encoding
and local I/O. This measures time to an image, not live viewport frame rate.
"""
import argparse
import json
import statistics
import time

from maccad_mcp import DEFAULT_APP, DocSession, find_example, temp_client


def measure(doc, folder, count, samples):
    assert not doc.opened["rebuildIssues"]
    view = doc.call("saved_view", action="list")["views"][0]
    for mode in ["model", "interactive", "progressive"]:
        doc.call("saved_view", action="recall", viewID=view["id"])
        if mode == "model":
            doc.call("studio", action="model")
        else:
            doc.call("studio", action="show", preset="interactive",
                     settings={"rayTracing": True, "pathSamples": 0 if mode == "interactive" else samples})
        times = []
        for i in range(count + 1):
            png = folder / f"{mode}-{i}.png"
            start = time.perf_counter()
            doc.call("export_image", subject="viewport" if mode == "model" else "studio",
                     resolution="hd", path=str(png))
            times.append(round((time.perf_counter() - start) * 1000, 1))
            with png.open("rb") as f:
                assert f.read(24)[16:] == bytes.fromhex("0000078000000438")
            png.unlink()
        print(json.dumps(dict(example=doc.path.name, camera=view["name"], mode=mode,
                              pathSamples=samples if mode == "progressive" else 0,
                              warmupMS=times[0], samplesMS=times[1:],
                              medianMS=statistics.median(times[1:]))), flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", nargs="?", default=DEFAULT_APP)
    parser.add_argument("--count", type=int, default=3)
    parser.add_argument("--samples", type=int, default=2)
    parser.add_argument("--examples", nargs="+", default=["296", "295", "273"])
    args = parser.parse_args()
    if args.count < 1 or not 1 <= args.samples <= 64:
        parser.error("Use at least one measured pass and between 1 and 64 path samples.")
    for example in args.examples:
        with temp_client(args.executable, "--mcp-mode", "headless", name="Argento benchmark",
                         isolate_home=True, timeout=600) as (client, folder):
            with DocSession.open_copy(client, find_example(example), folder) as session:
                measure(session, folder, args.count, args.samples)
