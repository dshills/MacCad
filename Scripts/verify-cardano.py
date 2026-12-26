#!/usr/bin/env python3
"""MOD-150–155. Six disposable projects, a known isolation response and native exports."""
from argparse import ArgumentParser
import cmath
from copy import deepcopy
from math import pi, sqrt, isclose, sin, cos, exp
from pathlib import Path

from cardano import TITLES
from maccad_mcp import DEFAULT_APP, EXAMPLES, DocSession, decode_png, expect_error, temp_client


def reference_trace():
    """Independent continuous 1 kg model with 8 N s/m damping instead of Quiete's 5."""
    k, d, omega, amplitude = 500, 8, 16*pi, 1.5
    # Absolute displacement y satisfies y'' + d y' + k y = d b' + k b.
    h = amplitude * (k + 1j*d*omega) / (k - omega**2 + 1j*d*omega)
    wd = sqrt(k - (d/2)**2)
    a = amplitude - h.real
    b = (omega*h.imag + d*a/2)/wd
    lines = ["time,position"]
    for i in range(401):
        t = i/100
        y = (h * cmath.exp(1j*omega*t)).real + exp(-d*t/2)*(a*cos(wd*t)+b*sin(wd*t))
        lines.append(f"{t:.2f},{y:.7f}")
    return "\n".join(lines) + "\n"


