#!/usr/bin/env python3
"""Check native Print Studio through real stdio, without touching user profiles or examples."""
import argparse
import json
from pathlib import Path
import zipfile
from maccad_mcp import DocSession, decode_png, expect_error, find_example, temp_client

def run(s, folder, out):
    def call(action, **kw):
        return s.edit("print_studio",action=action,**kw)
    presets = call("profiles")["presets"]
    assert len(presets)>=6 and presets[0]["width"]==180
    custom=dict(name="Bench",material="PLA bronze",width=90,depth=90,height=80,nozzle=.5,clearance=.45,sliding=.32,calibrated=True)
    key=dict(savedPrinter=custom["name"],savedMaterial=custom["material"])
    assert call("saveProfile",profile=custom)["saved"][-1]["calibrated"]
    expect_error(lambda:call("saveProfile",profile=custom),"already")
    small=call("plan",**key)
    assert small["blocked"] and small["report"]["printer"]["clearance"]==.45
    expect_error(lambda:call("write",reviewID=small["reviewID"],acknowledgeWarnings=True,path=str(folder/"small.zip")),"Resolve")
    body = small["report"]["placements"][0]["body"]
    suggestion=s.edit("maker_tools",action="suggest",body=body,kind="split",**key)
    assert suggestion["clearanceMM"]==custom["sliding"]
    call("removeProfile",**key)
    expect_error(lambda:call("plan",**key),"saved")
    expect_error(lambda:call("plan",profile=dict(nozzle=0)),"nozzle")
    plan=call("plan",orientation="upright",profile=dict(width=118,depth=160,height=80))
    assert not plan["blocked"] and len(plan["report"]["placements"])==13
    expect_error(lambda:call("render",reviewID=small["reviewID"]),"reviewID")
    dest=folder/"fixture.zip"
    dest.write_bytes(b"existing")
    expect_error(lambda:call("write",path=str(dest),reviewID=plan["reviewID"],acknowledgeWarnings=True))
    assert dest.read_bytes()==b"existing"
    call("write",path=str(dest),reviewID=plan["reviewID"],acknowledgeWarnings=True,overwrite=True)
    with zipfile.ZipFile(dest) as z:
        assert "Assembly.html" in z.namelist() and len(json.loads(z.read("Print-plan.json"))["placements"])==13
    print("Printer profile, measured gap, oversize refusal, stale review, protected replacement and 13-part archive passed.")
    kit=call("calibration")
    report=kit["report"]
    print("Calibration",len(report["placements"]),report["plateCount"],sorted(set(f["kind"] for f in report["findings"])))
    assert not kit["blocked"] and report["plateCount"]==1, report["findings"][:8]
    assert len(report["placements"])==44
    path=out/"calibration.3mf"
    expect_error(lambda:call("write",path=str(path),reviewID=kit["reviewID"],plate=1),"acknowledgeWarnings")
    call("write",path=str(path),reviewID=kit["reviewID"],plate=1,acknowledgeWarnings=True,overwrite=True)
    with zipfile.ZipFile(path) as z: assert not z.testzip()
    png=decode_png(s.call_with_content("print_studio",action="render",revision=s.revision,
        reviewID=kit["reviewID"],plate=1,inspect=False),strict=True)
    (out/"calibration.png").write_bytes(png)

if __name__=="__main__":
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument("app")
    cli.add_argument("--proofs",type=Path)
    args=cli.parse_args()
    with temp_client(args.app,"--mcp-tools","printing",name="Print Studio",isolate_home=True) as (client,folder):
        with DocSession.open_copy(client,find_example("06"),folder) as s:
            run(s,folder,args.proofs or folder)
