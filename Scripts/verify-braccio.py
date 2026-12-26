#!/usr/bin/env python3
"""MOD-156–161. Run the six Machine Loads exercises through real stdio on copies."""
from argparse import ArgumentParser
from copy import deepcopy
from math import isclose
from pathlib import Path
from time import monotonic

from braccio import TITLES
from maccad_mcp import DEFAULT_APP, EXAMPLES, DocSession, decode_png, expect_error, temp_client


def check(doc, n):
    def operate(action, **kw):
        return doc.edit("machine_loads", action=action, **kw)

    def run(plan):
        return operate("simulate", plan=plan)["report"]

    revision = doc.revision
    assert not doc.opened["rebuildIssues"]
    setup = operate("inspect")
    p = setup["savedPlan"]
    assert setup["plan"] == p and len(setup["materials"]) >= 6
    start = monotonic()
    r = run(p)
    duration = monotonic() - start
    assert len(r["frames"]) == 121 and len(r["inertias"]["links"]) == len(p["axes"])
    assert not any(a["fallbackCount"] for a in [r["inertias"]["fixed"], *r["inertias"]["links"]])
    assert r["passed"] == (n != 381)
    print(n, doc.opened["activeBodyCount"], "bodies, first study", round(duration, 3), "seconds",
          "peak", [round(x, 3) for x in r["peakEfforts"]])
    draft = deepcopy(p)
    if n == 379:
        draft["axes"][0]["springRate"] = 0
        unassisted = run(draft)
        assert unassisted["peakEfforts"][0] > r["peakEfforts"][0]
        assert unassisted["peakBearingN"] == r["peakBearingN"]
        print("Unassisted", unassisted["peakEfforts"][0])
    elif n == 381:
        assert "Drive" in r["frames"][r["firstIssue"]]["reactions"][2]["warnings"][0]
        draft["axes"][2]["payloadKg"] = 0.5
        lighter = run(draft)
        assert lighter["passed"]
        print("Lighter tool", lighter["peakEfforts"][2])
    else:
        if n == 382:
            draft["axes"][6]["payloadKg"] = 6
            start = monotonic()
            loaded = run(draft)
            assert not loaded["passed"] and loaded["peakEfforts"][1] > 90
            assert isclose(loaded["frames"][0]["massKg"] - r["frames"][0]["massKg"], 6)
            assert loaded["frames"][loaded["firstIssue"]]["reactions"][1]["warnings"]
            print("Loaded peak", loaded["peakEfforts"][1], "cached run", round(monotonic() - start, 3))
        start = monotonic()
        candidate = operate("balance", plan=draft)
        result, b = candidate["report"], candidate["balance"]
        winner = b["trials"][b["bestIndex"]]
        assert result["passed"] and winner["passed"]
        print("Best", len(b["trials"]), winner, round(monotonic() - start, 3), "seconds")
        if n == 380:
            assert result["peakBearingN"][0] < r["peakBearingN"][0]
        elif n == 382:
            assert len(b["trials"]) == 225 and winner["ballastKg"] == 0 and winner["peakEffort"] < 25
            fixed = deepcopy(draft)
            fixed["search"]["pivotOffsetsMM"] = [0]
            keep = operate("balance", plan=fixed)["balance"]
            print("Fixed bearing", keep["trials"][keep["bestIndex"]])
            fixed["axes"][1]["maxEffort"] = 0.1
            assert not operate("balance", plan=fixed)["balance"].get("best")
        else:
            assert result["peakEfforts"][0] < r["peakEfforts"][0]
        draft = b["best"]
    assert doc.revision == revision
    view = operate("show", plan=draft, fraction=0.5)
    assert view["active"] and view["activePlan"] == draft
    assert operate("play")["playing"]
    assert not operate("pause")["playing"]
    end = operate("scrub", fraction=1)
    assert isclose(end["frame"]["time"], draft["seconds"])
    assert not operate("close")["active"]
    assert operate("inspect")["savedPlan"] == p and doc.revision == revision
    if n in (378, 382):
        expect_error(lambda: operate("simulate", revision=revision+1))
        bad = deepcopy(p)
        bad["axes"][0]["maxEffort"] = -1
        expect_error(lambda: operate("save", plan=bad))
        assert doc.revision == revision
        operate("show", plan=draft)
        assert operate("save")["savedPlan"] == draft
        doc.reopen(compact=True)
        assert operate("inspect")["savedPlan"] == draft
        assert "savedPlan" not in operate("clear")
        doc.undo()
        assert operate("inspect")["savedPlan"] == draft
        doc.save()


if __name__ == "__main__":
    cli = ArgumentParser(description=__doc__)
    cli.add_argument("--app", type=Path, default=DEFAULT_APP)
    cli.add_argument("--example", type=int, choices=list(TITLES))
    cli.add_argument("--gallery", action="store_true")
    args = cli.parse_args()
    with temp_client(args.app, "--mcp-mode", "headless", name="Braccio", isolate_home=True, timeout=240) as (client, tmp):
        for number, title in TITLES.items():
            if args.example and args.example != number:
                continue
            source = EXAMPLES / f"{number} {title}.maccad"
            before = (source/"manifest.json").read_bytes()
            if args.gallery:
                assert decode_png(client.call_with_content("examples", action="read", example=number, image=True), strict=True)
            with DocSession.open_copy(client, source, tmp, compact=True) as project:
                check(project, number)
            assert before == (source/"manifest.json").read_bytes()
