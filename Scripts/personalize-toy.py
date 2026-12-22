#!/usr/bin/env python3
"""Make a Toymaker keepsake in a disposable local MacCad MCP session."""
import argparse
import json
from math import isclose
from pathlib import Path
import shutil
import unicodedata

from maccad_mcp import DEFAULT_APP, DocSession, check, find_example, temp_client
from printable_plates import check_plate

# Replace red, plum, teal, blue, jade and coral while preserving the
# source's material settings, cream highlights and gold trim.
ACCENTS = ("EA3E4D", "77366A", "113E49", "2366B4", "19B78E", "FF7155")
PALETTES = {
    "lilac": ("FC76A2", "8B58C5", "493371", "9970FF", "BC8DF7", "FFB0CD"),
    "ocean": ("18C8CA", "006684", "17336E", "006DB4", "99E99E", "FC9965"),
    "orchard": ("F76533", "267451", "0A453D", "309663", "95C946", "FFD047")
}


def plaque(doc, text, offset, z, enamel):
    """Stand an independent plaque just in front of the original display."""
    profile = dict(id="rim", shape="roundedRectangle", anchor="center", x=0, y=z, width=76, height=18, radius=5)
    holes = [dict(id=name, shape="circle", x=x, y=z, radius=2.1) for name, x in (("left", -32), ("right", 32))]
    plan, _ = doc.run("create_sketch_geometry", name="Plaque outline", plane="XZ",
                      offset=offset, entities=[], profiles=[profile] + holes)
    stock = doc.edit("extrude", sketch=plan["results"][0]["featureID"], distance=3, name="Plaque stock")
    body = next(b["id"] for b in stock["bodies"] if b["featureID"] == stock["feature"]["id"])
    doc.edit("set_body", body=body, name="Nameplate", customFinish=dict(hex="#" + enamel, metallic=.25, roughness=.34))
    depth = .8
    # Some glyph pairs touch in a proportional face. A preview leaves the
    # document unchanged so the cut can be retried with a fixed-pitch font.
    style = dict(support=dict(body=body, cap="end"), text=text, height=min(10, 41 / len(text)),
                 depth=depth, font="AvenirNext-Bold")
    try:
        preview = doc.edit("engrave", preview=True, **style)
    except RuntimeError as exc:
        if "profile loops cross or touch" not in str(exc) and "lettering must fit" not in str(exc):
            raise
        style["font"] = "Menlo-Bold"
        print("Trying Menlo Bold for separated letter outlines.")
        preview = doc.edit("engrave", preview=True, **style)
    result = doc.edit("engrave", **style)
    check(result["removedMM3"] > 0 and isclose(preview["removedMM3"], result["removedMM3"]),
          "Engraved volume differs from the preview.")

    # Find the floors of the cut, including separate dots or accents.
    # The plate faces toward −Y and each floor is depth mm behind its front.
    front_y = -offset - 3
    refs = []
    while True:
        faces = doc.call("get_topology", body=body, kind="face", space="authored",
                         limit=500, offset=len(refs),
                         filter=dict(surface="plane", nearPointMM=[0, front_y, z], withinMM=35))
        refs.extend(faces["items"])
        if len(refs) >= faces["total"]:
            break
        check(faces["items"], "Missing topology page.")
    floors = [face["reference"] for face in refs if abs(face["pointMM"][1] - front_y - depth) < 1e-5]
    check(floors, "Could not locate the engraved letters.")
    for ref in floors:
        doc.edit("set_body", body=body, faceReference=ref, customFinish=dict(hex="#FFE780", metallic=.18, roughness=.32))
    print(f"Engraved {len(floors)} gold faces at {style['height']:.1f} mm cap height.")
    return body, floors


def recolor(doc, original, active, colors):
    accents = dict(zip(ACCENTS, colors))
    changed = {}
    for part in original["bodies"]:
        app = part.get("appearance")
        old = app.get("hex", "").removeprefix("#").upper() if isinstance(app, dict) else None
        if old in accents and part["id"] in active:
            finish = dict(app, hex="#" + accents[old])
            doc.edit("set_body", body=part["id"], customFinish=finish)
            changed[part["id"]] = finish["hex"]
    check(changed, "No matching Toymaker accents.")
    return changed


