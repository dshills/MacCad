#!/usr/bin/env python3
"""Generate, verify and draw ranked planetary and external gear drives through native MacCad MCP."""
import argparse
import json
import math
from pathlib import Path
import sys
import time

from maccad_mcp import Client


def bind(value, bodies):
    if isinstance(value, str) and value.startswith("@"):
        return bodies[value[1:]]
    if isinstance(value, list):
        return [bind(v, bodies) for v in value]
    if isinstance(value, dict):
        return {k: bind(v, bodies) for k, v in value.items()}
    return value


def step(command, alias=None, **options):
    result = {"command": "maccad_" + command, "arguments": options}
    if alias:
        result["as"] = alias
    return result


class Assembly:
    def __init__(self, client):
        self.client = client
        self.document = client.call("new_document")["id"]
        self.revision = 0
        self.bodies = {}

    def call(self, tool, **args):
        return self.client.call(tool, document=self.document, **args)

    def plan(self, title, steps, prefix=""):
        pending = self.call("preview_plan", revision=self.revision, label=title, steps=steps)
        deadline = time.monotonic() + 240
        while time.monotonic() < deadline:
            status = self.call("plan_status")
            if status["planId"] != pending["planId"]:
                raise RuntimeError("Unexpected plan replacement")
            if status["status"] != "preparing":
                break
            time.sleep(.1)
        if status["status"] != "ready":
            raise RuntimeError(status.get("message", status["status"]))
        receipt = self.call("apply_plan", planId=status["planId"])
        self.revision = receipt["revision"]
        for item in status["results"]:
            if "as" in item and "bodyID" in item:
                self.bodies[prefix + item["as"]] = item["bodyID"]
        print(title, self.revision, flush=True)
        return status

    def build(self, design):
        if "steps" in design:
            for edit in design["steps"]:
                if edit["command"] == "maccad_set_body":
                    props = edit["arguments"]
                    props["densityKgM3"] = 7850 if props["appearance"] == "turnedSteel" else 8500
            self.plan("Mesh and drive external gears", design["steps"])
            return self.call("motor", action="status")["drive"]
        for stage in ("input", "output"):
            self.plan(stage.title() + " reduction", design[stage+"Steps"], stage+".")
        drive = bind(design["motorTemplate"], self.bodies)
        finishes = {"sun": "turnedSteel", "carrier": "cobaltMetallic", "ring": "turnedBrass"}
        names = []
        for key, body in self.bodies.items():
            role = key.split(".")[1]
            names.append(step("set_body", body=body, name=key.replace(".", " ").title(),
                              densityKgM3=design["densityKgM3"][role.rstrip("0123456789")],
                              appearance=finishes.get(role, "turnedAluminum")))
        if len(names) == 16:
            self.plan("Finish input stage", names[:8])
            names = names[8:]
        self.plan("Couple stages and save motion", names + [step("motor", action="save", drive=drive)])
        return drive


def build(client, design, request, target, render=False):
    row = design["candidates"][design["rank"] - 1].copy()
    assembly = Assembly(client)
    drive = assembly.build(design)
    stages = assembly.call("motor", action="status")["stages"]
    if "layout" in design:
        row["layout"] = design["layout"]
        output = len(stages) - 1
    else:
        row["layout"] = "planetary"
        output = next(i for i, stage in enumerate(drive["stages"])
                      if stage["body"] == assembly.bodies["output.carrier"])
    ratio = stages[output]["ratio"]
    if not math.isclose(ratio, (-1 if row["layout"] == "pair" else 1) / row["reduction"]):
        raise RuntimeError("Unexpected carrier ratio")
    row["outputRPM"] = ratio * drive["rpm"]
    report = assembly.call("check_assembly", revision=assembly.revision)
    if not report["complete"] or not report["passed"]:
        raise RuntimeError(f"Check assembly before saving: {report}")
    row["pairs"] = report["scopePairCount"]
    brief = assembly.call("design_brief")
    row["solidMM3"] = brief["scope"]["volumeMM3"]
    row["massGrams"] = brief["scope"]["massGrams"]
    row["bodyCount"] = brief["counts"]["assembledBodies"]
    row["sizeMM"] = brief["scope"]["sizeMM"]
    print(f'Output {row["outputRPM"]:.4g} rpm, {row["pairs"]} pairs clear, {row["massGrams"]:.2f} g', flush=True)
    limits = [dict(metric="massGrams", maximum=row["blankMassGrams"])]
    if row["layout"] == "planetary":
        limits.extend(dict(metric=axis, maximum=request["maxOutsideDiameterMM"]) for axis in ("widthMM", "depthMM"))
    else:
        limits.append(dict(metric="depthMM", maximum=request["maxOutsideDiameterMM"]))
        if "maxWidthMM" in request:
            limits.append(dict(metric="widthMM", maximum=request["maxWidthMM"]))
    checks = [dict(name="Assembled fit", assembly={}), dict(name="Package and mass", constraints=limits)]
    receipt = assembly.call("set_requirements", revision=assembly.revision, action="replace", requirements=checks)
    if not receipt["passed"]:
        raise ValueError(f"Design requirements failed: {receipt}")
    assembly.revision = receipt["revision"]
    title = f'{row["layout"].title()} reducer · {row["reduction"]:g} to 1'
    layout = assembly.call("assembly_drawing", action="status")["layout"]
    layout.update(title=title, number=f'DR-{row["rank"]:02}', organization="MacCad")
    assembly.revision = assembly.call("assembly_drawing", revision=assembly.revision,
                                      action="save", layout=layout)["revision"]
    export = assembly.call("assembly_drawing", revision=assembly.revision, action="export",
                           path=str(target.with_suffix(".pdf")))
    if export["issues"]:
        raise ValueError(f'Drawing needs review: {export["issues"]}')
    row["drawingSheets"] = export["sheets"]
    assembly.call("save_document", path=str(target))
    if render:
        assembly.call("studio", action="show", preset="gallery",
                      cameraAngles={"azimuth": -52, "elevation": 53}, frameFill=.88)
        assembly.call("export_image", subject="studio", resolution="hd", path=str(target.with_suffix(".png")))
        assembly.call("studio", action="model")
    assembly.call("close_document")
    return row


