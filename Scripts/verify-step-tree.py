#!/usr/bin/env python3
"""Round-trip Gemini through STEP twice and optionally check a nested Galvani part."""
from collections import Counter
from pathlib import Path
import argparse

from maccad_mcp import DocSession, EXAMPLES, temp_client


def branches(s):
    feature = next(f for f in s.manifest()["features"] if f["type"]=="importSTEP")
    return [p["instanceNames"] for p in feature["parameters"]["solids"]]


def export(s, path, **options):
    result = s.edit("export_model",format="step",preserveAssembly=True,path=str(path),**options)
    assert b"NEXT_ASSEMBLY_USAGE_OCCURRENCE" in path.read_bytes()
    return Counter(map(tuple,result["assemblyPaths"]))


def check(client,root,out):
    with DocSession.open_copy(client,EXAMPLES/"24 Gemini Twin Screws.maccad",root) as s:
        path=(out or root)/"24-gemini.step"
        expected=export(s,path)
        print("Gemini",expected,flush=True)
        assert sum(expected.values())==14
        assert {("Test stand",),("Test stand","Left spindle"),("Test stand","Right spindle")}==set(expected)
        second=root/"roundtrip.step"
        with DocSession.new(client) as restored:
            restored.edit("import_step",path=str(path))
            restored.reopen(root/"Gemini import.maccad")
            paths=branches(restored)
            print("Products",paths,flush=True)
            assert expected==Counter(tuple(p[:-1]) for p in paths)
            assert ["Test stand","Left spindle","Left shaft"] in paths
            assert ["Test stand","Right spindle","Right shaft"] in paths
            assert export(restored,second)==expected
            chosen=[b["id"] for b in restored.manifest()["bodies"] if b["name"]=="Left shaft"]
            assert export(restored,root/"left.step",bodies=chosen)=={("Test stand","Left spindle"):1}
        with DocSession.new(client) as reread:
            reread.edit("import_step",path=str(second))
            reread.save(root/"Gemini reimport.maccad")
            assert sorted(branches(reread))==sorted(paths)
        print("Verified both exports and an isolated shaft.",flush=True)


def check_nested(client, root):
    """XCHG-04. A single leaf must keep the ancestors that have no selected solids."""
    expected = ["Root", "Arm drive", "Exchange arm"]
    path = root / "quill.step"
    with DocSession.open_copy(client, EXAMPLES / "294 Galvani Five-Axis Machining Center.maccad", root) as doc:
        chosen = [body["id"] for body in doc.manifest()["bodies"] if body["name"] == "Transfer quill"]
        assert len(chosen) == 1
        assert export(doc, path, bodies=chosen) == {tuple(expected): 1}
    with DocSession.new(client) as restored:
        restored.edit("import_step", path=str(path))
        restored.reopen(root / "Quill.maccad")
        assert branches(restored) == [expected + ["Transfer quill"]]
        print("Galvani", " → ".join(branches(restored)[0]))


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable")
    parser.add_argument("--output",type=Path)
    parser.add_argument("--galvani", action="store_true", help="Also export and reopen a nested transfer quill")
    args=parser.parse_args()
    with temp_client(args.executable, "--mcp-mode", "headless", name="STEP products", isolate_home=True) as (client,root):
        check(client,root,args.output)
        if args.galvani:
            check_nested(client, root)