def check(doc, n, tmp, output):
    def operate(action, **kw):
        return doc.edit("experience", action=action, **kw)

    def study(action, **kw):
        return doc.edit("experience_control", action=action, **kw)["study"]

    revision = doc.revision
    p = operate("inspect")["program"]
    count = 481 if n == 376 else 401
    run = operate("simulate", samples=count)["run"]
    frames = run["frames"]
    assert not doc.opened["rebuildIssues"]
    assert len(frames) == count
    axis = [frame["states"][0] for frame in frames]
    assert all("feedback" in s for s in axis)
    alt = deepcopy(p)
    a = alt["axes"][0]
    print(n, "bodies", doc.opened["activeBodyCount"], "peak A", round(run["peakAmps"], 4))
    if n == 375:
        last = max(abs(s["feedback"]["position"]) for s in axis[-51:])
        assert 0.39 < last < 0.43
        a["disturbance"]["frequencyHz"] = 3.6
        test = operate("simulate", samples=401, program=alt)["run"]
        assert max(abs(f["states"][0]["feedback"]["position"]) for f in test["frames"][-51:]) > last
        file = EXAMPLES / "exchange/375-quiete-synthetic.csv"
        assert file.read_text() == reference_trace()
        result = study("correlate", axis=0, path=str(file), fit=True)
        print("Synthetic bench fit", result["damping"], result["rms"], result.get("fittedRMS"))
        assert abs(result["damping"]-8) < 0.05 and result["fittedRMS"] < result["rms"] * 0.01
        assert len(result["points"]) == 401
        expect_error(lambda: study("correlate", axis=0, csv="time,position\n0,1\n0,2\n1,3"))
        expect_error(lambda: study("correlate", axis=0, path=str(file), csv=reference_trace()))
        assert doc.revision == revision
        operate("show", program=result["fitted"])
        operate("save")
        doc.reopen(compact=True)
        assert operate("inspect")["program"] == result["fitted"]
        return

    pair = study("compare", samples=count)
    assert pair["controlled"] == run
    disabled = pair["uncontrolled"]
    if n in (371, 376):
        for j in range(len(p["axes"])):
            def rms(r):
                return sqrt(sum(f["states"][j]["feedback"]["error"]**2 for f in r["frames"])/len(frames))
            assert rms(run) < rms(disabled) * .3
    if n == 372:
        a["control"]["target"] = 30
        end = operate("simulate", program=alt)["run"]["frames"][-1]["states"][0]
        assert abs(end["position"]-30) < 2 and abs(axis[-1]["position"]-54) < 2
        options = [dict(name=f"{d} mm drum", pitchDiameterMM=d) for d in [14,18]]
        tuned = study("tune", axis=0, choices=options, varyDrive=True, maxAmps=4, maxError=110)
        assert not study("tune", axis=0, maxAmps=0).get("best")
        assert all(any(isclose(row["travel"],pi*d) for row in tuned["trials"]) for d in [14,18])
        score = tuned["trials"][tuned["bestIndex"]]
        assert score["passed"] and score["rms"] < tuned["trials"][0]["rms"]
        print("Travel study",len(tuned["trials"]),"trials",tuned["trials"][0]["rms"],"to",score["rms"])
        assert doc.revision == revision
        operate("configure",program=tuned["best"])
        doc.undo()
        assert operate("inspect")["program"] == p
        doc.save()
        return
    if n == 373:
        a["control"]["target"] = 5
        slower = operate("simulate",program=alt,samples=401)["run"]["frames"]
        assert 4 < slower[100]["states"][0]["velocity"] < 6 and axis[100]["velocity"] > 10
        assert axis[300]["velocity"] < -10
    if n == 374:
        a["disturbance"]["force"] = 0.18
        loaded = operate("simulate",program=alt)["run"]
        assert loaded["peakAmps"] > run["peakAmps"]
        assert max(abs(f["states"][0]["feedback"]["error"]) for f in loaded["frames"]) > max(abs(s["feedback"]["error"]) for s in axis)
    if n == 376:
        print("Camera RMS degrees",disabled["mountRMS"],run["mountRMS"])
        assert run["mountRMS"] < disabled["mountRMS"] * 0.15
        assert not run["events"] and run["peakAmps"] < 7
        a["control"]["limitV"] = 0
        expect_error(lambda: operate("simulate",program=alt))
        expect_error(lambda: study("tune",axis=12))
        expect_error(lambda: study("compare",revision=revision+1))
        assert doc.revision == revision
        original = operate("show",fraction=.4,mounted=True)
        try:
            off = operate("compare",uncontrolled=True)
            assert off["frame"]["time"] == original["frame"]["time"]
            assert off["frame"]["mountDegrees"] > original["frame"]["mountDegrees"]
            expect_error(lambda:operate("target",axis=0,target=2))
            assert operate("compare",uncontrolled=False)["frame"] == original["frame"]
            assert operate("target",axis=0,target=2)["activeProgram"]["axes"][0]["control"]["targets"][-1]["target"] == 2
            operate("pause")
        finally:
            operate("close")
        assert operate("inspect")["program"] == p
        for mode in ("mounted","experience","comparison"):
            path = (output or tmp)/f"376-{mode}.png"
            result = doc.edit("export_animation",mode=mode,path=str(path),fps=24,proofFrame=84)
            assert result["frames"] == 192 and path.stat().st_size > 10000
        if output:
            doc.edit("export_animation",mode="comparison",path=str(output/"Cardano.mp4"),fps=24)
    assert doc.revision == revision


if __name__ == "__main__":
    cli = ArgumentParser(description=__doc__)
    cli.add_argument("--app",type=Path,default=DEFAULT_APP)
    cli.add_argument("--gallery",action="store_true")
    cli.add_argument("--output",type=Path,help="New directory to retain camera proofs and comparison movie")
    cli.add_argument("--example",type=int,choices=list(TITLES))
    args = cli.parse_args()
    if args.output:
        args.output = args.output.resolve()
        args.output.mkdir(parents=True)
    with temp_client(args.app,"--mcp-mode","headless",name="Cardano",isolate_home=True,timeout=300) as (client,tmp):
        for n,title in TITLES.items():
            if args.example and args.example != n:
                continue
            source = EXAMPLES / f"{n} {title}.maccad"
            before = (source/"manifest.json").read_bytes()
            if args.gallery:
                assert decode_png(client.call_with_content("examples",action="read",example=n,image=True),strict=True)
            with DocSession.open_copy(client, source, tmp, compact=True) as doc:
                check(doc,n,tmp,args.output)
            assert before == (source/"manifest.json").read_bytes()
