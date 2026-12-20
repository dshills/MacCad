"""Check native IGES and large STEP handoff on disposable copies through stdio MCP."""
import argparse
import time
from maccad_mcp import DEFAULT_APP, DocSession, find_example, temp_client


def legacy_sketch(client, folder):
    source = folder / "Legacy tab.dxf"
    source.write_text("\n".join([
        "0", "SECTION", "2", "ENTITIES", "0", "POLYLINE", "66", "1", "70", "1",
        "0", "VERTEX", "10", "0", "20", "0",
        "0", "VERTEX", "10", "40", "20", "0", "42", "1",
        "0", "VERTEX", "10", "40", "20", "20",
        "0", "VERTEX", "10", "0", "20", "20",
        "0", "SEQEND", "0", "ENDSEC", "0", "EOF", "",
    ]), encoding="ascii")
    with DocSession.new(client) as target:
        target.run("import_sketch_dxf", path=str(source), units="mm", plane="XY")
        target.reopen(folder / "Legacy tab.maccad")
        curves = target.manifest()["features"][0]["parameters"]["entities"]
        assert len(curves) == 4
        print("DXF → 4 editable curves", flush=True)


def roundtrip(client, folder, example, fmt):
    start = time.monotonic()
    with DocSession.open_copy(client, find_example(example), folder) as source:
        count = source.opened["activeBodyCount"]
        output = folder / f"assembly.{fmt}"
        report = source.edit("export_model", format=fmt, path=str(output))
        assert report["bodies"] == count
    with DocSession.new(client) as target:
        target.edit("import_step", path=str(output))
        target.reopen(folder / f"Imported {fmt}.maccad", compact=True)
        assert target.opened["activeBodyCount"] == count
    print(f"{example} → {fmt}, verified {count} bodies, {output.stat().st_size} bytes "
          f"through save and reopen in {time.monotonic() - start:.1f} s", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", default=DEFAULT_APP)
    parser.add_argument("--step", default="289", help="Assembly example number or package path")
    parser.add_argument("--iges", default="16", help="Solid example number or package path")
    args = parser.parse_args()
    with temp_client(args.app, name="Verified exchange", isolate_home=True) as (client, folder):
        legacy_sketch(client, folder)
        roundtrip(client, folder, args.iges, "iges")
        roundtrip(client, folder, args.step, "step")
