#!/usr/bin/env python3
"""Render the same timed cues in a still and a movie through the headless MCP server."""
import argparse
import json
import shutil
from pathlib import Path

from maccad_mcp import DEFAULT_APP, DocSession, expect_error, find_example, temp_client


def recipe(model, long_take):
    views = {item["name"]: item["id"] for item in model["savedCameraViews"]}
    if "Argento" in views:
        # Retiming gives the leaf shutter roughly a quarter of the shot.
        keys = [
            (0, "Argento", 0, 28, 0),
            (.14, "Helicoid", 66, -8, 48),
            (.24, "Optics", 90, -12, 0),
            (.32, "Optics", 145, -22, 0),
            (.41, "Optics", 170, 8, 0),
            (.52, "Optics", 185, 24, 0),
            (.62, "Optics", 200, 34, 0),
            (.74, "Release", 250, -30, 0),
            (.84, "Release", 320, 5, 0),
            (1, "Atelier", 360, 40, 100),
        ]
    else:
        keys = [(0, "Breguet", 0, -42, 0), (.20, "Chapter", 70, -14, 0),
                (.42, "Tourbillon", 90, 14, 0), (.66, "Tourbillon", 108, 34, 0),
                (1, "Atelier", 360, 54, 100)]
    cues = [dict(fraction=t, viewID=views[view], driveFraction=angle / 360, lightRotation=light,
                 explodedPercent=spread, curve="linear") for t, view, angle, light, spread in keys]
    return dict(seconds=24 if long_take else 3, fps=24 if long_take else 12,
                timeline=dict(keys=cues, returnLoop=True))


def verify(args):
    model = args.model or find_example("295")
    source = model / "manifest.json"
    original = source.read_bytes()
    shot = recipe(json.loads(original), args.full)
    with temp_client(args.app, "--mcp-mode", "headless", name="MacCad-Cinema", isolate_home=True) as (client, folder):
        doc = DocSession.open_copy(client, model, folder)
        assert not doc.opened.get("rebuildIssues")
        revision = doc.revision
        frames = shot["seconds"] * shot["fps"]

        def export(filename, **options):
            path = folder / filename
            result = doc.edit("export_animation", mode="timeline", path=str(path), **options)
            assert result["frames"] == frames and result["mode"] == "timeline"
            return path

        cover = export("cover.png", proofFrame=0, **shot)
        assert cover.read_bytes()[16:24] == bytes.fromhex("0000078000000438")
        end = export("exploded.png", proofFrame=frames // 2, **shot)
        assert end.read_bytes() != cover.read_bytes()
        expect_error(lambda: export("invalid.png", proofFrame=frames, **shot))
        assert not (folder / "invalid.png").exists()
        # Build a handful of solids before sectioning them. The main movie uses the whole assembly.
        cues = [dict(key, buildPercent=0.3, sectionPercent=50, focusOffsetMM=-2) for key in shot["timeline"]["keys"]]
        section = export("cut.png", proofFrame=0, **dict(shot, timeline=dict(keys=cues, sectionAxis="x")))
        assert section.read_bytes() != cover.read_bytes()
        clip = export("cinema.mp4", **shot)
        assert clip.read_bytes()[4:8] == b"ftyp"
        assert doc.revision == revision and source.read_bytes() == original
        if args.output:
            args.output.mkdir(parents=True, exist_ok=True)
            for path in [cover, end, section, clip]:
                shutil.copy2(path, args.output / path.name)
            (args.output / "cinema.json").write_text(json.dumps(shot, indent=2) + "\n")
        print(model.stem, frames, "frames, three HD proofs and rejected out-of-range frame. Source unchanged.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", nargs="?", default=DEFAULT_APP)
    parser.add_argument("--model", type=Path)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--full", action="store_true")
    verify(parser.parse_args())