def alternatives(candidates):
    # Reversing two stages is a useful build option, but gives the same
    # diameter, stock and pattern count. Keep the first order for comparison.
    seen = set()
    for row in candidates:
        key = tuple(sorted((tuple(row["inputTeeth"]), tuple(row["outputTeeth"]))))
        if key not in seen:
            seen.add(key)
            yield row["rank"]
            if len(seen) == 3:
                break


def write_comparison(folder, request, rows):
    (folder / "comparison.json").write_text(json.dumps(dict(request=request, results=rows), indent=2))
    cards = []
    for row in rows:
        rank = row["rank"]
        if "stages" in row:
            teeth = [f'{stage["pinionTeeth"]} / {stage["wheelTeeth"]}' for stage in row["stages"]]
            teeth.append("—")
        else:
            teeth = [" / ".join(map(str, row[stage + "Teeth"])) for stage in ("input", "output")]
        cards.append(f"""
        <article>
          <a href="rank-{rank}.png"><img src="rank-{rank}.png" alt="Rank {rank} reducer in Photo Studio"></a>
          <div>RANK {rank:02} &nbsp; · &nbsp; {row['outputRPM']:.3g} rpm</div>
          <h2>Ø {row['outsideDiameterMM']:.2f} mm</h2>
          <dl>
            <dt>Finished mass</dt><dd>{row['massGrams']:.1f} g</dd>
            <dt>Parts</dt><dd>{row['bodyCount']}</dd>
            <dt>Reduction</dt><dd>{row['reduction']:.5g} : 1</dd>
            <dt>Input teeth</dt><dd>{teeth[0]}</dd>
            <dt>Output teeth</dt><dd>{teeth[1]}</dd>
            <dt>Gear patterns</dt><dd>{row['gearPatterns']}</dd>
            <dt>Blank estimate</dt><dd>{row['blankVolumeMM3']/1000:.2f} cm³</dd>
            <dt>Solid volume</dt><dd>{row['solidMM3']/1000:.2f} cm³</dd>
            <dt>Static fit</dt><dd>{row['pairs']} pairs clear</dd>
          </dl>
          <a href="rank-{rank}.maccad">Model ↗</a> &nbsp; <a href="rank-{rank}.pdf">Drawing · {row["drawingSheets"]} sheets ↗</a>
        </article>""")
    html = """<!doctype html><html lang="en"><meta charset="utf-8">
    <meta name="viewport" content="width=device-width,initial-scale=1">
    <title>MacCad · Compound reducers</title>
    <style>
    body{background:#0f141b;color:#eaf1fc;font:16px/1.5 system-ui;max-width:1210px;margin:5vh auto;padding:0 4%}
    div,a{color:#82dbec;font-weight:600}h1,h2{margin:.25em 0;line-height:1.2}h1{font-size:clamp(2rem,5vw,3.6rem)}
    main{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,300px),1fr));gap:18px;margin:2em 0}
    article{background:#1b2532;padding:20px;border-radius:18px;overflow:hidden;font-variant-numeric:tabular-nums}
    img{display:block;width:calc(100% + 40px);margin:-20px -20px 20px}div{font-size:.85rem;letter-spacing:.09em}
    dl{display:grid;grid-template-columns:auto auto;gap:.55em}dd{text-align:right;margin:0}dt,p{color:#b3c1d3}
    </style>""" + f"""
    <div>MACCAD &nbsp; / &nbsp; MECHANICAL DESIGN</div>
    <h1>{request['reduction']:g} : 1 {request.get('layout', 'planetary')} reducers</h1>
    <p>Ø {request['boreDiameterMM']:g} mm shaft ·
    {request['moduleMM']:g} mm module · {request['motorRPM']} rpm input · {request.get('objective', 'ratio')} ranking</p>
    <main>{''.join(cards)}</main>
    <p>Teeth follow sun / planet / ring or pinion / wheel. Diameter is the largest gear blank. Each view fills its own frame. Use the listed diameters to compare size.
    Static fit checks the assembled position only. Open the named packages in MacCad to run each drive.</p>
    <a href="comparison.json">Search inputs and measured results</a></html>"""
    (folder / "index.html").write_text(html, encoding="utf-8")


