#!/usr/bin/env python3
"""MOD-173 · Compare the six print-bench interfaces and rebuild a corrected Scatto copy over MCP."""
import argparse
from pathlib import Path
from maccad_mcp import DocSession, check, decode_png, expect_error, find_example, near, temp_client

# These are educational gap criteria, in mm per side. Specify the design gap
# for external hardware, disassembled parts and interfaces with closer surfaces.
interfaces = {
    387: (["Bore block", "Gauge pin"], "sliding", .15, 10, "holeAllowance", "bore"),
    388: (["Bed", "Traveling jaw"], "sliding", .30, 46, "slideGap", "gap"),
    389: (["Frame", "Ratchet wheel"], "rotating", .50, 48, "runningGap", "gap"),
    390: (["Filter seat"], "sliding", .35, 58, "hoodGap", "gap"),
    391: (["Receiver", "Tool cassette"], "sliding", .35, 40, "slideGap", "gap"),
    392: (["Planet 1", "Carrier"], "rotating", None, 9, "pin", "pin")
}


def verify(doc, number, output):
    names, kind, gap, span, parameter, control = interfaces[number]
    original = doc.manifest()
    values = original["scriptRecipe"]["values"]
    ids = {b["name"]: b["id"] for b in original["bodies"]}
    pair = [ids[n] for n in names]
    inputs = dict(bodies=pair, kind=kind, spanMM=span, axis=1 if number == 388 else 0, orientation="upright", demonstration=True,
                  minimumMM=.38 if number == 392 else .1, maximumMM=.6, parameter=parameter, control=control)
    if gap is not None:
        inputs["nominalGapMM"] = gap

    def study():
        plate = doc.edit("print_studio", action="plan", orientation="upright", bodies=pair)
        check(not plate["blocked"], "Pair did not fit the test printer")
        request = dict(revision=doc.revision, reviewID=plate["reviewID"], **inputs)
        result = doc.call_with_content("print_reliability", image=True, **request)
        response = result["structuredContent"]
        report = response["report"]
        check(len(report["candidates"]) == 6 and report["demonstration"], "Missing practice directions")
        chosen = next(c for c in report["candidates"] if c["orientation"] == "upright")
        return response, chosen, decode_png(result, strict=True)

    response, chosen, picture = study()
    check(doc.manifest() == original, "A comparison changed the design")
    print(number, names, response["report"]["nominalGapMM"], chosen["lot"]["passed"], "in range")
    if output:
        with (output / f"{number}-study.png").open("xb") as file:
            file.write(picture)
    if number != 392:
        return
    near(response["report"]["nominalGapMM"], .50, 1e-6)
    change = chosen["correction"]
    proposed = {v["name"]: v["value"] for v in response["previewValues"]}
    check({**values, "pin": proposed["pin"]} == proposed, "Correction altered other inputs")
    near(proposed["pin"], values["pin"]-2*change["deltaMM"], 1e-8)
    doc.edit("script_studio", action="document")
    preview = doc.edit("script_studio", action="preview", values=response["previewValues"])
    check(preview["canApply"], preview["status"])
    check(doc.manifest() == original, "Preview modified the original")
    doc.edit("script_studio", action="apply", reviewID=preview["reviewID"])
    expect_error(lambda: doc.edit("print_reliability", reviewID=response["reviewID"], **inputs))
    inputs["spanMM"] = proposed["pin"]
    revised, candidate, _ = study()
    near(revised["report"]["solidGapMM"], change["gapMM"], 1e-6)
    check(candidate["lot"]["passed"] > chosen["lot"]["passed"], "Rebuilt pin failed to improve this lot")
    print("Scatto pin", proposed["pin"], "gap", revised["report"]["solidGapMM"],
          "validated", change["validation"]["passed"], "rebuilt", candidate["lot"]["passed"])
    doc.undo()
    doc.reopen(compact=True)
    check(doc.manifest()["scriptRecipe"]["values"] == values, "Original inputs lost after undo and reopen")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--images", type=Path)
    parser.add_argument("--only", type=int, choices=interfaces)
    args = parser.parse_args()
    if args.images:
        args.images.mkdir()
    with temp_client(args.app, "--mcp-mode", "headless", "--mcp-tools", "printing",
                     name="Print bench verification", isolate_home=True) as (client, folder):
        for number in ([args.only] if args.only else interfaces):
            with DocSession.open_copy(client, find_example(str(number)), folder) as doc:
                verify(doc, number, args.images)
