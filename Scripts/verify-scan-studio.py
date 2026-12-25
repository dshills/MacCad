#!/usr/bin/env python3
"""Exercise MOD-135 … MOD-140 against the actual stdio MCP server."""
import argparse
from pathlib import Path
from maccad_mcp import DEFAULT_APP, EXAMPLES, DocSession, decode_png, expect_error, near, temp_client

STUDIO = "scan_studio"
REF = EXAMPLES / "references"


def change(doc, action, **options):
    return doc.edit(STUDIO, action=action, preview=False, **options)


def shoe(doc, folder, examples):
    source = str(REF / "360-shoe.obj")
    pending = doc.edit(STUDIO, action="load", path=source, preview=True)
    assert pending["scan"]["points"] == 264 and "scan" not in doc.call(STUDIO, action="status")
    change(doc, "load", path=source)
    report = doc.edit(STUDIO, action="recognize")["recognition"]
    plate = report["candidates"][0]
    assert plate["kind"] == "plate" and len(plate["holes"]) == 4, plate
    shape = change(doc, "reconstruct")
    near(shape["volumeMM3"], 13296, tolerance=0.001)
    original, = shape["bodyIDs"]
    fit = doc.edit(STUDIO, action="fit", bodyID=original, includeSamples=True)["fit"]
    assert fit["contactCount"] == 264 and len(fit["samples"]) == 264, fit["contactCount"]
    print("Shoe 13,296 mm³, four holes, 264 measured contacts")
    for kind in ("sleeve","pocket","coupon"):
        proposal = doc.edit(STUDIO, action=kind, preview=True)
        assert proposal["volumeMM3"] > 0
    coupon = change(doc, "coupon")
    body, = coupon["bodyIDs"]
    stl = folder / "coupon.stl"
    doc.edit("export_model", format="stl", path=str(stl), bodies=[body])
    assert stl.stat().st_size > 84
    trial = doc.call_with_content(STUDIO, action="fit", revision=doc.revision, bodyID=body,
                                  insertionMM=[0,0,-8], steps=8, includeImage=True)
    image = decode_png(trial,strict=True)
    check = trial["structuredContent"]["fit"]
    assert len(check["path"]) == 9 and check["intrusionCount"] == 0
    print("Coupon STL", stl.stat().st_size, "bytes, sampled insertion minimum",check["worstMM"])
    change(doc,"record",targetMM=0.25,measuredMM=0.15)
    near(doc.call(STUDIO,action="status")["correctionMM"],0.1)
    corrected = doc.edit(STUDIO,action="coupon",useCorrection=True,preview=True)
    assert corrected["volumeMM3"] > coupon["volumeMM3"]
    doc.undo()
    assert not doc.call(STUDIO,action="status")["trials"]
    doc.undo()
    assert len(doc.call(STUDIO,action="status")["bodies"]) == 1
    socket = change(doc,"pocket")
    doc.reopen(folder / "Socket.maccad")
    assert doc.call(STUDIO,action="status")["scan"] == pending["scan"]
    assert len(doc.model()["document"]["bodies"]) == 2
    print("Reopened shoe and pocket",socket["volumeMM3"],"mm³")
    if examples:
        examples.mkdir(parents=True, exist_ok=True)
        (examples/"fit.png").write_bytes(image)
        change(doc,"link",parameter="shoe_depth",axis="z")
        doc.edit("set_extrusion_depth",featureID=shape["featureIDs"][-1],distance=6,distanceFormula="shoe_depth")
        doc.edit("set_body",body=original,name="Dock shoe",appearance="turnedBrass")
        doc.edit("set_body",body=socket["bodyIDs"][0],name="Receiver",appearance="cobaltMetallic")
        doc.save(examples/"361 Forma Fit Study.maccad")
        doc.call("studio", action="show", preset="showcase", frameFill=0.83,
                 cameraAngles=dict(azimuth=-59, elevation=37))
        doc.call("export_image",subject="studio",resolution="hd",path=str(examples/"361-fit.png"))
        doc.call("studio",action="model")
    change(doc,"remove")
    doc.save(folder / "Removed.maccad")
    assert "scan" not in doc.call(STUDIO,action="status")