def external(client, request, rank):
    design = client.call("design_gear_train", rank=rank, **request)
    for row in design["candidates"]:
        gears = [(stage[key], density) for stage in row["stages"]
                 for key, density in (("pinionTeeth", 7850), ("wheelTeeth", 8500))]
        row["outsideDiameterMM"] = row["sizeMM"][1]
        row["gearPatterns"] = len(set(gears))
        blanks = [(math.pi / 4 * (((n + 2) * request["moduleMM"]) ** 2 - request["boreDiameterMM"] ** 2)
                   * request["faceWidthMM"], density) for n, density in gears]
        row["blankVolumeMM3"] = sum(v for v, _ in blanks)
        row["blankMassGrams"] = sum(v * d * 1e-6 for v, d in blanks)
    return design


def generate(client, args):
    request = dict(reduction=args.reduction, moduleMM=args.module, faceWidthMM=args.face_width,
                   boreDiameterMM=args.shaft, maxOutsideDiameterMM=args.diameter, motorRPM=90)
    if args.layout == "planetary":
        request.update(twoStage=True, pressureAngleDegrees=25, helixAngleDegrees=args.helix, pinDiameterMM=6,
                       planetCount=args.planets, objective=args.objective)
        for key, value in (("maxMillTravelMM", args.mill_travel), ("maxGearPatterns", args.patterns),
                           ("maxBlankMassGrams", args.blank_grams)):
            if value is not None:
                request[key] = value

        def search(rank):
            return client.call("design_planetary", rank=rank, **request)
    else:
        request.update(layout=args.layout)
        if args.width is not None:
            request["maxWidthMM"] = args.width

        def search(rank):
            return external(client, request, rank)

    design = search(args.rank)
    print(json.dumps(design["candidates"], indent=2))
    if design["status"] != "matched":
        raise ValueError(design["status"])
    if args.output:
        build(client, design, request, args.output.resolve())
    if args.compare:
        folder = args.compare.resolve()
        folder.mkdir()
        rows = []
        ranks = (alternatives(design["candidates"]) if args.layout == "planetary" else
                 [r["rank"] for r in design["candidates"] if r["accepted"]][:3])
        for rank in ranks:
            candidate = design if rank == 1 else search(rank)
            rows.append(build(client, candidate, request, folder / f"rank-{rank}.maccad", render=True))
            if args.objective == "mass":
                rows.sort(key=lambda row: row["massGrams"])
            write_comparison(folder, request, rows)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    output = parser.add_mutually_exclusive_group()
    output.add_argument("--output", type=Path, help="Build the selected rank in a new .maccad package")
    output.add_argument("--compare", type=Path, help="Create a folder with up to three editable alternatives and a visual report")
    parser.add_argument("--rank", type=int, choices=range(1, 11), default=1)
    parser.add_argument("--objective", choices=["compact", "workshop", "stock", "mass"], default="compact")
    parser.add_argument("--layout", choices=["planetary", "inline", "reverted", "pair"], default="planetary")
    parser.add_argument("--face-width", type=float, default=8, help="Gear face width in mm")
    parser.add_argument("--helix", type=float, help="Planetary sun helix in degrees, default 12")
    parser.add_argument("--mill-travel", type=float, help="Maximum carrier pin envelope in mm")
    parser.add_argument("--patterns", type=int, choices=range(3, 7), help="Maximum planetary gear patterns")
    parser.add_argument("--blank-grams", type=float, help="Maximum estimated planetary blank mass in grams")
    parser.add_argument("--width", type=float, help="Overall X span limit for external trains in mm")
    parser.add_argument("--reduction", type=float, default=12)
    parser.add_argument("--module", type=float, default=1.6, help="Gear module in mm")
    parser.add_argument("--shaft", type=float, default=20, help="Shaft diameter in mm")
    parser.add_argument("--diameter", type=float, default=120, help="Maximum ring diameter in mm")
    parser.add_argument("--planets", type=int, choices=range(2, 6), default=3)
    args = parser.parse_args()
    if args.layout == "planetary":
        if args.width is not None:
            parser.error("Use --diameter to limit a planetary drive.")
        if args.helix is None:
            args.helix = 12
    elif args.objective != "compact" or any(v is not None for v in
            (args.mill_travel, args.patterns, args.blank_grams, args.helix)):
        parser.error("External gear trains use --diameter and --width with native spur gear ranking.")
    if args.output and args.output.with_suffix(".pdf").exists():
        parser.error("The companion assembly PDF already exists.")
    if args.output and (args.output.exists() or args.output.suffix != ".maccad"):
        parser.error("Choose an unused .maccad path.")
    if args.compare and (args.compare.exists() or args.rank != 1):
        parser.error("Use --compare with a new folder name and the default rank.")
    with Client(str(args.executable.resolve()), sys.stderr, timeout=300) as client:
        client.initialize("Compound reducer")
        generate(client, args)
