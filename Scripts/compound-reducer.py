#!/usr/bin/env python3
"""Build a ranked compound reducer through MacCad MCP in a fresh document."""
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
        for stage in ("input", "output"):
            self.plan(stage.title() + " reduction", design[stage+"Steps"], stage+".")
        drive = bind(design["motorTemplate"], self.bodies)
        finishes = {"sun": "turnedSteel", "carrier": "cobaltMetallic", "ring": "turnedBrass"}
        names = []
        for key, body in self.bodies.items():
            role = key.split(".")[1]
            names.append(step("set_body", body=body, name=key.replace(".", " ").title(),
                              appearance=finishes.get(role, "turnedAluminum")))
        if len(names) == 16:
            self.plan("Finish input stage", names[:8])
            names = names[8:]
        self.plan("Couple stages and save motion", names + [step("motor", action="save", drive=drive)])
        return drive


def build(client, design, target, render=False):
    row = design["candidates"][design["rank"] - 1].copy()
    assembly = Assembly(client)
    drive = assembly.build(design)
    stages = assembly.call("motor", action="status")["stages"]
    output = next(i for i, stage in enumerate(drive["stages"]) if stage["body"] == assembly.bodies["output.carrier"])
    ratio = stages[output]["ratio"]
    if not math.isclose(ratio, 1 / row["reduction"]):
        raise RuntimeError("Unexpected carrier ratio")
    row["outputRPM"] = ratio * drive["rpm"]
    report = assembly.call("check_assembly", revision=assembly.revision)
    if not report["complete"] or not report["passed"]:
        raise RuntimeError(f"Check assembly before saving: {report}")
    row["pairs"] = report["scopePairCount"]
    bodies = assembly.call("get_model")["document"]["bodies"]
    row["solidMM3"] = sum(body["volumeMM3"] for body in bodies)
    print(f'Output {row["outputRPM"]:.4g} rpm, {row["pairs"]} pairs clear', flush=True)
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
        teeth = [" / ".join(map(str, row[stage + "Teeth"])) for stage in ("input", "output")]
        cards.append(f"""
        <article>
          <a href="rank-{rank}.png"><img src="rank-{rank}.png" alt="Rank {rank} reducer in Photo Studio"></a>
          <div>RANK {rank:02} &nbsp; · &nbsp; {row['outputRPM']:.3g} rpm</div>
          <h2>Ø {row['outsideDiameterMM']:.2f} mm</h2>
          <dl>
            <dt>Reduction</dt><dd>{row['reduction']:.5g} : 1</dd>
            <dt>Input teeth</dt><dd>{teeth[0]}</dd>
            <dt>Output teeth</dt><dd>{teeth[1]}</dd>
            <dt>Gear patterns</dt><dd>{row['gearPatterns']}</dd>
            <dt>Blank estimate</dt><dd>{row['blankVolumeMM3']/1000:.2f} cm³</dd>
            <dt>Solid volume</dt><dd>{row['solidMM3']/1000:.2f} cm³</dd>
            <dt>Static fit</dt><dd>{row['pairs']} pairs clear</dd>
          </dl>
          <a href="rank-{rank}.maccad">rank-{rank}.maccad ↗</a>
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
    <h1>{request['reduction']:g} : 1 compound reducers</h1>
    <p>Ø {request['boreDiameterMM']:g} mm shaft · {request['planetCount']} planets per stage ·
    {request['moduleMM']:g} mm module · {request['motorRPM']} rpm input · {request['objective']} ranking</p>
    <main>{''.join(cards)}</main>
    <p>Tooth counts follow sun / planet / ring. Each view fills its own frame. Use the listed diameters to compare size.
    Static fit checks the assembled position only. Open the named packages in MacCad to run each drive.</p>
    <a href="comparison.json">Search inputs and measured results</a></html>"""
    (folder / "index.html").write_text(html, encoding="utf-8")


def generate(client, args):
    request = dict(twoStage=True, reduction=args.reduction, moduleMM=args.module, faceWidthMM=8,
                   pressureAngleDegrees=25, helixAngleDegrees=12, pinDiameterMM=6,
                   boreDiameterMM=args.shaft, maxOutsideDiameterMM=args.diameter,
                   planetCount=args.planets, motorRPM=90, objective=args.objective)
    design = client.call("design_planetary", rank=args.rank, **request)
    print(json.dumps(design["candidates"], indent=2))
    if design["status"] != "matched":
        raise ValueError(design["status"])
    if args.output:
        build(client, design, args.output.resolve())
    if args.compare:
        folder = args.compare.resolve()
        folder.mkdir()
        rows = []
        for rank in alternatives(design["candidates"]):
            candidate = design if rank == 1 else client.call("design_planetary", rank=rank, **request)
            rows.append(build(client, candidate, folder / f"rank-{rank}.maccad", render=True))
            write_comparison(folder, request, rows)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    output = parser.add_mutually_exclusive_group()
    output.add_argument("--output", type=Path, help="Build the selected rank in a new .maccad package")
    output.add_argument("--compare", type=Path, help="Create a folder with up to three editable alternatives and a visual report")
    parser.add_argument("--rank", type=int, choices=range(1, 11), default=1)
    parser.add_argument("--objective", choices=["compact", "workshop", "stock"], default="compact")
    parser.add_argument("--reduction", type=float, default=12)
    parser.add_argument("--module", type=float, default=1.6, help="Gear module in mm")
    parser.add_argument("--shaft", type=float, default=20, help="Shaft diameter in mm")
    parser.add_argument("--diameter", type=float, default=120, help="Maximum ring diameter in mm")
    parser.add_argument("--planets", type=int, choices=range(2, 6), default=3)
    args = parser.parse_args()
    if args.output and (args.output.exists() or args.output.suffix != ".maccad"):
        parser.error("Choose an unused .maccad path.")
    if args.compare and (args.compare.exists() or args.rank != 1):
        parser.error("Use --compare with a new folder name and the default rank.")
    with Client(str(args.executable.resolve()), sys.stderr, timeout=300) as client:
        client.initialize("Compound reducer")
        generate(client, args)