def study(client,folder):
    for number in (360,361):
        decode_png(client.call_with_content("examples",action="read",example=number,image=True),strict=True)
    with DocSession.open_copy(client,EXAMPLES/"361 Forma Fit Study.maccad",folder) as doc:
        status = doc.call(STUDIO,action="status")
        bodies = {b["name"]:b["id"] for b in status["bodies"]}
        assert status["links"][0]["parameter"] == "shoe_depth"
        for name in ("Dock shoe","Receiver"):
            fit = doc.edit(STUDIO,action="fit",bodyID=bodies[name])["fit"]
            assert fit["signed"] and fit["intrusionCount"] == 0
            print(name,fit["contactCount"],"contacts,",fit["uncertainCount"],"uncertain")
            if name == "Dock shoe":
                assert fit["contactCount"] == 264
            else:
                assert 0 < fit["contactCount"] < 264
        change(doc,"link",axis="z",parameter="shoe_depth",offsetMM=2)
        body = next(b for b in doc.model()["document"]["bodies"] if b["id"] == bodies["Dock shoe"])
        near(body["maximumMM"][2]-body["minimumMM"][2],8)
        doc.undo()
        doc.save()


def grip(doc):
    change(doc,"load", path=str(REF/"360-grip.xyz"))
    change(doc,"link",parameter="span",axis="x")
    profile = dict(id="post",shape="circle",x=0,y=0,radius=3)
    sketch,_ = doc.run("create_sketch_geometry",name="Test post",plane="XY",entities=[],profiles=[profile])
    doc.edit("extrude",sketch=sketch["results"][0]["featureID"],distance=80,distanceFormula="span")
    def length():
        return doc.model()["document"]["bodies"][0]["maximumMM"][2]
    near(length(),80)
    merged = change(doc,"merge",path=str(REF/"360-grip-second.ply"),
                    sourceMM=[[10,5,14],[30,5,13],[10,25,9]],fixedMM=[[0,0,12],[20,0,11],[0,20,7]])
    near(merged["alignmentRMSMM"],0)
    assert merged["scan"]["points"] == 1407
    preview = doc.edit(STUDIO,action="refresh",preview=True)
    near(preview["changesMM"]["span"],90)
    assert preview["bodyIDs"],preview
    near(length(),80)
    change(doc,"refresh")
    near(length(),90)
    doc.undo()
    near(length(),80)
    change(doc,"unlink",parameter="span")
    change(doc,"clean",voxelMM=0.25)
    panel = change(doc,"cover",clearanceMM=0.3,wallMM=2)
    coupon = doc.edit(STUDIO,action="coupon",preview=True,couponFraction=0.25)
    near(coupon["volumeMM3"]*16,panel["volumeMM3"],tolerance=0.1)
    print("Aligned 1,407 points. Dependent post 80 → 90 mm, undo 80. Curved coupon",coupon["volumeMM3"],"mm³")


def photograph(doc,folder):
    photo = doc.edit("photo_reference",action="import",name="Plate",path=str(REF/"359-galileo-plate.png"),
                     plane="XY",points=[[0,0],[1200,0]],widthMM=120)["referenceID"]
    mid = doc.edit("photo_reference",action="measure",source="photo",name="Pitch",referenceID=photo,
                   points=[[200,180],[1000,180]],uncertaintyMM=0.1)["measurementID"]
    change(doc,"link",parameter="pitch",measurementID=mid,offsetMM=0.5)
    doc.reopen(folder/"Photograph.maccad")
    doc.edit("photo_reference",action="update",referenceID=photo,widthMM=123)
    near(doc.call(STUDIO,action="status")["links"][0]["proposedMM"],82.5)
    near(change(doc,"refresh")["changesMM"]["pitch"],82.5)
    expect_error(lambda: doc.edit(STUDIO,action="unlink",parameter="pitch",revision=0,preview=False))
    print("Photo link survived reopening, recalibration and stale revision rejection")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("app",type=Path,nargs="?",default=DEFAULT_APP)
    parser.add_argument("--examples",type=Path)
    args = parser.parse_args()
    with temp_client(args.app,name="Forma",isolate_home=True) as (client,folder):
        assert "maccad_scan_studio" in client.tool_names()
        study(client,folder)
        with DocSession.new(client) as doc:
            shoe(doc,folder,args.examples.resolve() if args.examples else None)
        with DocSession.new(client) as doc:
            grip(doc)
            doc.save(folder / "Grip.maccad")
        with DocSession.new(client) as doc:
            photograph(doc,folder)
            doc.save()