def handoff(doc, folder, body, accept):
    # The plate lies flat with −Y up. Only that body goes into the 3MF.
    plan = doc.edit("print_studio", action="plan", bodies=[body], orientation="back",
                    profile=dict(width=180, depth=180, height=180, margin=5, nozzle=.4))
    report = plan["report"]
    (folder / "Nameplate.json").write_text(json.dumps(report, indent=2) + "\n")
    for warning in report["findings"]:
        print(warning["kind"], warning["message"])
    if plan["blocked"] or (report["findings"] and not accept):
        print("No mesh written. Review Nameplate.json and the model in Print Studio.")
        return
    path = folder / "Nameplate.3mf"
    doc.edit("print_studio", action="write", reviewID=plan["reviewID"], acknowledgeWarnings=accept,
             plate=1, path=str(path))
    triangles = check_plate(path, {"Nameplate": body}, False)
    check(triangles == report["placements"][0]["triangleCount"], "Export differs from the reviewed plate.")
    print(f"Verified {triangles} triangles in Nameplate.3mf. Review in your slicer.")


def personalize(client, folder, args):
    source = find_example(str(args.toy))
    with DocSession.open_copy(client, source, folder, name="Keepsake.maccad") as doc:
        check(not doc.opened["rebuildIssues"], "Example failed to rebuild.")
        model = doc.model()
        original = model["manifest"]
        visible = model["document"]["bodies"]
        lower = [min(b["minimumMM"][index] for b in visible) for index in range(3)]
        colors = PALETTES[args.palette]
        plate, floors = plaque(doc, args.name, round(2 - lower[1], 4), round(9 + lower[2], 4), colors[2])
        changes = recolor(doc, original, {b["id"] for b in visible}, colors)
        fresh = doc.reopen(compact=True)
        check(not fresh["rebuildIssues"], "Could not rebuild the personalized model.")
        saved = doc.manifest()
        check(original["compoundMotion"] == saved["compoundMotion"], "The movement changed.")
        bodies = {b["id"]: b for b in saved["bodies"]}
        check(all(bodies[key]["appearance"]["hex"] == color for key, color in changes.items()),
              "Missing body finishes after reopen.")
        check(set(bodies[plate]["faceFinishes"]) == set(floors), "Missing engraving finish after reopen.")
        motion = doc.edit("compound_motion", action="show", angleDegrees=45, detail=True)
        moving = {t["body"] for t in motion["transforms"]}
        check(moving and plate not in moving, "The nameplate must remain stationary.")
        doc.edit("compound_motion", action="close")
        print(f"Reopened {source.stem} with {len(changes)} recolored parts and the original movement.")
        doc.call("saved_view", action="recall", viewID=saved["savedCameraViews"][0]["id"])
        doc.call("export_image", subject="studio", resolution="hd", path=str(folder / "Keepsake.png"))
        handoff(doc, folder, plate, args.accept_warnings)
    args.out.mkdir(parents=True)
    shutil.copytree(doc.path, args.out / doc.path.name)
    for name in ("Keepsake.png", "Nameplate.json", "Nameplate.3mf"):
        if (folder / name).exists():
            shutil.copy2(folder / name, args.out)
    print(args.out.resolve())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", nargs="?", default=DEFAULT_APP)
    parser.add_argument("--toy", type=int, choices=range(308, 316), default=315)
    parser.add_argument("--name", required=True, help="Up to ten printable letters or digits, including spaces")
    parser.add_argument("--palette", choices=PALETTES, default="lilac")
    parser.add_argument("--out", required=True, type=Path, help="A new output folder")
    parser.add_argument("--accept-warnings", action="store_true", help="Export the plaque after reviewing findings")
    args = parser.parse_args()
    args.name = unicodedata.normalize("NFC", args.name.strip())
    if not 1 <= len(args.name) <= 10 or not all(c.isalnum() or c in " -’'" for c in args.name):
        parser.error("Supply 1–10 letters, digits, spaces, hyphens or apostrophes.")
    if any(p.suffix.lower() == ".maccad" for p in args.out.resolve().parents):
        parser.error("Keep the output outside MacCad document packages.")
    if args.out.exists() or args.out.is_symlink():
        parser.error("Choose a new output folder.")
    if not __debug__:
        parser.error("Run without Python's -O flag to enable mesh verification.")
    with temp_client(args.app, name="Keepsake", isolate_home=True, timeout=350) as (cli, folder):
        personalize(cli, folder, args)
