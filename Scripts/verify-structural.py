#!/usr/bin/env python3
"""Check a bonded First Plate against independent thermoelastic and mesh trends."""
import argparse
import math
from pathlib import Path

from maccad_mcp import DocSession, EXAMPLES, decode_png, expect_error, temp_client


def verify(client, folder, image):
    source = EXAMPLES / "01 First Plate.maccad"
    with DocSession.open_copy(client, source, folder) as doc:
        original = doc.manifest()
        body, = original["bodies"]
        settings = dict(body=body["id"], axis="x", fixed="min", forceN=[0, 0, 0], divisions=16,
                        element="tetra4", material="aluminum", temperatureChangeC=20,
                        layerMaterial="steel", layerAxis="z", layerFraction=0.5)

        def solve(**updates):
            return doc.edit("structural", **{**settings, **updates})

        raw = doc.call_with_content("structural", revision=doc.revision, **settings,
                                    refine=True, detail=True, field="displacement", image=True)
        data = raw["structuredContent"]
        assert data["comparison"]["coarseDivisions"] == 12
        assert len(data["cellNodes"]) == data["elements"] == len(data["cellYieldMPa"])
        assert all(len(cell) == 4 for cell in data["cellNodes"])
        assert set(data["cellYieldMPa"]) == {250, 276}
        assert math.dist(data["reactionN"], [0, 0, 0]) < 1e-5 and data["relativeResidual"] < 1e-8
        assert math.isclose(data["minSafetyFactor"], min(y/s for y,s in zip(
            data["cellYieldMPa"], data["cellStressMPa"]) if s > 0))
        if image:
            image.write_bytes(decode_png(raw, strict=True))
        print({k:v for k,v in data.items() if not isinstance(v,list)})
        cold = solve(temperatureChangeC=-20, detail=True)
        assert all(math.dist(u, [-x for x in v]) < 1e-8 for u,v in zip(data["displacementsMM"], cold["displacementsMM"]))
        double = solve(temperatureChangeC=40)
        for key in ("maxDisplacementMM", "maxStressMPa"):
            assert math.isclose(double[key], 2*data[key])
        assert math.isclose(double["strainEnergyNMM"], 4*data["strainEnergyNMM"])
        expect_error(lambda: solve(temperatureChangeC=0), "applied force")
        expect_error(lambda: solve(divisions=6,refine=True), "10 divisions")
        assert doc.manifest() == original
        print("Thermal reversal, double load, energy, per-material yield and source integrity verified.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable",type=Path)
    parser.add_argument("--image",type=Path)
    args = parser.parse_args()
    with temp_client(args.executable,"--mcp-tools","studies",name="Bonded plate",isolate_home=True) as (client,folder):
        verify(client,folder,args.image)
