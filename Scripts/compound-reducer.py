#!/usr/bin/env python3
"""Build a ranked compound reducer through MacCad MCP in a fresh document."""
import argparse
import json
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
        self.plan("Couple stages and save motion", names + [step("motor", action="save", drive=drive)])
        return drive


def generate(c, target, rank, objective):
    request = dict(twoStage=True, reduction=12, moduleMM=1.6, faceWidthMM=8, pressureAngleDegrees=25,
                   helixAngleDegrees=12, pinDiameterMM=6, boreDiameterMM=20, maxOutsideDiameterMM=120,
                   planetCount=3, motorRPM=90, rank=rank, objective=objective)
    design = c.call("design_planetary", **request)
    print(json.dumps(design["candidates"], indent=2))
    if design["status"] != "matched":
        raise ValueError(design["status"])
    if not target:
        return
    a = Assembly(c)
    a.build(design)
    check = a.call("motor", action="status")
    print("Stage ratios", [s["ratio"] for s in check["stages"]])
    if abs(check["stages"][5]["ratio"] - 1/12) > 1e-8:
        raise RuntimeError("Unexpected carrier ratio")
    a.call("save_document", path=str(target))
    a.call("close_document")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--rank", type=int, choices=range(1, 11), default=1)
    parser.add_argument("--objective", choices=["compact", "workshop", "stock"], default="compact")
    args = parser.parse_args()
    if args.output and (args.output.exists() or args.output.suffix != ".maccad"):
        parser.error("Choose an unused .maccad path.")
    with Client(str(args.executable.resolve()), sys.stderr, timeout=300) as client:
        client.initialize("Compound reducer")
        generate(client, args.output.resolve() if args.output else None, args.rank, args.objective)
