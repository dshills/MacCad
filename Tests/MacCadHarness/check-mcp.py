"""Exercise the MacCad app across the actual MCP stdio transport."""

import argparse
import base64
from concurrent.futures import ThreadPoolExecutor
import csv
import hashlib
import json
import math
import os
from pathlib import Path
import shutil
import statistics
import struct
import subprocess
import sys
import time
from uuid import uuid4
from xml.etree import ElementTree
from zipfile import ZipFile


sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Scripts"))
from maccad_mcp import Client as MCPClient, DocSession, EXAMPLES, PDF_SIGNATURE, PNG_SIGNATURE, formula, param, step


class Client(MCPClient):
    def call(self, tool_name, *, error=False, schema_error=False, **arguments):
        response = self.request("tools/call", name="maccad_" + tool_name, arguments=arguments)
        if schema_error:
            assert not error and "result" not in response and response["error"]["code"] == -32602, response
            assert "input schema" in response["error"]["message"], response
            return
        assert "result" in response, response
        result = response["result"]
        assert bool(result.get("isError", False)) == error, response
        return result["content"][0]["text"] if error else result["structuredContent"]


class Doc(DocSession):
    """Harness document session with fast plan polling and revision tracking."""

    def wait_plan(self, plan, expected="ready", *, timeout=15, interval=0.02, compact=False):
        return wait_for_plan(self.client, self.id, plan, expected, timeout=timeout, interval=interval)

    def preview(self, tool="preview_plan", status="ready", *, timeout=15, interval=0.02, **args):
        return self.wait_plan(self.edit(tool, **args), status, timeout=timeout, interval=interval)

    def run(self, tool="preview_plan", *, timeout=15, interval=0.02, **args):
        plan = self.preview(tool, "ready", timeout=timeout, interval=interval, **args)
        return plan, self.apply(plan)

    def steps(self, steps, status="ready", **args):
        return self.preview("preview_plan", status, steps=steps, **args)

    def run_steps(self, steps, **args):
        return self.run("preview_plan", steps=steps, **args)

    def set_params(self, *params, **args):
        return self.edit("set_parameters", parameters=list(params), **args)

    def apply_edit(self, tool, status="ready", **args):
        plan = self.preview(tool, status, **args)
        if status == "ready":
            self.apply(plan)
            return plan["results"][0]
        return plan

    def bodies(self):
        return self.model()["document"]["bodies"]

    def features(self):
        return self.manifest()["features"]


def body_by_id(model, body_id):
    bodies = model["document"]["bodies"] if "document" in model else model["bodies"]
    return next(body for body in bodies if body["id"] == body_id)


def initialize(client):
    client.initialize("MacCad harness")


def check_step_archive(client, model, scratch):
    call = lambda tool, **options: client.call(tool, document=model["id"], **options)
    body = model["bodies"][0]["id"]
    plan = call("plan_step_export", bodies=[body])
    assert plan["files"] == [{"file": "Assembly-001.step", "bodyIDs": [body]}]
    assert plan["revision"] == model["revision"] and plan["limitPerFile"] == 256
    call("plan_step_export", bodies=[body, body], error=True)
    path = scratch / "Verified.zip"
    options = dict(format="stepZip", path=str(path), bodies=[body])
    call("export_model", **options, error=True)
    assert not path.exists()
    receipt = call("export_model", **options, revision=plan["revision"])
    assert receipt["files"] == plan["files"]
    with ZipFile(path) as archive:
        assert archive.testzip() is None
        manifest = json.loads(archive.read("manifest.json"))
        assert manifest["revision"] == model["revision"] and manifest["units"] == "mm"
        entry, = manifest["files"]
        row, = entry["bodies"]
        assert row["bodyID"] == body and body in row["stepName"]
        assert math.isclose(row["volumeMM3"], model["bodies"][0]["volumeMM3"], rel_tol=1e-6)
        assert hashlib.sha256(archive.read(entry["file"])).hexdigest() == entry["sha256"]
    original = path.read_bytes()
    call("export_model", **options, revision=plan["revision"], error=True)
    call("export_model", **options, revision=plan["revision"] + 1, overwrite=True, error=True)
    assert path.read_bytes() == original


def check_transport(client, scratch):
    client.process.stdin.write(b"{broken json}\n")
    client.process.stdin.flush()
    assert client.receive()["error"]["code"] == -32700
    assert client.request("tools/list")["error"]["code"] == -32002
    initialize(client)
    tools = client.request("tools/list")["result"]["tools"]
    assert any(tool["name"] == "maccad_edit_feature" for tool in tools)
    assert any(tool["name"] == "maccad_reference_repair" for tool in tools)
    assert {"maccad_studio", "maccad_studio_batch", "maccad_studio_batch_job", "maccad_engrave", "maccad_saved_view", "maccad_export_image", "maccad_check_travel",
            "maccad_motor", "maccad_design_options", "maccad_design_indexer", "maccad_export_animation", "maccad_iso_fit", "maccad_tolerance_stack",
            "maccad_list_components", "maccad_create_component", "maccad_rename_component", "maccad_place_component",
            "maccad_align_component",
            "maccad_list_joints", "maccad_suggest_joints", "maccad_get_joint_edges", "maccad_create_joint", "maccad_edit_joint", "maccad_remove_joint",
            "maccad_lead_screw", "maccad_matching_nut", "maccad_list_screw_drives",
            "maccad_create_screw_drive", "maccad_edit_screw_drive", "maccad_remove_screw_drive",
            "maccad_export_print", "maccad_export_configuration_stl_archive", "maccad_export_configuration_fabrication_package",
            "maccad_list_configurations", "maccad_capture_configuration", "maccad_edit_configuration",
            "maccad_remove_configuration", "maccad_compare_configurations", "maccad_preview_configuration",
            "maccad_list_library_parts", "maccad_save_library_part", "maccad_insert_library_part",
            "maccad_rename_library_part", "maccad_remove_library_part", "maccad_export_library_part",
            "maccad_remove_damaged_library_part", "maccad_reset_library",
            "maccad_export_library_pack", "maccad_preview_library_import", "maccad_apply_library_import",
            "maccad_cancel_library_import",
            "maccad_parts_list", "maccad_export_parts_list_csv",
            "maccad_assembly_drawing", "maccad_exploded_view", "maccad_export_exploded_pdf", "maccad_measure_geometry", "maccad_manufacturing_checks",
            "maccad_get_draft_walls", "maccad_draft_faces",
            "maccad_sweep", "maccad_spur_gear", "maccad_gear_rack", "maccad_helical_coil",
            "maccad_align_body",
            "maccad_trace_dependencies", "maccad_compare_feature",
            "maccad_capture_snapshot", "maccad_list_snapshots", "maccad_compare_snapshot",
            "maccad_restore_snapshot_copy", "maccad_delete_snapshot",
            "maccad_list_parameters", "maccad_edit_parameter",
            "maccad_move_bodies",
            "maccad_measure_section",
            "maccad_get_sketch",
            "maccad_edit_loft", "maccad_edit_shell", "maccad_get_sheet_metal", "maccad_edit_sheet_metal", "maccad_export_bend_csv", "maccad_export_punch_csv", "maccad_export_flat_dxf", "maccad_export_flat_svg",
            "maccad_check_clearances", "maccad_nest_sheet", "maccad_export_nested_dxf", "maccad_plan_step_export",
            "maccad_capture_targets", "maccad_boolean", "maccad_split_body", "maccad_body_mirror", "maccad_body_pattern",
            "maccad_edit_body_pattern", "maccad_path_pattern", "maccad_point_pattern", "maccad_list_motions", "maccad_set_motion", "maccad_joint_playback",
            "maccad_import_sketch_dxf", "maccad_export_sketch_dxf", "maccad_revolve", "maccad_hole",
            "maccad_create_sketch_geometry", "maccad_edit_sketch_geometry", "maccad_fillet", "maccad_chamfer"} <= {
        tool["name"] for tool in tools
    }
    assert client.call("list_documents") == {"documents": []}
    with Doc.new(client) as s:
        profile = s.edit("create_sketch", plane="XY", shape="rectangle", width=30, height=20)
        sketch = profile["feature"]["id"]
        s.set_params(param("height", "10 mm"))
        assert "revision" in s.call("extrude", error=True, revision=0, sketch=sketch, distance=10)
        preview = s.edit("extrude", sketch=sketch, distance=10, preview=True)
        assert preview["preview"] and math.isclose(preview["bodies"][0]["volumeMM3"], 6000)
        assert not s.bodies()
        extrusion = s.edit("extrude", sketch=sketch, distance=10, distanceFormula="height")
        (body,) = extrusion["bodies"]
        assert math.isclose(body["volumeMM3"], 6000)
        body_id = body["id"]
        frame_id = check_visual_pick(client, s.id, s.revision, body_id)
        updated = s.set_params(param("height", "12 mm"))
        assert math.isclose(updated["bodies"][0]["volumeMM3"], 7200)
        s.edit("visual_pick", frameID=frame_id, points=[dict(x=.5, y=.5)], error=True)
        topo = s.call("get_topology", body=body_id, kind="face", limit=2)
        assert topo["total"] == 6 and len(topo["items"]) == 2
        all_faces = s.call("get_topology", body=body_id, kind="face")["items"]
        (reference,) = [face["reference"] for face in all_faces if face.get("extrusionCap") == "end"]
        assert s.call("measure", kind="area", body=body_id, reference=reference)["areaMM2"] > 0
        assert s.call("select", body=body_id)["selectedBody"] == body_id
        assert s.call("set_view")["adaptiveDetail"] is True
        s.call("set_view", adaptiveDetail=False, modelLighting="midnight", modelEdges=True)
        s.call("set_view", adaptiveDetail=True, modelLighting="amber", modelEdges=False, lookAtSection=True, error=True)
        view = s.call("set_view")
        assert view["adaptiveDetail"] is False
        assert view["modelLighting"] == "midnight" and view["modelEdges"] is True
        assert s.call("set_view", adaptiveDetail=True, modelLighting="automatic", modelEdges=False)["adaptiveDetail"] is True
        s.call("set_view", orientation="Top", projection="Orthographic", blueprintSplit=.5,
               section={"axis": "z", "offset": 5}, fit="all")
        check_png_sources(client, scratch, s.id, s.revision, sketch, body_id)
        check_studio(client, scratch, s.id, s.revision)
        s.call("set_view", section=None)

        # A general modeling command uses the same native Feature record as the UI.
        shell = s.edit("edit_feature", action="append",
                       feature={"type": "shell", "name": "Open-top shell",
                                "inputs": [{"role": "target", "kind": "body",
                                            "bodyId": body_id, "featureId": body["featureID"]},
                                           {"role": "support", "kind": "subshape", "subshapeType": "face",
                                            "bodyId": body_id, "featureId": body["featureID"],
                                            "provenanceKey": reference}],
                                "parameters": {"thickness": 2}})
        assert shell["bodies"][0]["volumeMM3"] < 7200
        assert math.isclose(s.undo()["bodies"][0]["volumeMM3"], 7200)
        assert math.isclose(s.redo()["bodies"][0]["volumeMM3"], shell["bodies"][0]["volumeMM3"])
        assert s.model()["featureStates"][-1]["state"] == "Valid"
        model_path = scratch / "MCP Enclosure.maccad"
        s.save(model_path)
    with Doc.open(client, model_path, compact=True) as compact:
        receipt = compact.opened
        assert receipt["activeBodyCount"] == 1 and "bodies" not in receipt
        assert receipt in client.call("list_documents", compact=True)["documents"]
        brief = compact.call("design_brief", query=body_id)
        assert brief["matches"] == 1 and brief["items"][0]["id"] == body_id
        assert math.isclose(brief["scope"]["volumeMM3"], shell["bodies"][0]["volumeMM3"])
        compact.call("design_brief", revision=compact.revision + 1, error=True)
    reopened = client.call("open_document", path=str(model_path))
    assert math.isclose(reopened["bodies"][0]["volumeMM3"], shell["bodies"][0]["volumeMM3"])
    step_path = scratch / "MCP Enclosure.step"
    receipt = client.call("export_model", document=reopened["id"], path=str(step_path), format="step")
    assert not {"stlQuality", "linearDeflectionMM", "angularDeflectionRadians"}.intersection(receipt)
    contents = step_path.read_bytes()
    assert contents.startswith(b"ISO-10303-21;")
    client.call("export_model", error=True, document=reopened["id"], path=str(step_path), format="step")
    assert step_path.read_bytes() == contents
    check_step_archive(client, reopened, scratch)
    pdf_path = scratch / "MCP Drawing.pdf"
    client.call("shop_drawing", document=reopened["id"], body=body_id, action="export", path=str(pdf_path))
    assert pdf_path.read_bytes().startswith(b"%PDF-")
    check_saved_view(client, reopened, model_path)
    check_studio_review(client, scratch)
    check_studio_zebra(client, scratch)
    check_studio_draft_analysis(client, scratch)
    check_stl_quality(client, scratch)
    check_export_print(client, scratch)
    with Doc.new(client) as imported:
        assert len(imported.edit("import_step", path=str(step_path))["bodies"]) == 1
        imported.save(scratch / "MCP Import.maccad")



def check_thread_and_plan(client, scratch):
    threaded = check_thread(client, scratch)
    client.call("close_document", document=threaded)
    check_pocket(client, scratch)
    check_modeling_plan(client, scratch)
    check_staged_candidate_discovery(client, scratch)
    check_face_boundary(client, scratch)
    check_typed_sketch_geometry(client, scratch)
    check_typed_edge_finishes(client, scratch)
    check_typed_revolve_and_hole(client, scratch)
    check_sketch_entrances(client, scratch)
    check_typed_face_hole(client, scratch)
    check_workflow(client, scratch)


def check_measure_and_sweep(client, scratch):
    check_world_sketch_point_measurement(client, scratch)
    check_geometry_measurements(client, scratch)
    check_assembly_mass(client, scratch)
    check_saved_densities(client, scratch)
    check_engraved_shots(client, scratch)
    check_draft_faces(client, scratch)
    check_sweep(client, scratch)
    check_major_arc_sweep(client, scratch)
    check_sweep_wall_placement(client, scratch)
    check_thin_extrude(client, scratch)
    check_thin_revolve(client, scratch)
    check_symmetric_revolve(client, scratch)
    check_two_sides_revolve(client, scratch)
    check_body_alignment(client, scratch)
    check_dependencies(client, scratch)
    check_parameter_edits(client, scratch)
    check_formula_functions(client, scratch)
    check_move_bodies(client, scratch)


def check_sketch_tools(client, scratch):
    check_sketch_patterns(client, scratch)
    check_sketch_grid_angle(client, scratch)
    check_sketch_mirror(client, scratch)
    check_sketch_outline(client, scratch)
    check_sketch_transforms(client, scratch)
    check_face_section(client, scratch)
    check_section_areas(client, scratch)
    check_sketch_corners(client, scratch)
    check_sketch_spans(client, scratch)
    check_closing_edge(client, scratch)
    check_add_geometry(client, scratch)
    check_project_edge(client, scratch)
    check_solved_sketch(client, scratch)
    check_precision_profiles(client, scratch)
    check_polygon_clocking(client, scratch)
    check_angled_rectangle(client, scratch)
    check_angled_rounded_rectangle(client, scratch)
    check_dogbone(client, scratch)
    check_t_bone(client, scratch)
    check_arc_slot(client, scratch)
    check_dimensioned_arc(client, scratch)
    check_shaft_profile(client, scratch)
    check_keyway(client, scratch)
    check_keyway_clocking(client, scratch)
    check_keyhole(client, scratch)
    check_belt_path(client, scratch)
    check_splined_shaft(client, scratch)
    check_spline_clocking(client, scratch)
    check_resize_rectangle(client, scratch)
    check_sketch_copy(client, scratch)


def check_sheet_and_finishes(client, scratch):
    check_group_clearances(client, scratch)
    check_punch_grids(client, scratch)
    check_sheet_keyholes(client, scratch)
    check_sheet_windows(client, scratch)
    check_sheet_curls(client, scratch)
    check_bend_radii(client, scratch)
    check_custom_finish(client, scratch)
    check_body_finish_presets(client, scratch)
    check_multi_shell(client, scratch)
    check_edit_shell(client, scratch)
    check_local_face_exchange(client, scratch)
    check_spherical_thicken(client, scratch)
    check_body_mirror(client, scratch)
    check_body_placement(client, scratch)


def check_mechanical_parts(client, scratch):
    check_hardware(client, scratch)
    check_socket_clearance(client, scratch)
    check_fastener_seat(client, scratch)
    check_spur_gear(client, scratch)
    check_helical_gears(client, scratch)
    check_herringbone_gears(client, scratch)
    check_gear_profile_shift(client, scratch)
    check_internal_spur_gear(client, scratch)
    check_helical_ring_gear(client, scratch)
    check_gear_rack(client, scratch)
    check_gear_rack_extensions(client, scratch)
    check_helical_rack(client, scratch)
    check_gear_pressure_angle(client, scratch)


def check_coils(client, scratch):
    check_helical_coil(client, scratch)
    check_hollow_coil(client, scratch)
    check_conical_coil(client, scratch)
    check_variable_pitch_coil(client, scratch)
    check_strip_coil(client, scratch)


def check_features_and_drawings(client, scratch):
    check_fitted_parts(client, scratch)
    check_historical_insertion(client, scratch)
    check_linked_instances(client, scratch)
    check_parts_list(client, scratch)
    check_manufacturing(client, scratch)
    check_face_modeling(client, scratch)
    check_sketch_region(client, scratch)
    check_curved_sketch_region(client, scratch)
    check_sketch_dxf(client, scratch)
    check_guided_loft_and_shell(client, scratch)
    check_polygon_circle_loft(client, scratch)
    check_guided_polygon_circle_loft(client, scratch)
    check_paired_polygon_circle_loft(client, scratch)
    check_twisted_polygon_loft(client, scratch)
    check_edit_loft(client, scratch)
    check_sheet_metal(client, scratch)
    check_solid_operations(client, scratch)
    check_solid_grid_angle(client, scratch)
    check_helical_body_pattern(client, scratch)
    check_path_pattern(client, scratch)
    check_point_pattern(client, scratch)
    check_connected_path_pattern(client, scratch)
    check_fixed_pitch_path_pattern(client, scratch)
    check_variable_pitch_path_pattern(client, scratch)


def check_assemblies(client, scratch):
    check_component_insertion(client, scratch)
    if client.call("list_library_parts")["temporary"]:
        check_part_library(client, scratch)
        print("MacCad MCP verified Part Library placement, independent copies and pack review")
    check_component_placement(client, scratch)
    check_component_alignment(client, scratch)
    check_joint_definitions(client, scratch)
    check_motion_requirements(client, scratch)
    check_independent_motion(client, scratch)
    check_tolerance_study(client, scratch)
    check_gear_train(client, scratch)
    check_indexer(client, scratch)
    check_planetary(client, scratch)
    check_design_history(client, scratch)


def check_drive_configurations(client, scratch):
    check_screw_drives(client, scratch)
    check_configurations(client, scratch)


def check_recovery(client, scratch):
    check_hole_table(client, scratch)
    check_turning_fit(client, scratch)
    check_recover_turning(client, scratch)


def check_family_recovery(client, scratch):
    check_recover_family(client, scratch)


def check_plate_recovery(client, scratch):
    check_recover_plate(client, scratch)
    check_match_plate(client, scratch)


def check_assembly_parents(client, scratch):
    with Doc.new(client) as s:
        sketch = s.edit("create_sketch", plane="XY", shape="circle", radius=6)
        stock = s.edit("extrude", sketch=sketch["feature"]["id"], distance=8)
        ref = dict(document=s.id, revision=stock["revision"])
        parents = [client.call("new_document")["id"] for _ in range(2)]
        for parent in parents:
            plan = client.call("edit_assembly_link", document=parent, revision=0, action="insert", source=ref, name="Pin")
            wait_for_plan(client, parent, plan, "ready")
            client.call("apply_plan", document=parent, planId=plan["planId"])
        assert len(s.call("list_assembly_links")["parents"]) == 2
        for size in (10, 12):
            ref["revision"] = client.call("set_extrusion_depth", **ref, featureID=stock["feature"]["id"],
                                          distance=size)["revision"]
            if size == 10:
                plans = client.call("edit_assembly_link", action="refreshParents", **ref)["plans"]
                assert {p["document"] for p in plans} == set(parents)
                for plan in plans:
                    result = wait_for_plan(client, plan["document"], plan, "ready")
                    assert result["results"][0]["clearancePassed"]
                client.call("apply_plan", document=plans[0]["document"], planId=plans[0]["planId"])
        stale = plans[1]
        assert "source" in client.call("apply_plan", document=stale["document"], planId=stale["planId"], error=True).lower()
        for i, parent in enumerate(parents):
            link, = client.call("list_assembly_links", document=parent)["items"]
            assert link["status"] == "changed"
            assert link["sourceRevision"] == (stock["revision"] if parent == stale["document"] else stock["revision"] + 1)
            client.call("save_document", document=parent, path=str(scratch / f"Parent-{i}.maccad"))
            client.call("close_document", document=parent)
        s.save(scratch / "Pin.maccad")


def check_links_and_lens(client, scratch):
    check_assembly_parents(client, scratch)
    check_linked_dimensions(client, scratch)
    check_assembly_lens(client, scratch)
    check_engineering(client)


def check_motion_and_repairs(client, scratch):
    check_drive_stock(client, scratch)
    check_bearing_carrier(client, scratch)
    check_coupling(client, scratch)
    check_exploded_view(client, scratch)
    check_worm_motor(client, scratch)
    check_motor(client, scratch)
    if os.environ.get("MACCAD_CHECK_MERIDIAN") == "1":
        check_assembly_travel(client, scratch)
        print("MacCad MCP verified Meridian adaptive travel, motion preview, Undo and reopen")
    check_feature_repeat(client, scratch)
    check_vertex_plane(client, scratch)
    check_target_capture(client, scratch)
    check_end_face_repair(client, scratch)
    check_hole_entry_repair(client, scratch)
    check_face_reference_repair(client, scratch)
    check_edge_reference_repair(client, scratch)
    check_midplane_reference_repair(client, scratch)
    check_angled_reference_repair(client, scratch)
    assert client.call("list_documents") == {"documents": []}
    # Disconnect with a clean, automated preview open. Client.close() checks
    # that MacCad exits instead of waiting for a manual draft confirmation.
    motor_doc = client.call("open_document", path=str(scratch / "Motor.maccad"))["id"]
    assert client.call("motor", document=motor_doc, action="show", fraction=0.25)["shown"]


def check_visual_pick(client, document, revision, body):
    def pick(**options):
        args = dict(document=document, revision=revision, **options)
        return client.request("tools/call", name="maccad_visual_pick", arguments=args)["result"]

    # A 30 × 20 plate, looking down the extrusion axis at 87% frame height.
    frame = pick(orientation="Top", bodyIDs=[body])
    token = frame["structuredContent"]["frameID"]
    assert struct.unpack(">II", base64.b64decode(frame["content"][1]["data"])[16:24]) == (1280, 720)
    client.call("set_view", document=document, orientation="Right")
    before = client.call("get_model", document=document)["manifest"]
    x = .5 - .87 * 720 * 1.5 / (2 * 1280)
    points = [dict(x=.5, y=.5), dict(x=.5, y=.065, kind="edge"), dict(x=x, y=.065, kind="vertex"),
              dict(x=.5, y=.5, kind="body"), dict(x=.01, y=.1)]
    result = pick(frameID=token, points=points)
    assert struct.unpack(">II", base64.b64decode(result["content"][1]["data"])[16:24]) == (1680, 720)
    hits = result["structuredContent"]["picks"]
    assert math.dist(hits[0]["meshPointMM"], [15, 10, 10]) < .0001
    assert not hits[-1]["hit"] and "selection" not in hits[-1]
    for item in hits[:4]:
        assert item["bodyID"] == body and item["selection"]["body"] == body
        client.call("select", document=document, **item["selection"])
    assert client.call("get_model", document=document)["manifest"] == before
    compact = pick(frameID=token, points=points[:1], includeImage=False)
    assert len(compact["content"]) == 1 and compact["structuredContent"]["picks"] == hits[:1]
    line = dict(document=document, revision=revision, frameID=token, x=.5, y=.5)
    stack = client.call_with_content("probe_stack", **line, toleranceMM=.005)
    lock = stack["structuredContent"]["requirement"]
    assert client.call("verify_design", document=document, revision=revision, requirements=[lock])["passed"]
    shifted = dict(lock["stack"], expected=[dict(lock["stack"]["expected"][0], bodyID=str(uuid4()))])
    result = client.call("probe_stack", document=document, revision=revision, **shifted, includeImage=False)
    assert not result["comparison"]["passed"] and "in place" in result["problems"][0]
    layer, = stack["structuredContent"]["layers"]
    assert layer["bodyID"] == body and math.isclose(layer["lengthMM"], 10, abs_tol=1e-6)
    assert math.dist(layer["fromMM"], [15, 10, 10]) < 1e-4
    assert math.dist(layer["toMM"], [15, 10, 0]) < 1e-4
    assert stack["content"][1]["mimeType"] == "image/png"
    miss = client.call("probe_stack", **dict(line, x=.01), includeImage=False)
    assert miss["layers"] == [] and miss["materialMM"] == 0 and not miss["internalGaps"]
    client.call("probe_stack", **line, bodyIDs=[body], error=True)
    second = pick(orientation="Top")["structuredContent"]["frameID"]
    assert second != token and pick(frameID=token, points=points)["isError"]
    client.call("probe_stack", **line, error=True)
    return second


def check_engraved_shots(client, scratch):
    with Doc.new(client) as s:
        sketch = s.edit("create_sketch", plane="XY", shape="rectangle", width=36, height=16)
        plate = s.edit("extrude", sketch=sketch["feature"]["id"], distance=3)
        body = plate["bodies"][0]["id"]
        faces = s.call("get_topology", body=body, kind="face")["items"]
        cap = next(f["reference"] for f in faces if f.get("extrusionCap") == "end")
        mark = dict(revision=plate["revision"], support=dict(body=body, reference=cap), text="R-08", depth=.4)
        proof = s.call("engrave", preview=True, **mark)
        assert proof["preview"] and proof["revision"] == plate["revision"]
        cut = s.call("engrave", **mark)
        assert cut["removedMM3"] > 0 and cut["removedMM3"] == proof["removedMM3"]
        s.call("engrave", error=True, **mark)
        change = dict(engravingID=cut["engravingID"], revision=cut["revision"], text="R-09")
        s.call("engrave", error=True, offsetX=40, **change)
        edited = s.call("engrave", **change)
        assert edited["sketchID"] == cut["sketchID"] and edited["label"]["text"] == "R-09"
        s.call("studio", action="show", preset="showcase", orientation="Isometric", frameFill=.85)
        first = s.edit("saved_view", action="save", name="Oblique")
        s.call("studio", action="show", orientation="Top", frameFill=.85, settings={"transparentPNG": True})
        second = s.edit("saved_view", action="save", name="Dial")
        live = s.call("studio", action="status")
        path = scratch / "Shot List.zip"
        views = [v["id"] for v in second["views"]]
        batch = dict(viewIDs=views, path=str(path), divider=.35, revision=second["revision"])
        result = s.call("studio_batch", **batch)
        assert result["comparison"] and s.call("studio", action="status") == live
        with ZipFile(path) as archive:
            manifest = json.loads(archive.read("shots.json"))
            assert [entry["viewID"] for entry in manifest] == views
            for name in result["shots"] + ["comparison.png"]:
                assert struct.unpack(">II", archive.read(name)[16:24]) == (1920, 1080)
        s.call("studio_batch", error=True, **batch)
        before = path.read_bytes()
        job = s.call("studio_batch", background=True, overwrite=True, resolution="uhd", **batch)
        state = s.call("studio_batch_job", action="cancel", jobID=job["jobID"])
        for _ in range(500):
            if state["state"] != "canceling":
                break
            time.sleep(.02)
            state = s.call("studio_batch_job", action="status", jobID=job["jobID"])
        assert state["state"] == "canceled" and path.read_bytes() == before, state
        s.save(scratch / "Engraved.maccad")


def check_draft_faces(client, scratch):
    with Doc.new(client) as s:
        angle = lambda value: s.edit("set_parameters", parameters=[param("pull", value, "angle")])
        angle(5)
        profile = s.edit("create_sketch", plane="XY", shape="rectangle", width=20, height=20)
        seed = s.edit("extrude", sketch=profile["feature"]["id"], distance=10)["bodies"][0]
        neutral = dict(body=seed["id"], featureID=seed["featureID"], cap="start")
        support = s.call("get_draft_walls", neutral=neutral)
        assert support["total"] == 4 and all(i["surface"] == "planar" for i in support["items"])
        wall = support["items"][0]["reference"]
        for opts in [dict(walls=[wall, wall]), dict(walls=[support["neutral"]["reference"]]),
                     dict(walls=[wall], allWalls=True), dict(allWalls=False)]:
            s.preview("draft_faces", "failed", neutral=neutral, angleDegrees=5, **opts)
        s.preview("draft_faces", "failed", neutral=neutral, allWalls=True, angleDegrees=0)
        steps = [step("get_draft_walls", "stock", neutral=neutral),
                 step("draft_faces", neutral="$stock.neutral", walls=["$stock.items.0.reference"], angleDegrees=3, angleFormula="pull")]
        plan = s.steps(steps)
        draft = plan["results"][1]["featureID"]
        applied = s.apply(plan)
        def check_one_wall(body, degrees):
            assert body["id"] == seed["id"] and body["featureID"] == draft
            expected = 4000 - 1000 * math.tan(math.radians(degrees))
            assert math.isclose(body["volumeMM3"], expected, abs_tol=1e-5), body

        check_one_wall(applied["bodies"][0], 5)
        edited = angle(10)
        check_one_wall(edited["bodies"][0], 10)
        s.preview("draft_faces", "failed", neutral=neutral, angleDegrees=5, allWalls=True, replace=draft, partingDepth=10)
        _, split = s.run("draft_faces", neutral=neutral, angleDegrees=5, walls=[wall], replace=draft,
                         partingDepth=5, partingDepthFormula="3 mm")
        expected = 4000 - 10 * (3**2 + 7**2) * math.tan(math.radians(5))
        assert math.isclose(split["bodies"][0]["volumeMM3"], expected, abs_tol=1e-5), split
        assert s.undo()["bodies"] == edited["bodies"]
        s.call("get_draft_walls", neutral=neutral, error=True)
        assert s.call("get_draft_walls", neutral=neutral, beforeFeatureID=draft) == support
        _, widened = s.run("draft_faces", neutral=neutral, angleDegrees=-5, allWalls=True, replace=draft)
        delta = 10 * math.tan(math.radians(5))
        assert_body_bounds(widened["bodies"][0], [-delta, -delta, 0], [20 + delta, 20 + delta, 10])
        assert s.undo()["bodies"] == edited["bodies"]
        s.redo()
        reopened = s.reopen(scratch / "Four draft walls.maccad")
        assert reopened["bodies"] == widened["bodies"]


def check_sweep(client, scratch):
    with Doc.new(client) as s:
        def set_sizes(station, thickness):
            return s.edit("set_parameters", parameters=[
                param(name, mm)
                for name, mm in [("station", station), ("tube_wall", thickness)]])

        tube_volume = lambda distance, wall: (40 - distance + 5 * math.pi) * math.pi * (9 - (3 - wall) ** 2)
        set_sizes(4, 1)
        route = [dict(id="straight", type="line", start=[0, 0], end=[20, 0]),
                 dict(id="bend", type="arc", center=[20, 10], radius=10, startAngleDegrees=-90, sweepDegrees=90),
                 dict(id="out", type="line", start=[30, 10], end=[30, 30])]
        position = dict(path="$route", segment="$route.entityIDs.straight", position="distanceFromStart", distance=2, formula="station")
        profile = [dict(id="circle", type="circle", center=[0, 0], radius=3)]
        steps = [step("create_sketch_geometry", "route", plane="XY", entities=route),
                 step("create_sketch_geometry", "section", pathNormal=position, entities=profile),
                 step("sweep", section="$section", path="$route", startSegment="$route.entityIDs.straight", wallThickness=0.5, wallFormula="tube_wall")]
        plan = s.steps(steps)
        path, section, sweep = plan["results"]
        segments = [path["entityIDs"][key] for key in ("straight", "bend", "out")]
        assert sweep["segments"] == segments and not sweep["closesAtStation"]
        applied = s.apply(plan)
        assert math.isclose(applied["bodies"][0]["volumeMM3"], tube_volume(4, 1), rel_tol=1e-6)
        assert_body_bounds(applied["bodies"][0], [4, -3, -3], [33, 30, 3])
        changed = set_sizes(7, 1.5)
        assert math.isclose(changed["bodies"][0]["volumeMM3"], tube_volume(7, 1.5), rel_tol=1e-6)
        assert_body_bounds(changed["bodies"][0], [7, -3, -3], [33, 30, 3])
        support = dict(path=path["id"], segment=segments[0], position="start", distance=2)
        s.preview("create_sketch_geometry", "failed", pathNormal=support, entities=profile)
        args = dict(section=section["id"], path=path["id"], replace=sweep["featureID"])
        s.preview("sweep", "failed", **args, segments=segments, startSegment=segments[0])
        s.preview("sweep", "failed", **args, segments=segments, wallThickness=4)
        s.preview("sweep", "failed", **args, segments=[segments[0], segments[2]])
        proposal = s.preview("sweep", **args, segments=[segments[0]])
        solid = s.apply(proposal)["bodies"][0]
        assert solid["id"] == sweep["bodyID"] and math.isclose(solid["volumeMM3"], 13 * math.pi * 9)
        assert s.undo()["bodies"] == changed["bodies"]
        reopened = s.reopen(scratch / "Station sweep.maccad")
        assert reopened["bodies"] == changed["bodies"]


def check_major_arc_sweep(client, scratch):
    with Doc.new(client) as s:
        def section(path, segment):
            return dict(pathNormal=dict(path=f"${path}", segment=f"${path}.entityIDs.{segment}", position="start"),
                        entities=[dict(id="outside", type="circle", center=[0, 0], radius=3)])

        bend = [dict(id="lead", type="line", start=[0, 0], end=[20, 0]),
                dict(id="turn", type="arc", center=[20, 10], radius=10, startAngleDegrees=-90, sweepDegrees=180),
                dict(id="out", type="line", start=[20, 20], end=[0, 20])]
        major = dict(id="arc", type="arc", center=[60, 0], radius=15, startAngleDegrees=0, sweepDegrees=270)
        steps = [
            step("create_sketch_geometry", "track", plane="XY", entities=bend),
            {"command": "maccad_create_sketch_geometry", "as": "rod", "arguments": section("track", "lead")},
            step("sweep", section="$rod", path="$track", startSegment="$track.entityIDs.lead"),
            step("create_sketch_geometry", "route", plane="XY", entities=[major]),
            {"command": "maccad_create_sketch_geometry", "as": "tube", "arguments": section("route", "arc")},
            step("sweep", section="$tube", path="$route", segments=["$route.entityIDs.arc"], wallThickness=1)]
        plan = s.steps(steps)
        track, _, rod, route, _, tube = plan["results"]
        assert rod["segments"] == [track["entityIDs"][e["id"]] for e in bend] and not rod["closesAtStation"]
        (solid,) = rod["bodies"]
        assert math.isclose(solid["volumeMM3"], 9 * math.pi * (40 + 10 * math.pi), rel_tol=1e-6)
        assert_body_bounds(solid, [0, -3, -3], [33, 23, 3], tolerance=1e-6)
        applied = s.apply(plan)

        def check_tube(result, degrees, end):
            body = body_by_id(result, tube["bodyID"])
            assert body["featureID"] == tube["featureID"] and body["solidCount"] == 1
            assert math.isclose(body["volumeMM3"], 5 * math.pi * 15 * math.radians(abs(degrees)), rel_tol=1e-6)
            cap = s.call("get_topology", body=body["id"], kind="face", expectedCount=1,
                       filter=dict(surface="plane", nearPointMM=end, withinMM=1e-5))
            return cap["references"][0]

        # The two 270° sweeps have the same volume and bounding box. Their end faces distinguish direction.
        end_cap = check_tube(applied, 270, [60, -15, 0])
        feature = next(f for f in s.features() if f["id"] == route["id"])
        (arc,) = feature["parameters"]["entities"]
        assert arc["id"] == route["entityIDs"]["arc"]
        for degrees, end in [(-180, [45, 0, 0]), (-270, [60, 15, 0])]:
            arc["sweep"] = math.radians(degrees)
            applied = s.edit("edit_feature", action="replace", featureID=feature["id"], feature=feature)
            assert check_tube(applied, degrees, end) == end_cap
        arc["sweep"] = 2 * math.pi
        s.call("edit_feature", revision=applied["revision"], action="replace", featureID=feature["id"], feature=feature, error=True)
        saved = s.reopen(scratch / "Major arc sweeps.maccad")
        assert check_tube(saved, -270, [60, 15, 0]) == end_cap


def check_sweep_wall_placement(client, scratch):
    with Doc.new(client) as s:
        wall = lambda value: param("duct_wall", value)

        def check_body(body, outer, inner):
            width, height = outer
            assert_body_bounds(body, [-width/2, -height/2, 0], [width/2, height/2, 20])
            assert math.isclose(body["volumeMM3"], 20 * (width * height - inner[0] * inner[1])), body

        steps = [
            step("set_parameters", parameters=[wall(2)]),
            step("create_sketch_geometry", "route", plane="XZ", entities=[dict(id="run", type="line", start=[0, 0], end=[0, 20])]),
            step("create_sketch", "rim", plane="XY", shape="rectangle", origin=[-6, -4], width=12, height=8),
            step("sweep", section="$rim", path="$route", segments=["$route.entityIDs.run"], wallThickness=2),
        ]
        plan = s.steps(steps)
        _, path, profile, sweep = plan["results"]
        assert sweep["wallPlacement"] == "inward" and sweep["inwardThickness"] == 2 and sweep["outwardThickness"] == 0
        applied = s.apply(plan)
        check_body(applied["bodies"][0], (12, 8), (8, 4))

        def replace(side, status="ready", **kwargs):
            preview = s.call("sweep", revision=applied["revision"], replace=sweep["featureID"], section=profile["id"],
                           path=path["id"], segments=sweep["segments"], wallPlacement=side, **kwargs)
            return s.wait_plan(preview, status)

        replace("outward", "failed")
        replace("centered", "failed", wallThickness=8)
        centered = replace("centered", wallThickness=1, wallFormula="duct_wall")
        record = centered["results"][0]
        assert record["wallThickness"] == 2 and record["inwardThickness"] == record["outwardThickness"] == 1
        check_body(centered["bodies"][0], (14, 10), (10, 6))
        s.cancel(centered)
        outward = replace("outward", wallThickness=1, wallFormula="duct_wall")
        changed = s.apply(outward)
        check_body(changed["bodies"][0], (16, 12), (12, 8))
        (larger,) = s.set_params(wall(3))["bodies"]
        assert larger["id"] == sweep["bodyID"] and larger["featureID"] == sweep["featureID"]
        check_body(larger, (18, 14), (12, 8))
        reopened = s.reopen(scratch / "Outward sweep.maccad")
        assert reopened["bodies"] == [larger]
        saved = s.features()[-1]
        assert saved["parameters"]["wallPlacement"] == "outward"


def check_thin_extrude(client, scratch):
    with Doc.new(client) as s:
        def dimensions(width, rows):
            return s.edit("set_parameters", parameters=[
                param("kerf", width),
                dict(name="vents", kind="number", formula=dict(text=str(rows), lengthUnit="mm"))])

        dimensions(2, 3)
        outline = s.edit("create_sketch", plane="XY", shape="rectangle", width=40, height=24)
        blank = s.edit("extrude", sketch=outline["feature"]["id"], distance=4)["bodies"][0]
        centerline = dict(id="vent", type="line", start=[5, 4], end=[35, 4])
        path = dict(plane="XY", offset=4, entities=[centerline])
        args = dict(sketch="$path", mode="cut", target=blank["id"], thinWallThickness=1,
                    direction="reverse", termination=dict(type="throughAll"),
                    pattern=dict(type="rectangular", columns=1, rows=2, rowSpacing=5),
                    formulas=dict(thinWallThickness="kerf", rows="vents"))
        def stage(status="ready", **changes):
            steps = [step("create_sketch_geometry", "path", **path), step("extrude", **{**args, **changes})]
            return s.preview("preview_plan", status, steps=steps)

        stage("failed", formulas=dict(draftAngle="10 deg"))
        stage("failed", formulas=dict(instances="4"))
        stage("failed", thinWallThickness=0, formulas={})
        stage("failed", profileCurves=["$path.entityIDs.vent"])
        stage("failed", thinWallPlacement="inside")
        stage("failed", thinWallAnchor="$path.entityIDs.vent")
        plan = stage()
        s.cancel(plan)
        assert s.bodies() == [blank]
        plan = stage(thinWallPlacement="left")
        result = s.apply(plan)["bodies"][0]
        assert result["id"] == blank["id"] and math.isclose(result["volumeMM3"], 4 * (960 - 30 * 2 * 3))
        saved = s.features()[-1]["parameters"]
        assert saved["thinWallPlacement"] == "left" and saved["thinWallAnchor"] == plan["results"][0]["entityIDs"]["vent"]
        changed = dimensions(3, 4)
        assert math.isclose(changed["bodies"][0]["volumeMM3"], 4 * (960 - 30 * 3 * 4))
        assert s.undo()["bodies"] == [result]
        s.redo()
        ring = s.edit("create_sketch", plane="XY", shape="circle", origin=[60, 0], radius=5)
        annulus = dict(sketch=ring["feature"]["id"], distance=8, preview=True)
        s.edit("extrude", **annulus, thinWallPlacement="outside", error=True)
        s.edit("extrude", **annulus, thinWallPlacement="right", thinWallThickness=2, error=True)
        for side, inner, outer in (("inside", 3, 5), ("outside", 5, 7)):
            previewed = s.edit("extrude", **annulus, thinWallPlacement=side, thinWallThickness=2)
            part = next(b for b in previewed["bodies"] if b["id"] != blank["id"])
            assert math.isclose(part["volumeMM3"], 8 * math.pi * (outer**2 - inner**2)), part
        direct = s.edit("extrude", sketch=ring["feature"]["id"], distance=8, direction="symmetric", thinWallThickness=2)
        part = next(b for b in direct["bodies"] if b["id"] != blank["id"])
        assert_body_bounds(part, [54, -6, -4], [66, 6, 4])
        assert math.isclose(part["volumeMM3"], 160 * math.pi)
        reopened = s.reopen(scratch / "Grille slots.maccad")
        assert reopened["bodies"] == direct["bodies"]


def check_thin_revolve(client, scratch):
    with Doc.new(client) as s:
        def wall(revision, width):
            parameter = param("wall", width)
            return s.set_params(parameter)

        revision = wall(0, 2)["revision"]
        path = dict(plane="XZ", entities=[dict(id="rail", type="line", start=[10, 0], end=[10, 8])])
        settings = dict(sketch="$path", axis=dict(type="sketchY"), angleDegrees=360,
                        thinWallThickness=1, formulas=dict(thinWallThickness="wall"))

        def stage(status="ready", **changes):
            steps = [step("create_sketch_geometry", "path", **path), step("revolve", **{**settings, **changes})]
            return s.steps(steps, status)

        stage("failed", thinWallThickness=0, formulas={})
        stage("failed", profileCurves=["$path.entityIDs.rail"])
        stage("failed", formulas=dict(rows="3"))
        stage("failed", thinWallPlacement="outside")
        stage("failed", thinWallPlacement="left", thinWallAnchor=str(uuid4()))
        # Up the rail on XZ, left points toward the axis regardless of the sweep sign.
        for side, angle, inner, outer in (("left", 180, 8, 10), ("right", -180, 10, 12)):
            proposal = stage(angleDegrees=angle, thinWallPlacement=side, thinWallAnchor="$path.entityIDs.rail")
            (half,) = proposal["bodies"]
            assert math.isclose(half["volumeMM3"], 4 * math.pi * (outer**2 - inner**2)), half
            assert_body_bounds(half, [-outer, -outer if angle < 0 else 0, 0], [outer, outer if angle > 0 else 0, 8])
            s.cancel(proposal)
        plan = stage()
        sketch, sleeve = plan["results"]
        applied = s.apply(plan)
        (tube,) = applied["bodies"]
        assert_body_bounds(tube, [-11, -11, 0], [11, 11, 8])
        assert math.isclose(tube["volumeMM3"], 8 * math.pi * (11**2 - 9**2))
        widened = wall(applied["revision"], 4)
        (thicker,) = widened["bodies"]
        assert thicker["id"] == tube["id"] == sleeve["bodyID"]
        assert_body_bounds(thicker, [-12, -12, 0], [12, 12, 8])
        assert math.isclose(thicker["volumeMM3"], 8 * math.pi * (12**2 - 8**2))

        # The negative half-turn cuts away the side at negative Y.
        cut = s.preview("revolve", sketch=sketch["featureID"], axis=settings["axis"], angleDegrees=-180, mode="cut", captureTargets=True, thinWallThickness=6)
        assert cut["results"][0]["targetVersions"] == [dict(bodyID=tube["id"], featureID=sleeve["featureID"])]
        (half,) = cut["bodies"]
        assert_body_bounds(half, [-12, 0, 0], [12, 12, 8])
        assert math.isclose(half["volumeMM3"], thicker["volumeMM3"] / 2)
        s.cancel(cut)
        reopened = s.reopen(scratch / "Thin revolve.maccad")
        assert reopened["bodies"] == [thicker]


def check_symmetric_revolve(client, scratch):
    with Doc.new(client) as s:
        def angle(revision, degrees):
            parameter = param("sector_angle", degrees, "angle")
            return s.set_params(parameter)

        profile = s.edit("create_sketch", plane="XZ", shape="rectangle", origin=[9, 0], width=2, height=8)
        named = angle(profile["revision"], 120)
        _, applied = s.run("revolve", sketch=profile["feature"]["id"], axis=dict(type="sketchY"), angleDegrees=90, angleFormula="sector_angle", symmetric=True)
        (sector,) = applied["bodies"]
        # The 120° sector spans ±60° about the XZ plane.
        y = 11 * math.sin(math.radians(60))
        assert_body_bounds(sector, [4.5, -y, 0], [11, y, 8])
        volume = 8 * math.pi * (11**2 - 9**2)
        assert math.isclose(sector["volumeMM3"], volume / 3)
        (half,) = angle(applied["revision"], -180)["bodies"]
        assert half["id"] == sector["id"] and math.isclose(half["volumeMM3"], volume / 2)
        assert_body_bounds(half, [0, -11, 0], [11, 11, 8])
        reopened = s.reopen(scratch / "Symmetric revolve.maccad")
        assert reopened["bodies"] == [half]
        saved = s.features()[-1]["parameters"]
        assert saved["symmetric"] is True and math.isclose(saved["angle"], -math.pi), saved


def check_two_sides_revolve(client, scratch):
    with Doc.new(client) as s:
        def angles(revision, forward, reverse):
            return s.edit("set_parameters", parameters=[
                param(name, degrees, "angle")
                for name, degrees in (("main_angle", forward), ("return_angle", reverse))])

        profile = s.edit("create_sketch", plane="XZ", shape="rectangle", origin=[9, 0], width=2, height=8)
        args = dict(sketch=profile["feature"]["id"], axis=dict(type="sketchY"), angleDegrees=90)
        for invalid in (dict(reverseAngleDegrees=30, symmetric=True), dict(reverseAngleDegrees=-30),
                        dict(reverseAngleDegrees=0.00001), dict(angleDegrees=-300, reverseAngleDegrees=61),
                        dict(formulas={"reverseAngle": "30 deg"}),
                        dict(reverseAngleDegrees=30, formulas={"reverseAngle": "271 deg"})):
            assert s.steps([step("revolve", **{**args, **invalid})], "failed")["completedSteps"] == 0
        volume = 8 * math.pi * (11**2 - 9**2)
        ring = s.preview("revolve", **args, reverseAngleDegrees=270)
        assert math.isclose(ring["bodies"][0]["volumeMM3"], volume)
        s.cancel(ring)
        named = angles(profile["revision"], 90, 30)
        _, applied = s.run("revolve", **args, reverseAngleDegrees=15, angleFormula="main_angle", formulas={"reverseAngle": "return_angle"})
        (sector,) = applied["bodies"]
        assert_body_bounds(sector, [0, -5.5, 0], [11, 11, 8])
        assert math.isclose(sector["volumeMM3"], volume / 3)
        # A negative forward angle moves the positive reverse span to the other side of the sketch.
        (flipped,) = angles(applied["revision"], -90, 45)["bodies"]
        assert_body_bounds(flipped, [0, -11, 0], [11, 11 / math.sqrt(2), 8])
        assert flipped["id"] == sector["id"] and math.isclose(flipped["volumeMM3"], volume * 135 / 360)
        reopened = s.reopen(scratch / "Two sides revolve.maccad")
        assert reopened["bodies"] == [flipped]
        saved = s.features()[-1]["parameters"]
        assert math.isclose(saved["angle"], -math.pi / 2) and math.isclose(saved["reverseAngle"], math.pi / 4), saved


def check_body_alignment(client, scratch):
    with Doc.new(client) as sess:
        def set_gap(n):
            return sess.edit("set_parameters", parameters=[
                param("space", n),
                param("index_angle", "90 deg", "angle")])

        set_gap(2)
        steps = [
            step("create_sketch", "a", plane="XY", shape="rectangle", width=20, height=12),
            step("extrude", "base", sketch="$a", distance=5),
            step("create_sketch", "b", plane="XY", shape="rectangle", origin=[40, 20], width=6, height=4),
            step("extrude", "plate", sketch="$b", distance=3),
            step("align_body", "mate", kind="planarFace", moving=dict(body="$plate.bodyID", cap="start"), fixed=dict(body="$base.bodyID", cap="end"), formulas=dict(gap="space", twist="index_angle"))]
        proposal = sess.steps(steps)
        _, base, _, plate, mate = proposal["results"]
        assert mate["bodyID"] == plate["bodyID"] and len(mate["rotationXYZW"]) == 4
        assert_body_bounds(mate["bodies"][0], [8, 3, 7], [12, 9, 10])
        sess.apply(proposal)
        changed = set_gap(5)
        moving = lambda model: body_by_id(model, plate["bodyID"])
        assert_body_bounds(moving(changed), [8, 3, 10], [12, 9, 13])
        source = dict(body=plate["bodyID"], featureID=plate["featureID"], cap="start")
        target = dict(body=base["bodyID"], cap="end")
        args = dict(kind="planarFace", moving=source, fixed=target, gapMM=1)
        sess.preview("align_body", "failed", **args)
        sess.preview("align_body", "failed", **args, replace=mate["id"])
        sess.preview("align_body", "failed", **dict(args, moving=target))
        flat = sess.preview("align_body", **args, replace=mate["id"], formulas={})
        assert_body_bounds(moving(flat), [7, 4, 6], [13, 8, 9])
        sess.cancel(flat)
        assert moving(sess.model()["document"]) == moving(changed)
        def cylinder(x, r, length):
            s = sess.edit("create_sketch", plane="XY", shape="circle", origin=[x, 0], radius=r)
            result = sess.edit("extrude", sketch=s["feature"]["id"], distance=length)
            return next(b for b in result["bodies"] if b["featureID"] == result["feature"]["id"])

        pedestal = cylinder(60, 6, 7)
        pin = cylinder(100, 3, 11)
        def rim(body, height):
            edges = sess.call("get_topology", body=body["id"], kind="edge", filter=dict(curve="circle"))["items"]
            return next(item for item in edges if math.isclose(item["centerMM"][2], height, abs_tol=1e-6))

        fixed, tip = rim(pedestal, 7), rim(pin, 0)
        direction = "same" if fixed["normal"][2] * tip["normal"][2] > 0 else "opposed"
        _, complete = sess.run("align_body", moving=tip["selector"], fixed=fixed["selector"], kind="circularEdge",
                           gapMM=2 * fixed["normal"][2], relation=direction)
        aligned = body_by_id(complete, pin["id"])
        assert_body_bounds(aligned, [57, -3, 9], [63, 3, 20])
        assert pin in sess.undo()["bodies"]
        sess.redo()
        reopened = sess.reopen(scratch / "Aligned solids.maccad")
        assert reopened["bodies"] == complete["bodies"]


def check_dependencies(client, scratch):
    with Doc.new(client) as s:
        s.edit("set_parameters", parameters=[param("wall", "2 mm"), param("depth", "wall * 3")])
        baseline = s.model()
        steps = [
            step("create_sketch_geometry", "layout", plane="XY", entities=[dict(id="ring", type="circle", center=[0, 0], radius=8)]),
            step("extrude", "sleeve", sketch="$layout", distance=1, distanceFormula="depth", thinWallThickness=1, formulas=dict(thinWallThickness="wall")),
            step("trace_dependencies", "trace", root=dict(body="$sleeve.bodyID"), direction="inputs")]
        proof = s.steps(steps)
        assert proof["results"][2]["total"] == 4
        s.cancel(proof)
        assert s.model() == baseline
        proof = s.steps(steps)
        sketch, sleeve, trace = proof["results"]
        applied = s.apply(proof)
        def inspect(root, direction="inputs", **args):
            return s.call("trace_dependencies", root=root, direction=direction, **args)

        root = dict(body=sleeve["bodyID"])
        direct = inspect(root)
        assert direct["revision"] == applied["revision"] and direct["items"] == trace["items"]
        assert direct["root"]["selector"] == root and not direct["returnsToRoot"]
        writer = direct["items"][0]
        assert writer["selector"] == dict(feature=sleeve["featureID"]) and writer["via"] == direct["root"]
        assert writer["relationships"] == ["Latest body writer"]
        assert writer["status"] == "available" and writer["distance"] == 1
        assert inspect(root, limit=2)["items"] + inspect(root, offset=2)["items"] == direct["items"]
        assert inspect(root, offset=100)["items"] == []
        affected = inspect(dict(parameter="wall"), "outputs")
        assert affected == inspect(affected["root"]["selector"], "outputs")
        found = next(item for item in affected["items"] if item["selector"] == root)
        assert found["distance"] == 2 and found["via"]["selector"] == writer["selector"]
        curve = inspect(dict(entity=sketch["entityIDs"]["ring"]), "outputs")
        assert curve["root"]["selector"] == dict(feature=sketch["id"])
        inspect(dict(parameter="unknown"), error=True)
        inspect(dict(parameter="wall", body=sleeve["bodyID"]), error=True)
        inspect(root, offset=-1, schema_error=True)
        assert not s.undo()["bodies"]
        s.redo()
        s.reopen(scratch / "Traced sleeve.maccad")
        assert inspect(root)["items"] == direct["items"]


def check_parameter_edits(client, scratch):
    edit_param = lambda action, **kwargs: step("edit_parameter", action=action, **kwargs)
    path = scratch / "Parameter edit.maccad"
    with Doc.new(client) as s:
        steps = [dict(edit_param("create", name="base", kind="length", formula=formula("0.25 in")), **{"as": "base"}),
                 edit_param("create", name="height", kind="length", formula=formula("base * 2")),
                 edit_param("create", name="turn", kind="angle", formula=formula("45 deg")),
                 edit_param("lock", name="height"),
                 edit_param("rename", parameterID="$base.parameterID", newName="stock"),
                 step("list_parameters"),
                 step("create_sketch", "profile", plane="XY", shape="rectangle", width=20, height=10),
                 step("extrude", sketch="$profile", distance=1, distanceFormula="height")]
        plan = s.steps(steps)
        rows = plan["results"][5]["items"]
        assert rows[0]["parameterID"] == plan["results"][0]["parameterID"]
        assert rows[0]["name"] == "stock" and math.isclose(rows[0]["valueMM"], 6.35)
        assert rows[1]["locked"] and "stock" in rows[1]["formula"]["text"] and math.isclose(rows[1]["valueMM"], 12.7)
        assert math.isclose(rows[2]["valueDegrees"], 45)
        assert s.call("list_parameters")["items"] == []
        original = s.apply(plan)
        assert s.call("list_parameters")["items"] == rows
        assert math.isclose(original["bodies"][0]["volumeMM3"], 2540)
        for bad in (dict(action="delete", name="height"), dict(action="set", name="height", formula=formula("5 mm")),
                    dict(action="rename", name="stock", newName="height"), dict(action="set", name="stock", formula=formula("height / 2")),
                    dict(action="repair", missingID=rows[0]["parameterID"], parameterID=rows[1]["parameterID"]),
                    dict(action="delete", name="stock")):
            s.preview("edit_parameter", "failed", **bad)
        change = s.preview("edit_parameter", action="set", parameterID=rows[0]["parameterID"], formula=formula("8 mm"))
        assert math.isclose(change["bodies"][0]["volumeMM3"], 3200)
        s.cancel(change)
        assert s.call("list_parameters")["items"] == rows
        _, edited = s.run_steps([edit_param("unlock", name="height"), edit_param("delete", name="turn"),
                                 edit_param("rename", name="height", newName="length_mm"),
                                 edit_param("set", name="length_mm", formula=formula("stock + 1 mm"))])
        assert math.isclose(edited["bodies"][0]["volumeMM3"], 1470)
        assert s.undo()["bodies"] == original["bodies"]
        assert s.call("list_parameters")["items"] == rows
        s.redo()
        s.reopen(path)
        listing = s.call("list_parameters")
        assert not listing["missingLinks"] and len(listing["items"]) == 2
        _, value = listing["items"]
        assert value["name"] == "length_mm" and value["parameterID"] == rows[1]["parameterID"] and not value["locked"]

    # Simulate a deleted source replaced by a new parameter with the same spelling.
    damaged = shutil.copytree(path, scratch / "Reused parameter name.maccad")
    file = damaged / "manifest.json"
    manifest = json.loads(file.read_text())
    replacement = str(uuid4())
    manifest["parameterIdentities"]["stock"] = replacement
    file.write_text(json.dumps(manifest))
    with Doc.open(client, damaged) as s:
        missing = s.call("list_parameters")["missingLinks"]
        assert missing == [dict(symbol="stock", missingID=rows[0]["parameterID"])]
        _, fixed = s.run("edit_parameter", action="repair", missingID=missing[0]["missingID"], parameterID=replacement)
        assert math.isclose(fixed["bodies"][0]["volumeMM3"], 1470) and not s.call("list_parameters")["missingLinks"]
        s.save()


def check_formula_functions(client, scratch):
    with Doc.new(client) as s:
        preview = lambda steps, status="ready": s.steps(steps, status)

        parameter = lambda name, kind, text: dict(name=name, kind=kind, formula=formula(text))
        set_value = lambda name, text: step("edit_parameter", action="set", name=name, formula=formula(text))
        definitions = [
            parameter("arm", "length", "80 mm"), parameter("tilt", "angle", "30 deg"),
            parameter("rise", "length", "arm * sin(tilt)"),
            parameter("reach", "length", "sqrt(arm * arm - rise * rise)"),
            parameter("ratio", "number", "tan(45)"),
            parameter("incline", "angle", "atan(rise / reach)"),
            parameter("from_sine", "angle", "asin(rise / arm)"),
            parameter("from_cosine", "angle", "acos(reach / arm)")]
        steps = [
            step("set_parameters", parameters=definitions),
            step("create_sketch_geometry", "base", plane="XY", entities=[], profiles=[dict(id="envelope", shape="rectangle", x=0, y=0, width="arm * cos(tilt)", height="20 mm * ratio")]),
            step("extrude", sketch="$base", distance=1, distanceFormula="abs(-rise)"),
            step("list_parameters")]

        def verify(plan, degrees):
            rows = {p["name"]: p for p in plan["results"][-1]["items"]}
            rise = 80 * math.sin(math.radians(degrees))
            reach = 80 * math.cos(math.radians(degrees))
            assert math.isclose(rows["rise"]["valueMM"], rise) and math.isclose(rows["reach"]["valueMM"], reach)
            assert math.isclose(rows["ratio"]["value"], 1)
            for name in ["incline", "from_sine", "from_cosine"]:
                assert math.isclose(rows[name]["valueDegrees"], degrees)
            assert_body_bounds(plan["bodies"][0], [0, 0, 0], [reach, 20, rise], tolerance=1e-5)
            return rows

        created = preview(steps)
        initial = verify(created, 30)
        original = s.apply(created)
        tilt = initial["tilt"]["parameterID"]
        renamed = preview([step("edit_parameter", action="rename", parameterID=tilt, newName="opening"), set_value("opening", "45 deg"), steps[-1]])
        updated = verify(renamed, 45)
        assert updated["opening"]["parameterID"] == tilt and "sin(opening)" in updated["rise"]["formula"]["text"]
        changed = s.apply(renamed)
        assert changed["bodies"][0]["id"] == original["bodies"][0]["id"]
        s.reopen(scratch / "Formula functions.maccad")
        before = s.model()
        assert s.call("list_parameters")["items"] == renamed["results"][-1]["items"]
        # Even a successful first edit must roll back if the next expression fails.
        for name, text in [("reach", "sqrt(arm)"), ("rise", "sqrt(-1 mm * 1 mm)"),
                           ("incline", "asin(2)"), ("ratio", "sin(arm)"), ("rise", "80 mm * cos(ratio)")]:
            failed = preview([set_value("opening", "60 deg"), set_value(name, text)], "failed")
            assert failed["completedSteps"] == 1
        assert s.model() == before


def check_move_bodies(client, scratch):
    with Doc.new(client) as s:
        steps = []
        for index, x in enumerate([10, 30, 50]):
            steps.append(step("create_sketch", f"p{index}", plane="XY", shape="rectangle", origin=[x, 20], width=8, height=4))
            steps.append(step("extrude", f"b{index}", sketch=f"$p{index}", distance=6))
        plan = s.steps(steps)
        baseline = s.apply(plan)
        model = s.model()
        assert not model["groupMoveRestrictedIDs"]
        a, b, fixed = [body_by_id(baseline, plan["results"][n]["bodyID"]) for n in [1, 3, 5]]
        targets = [dict(body=item["id"], featureID=item["featureID"]) for item in [b, a]]
        args = dict(targets=targets, pivotMM=[10, 20, 0], rotationDegrees=[0, 0, 90], translationMM=[7, -3, 2])
        s.preview("move_bodies", "failed", targets=targets)
        s.preview("move_bodies", "failed", **dict(args, targets=[targets[0], targets[0]]))
        s.preview("move_bodies", "failed", **dict(args, rotationDegrees=[0, 0, 361]))
        stage = s.preview("move_bodies", **args)
        receipt = stage["results"][0]
        assert receipt["pivotMM"] == args["pivotMM"]
        assert [item["bodyID"] for item in receipt["moves"]] == [b["id"], a["id"]]
        assert [item["inputFeatureID"] for item in receipt["moves"]] == [b["featureID"], a["featureID"]]
        assert_body_bounds(receipt["bodies"][0], [13, 37, 2], [17, 45, 8])
        assert_body_bounds(receipt["bodies"][1], [13, 17, 2], [17, 25, 8])
        assert fixed in stage["bodies"]
        s.cancel(stage)
        assert s.model() == model
        steps = [step("move_bodies", "moved", **args),
                 step("compare_feature", featureID="$moved.moves.0.featureID")]
        plan = s.steps(steps)
        assert plan["results"][1]["changedBodyIDs"] == [b["id"]]
        applied = s.apply(plan)
        s.preview("move_bodies", "failed", **args)
        assert s.undo()["bodies"] == baseline["bodies"]
        s.redo()
        reopened = s.reopen(scratch / "Moved group.maccad")
        assert reopened["bodies"] == applied["bodies"]


def check_sketch_patterns(client, scratch):
    with Doc.new(client) as s:
        profile = [dict(id="disc", type="circle", center=[0, 0], radius=32),
                   dict(id="vent", type="circle", center=[24, 0], radius=2),
                   dict(id="pin", type="circle", center=[-5, -5], radius=1)]
        orbit = dict(type="circularPattern", entities=["$plate.entityIDs.vent"],
                     layout=dict(instances="vents", centerX=0, centerY=0, sweep=-360))
        grid = dict(type="rectangularPattern", entities=["$plate.entityIDs.pin"],
                    layout=dict(columns="0.3 mm / 0.1 mm", rows=2, columnSpacing="pitch", rowSpacing=10))

        def params(n):
            return [dict(name="vents", kind="number", formula=dict(text=str(n), lengthUnit="mm")),
                    param("pitch", "5 mm")]

        steps = [step("set_parameters", parameters=params(6)),
                 step("create_sketch_geometry", "plate", plane="XY", entities=profile),
                 step("edit_sketch_geometry", sketch="$plate", edits=[grid, orbit]),
                 step("extrude", sketch="$plate", distance=3)]

        def volume(model, vents, pins):
            assert math.isclose(model["bodies"][0]["volumeMM3"], math.pi * 3 * (32**2 - vents*4 - pins), abs_tol=1e-6)

        plan = s.steps(steps)
        sketch = plan["results"][1]["featureID"]
        a, b = plan["results"][2]["patterns"]
        assert len(a["copyIDs"]) == len(b["copyIDs"]) == 5
        assert a["angleDegrees"] == 0 and "angleDegrees" not in b
        volume(s.apply(plan), 6, 6)
        volume(s.edit("set_parameters", parameters=params(9)), 9, 6)
        baseline = s.model()
        replace = dict(type="rectangularPattern", patternID=a["patternID"], layout=dict(grid["layout"], rows=3))

        def layout(change, status="ready"):
            return s.preview("edit_sketch_geometry", status, sketch=sketch, edits=[change])

        for change in (dict(replace, patternID=b["patternID"]), dict(replace, layout=dict(replace["layout"], rows=1.5)),
                       dict(replace, layout=dict(replace["layout"], columnSpacing=0)),
                       dict(replace, layout=dict(replace["layout"], sweep=30)), dict(grid, entities=[b["copyIDs"][0]])):
            layout(change, "failed")
        change = layout(replace)
        updated, circular = change["results"][0]["patterns"]
        assert updated["patternID"] == a["patternID"] and updated["copyIDs"][:5] == a["copyIDs"]
        assert len(circular["copyIDs"]) == 8 and circular["copyIDs"][:5] == b["copyIDs"]
        volume(change, 9, 9)
        s.cancel(change)
        assert s.model() == baseline
        independent = layout(dict(type="detachPattern", patternID=b["patternID"]))
        assert independent["results"][0]["patterns"] == [a]
        s.apply(independent)
        volume(s.edit("set_parameters", parameters=params(12)), 9, 6)
        removed = layout(dict(type="removePattern", patternID=a["patternID"]))
        volume(s.apply(removed), 9, 1)
        volume(s.undo(), 9, 6)
        volume(s.redo(), 9, 1)
        reopened = s.reopen(scratch / "Sketch arrays.maccad")
        volume(reopened, 9, 1)


def check_sketch_grid_angle(client, scratch):
    with Doc.new(client) as sess:
        slant = lambda angle: [param("slant", angle, "angle")]
        layout = dict(columns=2, rows=2, columnSpacing=10, rowSpacing=-8)
        steps = [
            step("set_parameters", parameters=slant(15)),
            step("create_sketch_geometry", "vents", plane="XY", entities=[dict(id="bar", type="line", start=[2, 3], end=[5, 3])]),
            step("edit_sketch_geometry", sketch="$vents", edits=[
                dict(type="rectangularPattern", entities=["$vents.entityIDs.bar"], layout=dict(layout, angleDegrees="slant"))])]
        ready = sess.steps(steps)
        sketch = ready["results"][1]["featureID"]
        grid, = ready["results"][2]["patterns"]
        assert math.isclose(grid["angleDegrees"], 15) and grid["layout"]["angleDegrees"] == "slant"
        sess.apply(ready)

        def check(degrees, spacing, binding="slant"):
            record, = sess.call("get_sketch", sketch=sketch, list="patterns", entity=grid["copyIDs"][1])["items"]
            assert record["patternID"] == grid["patternID"] and record["copyIDs"] == grid["copyIDs"]
            assert math.isclose(record["angleDegrees"], degrees) and record["layout"]["angleDegrees"] == binding
            edges = {item["id"]: item["localMM"] for item in sess.call("get_sketch", sketch=sketch)["items"]}
            c, s = math.cos(math.radians(degrees)), math.sin(math.radians(degrees))
            for edge, (dx, dy) in zip(grid["sourceIDs"] + grid["copyIDs"], [(0, 0), (spacing, 0), (0, -8), (spacing, -8)]):
                x, y = 2 + c*dx - s*dy, 3 + s*dx + c*dy
                assert math.dist(edges[edge]["start"], [x, y]) < 1e-6
                assert math.dist(edges[edge]["end"], [x + 3, y]) < 1e-6

        def edit(status="ready", **updates):
            replace = dict(type="rectangularPattern", patternID=grid["patternID"], layout=dict(layout, **updates))
            plan = sess.preview("edit_sketch_geometry", status, sketch=sketch, edits=[replace])
            if status == "ready":
                return sess.apply(plan)

        check(15, 10)
        edit("failed", angleDegrees="3 mm")
        edit("failed", angleDegrees=-361)
        edit(columnSpacing=12)  # A four-field layout keeps both the angle and its formula.
        check(15, 12)
        sess.edit("set_parameters", parameters=slant(0))
        check(0, 12)
        sess.reopen(scratch / "Grid angle.maccad")
        sess.edit("set_parameters", parameters=slant(-15))
        check(-15, 12)
        edit(angleDegrees=90)
        sess.edit("set_parameters", parameters=slant(45))
        check(90, 10, binding=90)
        sess.save()


def check_sketch_mirror(client, scratch):
    with Doc.new(client) as s:
        params = lambda r: [param("port_r", r)]
        entities = [dict(id="disc", type="circle", center=[0, 0], radius=32),
                    dict(id="port", type="circle", center=[12, 10], radius=2),
                    dict(id="x", type="line", start=[-30, 0], end=[30, 0], construction=True),
                    dict(id="y", type="line", start=[0, -30], end=[0, 30], construction=True)]
        constraints = [dict(id="size", type="radius", references=[dict(entity="port", role="entity")], value=2, formula="port_r")]
        steps = [step("set_parameters", parameters=params(2)),
                 step("create_sketch_geometry", "face", plane="XY", entities=entities, constraints=constraints),
                 step("edit_sketch_geometry", sketch="$face", edits=[
                     dict(type="mirror", axis="$face.entityIDs.y", entities=["$face.entityIDs.port"])]),
                 step("extrude", sketch="$face", distance=4)]

        def check(model, radii):
            assert math.isclose(model["bodies"][0]["volumeMM3"], math.pi * 4 * (32**2 - sum(r*r for r in radii)), abs_tol=1e-6)

        plan = s.steps(steps)
        face = plan["results"][1]
        sketch = face["featureID"]
        ids = face["entityIDs"]
        link, = plan["results"][2]["mirrors"]
        assert link["axis"] == ids["y"] and link["sourceIDs"] == [ids["port"]]
        check(s.apply(plan), [2, 2])
        check(s.edit("set_parameters", parameters=params(3)), [3, 3])

        def mirror(status="ready", **change):
            return s.preview("edit_sketch_geometry", status, sketch=sketch, edits=[change])

        mirror("failed", type="mirror", axis=ids["port"], entities=[ids["port"]])
        mirror("failed", type="mirror", axis=ids["x"], entities=link["copyIDs"], linked=False)
        mirror("failed", type="replaceMirrorAxis", mirrorID=link["mirrorID"], axis=ids["disc"])
        reaxis = mirror(type="replaceMirrorAxis", mirrorID=link["mirrorID"], axis=ids["x"])
        assert reaxis["results"][0]["mirrors"] == [dict(link, axis=ids["x"])]
        applied = s.apply(reaxis)
        rings = s.call("get_topology", body=applied["bodies"][0]["id"], kind="edge", filter=dict(curve="circle"))
        assert {tuple(e["centerMM"][:2]) for e in rings["items"] if math.isclose(e["radiusMM"], 3)} == {(12, 10), (12, -10)}
        removed = mirror(type="removeMirror", mirrorID=link["mirrorID"])
        check(removed, [3])
        s.cancel(removed)
        detached = mirror(type="detachMirror", mirrorID=link["mirrorID"])
        assert not detached["results"][0]["mirrors"]
        s.apply(detached)
        check(s.edit("set_parameters", parameters=params(4)), [4, 3])
        independent = mirror(type="mirror", axis=ids["y"], entities=[ids["port"]], linked=False)
        result, = independent["results"][0]["independentMirrors"]
        assert result["entityIDs"][ids["port"]] != link["copyIDs"][0]
        assert face["constraintIDs"]["size"] in result["constraintIDs"]
        check(s.apply(independent), [4, 3, 4])
        check(s.undo(), [4, 3])
        check(s.redo(), [4, 3, 4])
        check(s.edit("set_parameters", parameters=params(5)), [5, 3, 5])
        reopened = s.reopen(scratch / "Mirror retention.maccad")
        check(reopened, [5, 3, 5])


def check_sketch_outline(client, scratch):
    with Doc.new(client) as s:
        params = lambda r, width: [param(k, x) for k, x in [("outer_r", r), ("lip", width)]]
        profile = dict(plane="XY", entities=[dict(id="rim", type="circle", center=[0, 0], radius=12)],
                       constraints=[dict(id="size", type="radius", references=[dict(entity="rim", role="entity")],
                                         value=12, formula="outer_r")])
        steps = [step("set_parameters", parameters=params(12, 2)),
                 step("create_sketch_geometry", "profile", **profile),
                 step("edit_sketch_geometry", sketch="$profile", edits=[
                     dict(type="offsetOutline", entity="$profile.entityIDs.rim", distance="lip", outward=False)]),
                 step("extrude", sketch="$profile", distance=7)]
        plan = s.steps(steps)
        sketch = plan["results"][1]["featureID"]
        seed = plan["results"][1]["entityIDs"]["rim"]
        link, = plan["results"][2]["outlines"]
        assert link["distanceMM"] == 2 and link["sourceIDs"] == [seed]
        outline = link["outlineID"]

        def volume(model, outer, inner):
            assert math.isclose(model["bodies"][0]["volumeMM3"], math.pi * 7 * (outer**2 - inner**2), abs_tol=1e-6)

        def change(action, status="ready", **args):
            return s.preview("edit_sketch_geometry", status, sketch=sketch, edits=[dict(type=action, outlineID=outline, **args)])

        volume(s.apply(plan), 12, 10)
        volume(s.edit("set_parameters", parameters=params(14, 3)), 14, 11)
        baseline = s.model()
        for bad in (14, -3, "missing_length"):
            change("editOutline", "failed", distance=bad, outward=False)
        outside = change("editOutline", distance=2, outward=True)
        volume(outside, 16, 14)
        result, = outside["results"][0]["outlines"]
        assert result == dict(link, outward=True, distanceMM=2)
        s.cancel(outside)
        assert s.model() == baseline
        detached = change("detachOutline")
        assert not detached["results"][0]["outlines"]
        s.apply(detached)
        volume(s.edit("set_parameters", parameters=params(16, 1)), 16, 11)
        s.undo()
        s.undo()
        removed = change("removeOutline")
        assert removed["results"][0]["deletions"][0]["outlineIDs"] == [outline]
        volume(s.apply(removed), 14, 0)
        independent = s.preview("edit_sketch_geometry", sketch=sketch, edits=[
            dict(type="offsetOutline", entity=seed, linked=False, distance="lip", outward=False)])
        assert len(independent["results"][0]["independentOutlines"][0]["copyIDs"]) == 1
        volume(s.apply(independent), 14, 11)
        volume(s.undo(), 14, 0)
        volume(s.redo(), 14, 11)
        volume(s.edit("set_parameters", parameters=params(17, 4)), 17, 13)
        reopened = s.reopen(scratch / "Offset disc.maccad")
        volume(reopened, 17, 13)


def check_sketch_transforms(client, scratch):
    with Doc.new(client) as s:
        params = lambda x, r: [param(k, value) for k, value in [("station", x), ("core_r", r)]]
        profile = dict(plane="XY", entities=[dict(id="bore", type="circle", center=[8, 0], radius=2)], constraints=[
            dict(id="position", type="fixPoint", references=[dict(entity="bore", role="center")],
                 value=[8, 0], xFormula="station"),
            dict(id="size", type="radius", references=[dict(entity="bore", role="entity")], value=2, formula="core_r")])
        steps = [step("set_parameters", parameters=params(8, 2)),
                 step("create_sketch_geometry", "layout", **profile),
                 step("edit_sketch_geometry", sketch="$layout", edits=[
                     dict(type="offsetOutline", entity="$layout.entityIDs.bore", distance=1, outward=True)]),
                 step("extrude", sketch="$layout", distance=4)]

        def check(model, x, y, r):
            body, = model["bodies"]
            assert_body_bounds(body, [x-r-1, y-r-1, 0], [x+r+1, y+r+1, 4])
            assert math.isclose(body["volumeMM3"], 4 * math.pi * (2*r+1), abs_tol=1e-6)

        plan = s.steps(steps)
        sketch = plan["results"][1]["featureID"]
        source = plan["results"][1]["entityIDs"]["bore"]
        link, = plan["results"][2]["outlines"]
        check(s.apply(plan), 8, 0, 2)
        before = s.model()
        shift = dict(type="translate", entities=[source], translationMM=[2, -2])
        rotate = dict(type="rotate", entities=[source], angleDegrees=90, pivotMM=[0, -2])
        scale = dict(type="scale", entities=[source], factor=1.5, pivotMM=[0, -2])
        for bad in (dict(shift, entities=[source, source]), dict(shift, translationMM=[0, 0]), dict(scale, factor=-1),
                    dict(rotate, angleDegrees=360), dict(shift, entities=link["copyIDs"])):
            s.preview("edit_sketch_geometry", "failed", sketch=sketch, edits=[bad])
        attempt = s.preview("edit_sketch_geometry", sketch=sketch, edits=[shift, rotate])
        check(attempt, 0, 8, 2)
        s.cancel(attempt)
        assert s.model() == before
        plan = s.preview("preview_plan", steps=[step("edit_sketch_geometry", sketch=sketch, edits=[shift, rotate, scale])])
        assert plan["results"][0]["outlines"] == [link]
        check(s.apply(plan), 0, 13, 3)
        check(s.undo(), 8, 0, 2)
        check(s.redo(), 0, 13, 3)
        check(s.edit("set_parameters", parameters=params(10, 4)), 0, 16, 6)
        reopened = s.reopen(scratch / "Transformed sketch.maccad")
        check(reopened, 0, 16, 6)


def check_face_section(client, scratch):
    with Doc.new(client) as s:
        steps = [step("create_component", "arm", name="Sloped arm"),
                 step("create_sketch", "pad", componentID="$arm", plane="XY", shape="rectangle", width=20, height=6),
                 step("extrude", "bar", sketch="$pad", distance=4),
                 step("place_component", componentID="$arm", translationMM=[30, 0, 8], rotationDegrees=[30, 0, 0])]
        plan = s.steps(steps)
        model = s.apply(plan)
        body, = model["bodies"]
        baseline = s.model()
        cap = dict(body=body["id"], featureID=body["featureID"], cap="end")
        args = dict(face=cap, offset=2)
        result = s.call("set_view", section=args, projection="Orthographic", lookAtSection=True, fit="all")
        plane = result["section"]
        assert plane["keepPositive"] and "axis" not in plane
        assert math.dist(plane["normal"], [0, .5, -math.sqrt(.75)]) < 1e-7, plane
        assert math.dist(plane["originMM"], [40, 3*math.sqrt(.75)-1, 9.5+math.sqrt(3)]) < 1e-7, plane
        assert result["revision"] == model["revision"]
        for bad in (dict(args, axis="x"), dict(offset=5), dict(args, offset=100001),
                    dict(args, face=dict(cap, featureID=plan["results"][1]["featureID"]))):
            s.call("set_view", section=bad, error=True)
        s.call("set_view", section=None, lookAtSection=True, error=True)
        s.call("set_view", lookAtSection=True, orientation="Front", error=True)
        assert s.call("set_view")["section"] == plane
        reference = next(i["selector"] for i in s.call("get_topology", kind="face", body=body["id"])["items"]
                         if i.get("extrusionCap") == "end")
        flipped = s.call("set_view", section=dict(face=reference, offset=2, keepPositive=False), lookAtSection=True)
        assert flipped["section"] == dict(plane, keepPositive=False)
        png = scratch / "Tilted arm section.png"
        s.call("export_image", subject="viewport", resolution="hd", path=str(png))
        assert png.read_bytes().startswith(b"\x89PNG")
        assert s.call("set_view", section=dict(axis="x", offset=40))["section"]["axis"] == "x"
        assert s.call("set_view", section=None)["section"] is None
        assert s.model() == baseline
        s.save(scratch / "Tilted arm.maccad")


def check_section_areas(client, scratch):
    with Doc.new(client) as s:
        steps = [
            step("create_sketch", "base", plane="XY", shape="rectangle", width=30, height=15),
            step("extrude", "plate", sketch="$base", distance=6),
            step("create_sketch", "round", plane="XY", shape="circle", origin=[45, 10], radius=5),
            step("extrude", "pin", sketch="$round", distance=12),
            step("measure_section", section=dict(axis="z", offset=3)),
            step("measure_section", section=dict(face=dict(body="$pin.bodyID", cap="end"), offset=3)),
        ]
        s.preview("preview_plan", "failed", steps=steps[:2] + [step("measure_section")])
        plan = s.steps(steps)
        plate, pin = [plan["results"][n]["bodyID"] for n in (1, 3)]
        lower, upper = plan["results"][-2:]
        assert lower["bodyCount"] == 2 and math.isclose(lower["sumAreaMM2"], 450 + math.pi * 25)
        assert math.isclose(lower["sumPerimeterMM"], 90 + math.pi * 10)
        centers = {x["bodyID"]: x["centroidMM"] for x in lower["items"]}
        assert math.dist(centers[plate], [15, 7.5, 3]) < 1e-8
        assert math.dist(centers[pin], [45, 10, 3]) < 1e-8
        fraction = 25 * math.pi / (450 + 25 * math.pi)
        assert math.dist(lower["centroidMM"], [15 + 30 * fraction, 7.5 + 2.5 * fraction, 3]) < 1e-8
        assert math.dist(upper["centroidMM"], [45, 10, 9]) < 1e-8
        circle = math.pi * 5**4 / 4
        assert math.isclose(upper["secondMomentsMM4"]["minimum"], circle)
        assert upper["secondMomentsMM4"]["principalAxes"] is None
        combined = lower["secondMomentsMM4"]
        reduced = 450 * fraction
        ix = 450 * 15**2 / 12 + circle + reduced * 2.5**2
        iy = 450 * 30**2 / 12 + circle + reduced * 30**2
        gap = math.hypot(ix - iy, 2 * reduced * 30 * 2.5)
        assert math.isclose(combined["polar"], ix + iy)
        assert math.isclose(combined["minimum"], (ix + iy - gap) / 2)
        assert math.isclose(combined["maximum"], (ix + iy + gap) / 2)
        for key in ("minimum", "maximum"):
            ax, ay, az = combined["principalAxes"][key]
            assert math.isclose(ax**2 + ay**2, 1) and abs(az) < 1e-9
            assert math.isclose(ix * ax**2 + iy * ay**2 - 2 * reduced * 75 * ax * ay, combined[key])
        assert math.isclose(combined["uu"] * combined["vv"] - combined["uv"]**2, ix * iy - (reduced * 75)**2)
        assert math.isclose(upper["items"][0]["perimeterMM"], math.pi * 10)
        assert {x["bodyID"] for x in lower["items"]} == {plate, pin}
        assert len(upper["items"]) == 1 and upper["items"][0]["bodyID"] == pin
        assert math.isclose(upper["sumAreaMM2"], math.pi * 25)
        model = s.apply(plan)
        baseline = s.model()
        s.call("measure_section", revision=0, section=dict(axis="x", offset=15), error=True)
        s.edit("measure_section", error=True)
        s.call("set_view", markSectionCentroid=True, error=True)
        s.call("set_view", markSectionAxes=True, error=True)
        s.call("set_view", section=dict(axis="z", offset=9), sectionBody=plate, error=True)
        assert s.call("set_view")["section"] is None
        cut = s.call("set_view", section=dict(axis="z", offset=3), orientation="Top", projection="Orthographic", fit="all")["section"]
        result = s.edit("measure_section")
        assert result["section"] == cut and result["items"] == lower["items"]
        assert result["revision"] == model["revision"]
        restricted = s.edit("measure_section", bodyIDs=[plate])
        assert restricted["bodyCount"] == 1 and math.isclose(restricted["sumAreaMM2"], 450)
        empty = s.edit("measure_section", section=dict(axis="z", offset=-30))
        assert empty["centroidMM"] is None and empty["secondMomentsMM4"] is None
        assert empty["sumAreaMM2"] == empty["sumPerimeterMM"] == 0 and empty["items"] == []
        s.edit("measure_section", bodyIDs=[plate, plate], error=True)
        s.edit("measure_section", bodyIDs=[plan["results"][0]["featureID"]], error=True)
        def capture(name):
            path = scratch / (name + ".png")
            s.call("export_image", subject="viewport", path=str(path), resolution="hd")
            return path.read_bytes()

        plain = capture("Plain section")
        assert s.call("set_view", markSectionCentroid=True)["markSectionCentroid"]
        combined = capture("Combined centroid")
        assert s.call("set_view", sectionBody=pin)["sectionBody"] == pin
        pin_image = capture("Pin centroid")
        assert len({plain, combined, pin_image}) == 3
        assert s.call("set_view", sectionBody=None).get("sectionBody") is None
        assert capture("All bodies") == combined
        assert s.call("set_view", markSectionAxes=True)["markSectionAxes"]
        assert capture("Combined axes") != combined
        s.call("set_view", sectionBody=pin)
        assert capture("Circular section") == pin_image
        s.call("set_view", markSectionCentroid=False, sectionBody=plate)
        assert capture("Plate axes only") != plain
        assert s.call("set_view")["section"] == cut and s.model() == baseline
        off = s.call("set_view", section=None)
        assert not off["markSectionCentroid"] and not off["markSectionAxes"]
        assert s.undo()["bodies"] == []
        s.save(scratch / "Section areas.maccad")


def check_sketch_corners(client, scratch):
    with Doc.new(client) as sess:
        params = lambda r, a, b: [param(k, value) for k, value in [("fillet_r", r), ("dx", a), ("dy", b)]]
        steps = [step("set_parameters", parameters=params(5, 12, 6)),
                 step("create_sketch", "plate", plane="XY", shape="rectangle", width=60, height=40),
                 step("extrude", sketch="$plate", distance=8)]
        _, baseline = sess.run_steps(steps)
        saved = sess.model()
        sketch = saved["manifest"]["features"][0]
        lines = [e["id"] for e in sketch["parameters"]["entities"]]
        fillet = dict(type="filletCorner", entities=lines[2:], radius="fillet_r")
        chamfer = dict(type="chamferCorner", entities=lines[:2], firstSetback="dx", secondSetback="dy")

        def check(model, r, a, b):
            body, = model["bodies"]
            assert body["featureID"] == baseline["bodies"][0]["featureID"]
            assert math.isclose(body["volumeMM3"], 8 * (2400 - r*r*(1-math.pi/4) - a*b/2), abs_tol=1e-5)

        for bad in (dict(fillet, radius=40), dict(fillet, entities=[lines[0], lines[2]]),
                    dict(chamfer, firstSetback=-1), dict(chamfer, entities=lines), dict(chamfer, secondSetback="missing")):
            sess.preview("edit_sketch_geometry", "failed", sketch=sketch["id"], edits=[bad])
        trial = sess.preview("edit_sketch_geometry", sketch=sketch["id"], edits=[dict(fillet, entities=lines[:2])])
        released = trial["results"][0]["corners"][0]["releasedConstraints"]
        original = {c["id"]: c["kind"] for c in sketch["parameters"]["constraints"]}
        assert released and all(original[item["id"]] == item["kind"] for item in released)
        sess.cancel(trial)
        equal = sess.preview("edit_sketch_geometry", sketch=sketch["id"], edits=[
            dict(type="chamferCorner", entities=lines[:2], firstSetback=10)])
        check(equal, 0, 10, 10)
        sess.cancel(equal)
        assert sess.model() == saved
        request = dict(sketch=sketch["id"], edits=[fillet, chamfer])
        ready = sess.preview("preview_plan", steps=[step("edit_sketch_geometry", **request)])
        result = ready["results"][0]
        arc, bevel = result["corners"]
        assert arc["sourceIDs"] == lines[2:] and bevel["sourceIDs"] == lines[:2]
        assert [math.dist(s["start"], s["end"]) for s in bevel["removedSpansMM"]] == [12, 6]
        assert result["inactiveBodyIDs"] == [baseline["bodies"][0]["id"]]
        assert result["newBodyIDs"] == [ready["bodies"][0]["id"]]
        assert set(arc["constraintIDs"]) == {"radius"} and not arc["releasedConstraints"]
        assert set(bevel["constraintIDs"]) == {"firstSetback", "secondSetback"}
        check(sess.apply(ready), 5, 12, 6)
        check(sess.undo(), 0, 0, 0)
        check(sess.redo(), 5, 12, 6)
        check(sess.edit("set_parameters", parameters=params(8, 15, 7)), 8, 15, 7)
        reopened = sess.reopen(scratch / "Treated corners.maccad")
        check(reopened, 8, 15, 7)
        assert reopened["bodies"][0]["id"] == result["newBodyIDs"][0]
        entities = {e["id"]: e["kind"] for e in sess.features()[0]["parameters"]["entities"]}
        assert entities[arc["entityID"]] == "arc" and entities[bevel["entityID"]] == "line"


def check_sketch_spans(client, scratch):
    with Doc.new(client) as s:
        entities = [dict(id="bottom", type="line", start=[0, 0], end=[70, 0]),
                    dict(id="right", type="line", start=[60, 0], end=[60, 40]),
                    dict(id="top", type="line", start=[60, 40], end=[10, 40]),
                    dict(id="left", type="line", start=[0, 40], end=[0, 0])]
        constraints = [dict(id="size", type="length", references=[dict(entity="bottom", role="entity")],
                            value=70, formula="stock_width")]
        steps = [step("set_parameters", parameters=[param("stock_width", "70 mm")]),
            step("create_sketch_geometry", "outline", plane="XY", entities=entities, constraints=constraints)]
        start = s.steps(steps)
        source = start["results"][1]
        sketch = source["featureID"]
        ids = source["entityIDs"]
        s.apply(start)
        baseline = s.model()
        trim = dict(type="trim", entity=ids["bottom"], nearMM=[65, 0])
        extend = dict(type="extend", entity=ids["top"], endpoint="end")
        for bad in (dict(trim, nearMM=[60, 0]), dict(extend, endpoint="start"), dict(trim, entity=sketch)):
            s.preview("edit_sketch_geometry", "failed", sketch=sketch, edits=[bad])
        args = dict(sketch=sketch, edits=[trim, extend])
        trial = s.preview("edit_sketch_geometry", **args)
        removed, added = trial["results"][0]["spanEdits"]
        assert removed["retainedIDs"] == [ids["bottom"]] and added["retainedIDs"] == [ids["top"]]
        assert removed["spanMM"] == dict(type="line", start=[60, 0], end=[70, 0])
        assert added["spanMM"] == dict(type="line", start=[10, 40], end=[0, 40])
        assert removed["releasedConstraints"] == [dict(id=source["constraintIDs"]["size"], kind="length",
                                                       formulas=["stock_width"])]
        for span in (removed, added):
            assert [j["kind"] for j in span["joints"]] == ["coincident"]
        s.cancel(trial)
        assert s.model() == baseline
        steps = [step("edit_sketch_geometry", "fixed", **args), step("extrude", sketch="$fixed", distance=8)]
        _, model = s.run_steps(steps)
        assert math.isclose(model["bodies"][0]["volumeMM3"], 19200)
        assert s.undo()["bodies"] == []
        assert s.redo()["bodies"] == model["bodies"]
        reopened = s.reopen(scratch / "Repaired plate.maccad")
        assert reopened["bodies"] == model["bodies"]


def check_closing_edge(client, scratch):
    with Doc.new(client) as s:
        entities = [dict(id="bottom", type="line", start=[0, -10], end=[30, -10]),
                    dict(id="nose", type="arc", center=[30, 0], radius=10, startAngleDegrees=-90, sweepDegrees=180),
                    dict(id="top", type="line", start=[30, 10], end=[0, 10]),
                    dict(id="axis", type="line", start=[-4, 0], end=[42, 0], construction=True)]
        creation = s.preview("create_sketch_geometry", plane="XY", entities=entities)
        sketch = creation["results"][0]["featureID"]
        axis = creation["results"][0]["entityIDs"]["axis"]
        s.apply(creation)
        initial = s.model()
        closure = dict(type="closeGap")
        args = dict(sketch=sketch, edits=[closure])
        toggle = dict(type="setConstruction", entity=axis, construction=False)
        s.preview("edit_sketch_geometry", "failed", sketch=sketch, edits=[dict(closure, entity=axis)])
        s.preview("edit_sketch_geometry", "failed", sketch=sketch, edits=[toggle, closure])
        invalid = [step("edit_sketch_geometry", sketch=sketch, edits=[toggle]),
                   step("edit_sketch_geometry", **args)]
        s.steps(invalid, "failed")
        trial = s.preview("edit_sketch_geometry", **args)
        edge = trial["results"][0]["closingEdge"]
        assert sorted([edge["startMM"], edge["endMM"]]) == [[0, -10], [0, 10]]
        assert len(set(edge["constraintIDs"])) == 2
        s.cancel(trial)
        assert s.model() == initial
        plan = s.preview("preview_plan", steps=[
            step("edit_sketch_geometry", "fixed", **args),
            step("extrude", sketch="$fixed", distance=6)])
        fixed = plan["results"][0]["closingEdge"]
        model = s.apply(plan)
        assert math.isclose(model["bodies"][0]["volumeMM3"], 6 * (600 + 50 * math.pi))
        s.preview("edit_sketch_geometry", "failed", **args)
        assert s.undo()["bodies"] == []
        assert s.redo()["bodies"] == model["bodies"]
        reopened = s.reopen(scratch / "Closed shoe.maccad")
        assert reopened["bodies"] == model["bodies"]
        sketch = s.features()[0]["parameters"]
        assert fixed["entityID"] in {e["id"] for e in sketch["entities"]}
        assert set(fixed["constraintIDs"]) == {r["id"] for r in sketch["constraints"]}


def check_add_geometry(client, scratch):
    with Doc.new(client) as s:
        outline = dict(plane="XY", entities=[dict(id="rim", type="circle", center=[0, 0], radius=20)],
                       constraints=[dict(id="location", type="fixPoint", references=[dict(entity="rim", role="center")]),
                                    dict(id="size", type="radius", references=[dict(entity="rim", role="entity")])])
        creation = s.preview("preview_plan", steps=[
            step("create_sketch_geometry", "disc", **outline),
            step("extrude", sketch="$disc", distance=5)])
        sketch = creation["results"][0]
        shape = sketch["featureID"]
        initial = s.apply(creation)
        original = s.model()
        bore = dict(type="circle", id="bore", center=[0, 0], radius=6)
        add = dict(type="addGeometry", geometry=[bore, dict(id="datum", type="point", position=[2, 3], construction=True)])
        align = dict(type="addConstraint", definition=dict(id="align", type="concentric", references=[
            dict(entity=sketch["entityIDs"]["rim"], role="entity"), dict(entity="bore", role="entity")]))
        size = dict(type="addConstraint", definition=dict(id="radius", type="radius", formula="12 mm / 2",
                                                           references=[dict(entity="bore", role="entity")]))
        for edits in ([add, add], [dict(add, geometry=[dict(bore, radius=-1)])],
                      [align], [add, dict(size, definition=dict(size["definition"], formula="unknown_length"))]):
            s.preview("edit_sketch_geometry", "failed", sketch=shape, edits=edits)
        args = dict(sketch=shape, edits=[add, align, size])
        trial = s.preview("edit_sketch_geometry", **args)
        s.cancel(trial)
        assert s.model() == original
        ready = s.preview("edit_sketch_geometry", **args)
        result = ready["results"][0]
        assert set(result["entityIDs"]) == {"bore", "datum"}
        assert set(result["constraintIDs"]) == {"align", "radius"}
        ring = s.apply(ready)["bodies"]
        assert len(ring) == 1 and ring[0]["id"] == initial["bodies"][0]["id"]
        assert math.isclose(ring[0]["volumeMM3"], 5 * math.pi * (400 - 36))
        assert s.undo()["bodies"] == initial["bodies"]
        assert s.redo()["bodies"] == ring
        moved = s.preview("edit_sketch_geometry", sketch=shape, edits=[
            dict(type="setDimension", constraint=sketch["constraintIDs"]["location"], field="x", value=60),
            dict(type="setDimension", constraint=result["constraintIDs"]["radius"], field="scalar", value=8)])
        shifted = s.apply(moved)["bodies"]
        assert len(shifted) == 1 and math.isclose(shifted[0]["minimumMM"][0], 40, abs_tol=1e-5)
        assert math.isclose(shifted[0]["volumeMM3"], 5 * math.pi * (400 - 64))
        reopened = s.reopen(scratch / "Concentric ring.maccad")
        assert reopened["bodies"] == shifted
        params = s.features()[0]["parameters"]
        assert {e["id"] for e in params["entities"]} == set(result["entityIDs"].values()) | {sketch["entityIDs"]["rim"]}


def check_project_edge(client, scratch):
    with Doc.new(client) as s:
        steps = []
        for key, x, radius in (("pin", -15, 4), ("post", 15, 6)):
            steps.extend([
                step("create_sketch", key + "Base", plane="XY", shape="circle", origin=[x, 0], radius=radius),
                step("extrude", key, sketch="$" + key + "Base", distance=8)])
        steps += [step("create_sketch", "outline", plane="XY", offset=8, shape="rectangle", origin=[-30, -12], width=60, height=24),
                  step("extrude", "cap", sketch="$outline", distance=3)]
        stage = s.steps(steps)
        pin, post, cap = [stage["results"][i]["bodyID"] for i in (1, 3, 5)]
        sketch = stage["results"][4]["featureID"]
        s.apply(stage)
        baseline = s.model()

        def rim(body):
            edges = s.call("get_topology", beforeFeatureID=sketch, body=body, kind="edge", filter=dict(curve="circle"))["items"]
            return next(i["selector"] for i in edges if math.isclose(i["centerMM"][2], 8))

        def check(result, radius):
            plate = body_by_id(result, cap)
            assert math.isclose(plate["volumeMM3"], 3 * (60 * 24 - math.pi * radius**2))

        first, second = rim(pin), rim(post)
        add = dict(type="projectEdge", id="bore", edge=first)
        for edits in ([add, dict(add, id="again")], [dict(add, edge=dict(first, featureID=sketch))],
                      [dict(add, edge=dict(first, body=cap))], [dict(type="replaceEdge", edge=second, entity=sketch)]):
            s.preview("edit_sketch_geometry", "failed", sketch=sketch, edits=edits)
        trial = s.preview("edit_sketch_geometry", sketch=sketch, edits=[dict(add, construction=True)])
        s.cancel(trial)
        assert s.model() == baseline
        ready = s.preview("edit_sketch_geometry", sketch=sketch, edits=[add])
        entity = ready["results"][0]["entityIDs"]["bore"]
        assert ready["results"][0]["projectedEntityIDs"] == [entity]
        check(s.apply(ready), 4)
        replace = dict(type="replaceEdge", entity=entity, edge=second)
        s.preview("edit_sketch_geometry", "failed", sketch=sketch, edits=[dict(replace, edge=first)])
        moved = s.preview("edit_sketch_geometry", sketch=sketch, edits=[replace])
        assert moved["results"][0]["projectedEntityIDs"] == [entity]
        check(s.apply(moved), 6)
        check(s.undo(), 4)
        check(s.redo(), 6)
        reopened = s.reopen(scratch / "Projected rim.maccad")
        check(reopened, 6)
        source = next(f for f in baseline["manifest"]["features"] if f["id"] == stage["results"][2]["featureID"])
        size = next(r["id"] for r in source["parameters"]["constraints"] if r["kind"] == "radius")

        def resize(value):
            proposal = s.preview("edit_sketch_geometry", sketch=source["id"], edits=[
                dict(type="setDimension", constraint=size, field="scalar", value=value)])
            return s.apply(proposal)

        check(resize(7), 7)
        detached = s.preview("edit_sketch_geometry", sketch=sketch, edits=[dict(type="detachProjections", entities=[entity])])
        assert detached["results"][0]["projectedEntityIDs"] == []
        check(s.apply(detached), 7)
        check(resize(5), 7)
        s.save()


def check_solved_sketch(client, scratch):
    with Doc.new(client) as s:
        geometry = dict(componentID="$arm", plane="XY", offset=3,
                        entities=[dict(id="hub", type="circle", center=[8, 2], radius=3)],
                        constraints=[dict(id="location", type="fixPoint", references=[dict(entity="hub", role="center")]),
                                     dict(id="size", type="radius", formula="8 mm / 2",
                                          references=[dict(entity="hub", role="entity")])])
        steps = [
            step("create_component", "arm", name="Offset arm"),
            step("create_sketch_geometry", "outline", **geometry),
            step("extrude", sketch="$outline", distance=4),
            step("place_component", componentID="$arm", translationMM=[30, 0, 8], rotationDegrees=[0, 0, 90]),
            step("get_sketch", sketch="$outline", expectedDegreesOfFreedom=0),
        ]
        trial = s.steps(steps)
        source = trial["results"][1]
        sketch = source["featureID"]
        item = trial["results"][-1]["items"][0]
        assert item["localMM"]["center"] == [8, 2] and math.dist(item["worldMM"]["center"], [28, 8, 11]) < 1e-7
        assert math.isclose(item["radiusMM"], 4) and math.isclose(item["lengthMM"], 8 * math.pi)
        s.apply(trial)
        baseline = s.model()
        data = s.call("get_sketch", sketch=sketch)
        assert data["items"] == [item] and data["degreesOfFreedom"] == 0 and data["constraintCount"] == 2
        assert data["revision"] == baseline["document"]["revision"]
        s.call("get_sketch", sketch=sketch, offset=-1, schema_error=True)
        for options in (dict(limit=101), dict(expectedDegreesOfFreedom=1), dict(entity=sketch)):
            s.call("get_sketch", sketch=sketch, error=True, **options)
        page = s.call("get_sketch", sketch=sketch, list="constraints", entity=item["id"], offset=1, limit=1)
        assert page["total"] == 2 and len(page["items"]) == 1
        size = page["items"][0]
        assert size["formula"] == "8 mm / 2" and size["id"] == source["constraintIDs"]["size"] and size["value"] == 4
        assert s.call("get_sketch", sketch=sketch, offset=1)["items"] == []
        addition = dict(type="addGeometry", geometry=[dict(type="point", id="datum", position=[0, 0])])
        steps = [step("edit_sketch_geometry", sketch=sketch, edits=[addition]),
                 step("get_sketch", sketch=sketch, expectedDegreesOfFreedom=0)]
        s.steps(steps, "failed")
        steps[-1]["arguments"]["expectedDegreesOfFreedom"] = 2
        ready = s.steps(steps)
        assert ready["results"][-1]["items"][1]["worldMM"]["point"] == [30, 0, 11]
        s.cancel(ready)
        assert s.model() == baseline
        s.reopen(scratch / "Placed sketch.maccad")
        assert s.call("get_sketch", sketch=sketch)["items"] == [item]


def check_precision_profiles(client, scratch):
    with Doc.new(client) as s:
        def parameters(span, width, angle, flats):
            return [dict(name=k, kind=t, formula=dict(text=str(v) + u, lengthUnit="mm"))
                    for k, t, v, u in [("plate_width", "length", span, " mm"), ("slot_width", "length", width, " mm"),
                                        ("bearing", "angle", angle, " deg"), ("hex_size", "length", flats, " mm")]]

        plate = dict(id="plate", shape="roundedRectangle", anchor="center", x=0, y=0, width="plate_width", height=50, radius=6)
        slot = dict(id="track", shape="slot", x="-plate_width / 4", y=-5, width="slot_width", centerDistance=18,
                    angleDegrees="bearing")
        hexagon = dict(id="socket", shape="regularPolygon", x="plate_width / 4", y=0, sides=6, inscribedDiameter="hex_size")
        window = dict(id="window", shape="rectangle", x=0, y=-16, anchor="center", width="plate_width / 8", height=6)
        bore = dict(id="bore", shape="circle", x="plate_width / 4", y=16, diameter="slot_width")
        pilot = dict(id="pilot", shape="circle", x="-plate_width / 3", y=16, radius=2)
        for profiles in ([dict(shape="circle", id="bad", x=0, y=0)], [dict(pilot, diameter=4)],
                         [dict(window, width=10, radius=1)],
                         [dict(plate, width=10)], [dict(slot, axis="vertical")], [dict(hexagon, sides=2)],
                         [dict(hexagon, diameter=10)], [plate, plate], [dict(plate, height="unknown")]):
            s.preview("create_sketch_geometry", "failed", plane="XY", profiles=profiles, entities=[])
        steps = [
            step("set_parameters", parameters=parameters(96, 6, 30, 12)),
            step("create_sketch_geometry", "blank", plane="XY", entities=[], profiles=[plate, slot, window, bore, pilot]),
            step("get_sketch", sketch="$blank", expectedDegreesOfFreedom=0),
            step("extrude", sketch="$blank", distance=5)]
        ready = s.steps(steps)
        profiles = ready["results"][1]["profiles"]
        assert len(profiles["plate"]["edgeIDs"]) == 8 and len(profiles["track"]["edgeIDs"]) == 4
        assert set(profiles["track"]["constraintIDs"]) == {"angle", "anchor", "centerDistance", "radius"}
        assert len(profiles["window"]["edgeIDs"]) == 4 and len(profiles["window"]["constructionIDs"]) == 1
        assert set(profiles["window"]["constraintIDs"]) == {"anchor", "width", "height"}
        for name in ("bore", "pilot"):
            assert len(profiles[name]["edgeIDs"]) == 1 and not profiles[name]["constructionIDs"]
            assert set(profiles[name]["constraintIDs"]) == {"anchor", "radius"}
        sketch = ready["results"][1]["featureID"]
        blank = s.apply(ready)

        def check(model, span, width, flats):
            area = span * 50 - (4 - math.pi) * 36 - (18 * width + math.pi * (width / 2)**2) - math.sqrt(3) * flats**2 / 2
            area -= span / 8 * 6 + math.pi * ((width / 2)**2 + 4)
            assert len(model["bodies"]) == 1 and math.isclose(model["bodies"][0]["volumeMM3"], area * 5, abs_tol=1e-5)
            assert model["bodies"][0]["id"] == blank["bodies"][0]["id"]

        check(blank, 96, 6, 0)
        options = dict(sketch=sketch, edits=[dict(type="addProfile", profile=hexagon)])
        trial = s.preview("edit_sketch_geometry", **options)
        s.cancel(trial)
        assert s.bodies() == blank["bodies"]
        plan = s.preview("edit_sketch_geometry", **options)
        socket = plan["results"][0]["profiles"]["socket"]
        assert len(socket["edgeIDs"]) == len(socket["constructionIDs"]) == 6
        assert set(socket["constraintIDs"]) == {"anchor", "radius"}
        check(s.apply(plan), 96, 6, 12)
        check(s.undo(), 96, 6, 0)
        check(s.redo(), 96, 6, 12)
        changed = s.edit("set_parameters", parameters=parameters(108, 8, 60, 16))
        check(changed, 108, 8, 16)
        reopened = s.reopen(scratch / "Precision plate.maccad")
        check(reopened, 108, 8, 16)
        ledger = s.call("get_sketch", sketch=sketch, list="constraints", limit=100, expectedDegreesOfFreedom=0)
        dims = {c["id"]: c for c in ledger["items"]}
        assert math.isclose(dims[profiles["track"]["constraintIDs"]["angle"]]["value"], 60)
        assert math.isclose(dims[socket["constraintIDs"]["radius"]]["value"], 16 / math.sqrt(3))
        assert math.isclose(dims[profiles["window"]["constraintIDs"]["width"]]["value"], 13.5)
        assert math.isclose(dims[profiles["bore"]["constraintIDs"]["radius"]]["value"], 4)
        assert math.isclose(dims[profiles["pilot"]["constraintIDs"]["radius"]]["value"], 2)


def check_polygon_clocking(client, scratch):
    with Doc.new(client) as s:
        parameters = lambda degrees: [param("clocking", degrees, "angle")]

        def vertex(degrees):
            angle = math.radians(degrees)
            radius = 12 / math.sqrt(3)
            return [3 + radius * math.cos(angle), -4 + radius * math.sin(angle)]

        socket = dict(id="hex", shape="regularPolygon", x=3, y=-4, sides=6, inscribedDiameter=12, angleDegrees="clocking")
        for bad in [dict(angleDegrees=0), dict(angleDegrees=360), dict(angleDegrees="15 mm"),
                    dict(angleDegrees=15, orientation="vertexRight")]:
            assert s.preview("create_sketch_geometry", "failed", plane="XY", entities=[], profiles=[dict(socket, **bad)])["completedSteps"] == 0
        steps = [
            step("set_parameters", parameters=parameters(15)),
            step("create_sketch_geometry", "dial", plane="XY", entities=[], profiles=[dict(id="rim", shape="circle", x=3, y=-4, radius=16), socket]),
            step("get_sketch", sketch="$dial", entity="$dial.profiles.hex.edgeIDs.0", expectedDegreesOfFreedom=0),
            step("extrude", sketch="$dial", distance=5)]
        plan = s.steps(steps)
        dial, edge = plan["results"][1:3]
        profile = dial["profiles"]["hex"]
        assert set(profile["constraintIDs"]) == {"anchor", "radius", "angle"}
        assert math.dist(edge["items"][0]["localMM"]["start"], vertex(15)) < 1e-6
        sketch, angle_id = dial["featureID"], profile["constraintIDs"]["angle"]
        blank = s.apply(plan)

        def check(model, degrees, formula):
            body, = model["bodies"]
            assert body["id"] == blank["bodies"][0]["id"]
            assert math.isclose(body["volumeMM3"], 5 * (256 * math.pi - 72 * math.sqrt(3)), abs_tol=1e-5)
            solved = s.call("get_sketch", sketch=sketch, expectedDegreesOfFreedom=0)
            starts = {e["id"]: e["localMM"]["start"] for e in solved["items"] if e["id"] in profile["edgeIDs"]}
            for i, edge_id in enumerate(profile["edgeIDs"]):
                assert math.dist(starts[edge_id], vertex(degrees + i * 60)) < 1e-6
            ledger = s.call("get_sketch", sketch=sketch, list="constraints", limit=100)
            angle = next(item for item in ledger["items"] if item["id"] == angle_id)
            assert math.isclose(angle["value"], degrees) and angle.get("formula") == formula

        check(blank, 15, "clocking")
        opened = s.reopen(scratch / "Clocked socket.maccad")
        changed = s.edit("set_parameters", parameters=parameters(45))
        check(changed, 45, "clocking")
        edit = dict(type="setDimension", constraint=angle_id, field="scalar", value=300)
        ready = s.preview("edit_sketch_geometry", sketch=sketch, edits=[edit])
        check(s.apply(ready), 300, None)
        s.save()


def check_angled_rectangle(client, scratch):
    with Doc.new(client) as sess:
        bearing = lambda degrees: param("bearing", degrees, "angle")
        plate = dict(id="plate", shape="rectangle", x=3, y=-4, anchor="center", width=40, height=32, angleDegrees="bearing")
        for bad in [dict(angleDegrees=0), dict(angleDegrees=360), dict(angleDegrees="30 mm")]:
            trial = sess.edit("create_sketch_geometry", plane="XY", entities=[], profiles=[dict(plate, **bad)])
            assert sess.wait_plan(trial, "failed")["completedSteps"] == 0
        steps = [
            step("set_parameters", parameters=[bearing(30)]),
            step("create_sketch_geometry", "outline", plane="XY", entities=[], profiles=[plate]),
            step("extrude", sketch="$outline", distance=5)]
        ready = sess.steps(steps)
        sketch = ready["results"][1]["featureID"]
        outer = ready["results"][1]["profiles"]["plate"]
        assert set(outer["constraintIDs"]) == {"anchor", "width", "height", "angle"}
        blank = sess.apply(ready)
        window = dict(id="window", shape="rectangle", x=3, y=-4, width=10, height=4, angleDegrees=300)
        proposal = sess.preview("edit_sketch_geometry", sketch=sketch, edits=[dict(type="addProfile", profile=window)])
        inner = proposal["results"][0]["profiles"]["window"]
        drilled = sess.apply(proposal)

        def check(model, angle, opening):
            (body,) = model["bodies"]
            assert body["id"] == blank["bodies"][0]["id"]
            assert math.isclose(body["volumeMM3"], (40 * 32 - 10 * 4) * 5, abs_tol=1e-5)
            c, s = abs(math.cos(math.radians(angle))), abs(math.sin(math.radians(angle)))
            dx, dy = 20 * c + 16 * s, 20 * s + 16 * c
            assert_body_bounds(body, [3 - dx, -4 - dy, 0], [3 + dx, -4 + dy, 5], tolerance=1e-5)
            solved = sess.call("get_sketch", sketch=sketch, expectedDegreesOfFreedom=0)
            edges = {e["id"]: e["localMM"] for e in solved["items"] if not e["construction"]}
            assert set(edges) == set(outer["edgeIDs"] + inner["edgeIDs"])
            ledger = sess.call("get_sketch", sketch=sketch, list="constraints", limit=100)
            values = {row["id"]: row.get("value") for row in ledger["items"]}
            for profile, expected in [(outer, angle), (inner, opening)]:
                assert math.isclose(values[profile["constraintIDs"]["angle"]], expected)
            # The opening's lowerLeft anchor remains the local corner even when it is the rightmost point.
            c, s = math.cos(math.radians(opening)), math.sin(math.radians(opening))
            points = [edges[i]["start"] for i in inner["edgeIDs"]]
            for u, v in [(0, 0), (10, 0), (10, 4), (0, 4)]:
                expected = [3 + u * c - v * s, -4 + u * s + v * c]
                assert any(math.dist(p, expected) < 1e-6 for p in points), points

        check(drilled, 30, 300)
        saved = sess.reopen(scratch / "Angled rectangles.maccad")
        rotated = sess.set_params(bearing(225))
        edit = dict(type="setDimension", constraint=inner["constraintIDs"]["angle"], field="scalar", value=120)
        ready = sess.preview("edit_sketch_geometry", sketch=sketch, edits=[edit])
        check(sess.apply(ready), 225, 120)
        sess.save()


def check_angled_rounded_rectangle(client, scratch):
    with Doc.new(client) as sess:
        parameters = lambda angle, radius: [param("bearing", angle, "angle"), param("corner_size", radius)]
        centered = dict(id="centered", shape="roundedRectangle", anchor="center", x=-36, y=4,
                        width=32, height=20, radius="corner_size", angleDegrees="bearing")
        corner = dict(centered, id="corner", anchor="lowerLeft", x=36, y=-4)
        for angle, radius in [(0, 3), (360, 3), (30, 10)]:
            invalid = dict(centered, angleDegrees=angle, radius=radius)
            assert sess.preview("create_sketch_geometry", "failed", plane="XY", entities=[], profiles=[invalid])["completedSteps"] == 0
        steps = [
            step("set_parameters", parameters=parameters(30, 3)),
            step("create_sketch_geometry", "outline", plane="XY", entities=[], profiles=[centered]),
            step("edit_sketch_geometry", sketch="$outline", edits=[dict(type="addProfile", profile=corner)]),
            step("extrude", sketch="$outline", distance=5)]
        plan = sess.steps(steps)
        sketch = plan["results"][1]["featureID"]
        profiles = [plan["results"][index]["profiles"][key] for index, key in [(1, "centered"), (2, "corner")]]
        for profile in profiles:
            assert len(profile["edgeIDs"]) == 8
            assert set(profile["constraintIDs"]) == {"anchor", "width", "height", "radius", "angle"}

        def check(model, angle, radius):
            c, s = math.cos(math.radians(angle)), math.sin(math.radians(angle))
            # The corner centers span an inset rectangle. Each circular arc adds a radius at its extremum.
            dx = (16 - radius) * abs(c) + (10 - radius) * abs(s) + radius
            dy = (16 - radius) * abs(s) + (10 - radius) * abs(c) + radius
            centers = [(-36, 4), (36 + 16 * c - 10 * s, -4 + 16 * s + 10 * c)]
            bodies = sorted(model["bodies"], key=lambda b: b["minimumMM"][0])
            assert len(bodies) == 2
            for body, (x, y) in zip(bodies, centers):
                assert_body_bounds(body, [x - dx, y - dy, 0], [x + dx, y + dy, 5], tolerance=1e-5)
                assert math.isclose(body["volumeMM3"], 5 * (32 * 20 - (4 - math.pi) * radius**2), abs_tol=1e-5)
            return [b["id"] for b in bodies]

        identities = check(sess.apply(plan), 30, 3)
        saved = sess.reopen(scratch / "Angled rounded rectangles.maccad")
        updated = sess.edit("set_parameters", parameters=parameters(225, 5))
        assert check(updated, 225, 5) == identities
        solved = sess.call("get_sketch", sketch=sketch, expectedDegreesOfFreedom=0, limit=100)
        edges = {e["id"]: e for e in solved["items"] if not e["construction"]}
        assert set(edges) == set(profiles[0]["edgeIDs"] + profiles[1]["edgeIDs"])
        arcs = [e for e in edges.values() if e["type"] == "arc"]
        assert len(arcs) == 8 and all(math.isclose(e["radiusMM"], 5) for e in arcs)
        sess.save()


def check_dogbone(client, scratch):
    _check_relief_pockets(client, scratch, "dogboneRectangle")


def check_t_bone(client, scratch):
    _check_relief_pockets(client, scratch, "tBoneRectangle")


def _check_relief_pockets(client, scratch, shape):
    with Doc.new(client) as s:
        t_bone = shape == "tBoneRectangle"
        parameter = "cutter" if t_bone else "cutter_diameter"
        parameters = lambda diameter: [param(parameter, diameter)]
        left = dict(id="left", shape=shape, x=-18, y=0, anchor="center", width=24, height=16, cutterDiameter=parameter)
        right = dict(left, id="right", x=6, y=-8, anchor="lowerLeft")
        if t_bone:
            right["axis"] = "vertical"
            # Exactly two diameters leave no straight segment between the reliefs.
            invalid = [dict(height=8), dict(width=3), dict(axis="vertical", width=8), dict(axis="vertical", height=3)]
        else:
            invalid = [dict(cutterDiameter=12), dict(width=5), dict(axis="horizontal")]
        for fields in invalid + [dict(cutterDiameter=0), dict(radius=2), dict(angleDegrees=30)]:
            trial = s.edit("create_sketch_geometry", plane="XY", entities=[], profiles=[{**left, "cutterDiameter": 4, **fields}])
            assert s.wait_plan(trial, "failed")["completedSteps"] == 0
        steps = [
            step("set_parameters", parameters=parameters(4)),
            step("create_sketch", "stock", plane="XY", shape="rectangle", origin=[-40, -20], width=80, height=40),
            step("extrude", "plate", sketch="$stock", distance=10),
            step("create_sketch_geometry", "pockets", plane="XY", entities=[], profiles=[left]),
            step("edit_sketch_geometry", sketch="$pockets", edits=[dict(type="addProfile", profile=right)]),
            step("extrude", sketch="$pockets", target="$plate.bodyID", mode="cut", distance=6),
        ]
        plan = s.steps(steps)
        plate, sketch, added = plan["results"][2:5]
        profiles = [sketch["profiles"]["left"], added["profiles"]["right"]]
        if t_bone:
            assert [profile["axis"] for profile in profiles] == ["horizontal", "vertical"]
        for profile in profiles:
            assert len(profile["edgeIDs"]) == 8 and set(profile["constraintIDs"]) == {"anchor", "width", "height", "radius"}

        def check(model, radii):
            body, = model["bodies"]
            assert body["id"] == plate["bodyID"] and body["solidCount"] == 1
            # T-bones add four semicircles. Dogbones also remove four corner triangles.
            relief = 2 * math.pi if t_bone else 2 * math.pi - 4
            area = sum(24 * 16 + relief * r**2 for r in radii)
            assert math.isclose(body["volumeMM3"], 80 * 40 * 10 - 6 * area, abs_tol=1e-5)
            solved = s.call("get_sketch", sketch=sketch["featureID"], limit=100, expectedDegreesOfFreedom=0)
            edges = {e["id"]: e for e in solved["items"] if not e["construction"]}
            for profile, x, r in zip(profiles, [-18, 18], radii):
                arcs = [edges[key] for key in profile["edgeIDs"] if edges[key]["type"] == "arc"]
                assert len(arcs) == 4
                if t_bone:
                    inset_x, inset_y = (0, r) if profile["axis"] == "horizontal" else (r, 0)
                else:
                    inset_x = inset_y = r / math.sqrt(2)
                for arc in arcs:
                    assert math.isclose(arc["radiusMM"], r) and math.isclose(abs(arc["sweepDegrees"]), 180)
                    cx, cy = arc["localMM"]["center"]
                    assert math.dist([abs(cx - x), abs(cy)], [12 - inset_x, 8 - inset_y]) < 1e-6

        check(s.apply(plan), [2, 2])
        opened = s.reopen(scratch / f"{shape} pockets.maccad")
        diameter, independent = (6, 2.5) if t_bone else (8, 3)
        changed = s.edit("set_parameters", parameters=parameters(diameter))
        check(changed, [diameter / 2] * 2)
        edit = dict(type="setDimension", constraint=profiles[0]["constraintIDs"]["radius"], field="scalar", value=independent)
        ready = s.preview("edit_sketch_geometry", sketch=sketch["featureID"], edits=[edit])
        check(s.apply(ready), [independent, diameter / 2])
        s.save()


def check_arc_slot(client, scratch):
    with Doc.new(client) as s:
        def parameters(delta):
            lengths = [("hub_x", 2 + delta), ("hub_y", -1 - delta), ("track_radius", 19 + delta), ("gap", 5 + delta)]
            angles = [("bearing", 328 + 2 * delta), ("opening", 118 + 2 * delta)]
            return [dict(name=name, kind=kind, formula=formula(f"{value} {unit}"))
                    for kind, unit, values in [("length", "mm", lengths), ("angle", "deg", angles)] for name, value in values]

        slot = dict(id="track", shape="arcSlot", x=0, y=0, pathRadius=20, radius=3, startAngleDegrees=30, sweepDegrees=240)
        for bad in (dict(width=6), dict(pathRadius=3), dict(startAngleDegrees=0), dict(sweepDegrees=-90),
                    dict(sweepDegrees=360), dict(sweepDegrees=350)):
            assert s.preview("create_sketch_geometry", "failed", plane="XY", entities=[], profiles=[dict(slot, **bad)])["completedSteps"] == 0

        def extrude(steps, profile):
            steps += [
                step("create_sketch_geometry", "outline", plane="XY", entities=[], profiles=[profile]),
                step("get_sketch", sketch="$outline", expectedDegreesOfFreedom=0),
                step("extrude", sketch="$outline", distance=5)]
            return s.steps(steps)

        def check(model, radius, width, sweep):
            (body,) = model["bodies"]
            area = radius * math.radians(sweep) * width + math.pi * (width / 2)**2
            assert math.isclose(body["volumeMM3"], area * 5, abs_tol=1e-5), body
            return body

        major = extrude([], slot)
        check(major, 20, 6, 240)
        s.cancel(major)
        driven = dict(id="track", shape="arcSlot", x="hub_x", y="hub_y", pathRadius="track_radius", width="gap",
                      startAngleDegrees="bearing", sweepDegrees="opening")
        plan = extrude([step("set_parameters", parameters=parameters(0))], driven)
        outline = plan["results"][1]
        profile = outline["profiles"]["track"]
        drivers = profile["constraintIDs"]
        assert len(profile["edgeIDs"]) == 4 and set(drivers) == {"anchor", "pathRadius", "radius", "startAngle", "sweep"}
        applied = s.apply(plan)
        original = check(applied, 19, 5, 118)
        changed = s.edit("set_parameters", parameters=parameters(1))
        updated = check(changed, 20, 6, 120)
        assert updated["id"] == original["id"]
        # From 330° through +X to 90°, the two caps extend 3 mm beyond their centers.
        assert_body_bounds(updated, [0, -15, 0], [26, 21, 5], tolerance=1e-5)
        saved = s.reopen(scratch / "Arc slot.maccad")
        assert saved["bodies"] == [updated]
        ledger = s.call("get_sketch", sketch=outline["featureID"], list="constraints",
                             limit=100, expectedDegreesOfFreedom=0)
        values = {c["id"]: c.get("value") for c in ledger["items"]}
        assert values[drivers["anchor"]] == [3, -2]
        for field, expected in dict(pathRadius=20, radius=3, startAngle=330, sweep=120).items():
            assert math.isclose(values[drivers[field]], expected), values


def check_dimensioned_arc(client, scratch):
    with Doc.new(client) as s:
        def parameters(delta):
            lengths = [("hub_x", 4 + delta), ("hub_y", -3 - delta), ("guide_diameter", 40 + 2 * delta)]
            angles = [("bearing", 270 + 5 * delta), ("turn", 180 + 10 * delta)]
            return [dict(name=name, kind=kind, formula=formula(f"{value} {unit}"))
                    for kind, unit, values in [("length", "mm", lengths), ("angle", "deg", angles)] for name, value in values]

        arc = dict(id="bend", shape="arc", x=0, y=0, radius=20, startAngleDegrees=30, sweepDegrees=120)
        for bad in (dict(diameter=40), dict(startAngleDegrees=0), dict(sweepDegrees=-90), dict(sweepDegrees=360)):
            s.preview("create_sketch_geometry", "failed", plane="XY", entities=[], profiles=[dict(arc, **bad)])
        driven = dict(id="bend", shape="arc", x="hub_x", y="hub_y", diameter="guide_diameter",
                      startAngleDegrees="bearing", sweepDegrees="turn")
        guide = "$route.profiles.bend.arc"
        steps = [
            step("set_parameters", parameters=parameters(0)),
            step("create_sketch_geometry", "route", plane="XY", entities=[], profiles=[driven]),
            step("get_sketch", sketch="$route", entity=guide, expectedDegreesOfFreedom=0),
            step("create_sketch_geometry", "tube", pathNormal=dict(path="$route", segment=guide, position="start"), entities=[dict(id="rim", type="circle", center=[0, 0], radius=2)]),
            step("sweep", section="$tube", path="$route", startSegment=guide, wallThickness=0.5),
            step("create_sketch", "tab", plane="XY", shape="rectangle", origin=[-1, -1], width=2, height=2),
            step("extrude", "seed", sketch="$tab", distance=1),
            step("path_pattern", target="$seed.bodyID", sketch="$route", entity="$route.profiles.bend.edgeIDs.0", count=3, keepOrientation=True)]
        plan = s.steps(steps)
        _, route, inspection, _, tube, _, _, pattern = plan["results"]
        profile = route["profiles"]["bend"]
        assert profile["edgeIDs"] == [profile["arc"]] == tube["segments"] == pattern["segments"]
        assert set(profile["constraintIDs"]) == {"anchor", "radius", "startAngle", "sweep"}
        assert inspection["items"][0]["type"] == "arc" and not inspection["items"][0]["construction"]

        def check(result, x, y, radius, bearing, turn):
            stock = {b["id"]: b for b in result["bodies"]}
            volume = math.pi * (2**2 - 1.5**2) * radius * math.radians(turn)
            assert math.isclose(stock[tube["bodyID"]]["volumeMM3"], volume, rel_tol=1e-6)
            start, end = math.radians(bearing), math.radians(bearing + turn)
            finish = [x + radius * math.cos(end), y + radius * math.sin(end), 0]
            s.call("get_topology", body=tube["bodyID"], kind="face", expectedCount=1,
                 filter=dict(surface="plane", nearPointMM=finish, withinMM=1e-5))
            dx, dy = radius * (math.cos(end) - math.cos(start)), radius * (math.sin(end) - math.sin(start))
            assert_body_bounds(stock[pattern["copyBodyIDs"][-1]], [dx-1, dy-1, 0], [dx+1, dy+1, 1], tolerance=1e-5)

        applied = s.apply(plan)
        check(applied, 4, -3, 20, 270, 180)
        updated = s.edit("set_parameters", parameters=parameters(1))
        check(updated, 5, -4, 21, 275, 190)
        steps = [
            step("edit_sketch_geometry", "added", sketch=route["id"], edits=[dict(type="addProfile", profile=dict(arc, x=100, radius="guide_diameter / 4"))]),
            step("get_sketch", sketch=route["id"], entity="$added.profiles.bend.arc", expectedDegreesOfFreedom=0)]
        add = s.preview("preview_plan", steps=steps)
        (extra,) = add["results"][-1]["items"]
        assert extra["id"] != profile["arc"] and math.isclose(extra["radiusMM"], 10.5)
        s.apply(add)
        saved = s.reopen(scratch / "Dimensioned arc.maccad")
        check(saved, 5, -4, 21, 275, 190)


def check_shaft_profile(client, scratch):
    with Doc.new(client) as s:
        def sizes(delta):
            return [param(k, v)
                    for k, v in [("hub_x", 2 + delta), ("hub_y", -3 - delta),
                                 ("shaft_diameter", 12 + 2 * delta), ("across_flats", 8 + delta)]]

        def area(radius, offset, flats):
            cap = radius**2 * math.acos(offset / radius) - offset * math.sqrt(radius**2 - offset**2)
            return math.pi * radius**2 - flats * cap

        outer = dict(id="hub", shape="shaft", x=2, y=-3, radius=12, flatOffset=9)
        for bad in [dict(diameter=24), dict(flatOffset=0), dict(flatOffset=11.9995), dict(axis="horizontal")]:
            assert s.preview("create_sketch_geometry", "failed", plane="XY", entities=[], profiles=[dict(outer, **bad)])["completedSteps"] == 0
        steps = [
            step("set_parameters", parameters=sizes(0)),
            step("create_sketch_geometry", "outline", plane="XY", entities=[], profiles=[dict(outer, x="hub_x", y="hub_y")]),
            step("get_sketch", sketch="$outline", expectedDegreesOfFreedom=0),
            step("extrude", sketch="$outline", distance=8)]
        plan = s.steps(steps)
        sketch = plan["results"][1]["featureID"]
        blank = s.apply(plan)
        (hub,) = blank["bodies"]
        assert_body_bounds(hub, [-10, -15, 0], [14, 6, 8], tolerance=1e-5)
        assert math.isclose(hub["volumeMM3"], 8 * area(12, 9, 1), abs_tol=1e-5)
        bore = dict(id="bore", shape="shaft", x="hub_x", y="hub_y", diameter="shaft_diameter",
                    flatOffset="across_flats / 2", flat="left", doubleFlat=True)
        ready = s.preview("edit_sketch_geometry", sketch=sketch, edits=[dict(type="addProfile", profile=bore)])
        profile = ready["results"][0]["profiles"]["bore"]
        drivers = profile["constraintIDs"]
        assert len(profile["edgeIDs"]) == 4 and set(drivers) == {"anchor", "radius", "flatOffset"}
        applied = s.apply(ready)
        assert math.isclose(hub["volumeMM3"] - applied["bodies"][0]["volumeMM3"], 8 * area(6, 4, 2), abs_tol=1e-5)
        (updated,) = s.edit("set_parameters", parameters=sizes(1))["bodies"]
        assert updated["id"] == hub["id"]
        assert_body_bounds(updated, [-9, -16, 0], [15, 5, 8], tolerance=1e-5)
        assert math.isclose(hub["volumeMM3"] - updated["volumeMM3"], 8 * area(7, 4.5, 2), abs_tol=1e-5)
        saved = s.reopen(scratch / "D hub and double-D bore.maccad")
        assert saved["bodies"] == [updated]
        ledger = s.call("get_sketch", sketch=sketch, list="constraints", limit=100, expectedDegreesOfFreedom=0)
        values = {c["id"]: c.get("value") for c in ledger["items"]}
        assert values[drivers["anchor"]] == [3, -4]
        assert math.isclose(values[drivers["radius"]], 7) and math.isclose(values[drivers["flatOffset"]], 4.5)


def check_keyway(client, scratch):
    with Doc.new(client) as s:
        def dimensions(diameter, width, depth):
            sizes = [("shaft_diameter", diameter), ("key_width", width), ("seat_depth", depth)]
            return [param(k, v) for k, v in sizes]

        seat = dict(id="seat", shape="keyway", x=0, y=0, diameter=20, width=6, offset=7)
        for bad in [dict(radius=10), dict(width=20), dict(offset=0), dict(offset=9.8), dict(offset=10), dict(flat="left")]:
            assert s.preview("create_sketch_geometry", "failed", plane="XY", entities=[], profiles=[dict(seat, **bad)])["completedSteps"] == 0
        seat.update(diameter="shaft_diameter", width="key_width", offset="shaft_diameter / 2 - seat_depth")
        hub = dict(id="hub", shape="circle", x=32, y=0, radius=16)
        steps = [
            step("set_parameters", parameters=dimensions(20, 6, 3)),
            step("create_sketch_geometry", "parts", plane="XY", entities=[], profiles=[seat, hub]),
            step("extrude", sketch="$parts", distance=8)]
        plan = s.steps(steps)
        sketch = plan["results"][1]["featureID"]
        blank = s.apply(plan)
        bore = dict(id="bore", shape="keyway", x=32, y=0, radius="shaft_diameter / 2",
                    width="key_width", offset="shaft_diameter / 2 + seat_depth", side="right")
        ready = s.preview("edit_sketch_geometry", sketch=sketch, edits=[dict(type="addProfile", profile=bore)])
        profile = ready["results"][0]["profiles"]["bore"]
        drivers = profile["constraintIDs"]
        assert len(profile["edgeIDs"]) == 4 and set(drivers) == {"anchor", "radius", "width", "offset"}
        applied = s.apply(ready)

        def check_pair(model, radius, width, depth):
            shaft, hub = sorted(model["bodies"], key=lambda body: body["minimumMM"][0])
            shoulder = math.sqrt(radius**2 - (width / 2)**2)
            assert_body_bounds(shaft, [-radius, -radius, 0], [radius, shoulder, 8], tolerance=1e-5)
            # When assembled, the rectangular key fills exactly the difference between the two profiles.
            key_volume = 8 * width * 2 * depth
            assert math.isclose(shaft["volumeMM3"] + hub["volumeMM3"] + key_volume, 8 * math.pi * 16**2, abs_tol=1e-5)
            assert {b["id"] for b in model["bodies"]} == {b["id"] for b in blank["bodies"]}

        check_pair(applied, 10, 6, 3)
        saved = s.reopen(scratch / "Keyed shaft and bore.maccad")
        updated = s.edit("set_parameters", parameters=dimensions(22, 8, 3.5))
        check_pair(updated, 11, 8, 3.5)
        solved = s.call("get_sketch", sketch=sketch, expectedDegreesOfFreedom=0)
        floor = [e["localMM"] for e in solved["items"] if e["id"] in profile["edgeIDs"] and e["type"] == "line"
                 and math.isclose(e["lengthMM"], 8)]
        (flat,) = floor
        for endpoint in [flat["start"], flat["end"]]:
            assert math.isclose(endpoint[0], 46.5) and math.isclose(abs(endpoint[1]), 4)
        s.save()


def check_keyway_clocking(client, scratch):
    with Doc.new(client) as s:
        parameters = lambda degrees: [param("key_angle", degrees, "angle")]
        seat = dict(id="seat", shape="keyway", x=0, y=0, diameter=20, width=6, offset=7, angleDegrees="key_angle")
        for bad in [dict(angleDegrees=0), dict(angleDegrees=360), dict(angleDegrees="25 mm"), dict(angleDegrees=25, side="top")]:
            assert s.preview("create_sketch_geometry", "failed", plane="XY", entities=[], profiles=[dict(seat, **bad)])["completedSteps"] == 0
        hub = dict(id="hub", shape="circle", x=32, y=0, radius=16)
        bore = dict(id="bore", shape="keyway", x=32, y=0, radius=10, width=6, offset=13, angleDegrees="key_angle")
        steps = [
            step("set_parameters", parameters=parameters(25)),
            step("create_sketch_geometry", "parts", plane="XY", entities=[], profiles=[seat, hub, bore]),
            step("extrude", sketch="$parts", distance=8),
        ]
        plan = s.steps(steps)
        sketch = plan["results"][1]["featureID"]
        profiles = plan["results"][1]["profiles"]
        blank = s.apply(plan)

        def check(model, seat_angle, bore_angle):
            assert len(model["bodies"]) == 2
            assert {b["id"] for b in model["bodies"]} == {b["id"] for b in blank["bodies"]}
            solved = s.call("get_sketch", sketch=sketch, expectedDegreesOfFreedom=0)
            curves = {item["id"]: item for item in solved["items"]}
            for shape, degrees in [(seat, seat_angle), (bore, bore_angle)]:
                profile = profiles[shape["id"]]
                assert set(profile["constraintIDs"]) == {"anchor", "radius", "width", "offset", "angle"}
                flat = curves[profile["edgeIDs"][1]]
                assert math.isclose(flat["lengthMM"], shape["width"], abs_tol=1e-6)
                points = flat["localMM"]
                midpoint = [(a + b) / 2 for a, b in zip(points["start"], points["end"])]
                angle = math.radians(degrees)
                target = [shape["x"] + shape["offset"] * math.cos(angle), shape["y"] + shape["offset"] * math.sin(angle)]
                assert math.dist(midpoint, target) < 1e-6, (midpoint, target)

        check(blank, 25, 25)
        opened = s.reopen(scratch / "Angled keyways.maccad")
        changed = s.edit("set_parameters", parameters=parameters(115))
        check(changed, 115, 115)
        edit = dict(type="setDimension", constraint=profiles["bore"]["constraintIDs"]["angle"], field="scalar", value=295)
        ready = s.preview("edit_sketch_geometry", sketch=sketch, edits=[edit])
        check(s.apply(ready), 115, 295)
        s.save()


def keyhole_area(radius, width, span):
    # Head disk minus the intercepted segment, plus straight neck and half-round cap.
    h = width / 2
    shoulder = math.sqrt(radius**2 - h**2)
    segment = radius**2 * math.asin(h / radius) - h * shoulder
    return math.pi * radius**2 - segment + width * (span - shoulder) + math.pi * h**2 / 2


def check_keyhole(client, scratch):
    with Doc.new(client) as s:
        def parameters(delta):
            sizes = dict(head_x=-12-delta, head_y=-5+delta, head_dia=10+2*delta, neck=4+delta, slide=12+delta)
            return [param(k, v) for k, v in sizes.items()]

        mount = dict(id="mount", shape="keyhole", x=-12, y=-5, diameter=10, width=4, centerDistance=12)
        for bad in [dict(radius=5), dict(width=10), dict(centerDistance=5), dict(axis="horizontal")]:
            s.preview("create_sketch_geometry", "failed", plane="XY", entities=[], profiles=[dict(mount, **bad)])
        plate = dict(id="panel", shape="rectangle", anchor="center", x=0, y=0, width=60, height=40)
        mount.update(x="head_x", y="head_y", diameter="head_dia", width="neck", centerDistance="slide")
        across = dict(id="across", shape="keyhole", x=8, y=0, radius=5, width=4, centerDistance=12, side="right")
        steps = [
            step("set_parameters", parameters=parameters(0)),
            step("create_sketch_geometry", "outline", plane="XY", entities=[], profiles=[plate, mount]),
            step("edit_sketch_geometry", sketch="$outline", edits=[dict(type="addProfile", profile=across)]),
            step("extrude", sketch="$outline", distance=3)]
        plan = s.steps(steps)
        _, outline, addition, _ = plan["results"]
        first, second = outline["profiles"]["mount"], addition["profiles"]["across"]
        for profile in [first, second]:
            assert set(profile["constraintIDs"]) == {"anchor", "radius", "width", "centerDistance"}
            assert len(profile["edgeIDs"]) == 4 and len(profile["constructionIDs"]) == 2
        applied = s.apply(plan)
        (body,) = applied["bodies"]
        assert math.isclose(body["volumeMM3"], 3 * (60 * 40 - 2 * keyhole_area(5, 4, 12)), abs_tol=1e-5)
        edit = dict(type="setDimension", constraint=second["constraintIDs"]["centerDistance"], field="scalar", value=14)
        ready = s.preview("edit_sketch_geometry", sketch=outline["featureID"], edits=[edit])
        (longer,) = s.apply(ready)["bodies"]
        assert math.isclose(body["volumeMM3"] - longer["volumeMM3"], 2 * 4 * 3, abs_tol=1e-5)
        saved = s.reopen(scratch / "Keyhole panel.maccad")
        (changed,) = s.edit("set_parameters", parameters=parameters(1))["bodies"]
        assert changed["id"] == body["id"]
        assert math.isclose(changed["volumeMM3"], 3 * (60 * 40 - keyhole_area(6, 5, 13) - keyhole_area(5, 4, 14)), abs_tol=1e-5)
        solved = s.call("get_sketch", sketch=outline["featureID"], expectedDegreesOfFreedom=0, limit=100)
        curves = {item["id"]: item for item in solved["items"]}
        for profile, center, end in [(first, [-13, -4], [-13, 9]), (second, [8, 0], [22, 0])]:
            _, cap, _, head = (curves[key] for key in profile["edgeIDs"])
            assert math.dist(head["localMM"]["center"], center) < 1e-6
            assert math.dist(cap["localMM"]["center"], end) < 1e-6
            assert all(curves[key]["construction"] for key in profile["constructionIDs"])
        s.save()


def check_belt_path(client, scratch):
    with Doc.new(client) as s:
        def dimensions(delta):
            sizes = dict(drive_x=-delta, drive_y=delta, driver=18+delta, follower=10+2*delta, spacing=60+4*delta)
            return [param(k, v) for k, v in sizes.items()]

        belt = dict(id="drive", shape="belt", x=0, y=0, firstRadius=18, secondRadius=10, centerDistance=60)
        for bad in [dict(centerDistance=28), dict(secondRadius=0), dict(width=2)]:
            s.preview("create_sketch_geometry", "failed", plane="XY", entities=[], profiles=[dict(belt, **bad)])
        belt.update(x="drive_x", y="drive_y", firstRadius="driver", secondRadius="follower", centerDistance="spacing")
        steps = [
            step("set_parameters", parameters=dimensions(0)),
            step("create_sketch_geometry", "path", plane="XY", entities=[], profiles=[belt]),
            step("extrude", sketch="$path", distance=6, thinWallPlacement="outside", thinWallThickness=2)]
        plan = s.steps(steps)
        sketch = plan["results"][1]["featureID"]
        profile = plan["results"][1]["profiles"]["drive"]
        ids = profile["constraintIDs"]
        assert set(ids) == {"anchor", "firstRadius", "secondRadius", "centerDistance"}
        assert len(profile["edgeIDs"]) == 4 and len(profile["constructionIDs"]) == 1

        def check(model, x, y, first, second, spacing):
            angle = math.asin((first - second) / spacing)
            length = 2 * spacing * math.cos(angle) + first * (math.pi + 2*angle) + second * (math.pi - 2*angle)
            solved = s.call("get_sketch", sketch=sketch, expectedDegreesOfFreedom=0)
            curves = {item["id"]: item for item in solved["items"]}
            edges = [curves[key] for key in profile["edgeIDs"]]
            assert math.isclose(sum(e["lengthMM"] for e in edges), length, abs_tol=1e-6)
            assert math.dist(edges[3]["localMM"]["center"], [x, y]) < 1e-6
            assert math.dist(edges[1]["localMM"]["center"], [x + spacing, y]) < 1e-6
            (body,) = model["bodies"]
            height = max(first, second) + 2
            assert_body_bounds(body, [x - first - 2, y - height, 0], [x + spacing + second + 2, y + height, 6], tolerance=1e-5)
            # Offsetting the convex contact path by t adds area tL + πt².
            assert math.isclose(body["volumeMM3"], 6 * (2 * length + 4 * math.pi), abs_tol=1e-5)
            return length

        applied = s.apply(plan)
        assert math.isclose(profile["pathLengthMM"], check(applied, 0, 0, 18, 10, 60))
        saved = s.reopen(scratch / "Belt drive.maccad")
        changed = s.edit("set_parameters", parameters=dimensions(1))
        check(changed, -1, 1, 19, 12, 64)
        edit = dict(type="setDimension", constraint=ids["secondRadius"], field="scalar", value=19)
        _, equal = s.run("edit_sketch_geometry", sketch=sketch, edits=[edit])
        check(equal, -1, 1, 19, 19, 64)
        assert equal["bodies"][0]["id"] == applied["bodies"][0]["id"]
        s.save()


def check_splined_shaft(client, scratch):
    with Doc.new(client) as s:
        def dimensions(delta):
            sizes = [("drive_x", delta), ("drive_y", -delta), ("root_size", 12 + delta),
                     ("tip_size", 15 + delta), ("tooth_width", 4 + delta)]
            return [param(k, v) for k, v in sizes]

        drive = dict(id="drive", shape="splinedShaft", teeth=8, x=0, y=0, rootRadius=12, tipRadius=15, width=4)
        for bad in [dict(width=10), dict(tipRadius=12), dict(width=0), dict(radius=15)]:
            assert s.preview("create_sketch_geometry", "failed", plane="XY", entities=[], profiles=[dict(drive, **bad)])["completedSteps"] == 0
        drive.update(x="drive_x", y="drive_y", rootRadius="root_size", tipRadius="tip_size", width="tooth_width")
        steps = [
            step("set_parameters", parameters=dimensions(0)),
            step("create_sketch_geometry", "outline", plane="XY", entities=[], profiles=[drive]),
            step("extrude", sketch="$outline", distance=8)]
        ready = s.steps(steps)
        sketch = ready["results"][1]["featureID"]
        profile = ready["results"][1]["profiles"]["drive"]
        drivers = profile["constraintIDs"]
        assert profile["teeth"] == 8 and len(profile["edgeIDs"]) == 32
        assert set(drivers) == {"anchor", "rootRadius", "tipRadius", "width"}

        def check(model, root, tip, width, shift):
            (body,) = model["bodies"]
            assert_body_bounds(body, [shift - tip, -shift - tip, 0], [shift + tip, -shift + tip, 8], tolerance=1e-5)

            # Each tooth adds the area between two circular arcs over the same straight flank spacing.
            def strip(radius):
                half = width / 2
                return half * math.sqrt(radius**2 - half**2) + radius**2 * math.asin(half / radius)

            area = math.pi * root**2 + 8 * (strip(tip) - strip(root))
            assert math.isclose(body["volumeMM3"], 8 * area, abs_tol=1e-5), body
            return body["id"]

        identity = check(s.apply(ready), 12, 15, 4, 0)
        saved = s.reopen(scratch / "Splined shaft.maccad")
        updated = s.edit("set_parameters", parameters=dimensions(1))
        assert check(updated, 13, 16, 5, 1) == identity
        edit = dict(type="setDimension", constraint=drivers["width"], field="scalar", value=6)
        proposal = s.preview("edit_sketch_geometry", sketch=sketch, edits=[edit])
        assert check(s.apply(proposal), 13, 16, 6, 1) == identity
        solved = s.call("get_sketch", sketch=sketch, limit=100, expectedDegreesOfFreedom=0)
        assert {e["id"] for e in solved["items"] if not e["construction"]} == set(profile["edgeIDs"])
        s.save()


def check_spline_clocking(client, scratch):
    with Doc.new(client) as s:
        parameters = lambda angle: [param("clocking", angle, "angle")]
        drive = dict(id="drive", shape="splinedShaft", x=0, y=0, rootRadius=12, tipRadius=15, width=4, teeth=8,
                     angleDegrees="clocking")
        for invalid in (0, 360, "12 mm"):
            assert s.preview("create_sketch_geometry", "failed", plane="XY", entities=[], profiles=[dict(drive, angleDegrees=invalid)])["completedSteps"] == 0
        rim = dict(id="rim", shape="circle", x=0, y=0, radius=20)
        steps = [
            step("set_parameters", parameters=parameters(12)),
            step("create_sketch_geometry", "shaft", plane="XY", entities=[], profiles=[drive]),
            step("extrude", sketch="$shaft", distance=8),
            step("create_sketch_geometry", "socket", plane="XY", entities=[], profiles=[rim, drive]),
            step("extrude", sketch="$socket", distance=8),
        ]
        plan = s.steps(steps)
        shaft, socket = plan["results"][1::2]
        body_ids = {result["bodyID"] for result in plan["results"][2::2]}

        def check(model, shaft_angle, socket_angle):
            assert {body["id"] for body in model["bodies"]} == body_ids
            volume = sum(body["volumeMM3"] for body in model["bodies"])
            assert math.isclose(volume, math.pi * 20**2 * 8, abs_tol=1e-5)
            for sketch, angle in [(shaft, shaft_angle), (socket, socket_angle)]:
                profile = sketch["profiles"]["drive"]
                assert set(profile["constraintIDs"]) == {"anchor", "rootRadius", "tipRadius", "width", "angle"}
                solved = s.call("get_sketch", sketch=sketch["featureID"], limit=100, expectedDegreesOfFreedom=0)
                curves = {curve["id"]: curve for curve in solved["items"]}
                tips = profile["edgeIDs"][1::4]
                assert len(tips) == 8
                for index, tip in enumerate(tips):
                    arc = curves[tip]
                    actual = arc["startAngleDegrees"] + arc["sweepDegrees"] / 2
                    expected = angle + 45 * index
                    assert abs((actual - expected + 180) % 360 - 180) < 1e-5, (actual, expected)

        check(s.apply(plan), 12, 12)
        opened = s.reopen(scratch / "Indexed coupling.maccad")
        edited = s.edit("set_parameters", parameters=parameters(32))
        check(edited, 32, 32)
        # Move just the shaft's first tooth back one pitch through the zero crossing.
        angle_id = shaft["profiles"]["drive"]["constraintIDs"]["angle"]
        edit = dict(type="setDimension", constraint=angle_id, field="scalar", value=347)
        ready = s.preview("edit_sketch_geometry", sketch=shaft["featureID"], edits=[edit])
        check(s.apply(ready), 347, 32)
        s.save()


def check_resize_rectangle(client, scratch):
    with Doc.new(client) as s:
        start = s.preview("preview_plan", steps=[
            step("create_sketch", "blank", plane="XY", shape="rectangle", width=32, height=24, origin=[-10, 7]),
            step("extrude", sketch="$blank", distance=4)])
        sketch = start["results"][0]["featureID"]
        body = s.apply(start)["bodies"][0]
        original = s.model()
        outline = s.call("get_sketch", sketch=sketch)
        edges = {e["id"] for e in outline["items"]}
        lengths = {r["id"] for r in s.call("get_sketch", sketch=sketch, list="constraints")["items"] if r["type"] == "length"}
        resize = dict(type="resizeRectangle", widthMM=60, heightMM=40)
        for bad in (dict(resize, widthMM=0), dict(resize, entity=sketch), dict(resize, widthMM=32, heightMM=24)):
            s.preview("edit_sketch_geometry", "failed", sketch=sketch, edits=[bad])
        s.preview("edit_sketch_geometry", "failed", sketch=sketch, edits=[resize, resize])
        trial = s.preview("edit_sketch_geometry", sketch=sketch, edits=[resize])
        report = trial["results"][0]["rectangleResize"]
        assert report["beforeMM"] == [32, 24] and report["afterMM"] == [60, 40]
        assert set(report["changedLengthIDs"]) == lengths and set(report["edgeIDs"]) == edges
        s.cancel(trial)
        assert s.model() == original
        ready = s.preview("edit_sketch_geometry", sketch=sketch, edits=[dict(resize, entity=next(iter(edges)))])
        result = s.apply(ready)["bodies"][0]
        assert result["id"] == body["id"] and math.isclose(result["volumeMM3"], 9600)
        assert math.dist(result["minimumMM"], [-10, 7, 0]) < 1e-5 and math.dist(result["maximumMM"], [50, 47, 4]) < 1e-5
        assert s.undo()["bodies"] == [body]
        assert s.redo()["bodies"] == [result]
        width = next(r["id"] for r in s.call("get_sketch", sketch=sketch, list="constraints")["items"] if r.get("value") == 60)
        s.run("preview_plan", steps=[
            step("set_parameters", parameters=[param("stock", "60 mm")]),
            step("edit_sketch_geometry", sketch=sketch, edits=[
                dict(type="setDimension", constraint=width, field="scalar", formula="stock")])])
        bound = s.model()
        s.preview("edit_sketch_geometry", "failed", sketch=sketch, edits=[dict(resize, widthMM=64)])
        assert s.model() == bound
        s.save(scratch / "Resized plate.maccad")


def check_sketch_copy(client, scratch):
    with Doc.new(client) as s:
        params = lambda x, r: [param(k, value) for k, value in [("station", x), ("core_r", r)]]
        profile = dict(plane="XY", entities=[dict(id="bore", type="circle", center=[8, 0], radius=2)], constraints=[
            dict(id="position", type="fixPoint", references=[dict(entity="bore", role="center")],
                 value=[8, 0], xFormula="station"),
            dict(id="size", type="radius", references=[dict(entity="bore", role="entity")], value=2, formula="core_r")])
        operations = [
            step("set_parameters", parameters=params(8, 2)),
            step("create_sketch_geometry", "source", **dict(profile, plane="XZ")),
            step("create_sketch", "plate", plane="XY", shape="rectangle", width=40, height=20),
            step("edit_sketch_geometry", sketch="$plate", edits=[
                dict(type="copyGeometry", sourceSketch="$source", entities=["$source.entityIDs.bore"], translationMM=[0, 10])]),
            step("extrude", sketch="$plate", distance=4)]
        plan = s.steps(operations)
        source, target, copy = plan["results"][1]["entityIDs"]["bore"], plan["results"][2]["featureID"], plan["results"][3]["copy"]
        first = copy["entityIDs"][source]
        assert source != first and len(copy["constraintIDs"]) == 2 and copy["formulaCount"] == 2
        assert copy["omittedConstraints"] == 0 and copy["detachedProjections"] == 0

        def check(model, count, r):
            body, = model["bodies"]
            assert math.isclose(body["volumeMM3"], 4 * (800 - count * math.pi * r**2), abs_tol=1e-5)

        check(s.apply(plan), 1, 2)
        before = s.model()
        duplicate = dict(type="copyGeometry", entities=[first], translationMM=[20, 0])
        for bad in [dict(duplicate, entities=[first, first]), dict(duplicate, translationMM=[0, 0]),
                    dict(duplicate, entities=[source]), dict(duplicate, sourceSketch=first)]:
            s.preview("edit_sketch_geometry", "failed", sketch=target, edits=[bad])
        assert s.model() == before
        ready = s.preview("edit_sketch_geometry", sketch=target, edits=[duplicate])
        second = ready["results"][0]["copy"]["entityIDs"][first]
        assert second not in {source, first}
        check(ready, 2, 2)
        live = s.model()
        assert live["manifest"] == before["manifest"] and live["document"]["bodies"] == before["document"]["bodies"]
        s.apply(ready)
        check(s.undo(), 1, 2)
        check(s.redo(), 2, 2)
        check(s.edit("set_parameters", parameters=params(10, 3)), 2, 3)
        path = scratch / "Transferred bores.maccad"
        reopened = s.reopen(path)
        check(reopened, 2, 3)
        curves = [item for item in s.call("get_sketch", sketch=target)["items"] if "radiusMM" in item]
        assert len(curves) == 2 and all(math.isclose(item["radiusMM"], 3) for item in curves)
        centers = sorted(item["localMM"]["center"] for item in curves)
        assert math.dist(centers[0], [10, 10]) < 1e-8 and math.dist(centers[1], [30, 10]) < 1e-8


def check_group_clearances(client, scratch):
    with Doc.new(client) as s:
        steps = []
        for alias, x in zip("abcd", [0, 12, -10, 8]):
            steps += [step("create_sketch", "sk" + alias, plane="XY", shape="rectangle", width=10, height=8, origin=[x, 0]),
                      step("extrude", alias, sketch="$sk" + alias, distance=6)]
        check = "maccad_check_clearances"
        steps.append(dict(command=check, arguments=dict(bodyIDs=["$a.bodyID"],
                          againstBodyIDs=["$b.bodyID", "$c.bodyID", "$d.bodyID"], minimumClearanceMM=2.5)))
        plan = s.steps(steps)
        report = plan["results"][-1]
        assert report["pairCount"] == report["issueCount"] == 3 and not report["passed"]
        assert report["minimumDistanceMM"] == 0
        assert [item["status"] for item in report["items"]] == ["overlap", "contact", "belowMinimum"]
        overlap, touch, gap = report["items"]
        assert math.isclose(overlap["overlapMM3"], 96) and "firstPointMM" not in overlap
        assert touch["overlapMM3"] == touch["distanceMM"] == 0
        assert gap["distanceMM"] == 2 and math.dist(gap["firstPointMM"], gap["secondPointMM"]) == 2
        a, b, c, d = [result["bodyID"] for result in plan["results"][1:8:2]]
        guard = [dict(name="No clashes", assembly={})]
        trial = s.edit("check_assembly", planId=plan["planId"], limit=1)
        assert trial["complete"] and not trial["passed"] and trial["scopePairCount"] == 6
        assert trial["overlapCount"] == 2 and trial["truncated"] and len(trial["overlaps"]) == 1
        assert math.isclose(trial["overlaps"][0]["volumeMM3"], 288)
        assert set(trial["overlaps"][0]["inspection"]["bodyIDs"]) == {b, d}
        s.call("apply_plan", planId=plan["planId"], requirements=guard, error=True)
        assert not s.manifest()["bodies"]
        scoped = s.edit("check_assembly", planId=plan["planId"], bodyIDs=[c])
        assert scoped["passed"] and scoped["scopePairCount"] == 3  # contact with a is permitted
        s.apply(plan)
        initial = s.model()
        pairs = s.edit("check_clearances", bodyIDs=[a, b, c, d])
        assert pairs["pairCount"] == len({frozenset([r["bodyID"], r["otherBodyID"]]) for r in pairs["items"]}) == 6
        assert pairs["issueCount"] == 3
        for other, expected in [(c, "contact"), (d, "overlap")]:
            detail = s.edit("inspect_clearance", bodyIDs=[a, other])
            assert detail["status"] == expected and detail["distanceMM"] == 0
            assert ("firstPointMM" in detail) == (expected == "contact")
            if expected == "contact":
                assert detail["imageUnavailable"]
            else:
                assert detail["imageKind"] == "interference" and math.isclose(detail["overlapMM3"], 96)
        hidden = s.preview("preview_plan", steps=[step("set_body", body=d, visible=False)])
        found = s.edit("check_assembly", planId=hidden["planId"], bodyIDs=[b])
        assert found["overlapCount"] == 1 and sum(found["overlaps"][0]["hidden"]) == 1
        hit = s.edit("inspect_pull", planId=hidden["planId"], bodyID=c, direction="+x", setAsideBodyIDs=[a, d])
        assert hit["localized"] and hit["blockedBy"] == [b]
        assert hit["clearThroughMM"] <= 12 <= hit["hitByMM"] <= hit["clearThroughMM"] + 0.01
        sample = s.edit("inspect_clearance", planId=hidden["planId"], **hit["inspection"])
        assert math.isclose(sample["distanceMM"], 12 - hit["illustratedTravelMM"])
        s.edit("inspect_pull", planId=hidden["planId"], bodyID=c, direction="+x", setAsideBodyIDs=[c], error=True)
        trial = s.edit("plan_removal", planId=hidden["planId"], bodyIDs=[c], directions=["+x"])
        assert trial["status"] == "blocked" and not trial["steps"]
        assert set(trial["initialPaths"][0]["directions"][0]["blockedBy"]) == {a, b, d}
        assert [item["bodyID"] for item in trial["obstacles"] if item["hidden"]] == [d]
        clear = s.edit("plan_removal", planId=hidden["planId"], bodyIDs=[c], directions=["-x"], offsetMM=1)
        assert clear["passed"] and clear["steps"][0]["translationMM"] == [-11, 0, 0]
        auto = s.edit("plan_removal", planId=hidden["planId"], bodyIDs=[c], directions=["+x"], discoverUpTo=2)
        assert auto["status"] == "blocked" and not auto["searchLimited"]
        s.edit("plan_removal", planId=hidden["planId"], bodyIDs=[c], discoverUpTo=2, removableBodyIDs=[a], error=True)
        s.edit("plan_removal", planId=hidden["planId"], bodyIDs=[c], fixedBodyIDs=[b], error=True)
        access = [dict(name="Right exit", removal=dict(bodyIDs=[c], directions=["+x"]))]
        failed = s.edit("verify_design", planId=hidden["planId"], requirements=access, includeSamples=False)
        assert failed["failed"] == ["Right exit"] and failed["results"][0]["removal"]["status"] == "blocked"
        s.call("apply_plan", planId=hidden["planId"], requirements=access, error=True)
        assert s.manifest() == initial["manifest"]
        s.edit("plan_removal", planId=hidden["planId"], bodyIDs=[c], removableBodyIDs=[c], error=True)
        s.edit("plan_removal", planId=hidden["planId"], bodyIDs=[str(uuid4())], error=True)
        s.cancel(hidden)
        s.edit("check_assembly", bodyIDs=[str(uuid4())], error=True)
        s.edit("check_assembly", motorFraction=.5, error=True)
        assert s.edit("check_clearances", bodyIDs=[a, b], minimumClearanceMM=2, requireClear=True)["passed"]
        s.call("check_clearances", revision=0, bodyIDs=[a, b], error=True)
        for bad in [dict(bodyIDs=[a]), dict(bodyIDs=[a, a]), dict(bodyIDs=[a, b], againstBodyIDs=[b]),
                    dict(bodyIDs=[a, b], minimumClearanceMM=-1), dict(bodyIDs=[c, a], requireClear=True)]:
            s.edit("check_clearances", error=True, **bad)

        def move(x, status):
            return s.preview("preview_plan", status, steps=[
                step("move_body", body=b, translationMM=[x, 0, 0]),
                dict(command=check, arguments=dict(bodyIDs=[a, b], minimumClearanceMM=1.5, requireClear=True))])

        failure = move(-1, "failed")
        assert failure["completedSteps"] == 1 and "belowMinimum" in failure["message"], failure
        assert s.manifest() == initial["manifest"]
        moved = move(1, "ready")
        assert moved["results"][-1]["minimumDistanceMM"] == 3
        s.apply(moved)
        assert s.edit("check_clearances", bodyIDs=[a, b])["minimumDistanceMM"] == 3
        s.undo()
        assert s.edit("check_clearances", bodyIDs=[a, b])["minimumDistanceMM"] == 2
        saved = lambda action, **kwargs: s.edit("set_requirements", action=action, **kwargs)
        assert not s.call("get_requirements")["requirements"]
        s.edit("verify_design", requirements="saved", error=True)
        recorded = saved("replace", requirements=guard)
        assert recorded["failed"] == ["No clashes"] and not recorded["passed"]
        assert s.call("get_requirements") == dict(revision=recorded["revision"], requirements=guard)
        assert saved("replace", requirements=guard)["revision"] == recorded["revision"]
        assert not s.edit("verify_design", requirements="saved")["passed"]
        saved("clear")
        assert not s.call("get_requirements")["requirements"]
        s.undo()
        assert s.call("get_requirements")["requirements"] == guard
        s.save(scratch / "Group fit.maccad")


def check_punch_grids(client, scratch):
    with Doc.new(client) as s:
        parameters = lambda span: [param("span", span)]
        s.edit("set_parameters", parameters=parameters(12))
        seed = dict(kind="window", run=2, along=7, across=8, diameter=2, windowLength=8, windowWidth=6,
                    grid=dict(columns=2, rows=3, alongPitch="span", acrossPitch="span + 2 mm", rowOffset="span / 2"))
        single = dict(run=1, along=7, across=8, diameter=5)
        stock = dict(width=60, thickness=2, insideRadius=2, kFactor=0.5, runs=[14, 46], bendDegrees=[90])
        made = s.edit("sheet_metal", punches=[seed, single], **stock)
        feature = made["feature"]["id"]
        table = lambda: s.call("get_sheet_metal", featureID=feature)["punches"]

        def change(patch, status="ready"):
            plan = s.preview("edit_sheet_metal", status, featureID=feature, punchEdits=[patch])
            if status == "ready":
                s.apply(plan)

        openings = table()
        assert len(openings) == 7 and "seedID" not in openings[-1]
        assert [p["along"] for p in openings[:-1]] == [7, 19, 13, 25, 7, 19]
        key = openings[0]["id"]
        assert all(row["seedID"] == key for row in openings[:-1])
        ref = dict(action="update", id=key)
        change(dict(ref, id=openings[1]["id"], diameter=3), "failed")
        for bad in [[1], [7], [3, 3]]:
            change(dict(ref, skip=bad), "failed")
        change(dict(ref, skip=[6, 2, 5]))
        active = table()
        assert active[0]["skip"] == [2, 5, 6]
        assert active[1:] == [openings[2], openings[3], openings[-1]]
        change(dict(ref, skip=[]))
        for bad in [dict(columns=2, rows=1, alongPitch=7), dict(columns=12, rows=7, alongPitch=12, acrossPitch=14),
                    dict(columns=1, rows=2, acrossPitch=12, rowOffset=-4), dict(columns=2, rows=1, alongPitch=12, rowOffset=3),
                    dict(columns=2, rows=2, alongPitch=12), dict(columns=2, rows=1, alongPitch=40)]:
            change(dict(ref, grid=bad), "failed")
        assert table() == openings
        base_grid = dict(columns=2, rows=3, alongPitch="span", acrossPitch=14, rowOffset=6)
        change(dict(ref, grid=dict(base_grid, angleDegrees=90)), "failed")
        change(dict(ref, along=37, across=8, grid=dict(base_grid, angleDegrees=90)))
        turned = table()
        assert [p["id"] for p in turned] == [p["id"] for p in openings]
        assert turned[0]["grid"]["angleDegrees"] == 90
        for p, x, y in zip(turned[:-1], [37, 37, 23, 23, 9, 9], [8, 20, 14, 26, 8, 20]):
            assert math.isclose(p["along"], x) and math.isclose(p["across"], y)
        s.undo()
        assert table() == openings
        change(dict(ref, along=37, across=48,
                    grid=dict(columns=2, rows=3, alongPitch="-span", acrossPitch="-span - 2 mm", rowOffset="-span / 2")))
        reverse = table()
        assert [p["id"] for p in reverse] == [p["id"] for p in openings]
        assert [p["along"] for p in reverse[:-1]] == [37, 25, 31, 19, 37, 25]
        assert [p["across"] for p in reverse[:-1]] == [48, 48, 34, 34, 20, 20]
        s.undo()
        assert table() == openings
        change(dict(ref, diameter=3))
        s.edit("set_parameters", parameters=parameters(14))
        updated = table()
        assert updated[0]["grid"] == dict(columns=2, rows=3, alongPitch=14, acrossPitch=16, rowOffset=7)
        assert [p["along"] for p in updated[:-1]] == [7, 21, 14, 28, 7, 21]
        assert [row["id"] for row in updated] == [row["id"] for row in openings]
        assert updated[5]["along"] == 21 and updated[5]["across"] == 40
        change(dict(ref, grid=dict(columns=3, rows=2, alongPitch="span", acrossPitch=19)))
        assert "punchRowOffset" not in json.dumps(s.manifest())
        assert table()[4]["along"] == 21
        assert table()[4]["id"] == updated[3]["id"] and table()[4]["column"] == 2 and table()[4]["row"] == 2
        change(dict(ref, grid=dict(columns=1, rows=1)))
        assert len(table()) == 2 and table()[0]["id"] == key and "grid" not in table()[0]
        assert "punchAlongPitch" not in json.dumps(s.manifest())
        change(dict(action="add", run=1, along=7, across=20, diameter=4, grid=dict(columns=1, rows=3, acrossPitch="span")))
        assert len(table()) == 5
        change(dict(action="remove", id=table()[-1]["seedID"]))
        assert len(table()) == 2 and "punchAcrossPitch" not in json.dumps(s.manifest())
        circle = dict(count=4, centerAlong="span + 1 mm", centerAcross="span + 2 mm")
        change(dict(ref, ring=circle, grid=dict(columns=1, rows=1)), "failed")
        change(dict(ref, ring=dict(circle, count=1)), "failed")
        change(dict(ref, ring=circle))
        ring = table()
        assert [item["instance"] for item in ring[:4]] == [1, 2, 3, 4] and "instance" not in ring[4]
        assert ring[0]["ring"] == dict(count=4, centerAlong=15, centerAcross=16)
        assert [item["seedID"] for item in ring[:4]] == [key] * 4
        assert math.isclose(ring[2]["along"], 23) and math.isclose(ring[2]["across"], 24)
        change(dict(ref, skip=[2, 4]))
        assert table()[1:] == [ring[2], ring[-1]]
        change(dict(ref, ring=circle))
        assert table() == ring
        s.edit("set_parameters", parameters=parameters(13))
        assert math.isclose(table()[2]["along"], 21) and math.isclose(table()[2]["across"], 22)
        assert [item["id"] for item in table()] == [item["id"] for item in ring]
        for bad in [0, 361, -361, "span", "0 deg"]:
            change(dict(ref, ring=dict(circle, sweepDegrees=bad)), "failed")
        def sweep(degrees):
            s.edit("set_parameters", parameters=parameters(13) + [param("travel", degrees, "angle")])
        sweep(180)
        change(dict(ref, ring=dict(circle, count=3, sweepDegrees="travel", rotateCopies=True)))
        for angle, xy in [(180, (21, 8)), (-180, (7, 22))]:
            if angle < 0:
                sweep(angle)
            arc = table()
            assert math.isclose(arc[0]["ring"]["sweepDegrees"], angle)
            assert arc[0]["ring"]["rotateCopies"] is True
            assert math.isclose(arc[1]["rotationDegrees"], angle / 2)
            assert math.isclose(arc[2]["rotationDegrees"], angle)
            assert [item["id"] for item in arc[:3]] == [item["id"] for item in ring[:3]]
            assert math.dist((arc[1]["along"], arc[1]["across"]), xy) < 1e-7
            assert math.dist((arc[2]["along"], arc[2]["across"]), (21, 22)) < 1e-7
        for turn in (361, "span", -361):
            change(dict(ref, rotationDegrees=turn), "failed")
        change(dict(ref, rotationDegrees="travel / 6"))
        arc = table()
        assert all(math.isclose(row["rotationDegrees"], -30 - 90*i) for i, row in enumerate(arc[:3]))
        target = scratch / "angled-openings.csv"
        receipt = s.edit("export_punch_csv", featureID=feature, path=str(target))
        rows = list(csv.DictReader(target.read_text().splitlines()))
        assert receipt["punchCount"] == len(rows) == len(arc) == 4
        for n, (row, punch) in enumerate(zip(rows, arc), 1):
            assert int(row["Punch"]) == n and row["Shape"] == punch["kind"] and row["PunchID"] == punch["id"]
            assert math.dist([float(row[k]) for k in ("FlatX_mm", "FlatY_mm")], punch["flatCenter"]) < 1e-8
            if punch["kind"] == "round":
                assert not row["Axis_deg"] and not row["Turn_deg"]
            else:
                assert math.isclose(float(row["Axis_deg"]), punch["rotationDegrees"])
                assert float(row["Length_mm"]) == 8 and float(row["Width_mm"]) == 6
        original = target.read_bytes()
        s.edit("export_punch_csv", featureID=feature, path=str(target), error=True)
        assert target.read_bytes() == original
        change(dict(ref, grid=dict(columns=2, rows=1, alongPitch=12)))
        assert all(math.isclose(row["rotationDegrees"], -30) for row in table()[:2])
        sweep(90)
        assert all(math.isclose(row["rotationDegrees"], 15) for row in table()[:2])
        manifest = json.dumps(s.manifest())
        assert "punchCenter" not in manifest and "punchSweep" not in manifest
        assert table()[0]["id"] == key and len(table()) == 3
        s.reopen(scratch / "Grid edits.maccad")
        assert math.isclose(table()[1]["rotationDegrees"], 15)
        change(dict(ref, kind="round"))
        assert "punchRotation" not in json.dumps(s.manifest())
        assert "rotationDegrees" not in table()[0]
        change(dict(ref, rotationDegrees=10), "failed")
        s.save()


def check_sheet_keyholes(client, scratch):
    with Doc.new(client) as s:
        parameters = lambda span: [param("slide", span)]
        stock = dict(width=80, thickness=2, insideRadius=2, kFactor=0.5, runs=[120, 12], bendDegrees=[90])
        opening = dict(kind="keyhole", run=1, along=25, across=20, diameter=10, centerDistance="slide",
                       rotationDegrees=30, grid=dict(columns=2, rows=1, alongPitch=60))
        rev = s.edit("set_parameters", parameters=parameters(12))["revision"]
        for bad in [{}, dict(windowWidth=4), dict(neckWidth=10), dict(neckWidth=4, centerDistance=5)]:
            s.call("sheet_metal", revision=rev, **stock, punches=[dict(opening, **bad)], error=True)
        made = s.call("sheet_metal", revision=rev, **stock, punches=[dict(opening, neckWidth="slide / 3")])
        feature = made["feature"]["id"]
        table = lambda: s.call("get_sheet_metal", featureID=feature)

        def check_stock(model, width, span):
            (body,) = model["bodies"]
            area = made["flatLength"] * 80 - 2 * keyhole_area(5, width, span)
            assert body["solidCount"] == 1 and math.isclose(body["volumeMM3"], 2 * area, abs_tol=1e-5)

        check_stock(made, 4, 12)
        rows = table()["punches"]
        assert [p["flatCenter"] for p in rows] == [[25, 20], [85, 20]]
        assert all(p["kind"] == "keyhole" and p["neckWidth"] == 4 and p["centerDistance"] == 12
                   and "windowWidth" not in p and "windowLength" not in p for p in rows)
        seed = rows[0]["seedID"]

        def change(status="ready", **patch):
            preview = s.call("edit_sheet_metal", revision=table()["revision"], featureID=feature,
                           punchEdits=[dict(action="update", id=seed, **patch)])
            plan = s.wait_plan(preview, status)
            if status == "ready":
                s.apply(plan)
                return plan["results"][0]["punches"]

        change("failed", windowWidth=5)
        change("failed", kind="window", windowLength=20, diameter=2)
        changed = change(neckWidth="slide / 2", ring=dict(count=2, centerAlong=55, centerAcross=40, rotateCopies=True))
        assert all(p["seedID"] == seed and p["neckWidth"] == 6 for p in changed)
        assert math.dist(changed[1]["flatCenter"], [85, 60]) < 1e-7
        assert math.isclose(changed[1]["rotationDegrees"], 210)
        path = scratch / "Keyhole punches.maccad"
        saved = s.reopen(path)
        updated = s.edit("set_parameters", parameters=parameters(14))
        check_stock(updated, 7, 14)
        assert all(p["neckWidth"] == 7 and p["centerDistance"] == 14 for p in table()["punches"])
        report = scratch / "Keyhole punches.csv"
        s.call("export_punch_csv", revision=updated["revision"], featureID=feature, path=str(report))
        punches = list(csv.DictReader(report.read_text().splitlines()))
        assert len(punches) == 2 and all(row["Shape"] == "keyhole" and float(row["Width_mm"]) == 7
                                         and float(row["Length_mm"]) == 5 + 14 + 3.5 for row in punches)
        round_holes = change(kind="round")
        assert all("neckWidth" not in p and "centerDistance" not in p for p in round_holes)
        assert not s.features()[-1].get("expressions")
        change("failed", neckWidth=4)
        change(kind="keyhole", neckWidth=4, centerDistance=12)
        s.save()


def check_sheet_windows(client, scratch):
    with Doc.new(client) as s:
        s.set_params(param("span", 24))
        window = dict(kind="window", run=2, along=20, across=20, diameter=4, windowLength="span", windowWidth="span / 2")
        stock = dict(width=80, thickness=2, insideRadius=2, kFactor=0.5, runs=[14, 40, 14], bendDegrees=[90, -90])
        feature = s.edit("sheet_metal", punches=[window], **stock)["feature"]["id"]
        table = lambda: s.call("get_sheet_metal", featureID=feature)["punches"]
        change = lambda patch, status="ready": s.apply_edit("edit_sheet_metal", status, featureID=feature, punchEdits=[patch])
        original = table()
        assert original[0]["windowLength"] == 24 and original[0]["windowWidth"] == 12
        ref = dict(action="update", id=original[0]["id"])
        for bad in [dict(centerDistance=3), dict(windowLength=46), dict(windowWidth=4),
                    dict(kind="slotAlong", centerDistance=5, windowWidth=9)]:
            change(dict(ref, **bad), "failed")
        assert table() == original
        change(dict(ref, windowWidth="span - 4 mm"))
        s.set_params(param("span", 28))
        assert table() == [dict(original[0], windowLength=28, windowWidth=24)]
        s.reopen(scratch / "Window shield.maccad")
        assert table()[0]["windowWidth"] == 24
        change(dict(ref, diameter=0))
        assert table()[0] == dict(original[0], windowLength=28, windowWidth=24, diameter=0)
        change(dict(ref, kind="round"), "failed")
        change(dict(ref, kind="slotAlong", diameter=4, centerDistance=8))
        assert "windowWidth" not in table()[0] and "windowLength" not in table()[0]
        manifest = json.dumps(s.manifest())
        assert "punchLength" not in manifest and "punchWidth" not in manifest
        change(dict(ref, kind="window", windowLength=26, windowWidth="span"))
        assert "centerDistance" not in table()[0] and table()[0]["windowWidth"] == 28
        change(dict(action="remove", id=ref["id"]))
        assert not table() and "punchWidth" not in json.dumps(s.manifest())
        s.save()


def check_sheet_curls(client, scratch):
    with Doc.new(client) as s:
        feature = s.edit("sheet_metal", width=30, thickness=2, insideRadius=10, kFactor=0.5, runs=[40, 3], bendDegrees=[270])["feature"]["id"]

        def verify(degrees):
            table = s.call("get_sheet_metal", featureID=feature)
            bend, = table["bends"]
            assert bend["degrees"] == degrees and bend["outsideSetback"] == 12
            assert math.isclose(table["flatLength"], 43 + 11 * math.radians(abs(degrees)))
            return bend

        assert verify(270)["curlOpeningDegrees"] == 90
        for degrees, expected in [(350, "failed"), (-180, "ready")]:
            preview = s.preview("edit_sheet_metal", expected, featureID=feature, bendEdits=[dict(bend=1, degrees=degrees)])
            assert verify(270)["curlOpeningDegrees"] == 90
            if expected == "ready":
                s.apply(preview)
        bend = verify(-180)
        assert "curlOpeningDegrees" not in bend and bend["openHemGap"] == 20
        s.save(scratch / "Curl to hem.maccad")


def check_bend_radii(client, scratch):
    with Doc.new(client) as s:
        drivers = lambda length, factor=0.5: [param("shoulder", length), param("neutral", factor, "number")]
        s.set_params(*drivers(8))
        stock = dict(width=40, thickness=2, insideRadius=2, kFactor=0.5, runs=[12, 25, 12], bendDegrees=[90, -90])
        row = dict(bend=2, insideRadius="shoulder")
        s.edit("sheet_metal", **stock, bendRadii=[row, row], error=True)
        override = dict(bend=2, kFactor="neutral")
        s.edit("sheet_metal", **stock, bendKFactors=[override, override], error=True)
        feature = s.edit("sheet_metal", **stock, bendRadii=[row], bendKFactors=[override])["feature"]["id"]
        table = lambda: s.call("get_sheet_metal", featureID=feature)
        edit_sm = lambda status="ready", **kw: s.apply_edit("edit_sheet_metal", status, featureID=feature, **kw)
        original = table()
        assert [(b["insideRadius"], b["usesDefaultRadius"]) for b in original["bends"]] == [(2, True), (8, False)]
        assert math.isclose(original["flatLength"], 49 + 6 * math.pi)
        assert [b["usesDefaultKFactor"] for b in original["bends"]] == [True, False]
        for bad in [dict(override, useDefaultKFactor=True), dict(bend=2, kFactor=1.1), dict(bend=2, kFactor="shoulder")]:
            edit_sm("failed", bendEdits=[bad])
        s.set_params(*drivers(8, 0.3))
        assert math.isclose(table()["flatLength"], 49 + 5.8 * math.pi)
        s.set_params(*drivers(8))
        restored = table()
        assert restored == dict(original, revision=restored["revision"])
        for bad in [dict(bend=2), dict(bend=2, insideRadius=0), dict(row, useDefaultRadius=True), dict(bend=3, insideRadius=2)]:
            edit_sm("failed", bendEdits=[bad])
        plan = s.preview("edit_sheet_metal", featureID=feature, insideRadius=4, bendEdits=[dict(bend=2, degrees=-60)])
        assert table() == restored
        s.apply(plan)
        s.set_params(*drivers(11))
        revised = table()
        assert [b["insideRadius"] for b in revised["bends"]] == [4, 11] and math.isclose(revised["flatLength"], 49 + 6.5 * math.pi)
        dest = scratch / "radii.csv"
        s.edit("export_bend_csv", featureID=feature, path=str(dest))
        rows = list(csv.DictReader(dest.read_text().splitlines()))
        assert [float(b["InsideRadius_mm"]) for b in rows] == [4, 11] and [float(b["KFactor"]) for b in rows] == [0.5, 0.5]
        edit_sm(bendEdits=[dict(bend=2, useDefaultRadius=True, useDefaultKFactor=True)])
        assert all(b["insideRadius"] == 4 and b["usesDefaultRadius"] and b["usesDefaultKFactor"] for b in table()["bends"])
        manifest_text = json.dumps(s.manifest())
        assert "sheetBendKFactor" not in manifest_text and "sheetBendRadius" not in manifest_text
        s.undo()
        s.reopen(scratch / "Mixed bends.maccad")
        assert table()["bends"] == revised["bends"]
        for bad in [dict(bend=2, allowance=15), dict(bend=2, allowance=12, kFactor=0.3), dict(bend=2, allowance=12, useDefaultKFactor=True)]:
            edit_sm("failed", bendEdits=[bad])
        edit_sm(bendEdits=[dict(bend=2, allowance="shoulder + 1 mm")])
        measured = table()["bends"][1]
        assert measured["usesAllowance"] and not measured["usesDefaultKFactor"]
        assert measured["allowance"] == 12 and math.isclose(measured["kFactor"], (36 / math.pi - 11) / 2)
        assert "sheetBendKFactor" not in json.dumps(s.manifest())
        s.set_params(*drivers(10))
        assert table()["bends"][1]["allowance"] == 11
        edit_sm(bendEdits=[dict(bend=2, useDefaultKFactor=True)])
        assert table()["bends"][1]["usesDefaultKFactor"] and "sheetBendAllowance" not in json.dumps(s.manifest())
        length = dict(bend=2, allowance=5)
        s.edit("sheet_metal", **stock, bendAllowances=[length, length], error=True)
        s.edit("sheet_metal", **stock, bendAllowances=[length], bendKFactors=[override], error=True)
        feature = s.edit("sheet_metal", **stock, bendAllowances=[length])["feature"]["id"]
        assert table()["bends"][1]["allowance"] == 5
        s.reopen()
        assert table()["bends"][1]["usesAllowance"] and table()["bends"][1]["allowance"] == 5
        row = dict(bend=2, deduction="shoulder - 7 mm")
        for bad in [dict(row, useDefaultKFactor=True), dict(row, allowance=4), dict(row, kFactor=0.5), dict(row, deduction=7)]:
            edit_sm("failed", bendEdits=[bad])
        edit_sm(bendEdits=[row])
        measured = table()["bends"][1]
        assert measured["usesDeduction"] and not measured["usesAllowance"] and not measured["usesDefaultKFactor"]
        assert math.isclose(measured["outsideSetback"], 4) and math.isclose(measured["allowance"], 5)
        s.set_params(*drivers(11))
        assert math.isclose(table()["bends"][1]["allowance"], 4)
        s.reopen()
        assert table()["bends"][1]["deduction"] == 4
        edit_sm(bendEdits=[dict(bend=2, useDefaultKFactor=True)])
        assert table()["bends"][1]["usesDefaultKFactor"] and "sheetBendDeduction" not in json.dumps(s.manifest())
        s.edit("sheet_metal", **stock, bendDeductions=[row, row], error=True)
        s.edit("sheet_metal", **stock, bendDeductions=[row], bendAllowances=[length], error=True)
        feature = s.edit("sheet_metal", **stock, bendDeductions=[row])["feature"]["id"]
        assert table()["bends"][1]["usesDeduction"] and math.isclose(table()["bends"][1]["allowance"], 4)
        assert table()["runBasis"] == "tangent" and table()["outsideLengths"] == [16, 33, 16]
        edit_sm(runBasis="outside", runEdits=[dict(run=2, length="shoulder * 3")])
        assert table()["runs"] == [12, 33, 12] and table()["tangentRuns"] == [8, 25, 8]
        s.set_params(*drivers(10))
        assert table()["runs"] == [12, 30, 12] and table()["tangentRuns"] == [8, 22, 8]
        edit_sm("failed", runEdits=[dict(run=2, length=8)])
        hole = dict(run=2, along="shoulder", across=7, diameter=3, alongFrom="outsideEnd", acrossFrom="far")
        feature = s.edit("sheet_metal", **stock, punches=[hole], runBasis="outside")["feature"]["id"]
        s.reopen()
        assert table()["runBasis"] == "outside" and table()["tangentRuns"] == [8, 17, 8]
        pin = table()["punches"][0]
        assert pin["along"] == 11 and pin["across"] == 33 and pin["input"] == dict(
            alongFrom="outsideEnd", acrossFrom="far", along=10, across=7)
        edit_sm(width=45, punchEdits=[dict(action="update", id=pin["id"], alongFrom="outsideStart")])
        # The earlier deduction also uses shoulder and accepts 11 mm but not 12.
        s.set_params(*drivers(11))
        moved = table()["punches"][0]
        assert moved["along"] == 7 and moved["across"] == 38 and moved["input"]["along"] == 11
        s.set_params(*drivers(12), error=True)
        assert table()["punches"][0] == moved
        s.save()


def check_custom_finish(client, scratch):
    with Doc.new(client) as s:
        finish = lambda: s.manifest()["bodies"][0].get("appearance")
        steps = [step("create_sketch", "sk", plane="XY", shape="rectangle", width=24, height=16),
                 step("extrude", "part", sketch="$sk", distance=4),
                 step("body_pattern", target="$part.bodyID", plane="XY", pattern=dict(type="rectangular", columns=3, rows=1, columnSpacing=28))]
        plan = s.steps(steps)
        stock = s.apply(plan)["bodies"][0]
        body = stock["id"]
        tint = dict(hex="#ffa811", metallic=0.9, roughness=0.27)
        s.edit("set_body", body=body, appearance="steel", customFinish=tint, error=True)
        s.edit("set_body", body=body, customFinish=dict(tint, hex="gold"), error=True)
        assert finish() is None
        plan = s.steps([step("set_body", body=body, customFinish=tint)])
        assert finish() is None
        changed = s.apply(plan)["bodies"][0]
        assert changed["volumeMM3"] == stock["volumeMM3"]
        expected = dict(tint, hex="#FFA811")
        assert plan["results"][0]["appearance"] == expected
        assert finish() == expected
        s.undo()
        assert finish() is None
        s.redo()
        assert finish() == expected
        records = s.manifest()["bodies"]
        first, second = [entry["id"] for entry in records if entry["id"] != body]
        for options in [dict(copyAppearanceFrom=body, additionalBodies=[first]),
                        dict(copyAppearanceFrom=body, additionalBodies=[second, second]),
                        dict(appearance="steel", copyAppearanceFrom=body),
                        dict(name="Ignored", additionalBodies=[second])]:
            s.edit("set_body", body=first, error=True, **options)
        assert s.manifest()["bodies"] == records
        s.edit("set_body", body=first, name="First", copyAppearanceFrom=body, additionalBodies=[second])
        assigned = s.manifest()["bodies"]
        assert all(b.get("appearance") == expected for b in assigned)
        assert [b["id"] for b in assigned if b["name"] == "First"] == [first]
        s.undo()
        assert s.manifest()["bodies"] == records
        s.redo()
        s.edit("set_body", body=body, appearance="plastic")
        assert all(b["appearance"] == expected for b in s.manifest()["bodies"] if b["id"] != body)
        s.undo()
        s.reopen(scratch / "Gold sample.maccad")
        assert finish() == expected


def check_body_finish_presets(client, scratch):
    finishes = ["brushedTitanium", "satinBronze", "polishedGold", "anodizedBlack",
                "anodizedRed", "ceramicIvory", "racingEnamel", "texturedNylon",
                "turnedAluminum", "turnedSteel", "turnedBrass",
                "cobaltMetallic", "garnetMetallic", "pearlWhite"]
    studio_finishes = ["glass", "acrylic", "knurledSteel", "knurledBrass", "groundSteel", "amberGrease", "frostedGlass", "oilFilm", "wornSteel", "flyCutAluminum", "engravedBrass"]
    with Doc.new(client) as s:
        steps = [
            step("create_sketch", "disk", plane="XY", shape="circle", radius=5),
            step("extrude", "sample", sketch="$disk", distance=2),
            step("set_body", body="$sample.bodyID", appearance=finishes[0]),
            step("body_pattern", "row", target="$sample.bodyID", plane="XY", pattern=dict(type="rectangular", columns=len(finishes) + len(studio_finishes) + 1, rows=1, columnSpacing=12)),
            *(step("set_body", body=f"$row.copyBodyIDs.{i}", appearance=finish) for i, finish in enumerate(finishes[1:]))]
        # Leave the final disk with its inherited titanium finish.
        plan, _ = s.run_steps(steps)
        results = plan["results"]
        assert [entry["appearance"] for entry in results if entry["command"] == "maccad_set_body"] == finishes
        ids = [results[1]["bodyID"], *results[3]["copyBodyIDs"]]
        # Keep each plan under the 16-edit limit while solids are present.
        plan, _ = s.run_steps([step("set_body", body=ids[i], appearance=finish)
                               for i, finish in enumerate(studio_finishes, start=len(finishes))])
        assert [entry["appearance"] for entry in plan["results"]] == studio_finishes
        finishes.extend(studio_finishes)
        palette = lambda: {body["id"]: body.get("appearance") for body in s.manifest()["bodies"]}
        expected = dict(zip(ids, finishes + [finishes[0]]))
        assert palette() == expected
        s.edit("set_body", body=ids[-1], copyAppearanceFrom=ids[-2])
        expected[ids[-1]] = finishes[-1]
        s.reopen(scratch / "Finish samples.maccad")
        assert palette() == expected


def check_local_face_exchange(client, scratch):
    folder = EXAMPLES / "exchange"
    with Doc.new(client) as s:
        ref = str(folder / "Chara-open.stl")
        missing = client.request("tools/call", name="maccad_inspect_stl", arguments=dict(document=s.id, path=ref))
        assert missing["error"]["code"] == -32602
        s.call("inspect_stl", path=ref, mmPerUnit=0, error=True)
        report = s.call("inspect_stl", path=ref, mmPerUnit=2, translationMM=[1, 2, 3], sectionZMM=13, openEdge=1)
        assert report["openEdges"] == 3 and report["maximumMM"] == [113, 76, 23]
        assert math.isclose(report["openEdge"]["lengthMM"], 2 * math.hypot(92, 10))
        assert report["sectionLengthMM"] > 0
        s.call("inspect_stl", path=ref, mmPerUnit=1, openEdge=4, error=True)
        supplier = folder / "Chara.step"
        original = supplier.read_bytes()
        stock = s.edit("import_step", path=str(supplier))["bodies"][0]
        body = stock["id"]

        def face(surface, z):
            return s.call("get_topology", body=body, kind="face", space="authored", expectedCount=1,
                          filter=dict(surface=surface, nearPointMM=[0, 0, z], withinMM=.001))["items"][0]["selector"]

        move = dict(operation="move", support=face("plane", 10), distance=2)
        before = s.manifest()
        s.edit("edit_face", **dict(move, distance=-11), error=True)
        preview = s.edit("edit_face", **move, preview=True)
        assert math.isclose(preview["volumeMM3"], stock["volumeMM3"] * 1.2)
        assert s.manifest() == before
        moved = s.edit("edit_face", **move)
        s.edit("edit_face", **move, error=True)  # the supplied face version is now stale
        filled = s.edit("edit_face", operation="heal", support=face("cylinder", 6))
        assert math.isclose(filled["volumeChangeMM3"], math.pi * 9 * 12)
        s.reopen(scratch / "Chara rework.maccad")
        s.edit("edit_face", featureID=moved["featureID"], distance=4)
        updated = s.bodies()[0]
        assert updated["id"] == body and math.isclose(updated["volumeMM3"], filled["volumeMM3"] * 14 / 12)
        assert supplier.read_bytes() == original
        s.save()


def check_edit_shell(client, scratch):
    with Doc.new(client) as s:
        params = lambda t: [param("skin", t)]
        s.edit("set_parameters", parameters=params(2))
        sketch = s.edit("create_sketch", plane="XY", shape="rectangle", width=30, height=20)["feature"]["id"]
        stock = s.edit("extrude", sketch=sketch, distance=12)["bodies"][0]
        body = stock["id"]
        made = s.edit("shell", opening=dict(body=body, cap="end"), thickness=2, floorThickness=4)
        feature = made["feature"]["id"]
        assert math.isclose(made["bodies"][0]["volumeMM3"], 7200 - 26 * 16 * 8)

        def opening(cap):
            return s.call("get_topology", body=body, kind="face", beforeFeatureID=feature,
                        filter=dict(extrusionCap=cap), expectedCount=1)["items"][0]["selector"]

        start, end = opening("start"), opening("end")

        def preview(status="ready", **fields):
            plan = s.edit("edit_shell", featureID=feature, **fields)
            return s.wait_plan(plan, status)

        def apply(volume, **fields):
            previous = s.manifest()
            plan = preview(**fields)
            assert s.manifest() == previous
            row = plan["results"][0]
            assert row["featureID"] == feature and row["bodyID"] == body
            assert row["targetVersions"] == [dict(bodyID=body, featureID=stock["featureID"])]
            updated = s.apply(plan)["bodies"][0]
            assert updated["id"] == body and math.isclose(updated["volumeMM3"], volume, abs_tol=1e-5)
            return row

        for fields in [dict(floorThickness=3, linkFloor=True), dict(thickness=30), dict(method="offset", floorThickness=3),
                       dict(method="offset", openings=[start, start]), dict(openings=[dict(start, featureID=feature)]),
                       dict(openings=[dict(end, body=sketch)]), dict(method="sealedInward", openings=[start])]:
            preview("failed", **fields)
        floor = apply(7200 - 26 * 16 * 7, thickness="skin", floorThickness="skin + 3 mm", openings=[start])
        assert floor["method"] == "enclosure" and floor["floorThickness"] == 5 and floor["openings"] == [start]
        override = dict(face=end, thickness="skin + 3 mm")
        preview("failed", method="offset", walls=[dict(override, face=start)])
        preview("failed", method="offset", walls=[override, override])
        walls = apply(7200 - 26 * 16 * 7, method="offset", walls=[override])
        assert walls["walls"] == [dict(face=end, thickness=5)] and walls["openings"] == [start]
        apply(7200 - 28 * 18 * 7, thickness=1)
        updated = s.edit("set_parameters", parameters=params(3))
        assert math.isclose(updated["bodies"][0]["volumeMM3"], 7200 - 28 * 18 * 6, abs_tol=1e-5)
        s.undo()
        s.undo()
        assert not apply(7200 - 26 * 16 * 10, walls=[])["walls"]
        s.undo()
        s.undo()
        linked = apply(7200 - 26 * 16 * 10, linkFloor=True)
        assert "floorThickness" not in linked
        mounts = dict(columns=2, rows=1, pitchX=14, pitchY=0, diameter=6, height=7, ribLength=0,
                      pilotDiameter=2, pilotDepth=8)
        shell_volume = 7200 - 26 * 16 * 10
        added = 2 * math.pi * (9 * 7 - 8)
        mounted = apply(shell_volume + added, mounts=mounts, pitchX="skin * 7")
        assert mounted["mounts"] == mounts and mounted["bossCount"] == 2 and mounted["pilotFloorRemainingMM"] == 1
        preview("failed", pitchX=21)  # posts would intersect the sidewalls
        preview("failed", thickness=1)  # the pilot would go through the linked floor
        preview("failed", method="thickenSymmetric")
        ribbed = preview(mounts=dict(mounts, ribLength=1), pitchX=12)
        assert ribbed["bodies"][0]["volumeMM3"] > shell_volume + added
        assert math.isclose(ribbed["results"][0]["ribThicknessMM"], 1.2)
        s.cancel(ribbed)
        lip = dict(kind="lip", width=0.8, height=1.5)
        rim = apply(shell_volume + added + 92 * 0.8 * 1.5, rim=lip, rimWidth="skin * 0.4")
        assert rim["rim"]["kind"] == "lip" and math.isclose(rim["rimShoulderMM"], 0.6)
        assert rim["bossCount"] == 2
        preview("failed", rimClearance=0.1)
        preview("failed", removeRim=True, rim=lip)
        preview("failed", rimWidth=2)
        cut = apply(shell_volume + added - 92 * 1.2 * 1.8,
                    rim=dict(lip, kind="groove", clearance=0.2, endClearance=0.3))
        assert math.isclose(cut["rimSpanMM"], 1.2) and math.isclose(cut["rimExtentMM"], 1.8)
        preview("failed", rimHeight=10)
        preview("failed", rimClearance=0.6)
        without_rim = apply(shell_volume + added, removeRim=True)
        assert "rim" not in without_rim
        removed = apply(shell_volume, removeMounts=True)
        assert "mounts" not in removed and "bossCount" not in removed
        preview("failed", method="thickenSymmetric", openings=[start, end])
        centered = apply(30 * 20 * 3, method="thickenSymmetric", thickness="skin + 1 mm")
        assert centered["method"] == "thickenSymmetric" and centered["thickness"] == 3 and centered["openings"] == [start]
        layer, = s.bodies()
        assert math.isclose(layer["minimumMM"][2], -1.5, abs_tol=1e-5)
        assert math.isclose(layer["maximumMM"][2], 1.5, abs_tol=1e-5)
        s.undo()
        # The start cap points down. Its outward distance controls the lower bound.
        preview("failed", method="thickenTwoSided")
        preview("failed", method="thickenSymmetric", outwardThickness=1)
        split = apply(30 * 20 * 7, method="thickenTwoSided", outwardThickness="skin + 3 mm")
        assert split["thickness"] == 2 and split["outwardThickness"] == 5 and split["openings"] == [start]
        layer, = s.bodies()
        assert math.isclose(layer["minimumMM"][2], -5, abs_tol=1e-5)
        assert math.isclose(layer["maximumMM"][2], 2, abs_tol=1e-5)
        apply(30 * 20 * 6, thickness=1)
        changed, = s.edit("set_parameters", parameters=params(3))["bodies"]
        assert math.isclose(changed["minimumMM"][2], -6, abs_tol=1e-5)
        assert math.isclose(changed["maximumMM"][2], 1, abs_tol=1e-5)
        s.undo()
        assert s.undo()["bodies"] == [layer]
        sealed = apply(7200 - 26 * 16 * 8, method="sealedInward")
        assert sealed["openings"] == [] and "outwardThickness" not in sealed
        preview("failed", method="offset")
        opened = apply(7200 - 26 * 16 * 12, method="offset", openings=[start, end])
        assert opened["openings"] == [start, end]
        resized = s.edit("set_parameters", parameters=params(3))
        assert math.isclose(resized["bodies"][0]["volumeMM3"], 7200 - 24 * 14 * 12, abs_tol=1e-5)
        apply((36 * 26 - 30 * 20) * 12, method="outward")
        assert s.undo()["bodies"] == resized["bodies"]
        reopened = s.reopen(scratch / "Updated shell.maccad")
        assert reopened["bodies"] == resized["bodies"]


def check_multi_shell(client, scratch):
    steps = [step("set_parameters", parameters=[param("skin", 1)]),
             step("create_sketch", "sk", plane="XY", shape="rectangle", width=20, height=14),
             step("extrude", "blank", sketch="$sk", distance=8)]
    primary = dict(body="$blank.bodyID", cap="end")
    base = dict(primary, cap="start")
    args = dict(opening=primary, method="offset", thickness=1, additionalOpenings=[base], formulas=dict(thickness="skin"))
    stage = lambda s, fields, status="ready": s.steps(steps + [step("shell", **fields)], status)
    with Doc.new(client) as s:
        box = stage(s, dict(opening=primary, method="offset", thickness=1,
                            walls=[dict(face=base, thickness="skin + 2 mm")]))
        assert math.isclose(box["bodies"][0]["volumeMM3"], 20 * 14 * 8 - 18 * 12 * 5)
        s.cancel(box)
        for bad in [dict(method="enclosure"), dict(additionalOpenings=[primary]), dict(additionalOpenings=[base, base]),
                    dict(formulas=dict(floorThickness="skin")), dict(additionalOpenings=[dict(base, featureID="$sk.featureID")])]:
            stage(s, dict(args, **bad), "failed")
        assert not s.features()
        _, made = s.run_steps(steps + [step("shell", **args)])
        assert math.isclose(made["bodies"][0]["volumeMM3"], (20 * 14 - 18 * 12) * 8)
        revised = s.set_params(param("skin", 2))
        assert math.isclose(revised["bodies"][0]["volumeMM3"], (20 * 14 - 16 * 10) * 8)
        assert math.isclose(s.edit("measure_section", section=dict(axis="z", offset=0.25))["sumAreaMM2"], 120)
        s.reopen(scratch / "Open tube.maccad")
        assert s.bodies() == revised["bodies"]
    with Doc.new(client) as s:
        stage(s, dict(args, method="outward", floorThickness=2), "failed")
        stage(s, dict(args, method="thickenInward"), "failed")
        for method, lower, upper in [("thickenInward", 7, 8), ("thickenOutward", 8, 9), ("thickenSymmetric", 7.5, 8.5)]:
            skin = stage(s, dict(opening=primary, method=method, thickness=1))
            layer, = skin["bodies"]
            assert math.isclose(layer["volumeMM3"], 280, abs_tol=1e-5)
            assert math.isclose(layer["minimumMM"][2], lower, abs_tol=1e-5) and math.isclose(layer["maximumMM"][2], upper, abs_tol=1e-5)
            s.cancel(skin)
        sides = dict(opening=primary, method="thickenTwoSided", thickness=1, outwardThickness=2)
        for bad in [dict(outwardThickness=0), dict(method="thickenOutward"), dict(additionalOpenings=[base])]:
            stage(s, dict(sides, **bad), "failed")
        stage(s, dict(opening=primary, method="thickenInward", thickness=1, formulas=dict(outwardThickness="skin")), "failed")
        split = stage(s, dict(sides, formulas=dict(thickness="skin + 1 mm", outwardThickness="skin + 3 mm")))
        layer, = split["bodies"]
        assert math.isclose(layer["minimumMM"][2], 6, abs_tol=1e-5) and math.isclose(layer["maximumMM"][2], 12, abs_tol=1e-5)
        assert split["results"][-1]["thickness"] == 2 and split["results"][-1]["outwardThickness"] == 4
        s.cancel(split)
        rounded = stage(s, dict(args, method="roundedOutward"))
        assert math.isclose(rounded["bodies"][0]["volumeMM3"], (68 + math.pi) * 8, abs_tol=1e-5)
        s.cancel(rounded)
        _, made = s.run_steps(steps + [step("shell", **dict(args, method="outward"))])
        assert math.isclose(made["bodies"][0]["volumeMM3"], (22 * 16 - 20 * 14) * 8)
        revised = s.set_params(param("skin", 5))
        assert math.isclose(revised["bodies"][0]["volumeMM3"], (30 * 24 - 20 * 14) * 8)
        assert math.isclose(s.edit("measure_section", section=dict(axis="z", offset=1))["sumAreaMM2"], 440)
        s.save(scratch / "Outward sleeve.maccad")
    for method, volume, middle, cap in [("sealedInward", 20 * 14 * 8 - 18 * 12 * 6, 64, 280),
                                        ("sealedOutward", 22 * 16 * 10 - 20 * 14 * 8, 72, 352)]:
        with Doc.new(client) as s:
            sealed = dict(body="$blank.bodyID", method=method, thickness=1, formulas=dict(thickness="skin"))
            for conflict in [dict(opening=primary), dict(additionalOpenings=[base]), dict(floorThickness=1), dict(method="offset")]:
                stage(s, dict(sealed, **conflict), "failed")
            _, made = s.run_steps(steps + [step("shell", **sealed)])
            assert math.isclose(made["bodies"][0]["volumeMM3"], volume)
            for z, area in [(4, middle), (0.5 if method == "sealedInward" else -0.5, cap)]:
                assert math.isclose(s.edit("measure_section", section=dict(axis="z", offset=z))["sumAreaMM2"], area)
            s.save(scratch / (method + ".maccad"))
    with Doc.new(client) as s:
        profiles = [dict(shape="circle", id=name, x=0, y=0, diameter=d) for name, d in [("outer", 40), ("inner", 20)]]
        _, made = s.run_steps([step("create_sketch_geometry", "ring", plane="XY", entities=[], profiles=profiles),
                               step("extrude", sketch="$ring", distance=12)])
        blank = made["bodies"][0]
        walls = s.call("get_topology", body=blank["id"], kind="face", filter=dict(surface="cylinder"), expectedCount=2)
        wall_diameter = lambda item: s.edit("measure_geometry", mode="diameter",
                                            selections=[dict(kind="face", selector=item["selector"])])["diameterMM"]
        for item in walls["items"]:
            selector = item["selector"]
            outer = math.isclose(wall_diameter(item), 40)
            s.edit("shell", method="enclosure", opening=selector, thickness=2, error=True)
            for method in ("offset", "outward"):
                previewed = s.edit("shell", method=method, opening=selector, thickness=2, preview=True)
                factor = (1552 if outer else 1808) if method == "offset" else (16 * (400 - 64 if outer else 484 - 100) - 12 * 300)
                assert math.isclose(previewed["bodies"][0]["volumeMM3"], factor * math.pi, abs_tol=1e-5), previewed
                s.edit("shell", method=method, opening=selector, thickness=2)
                area = (44 if outer else 76) if method == "offset" else (36 if outer else 84)
                assert math.isclose(s.edit("measure_section", section=dict(axis="z", offset=6))["sumAreaMM2"], area * math.pi, abs_tol=1e-6)
                s.undo()
        # Draft only the outside. Removing that cone retains a straight hub.
        outside = max(walls["items"], key=wall_diameter)
        s.run("draft_faces", neutral=dict(body=blank["id"], cap="start"),
              walls=[outside["reference"]], angleDegrees=math.degrees(math.atan(0.25)))
        cone = s.call("get_topology", body=blank["id"], kind="face", filter=dict(surface="cone"), expectedCount=1)["items"][0]
        s.edit("shell", method="enclosure", opening=cone["selector"], thickness=2, error=True)
        s.edit("shell", method="offset", opening=cone["selector"], thickness=6, error=True)
        for method, expected in [("offset", 44), ("outward", 36)]:
            assert s.edit("shell", method=method, opening=cone["selector"], thickness=2)["bodies"][0]["id"] == blank["id"]
            s.call("get_topology", body=blank["id"], kind="face", filter=dict(surface="cone"), expectedCount=2)
            assert math.isclose(s.edit("measure_section", section=dict(axis="z", offset=6))["sumAreaMM2"], expected * math.pi, abs_tol=1e-6)
            s.undo()
        s.save(scratch / "Ring.maccad")


def check_spherical_thicken(client, scratch):
    with Doc.new(client) as s:
        meridian = [dict(id="base", type="line", start=[0, 0], end=[20, 0]),
                    dict(id="rim", type="arc", center=[0, 0], radius=20, startAngleDegrees=0, sweepDegrees=90),
                    dict(id="axis", type="line", start=[0, 20], end=[0, 0])]
        plan = s.edit("preview_plan", steps=[
            step("create_sketch_geometry", "profile", plane="XZ", entities=meridian),
            step("revolve", sketch="$profile", axis=dict(type="sketchY"), angleDegrees=360)])
        ready = s.wait_plan(plan, "ready")
        stock, = s.apply(ready)["bodies"]

        def surface(**args):
            return s.call("get_topology", body=stock["id"], kind="face", space="authored", filter=dict(surface="sphere"),
                        expectedCount=1, **args)["items"][0]["selector"]

        face = surface()
        s.edit("shell", method="offset", opening=face, thickness=2, error=True)
        for method, inner, outer in [("thickenInward", 18, 20), ("thickenOutward", 20, 22), ("thickenSymmetric", 19, 21)]:
            layer, = s.edit("shell", method=method, opening=face, thickness=2, preview=True)["bodies"]
            assert layer["id"] == stock["id"]
            assert math.isclose(layer["volumeMM3"], 2 * math.pi * (outer**3 - inner**3) / 3, abs_tol=1e-4), layer
        feature = s.edit("shell", method="thickenInward", opening=face, thickness=2)["feature"]["id"]
        original = surface(beforeFeatureID=feature)
        ready = s.preview("edit_shell", featureID=feature, method="thickenTwoSided", openings=[original], outwardThickness=3)
        assert ready["results"][0]["openings"] == [face]
        layer, = s.apply(ready)["bodies"]
        assert math.isclose(layer["volumeMM3"], 2 * math.pi * (23**3 - 18**3) / 3, abs_tol=1e-4), layer
        s.save(scratch / "Two-sided dome.maccad")


def check_body_mirror(client, scratch):
    with Doc.new(client) as s:
        profile = s.edit("create_sketch", plane="XY", shape="rectangle", width=20, height=10)
        seed = s.edit("extrude", sketch=profile["feature"]["id"], distance=8)["bodies"][0]
        target = seed["id"]
        cap = dict(body=target, featureID=seed["featureID"], cap="end")
        for args in [dict(plane="YZ", face=cap), dict(plane="YZ", offset=10, result="joinSource"),
                     dict(face=cap, offset=1, result="joinSource"), dict(plane="XY", featureID=profile["feature"]["id"])]:
            s.preview("body_mirror", "failed", target=target, **args)
        joined = s.preview("body_mirror", target=target, face=cap, result="joinSource")
        result = joined["results"][0]
        assert result["bodyID"] == target and not result["copyBodyIDs"]
        assert math.isclose(result["bodies"][0]["volumeMM3"], 3200)
        s.cancel(joined)
        assert s.bodies() == [seed]
        steps = [step("body_mirror", "wing", target=target, plane="YZ", result="joinSource"),
                 step("body_mirror", "pair", target="$wing.bodyID", featureID="$wing.featureID", plane="XY", offsetFormula="-3 mm"),
                 step("move_body", body="$pair.copyBodyIDs.0", translationMM=[0, 2, 0])]
        plan = s.steps(steps)
        wing, pair, moved = plan["results"]
        assert pair["inputVersions"] == [dict(bodyID=target, featureID=wing["featureID"])]
        assert pair["copyBodyIDs"] == [pair["bodyID"]] and pair["bodyID"] != target
        assert_body_bounds(moved["bodies"][0], [-20, 2, -14], [20, 12, -6])
        applied = s.apply(plan)
        s.preview("body_mirror", "failed", target=target, replace=pair["featureID"], plane="XY")
        s.preview("body_mirror", "failed", target=target, replace=wing["featureID"], plane="YZ", result="newBody")
        _, changed = s.run("body_mirror", target=target, replace=pair["featureID"], plane="XY", offset=-6)
        copy = body_by_id(changed, pair["bodyID"])
        assert_body_bounds(copy, [-20, 2, -20], [20, 12, -12])
        assert s.undo()["bodies"] == applied["bodies"]
        s.redo()
        reopened = s.reopen(scratch / "Reflected pair.maccad")
        assert reopened["bodies"] == changed["bodies"]


def check_body_placement(client, scratch):
    with Doc.new(client) as s:
        def dimensions(factor):
            return s.edit("set_parameters", parameters=[
                dict(name="ratio", kind="number", formula=dict(text=str(factor), lengthUnit="mm")),
                param("turn", "90 deg", "angle")])

        dimensions(1.5)
        profile = s.edit("create_sketch", plane="XY", shape="rectangle", origin=[2, 4], width=8, height=6)
        seed = s.edit("extrude", sketch=profile["feature"]["id"], distance=4)["bodies"][0]
        body = seed["id"]
        s.preview("scale_body", "failed", body=body, factor=1)
        s.preview("scale_body", "failed", body=body, factor=2, pivot="centroid", formulas={"pivotX": "2 mm"})
        s.preview("move_body", "failed", body=body, pivot="origin", pivotMM=[0, 0, 0])
        move = dict(body=body, featureID=seed["featureID"], translationMM=[10, 3, 5], rotationDegrees=[0, 0, 90],
                    pivot="custom", pivotMM=[2, 4, 0], formulas={"rotationZ": "turn"})
        scale = dict(body=body, pivot="centroid", factor=2, formulas={"factor": "ratio"})
        steps = [step("move_body", "moved", **move), step("scale_body", **scale, featureID="$moved.featureID")]
        plan = s.steps(steps)
        shifted, resized = plan["results"]
        assert shifted["pivotMM"] == [2, 4, 0] and resized["factor"] == 1.5
        assert all(math.isclose(a, b) for a, b in zip(resized["pivotMM"], [9, 11, 7]))
        assert_body_bounds(shifted["bodies"][0], [6, 7, 5], [12, 15, 9])
        changed = s.apply(plan)
        assert_body_bounds(changed["bodies"][0], [4.5, 5, 4], [13.5, 17, 10])
        s.preview("move_body", "failed", **move)
        s.preview("move_body", "failed", **move, replace=resized["featureID"])
        doubled = dimensions(2)["bodies"][0]
        assert doubled["id"] == body and math.isclose(doubled["volumeMM3"], 8 * 6 * 4 * 8)
        assert_body_bounds(doubled, [3, 3, 3], [15, 19, 11])
        replacement = dict(move, replace=shifted["featureID"], translationMM=[20, 3, 5])
        moved = s.preview("move_body", **replacement)
        assert_body_bounds(moved["bodies"][0], [13, 3, 3], [25, 19, 11])
        s.cancel(moved)
        _, applied = s.run("scale_body", body=body, replace=resized["featureID"], factor=0.5, formulas={}, pivot="centroid")
        assert applied["bodies"][0]["featureID"] == resized["featureID"]
        assert_body_bounds(applied["bodies"][0], [7.5, 9, 6], [10.5, 13, 8])
        assert s.undo()["bodies"][0] == doubled
        s.redo()
        reopened = s.reopen(scratch / "Moved and scaled.maccad")
        assert reopened["bodies"] == applied["bodies"]


def check_hardware(client, scratch):
    catalog = client.call("hardware_catalog")
    assert catalog["total"] == len({row["size"] for row in catalog["items"]}) == 16
    unc, = client.call("hardware_catalog", size="1/4-20", series="unc")["items"]
    unf, = client.call("hardware_catalog", size="1/4-28", series="unf")["items"]
    assert unc["nominalDiameterMM"] == unf["nominalDiameterMM"] == 6.35
    assert math.isclose(unc["tapDrillMM"], 5.1054) and math.isclose(unf["tapDrillMM"], 5.4102)
    assert math.isclose(unc["pitchMM"], 1.27) and math.isclose(unf["pitchMM"], 25.4 / 28)
    assert client.call("hardware_catalog", size="m3", series="unc")["total"] == 0

    def check(model, size, length):
        blank, = model["bodies"]
        assert math.isclose(blank["minimumMM"][2], -length) and math.isclose(blank["maximumMM"][2], size["headHeightMM"])
        volume = math.pi / 4 * (size["nominalDiameterMM"] ** 2 * length + size["headDiameterMM"] ** 2 * size["headHeightMM"])
        volume -= math.sqrt(3) / 2 * size["socketAcrossFlatsMM"] ** 2 * size["socketDepthMM"]
        assert math.isclose(blank["volumeMM3"], volume)
        return blank["id"]

    with Doc.new(client) as s:
        s.preview("socket_head_fastener", "failed", size="m3", length=0.05)
        created, applied = s.run_steps([
            step("hardware_catalog", "series", size="1/4-20"),
            step("set_parameters", parameters=[param("grip", "0.5 in")]),
            step("socket_head_fastener", "hardware", size="$series.items.0.size", length=10, lengthFormula="grip", name="Socket screw")])
        record = created["results"][-1]
        assert record["size"] == "1/4-20" and math.isclose(record["lengthMM"], 12.7)
        body = check(applied, unc, 12.7)
        assert body == record["bodyID"]
        changed = s.preview("socket_head_fastener", size="m3", replace=record["featureID"], length=16)
        m3, = client.call("hardware_catalog", size="m3")["items"]
        assert check(changed, m3, 16) == body
        s.cancel(changed)
        assert check(s.model()["document"], unc, 12.7) == body
        _, applied = s.run("socket_head_fastener", size="m3", replace=record["featureID"], length=16)
        assert check(applied, m3, 16) == body
        assert check(s.undo(), unc, 12.7) == body
        s.redo()
        assert check(s.reopen(scratch / "Hardware.maccad"), m3, 16) == body


def check_socket_clearance(client, scratch):
    rows = client.call("hardware_catalog")["items"]
    for row in rows:
        clearance = row["clearanceMM"] - row["nominalDiameterMM"]
        assert math.isclose(row["socketHeadCounterboreDiameterMM"], row["headDiameterMM"] + clearance)
        assert row["socketHeadCounterboreDepthMM"] == row["headHeightMM"]
    m6 = next(row for row in rows if row["size"] == "m6")
    assert m6["clearanceMM"] == 6.6 and m6["socketHeadCounterboreDiameterMM"] == 10.6 and m6["socketHeadCounterboreDepthMM"] == 6
    preset = dict(size="m6", kind="socketHeadClearance")
    drill = dict(preset=preset, depth=dict(type="throughAll"))
    with Doc.new(client) as s:
        plan, model = s.run_steps([
            step("create_sketch", "outline", plane="XY", shape="rectangle", origin=[-24, -12], width=48, height=24, offset=-4),
            step("extrude", "plate", sketch="$outline", distance=10),
            step("hole", **drill, placement=dict(type="face", origin="faceCentroid",
                face=dict(body="$plate.bodyID", cap="end"), center=[0, 0])),
            step("create_sketch_geometry", "layout", plane="XY", offset=6, entities=[dict(id="right", type="point", position=[14, 0]), dict(id="left", type="point", position=[-14, 0])]),
            step("hole", **drill, captureTargets=True, placement=dict(type="sketchPlane", sketch="$layout", direction="reverse", centers=["$layout.entityIDs.right"])),
            step("socket_head_fastener", size="m6", length=28),
        ])
        _, plate, face, layout, captured, bolt = plan["results"]
        assert captured["targetVersions"] == [dict(bodyID=plate["bodyID"], featureID=face["featureID"])]
        placement = dict(type="sketchPlane", sketch=layout["featureID"], direction="reverse", centers=[layout["entityIDs"]["left"]])
        for override in [dict(diameter=6.6), dict(entrance=dict(type="standard")),
                         dict(entrance=dict(type="counterbore", diameter=10.6, depth=6)),
                         dict(formulas=dict(diameter="7 mm")), dict(formulas=dict(entranceDiameter="12 mm")),
                         dict(formulas=dict(entranceDepth="5 mm")), dict(depth=dict(type="blind", distance=6))]:
            assert s.preview("hole", "failed", placement=placement, captureTargets=True, **dict(drill, **override))["completedSteps"] == 0
        opened = s.reopen(scratch / "Flush socket head.maccad")
        assert opened["bodies"] == model["bodies"]
        holes = [f["parameters"] for f in s.features() if f["type"] == "hole"]
        assert len(holes) == 2
        for hole in holes:
            assert hole["preset"] == preset and hole["diameter"] == 6.6
            assert hole["entrance"] == "counterbore" and hole["entranceDiameter"] == 10.6 and hole["entranceDepth"] == 6
        bodies = {b["id"]: b for b in opened["bodies"]}
        stock, screw = bodies[plate["bodyID"]], bodies[bolt["bodyID"]]
        removed = 2 * math.pi * (5.3**2 * 6 + 3.3**2 * 4)
        assert math.isclose(stock["volumeMM3"], 48 * 24 * 10 - removed, abs_tol=1e-5)
        assert math.isclose(stock["maximumMM"][2], screw["maximumMM"][2], abs_tol=1e-6)
        contact = s.call("measure", kind="clearance", body=stock["id"], otherBody=screw["id"])
        assert contact["distanceMM"] < 1e-6 and contact["overlapMM3"] < 1e-6


def check_fastener_seat(client, scratch):
    with Doc.new(client) as s:
        def parameters(station, lift):
            return [param(name, value) for name, value in [("station", station), ("lift", lift)]]

        rim = lambda x: dict(curve="circle", radiusMM=3.3, nearPointMM=[x, 0, 6], withinMM=0.001)

        def drill(point):
            return step("hole", targets=["$plate.bodyID"], depth=dict(type="throughAll"), preset=dict(size="m6", kind="socketHeadClearance"), placement=dict(type="sketchPlane", sketch="$layout", direction="reverse",
                                   centers=[f"$layout.entityIDs.{point}"]))

        steps = [
            step("set_parameters", parameters=parameters(22, 0)),
            step("create_sketch", "base", plane="XY", shape="rectangle", origin=[0, -12], width=60, height=24),
            step("extrude", "plate", sketch="$base", distance=12),
            step("create_sketch_geometry", "layout", plane="XY", offset=12, entities=[dict(id="moving", type="point", position=[22, 0]), dict(id="fixed", type="point", position=[8, 0])], constraints=[dict(id="stop", type="fixPoint", references=[dict(entity="moving", role="point")],
                                  value=[22, 0], xFormula="station")]),
            drill("moving"),
            step("get_topology", "rim", body="$plate.bodyID", kind="edge", space="authored", filter=rim(22), expectedCount=1),
            step("socket_head_fastener", size="m6", length=20, seat="$rim.items.0.selector", formulas=dict(gap="lift", twist="15 deg")),
            drill("fixed"),  # The latest plate version is now too late to use for a replacement seat.
        ]
        plan = s.steps(steps)
        stock, query, bolt, latest = plan["results"][-4:]
        seat = bolt["seat"]
        assert seat == query["items"][0]["selector"] and seat["featureID"] == stock["featureID"]
        assert not bolt["flip"] and bolt["gapMM"] == 0 and math.isclose(bolt["twistDegrees"], 15)
        screw = lambda model: body_by_id(model, bolt["bodyID"])
        model = s.apply(plan)
        assert_body_bounds(screw(model), [17, -5, -14], [27, 5, 12])
        plate = seat["body"]
        contact = s.call("measure", kind="clearance", body=plate, otherBody=bolt["bodyID"])
        assert contact["distanceMM"] < 1e-6 and contact["overlapMM3"] < 1e-6
        history = dict(body=plate, kind="edge", beforeFeatureID=bolt["featureID"])
        pair = s.call("get_topology", **history, filter=dict(nearPointMM=[22, 0, 6], withinMM=0.001, curve="circle"), expectedCount=2)
        assert sorted(round(item["radiusMM"], 5) for item in pair["items"]) == [3.3, 5.3]
        assert s.call("get_topology", **history, filter=rim(22), expectedCount=1)["items"][0]["selector"] == seat
        for invalid in [dict(radiusMM=0), dict(curve="line", radiusMM=3.3)]:
            s.call("get_topology", **history, filter=invalid, error=True)

        def replace(status="ready", **args):
            rev = s.model()["document"]["revision"]
            plan = s.call("socket_head_fastener", revision=rev, size="m6", length=28, replace=bolt["featureID"], **args)
            return s.wait_plan(plan, status)

        replace("failed", seat=dict(seat, featureID=latest["featureID"]))
        replace("failed", detach=True, seat=seat)
        replace("failed", detach=True, gap=1)
        flipped = replace(seat=seat, flip=True, formulas={})
        assert_body_bounds(screw(flipped), [17, -5, 0], [27, 5, 34])
        s.cancel(flipped)
        longer = replace()
        receipt, = longer["results"]
        assert receipt["seat"] == seat and math.isclose(receipt["twistDegrees"], 15)
        s.apply(longer)
        opened = s.reopen(scratch / "Sliding clamp.maccad")
        assert_body_bounds(screw(opened), [17, -5, -22], [27, 5, 12])
        moved = s.edit("set_parameters", parameters=parameters(38, 3))
        assert_body_bounds(screw(moved), [33, -5, -19], [43, 5, 15])
        free = replace(detach=True)
        assert "seat" not in free["results"][0]
        assert_body_bounds(screw(s.apply(free)), [-5, -5, -28], [5, 5, 6])
        s.save()


def check_spur_gear(client, scratch):
    with Doc.new(client) as s:
        solid = dict(teeth=24, module=2, faceWidth=8)
        keyed = dict(solid, boreDiameter=12, keywayWidth=4, keywayDepth=2, keywayAngleDegrees=30)
        s.preview("spur_gear", "failed", **dict(keyed, keywayWidth=12))
        s.preview("spur_gear", "failed", **dict(solid, boreDiameter=12, keywayWidth=4))
        slot = s.preview("spur_gear", **keyed, formulas={"keywayWidth": "2 mm + 3 mm", "keywayAngleDegrees": "-45 deg"})
        result = slot["results"][0]
        assert result["keywayWidthMM"] == 5 and result["keywayDepthMM"] == 2
        assert math.isclose(result["keywayAngleDegrees"], -45)
        s.cancel(slot)
        s.preview("spur_gear", "failed", **keyed, hubDiameter=16, hubStart=3)
        s.preview("spur_gear", "failed", **keyed, hubEnd=4)
        boss = s.preview("spur_gear", **keyed, hubDiameter=24, hubEnd=5,
                       formulas={"hubStart": "1 mm + 2 mm", "hubDiameter": "2 * 11 mm"})
        result = boss["results"][0]
        assert result["hubDiameterMM"] == 22 and result["maximumBoreDiameterMM"] == 21.8
        assert result["hubStartMM"] == 3 and result["hubEndMM"] == 5 and result["overallWidthMM"] == 16
        s.cancel(boss)
        web = dict(keyed, spokeCount=5, spokeWidth=3, windowInnerDiameter=22, windowOuterDiameter=38, windowCornerRadius=1)
        s.preview("spur_gear", "failed", **keyed, spokeWidth=3)
        s.preview("spur_gear", "failed", **web, hubDiameter=23, hubEnd=4)
        s.preview("spur_gear", "failed", **web, formulas={"spokeCount": "5.5"})
        windows = s.preview("spur_gear", **web, formulas={"spokeCount": "3 + 3", "spokeAngleDegrees": "-12 deg"})
        result = windows["results"][0]
        assert result["spokeCount"] == 6 and result["spokeWidthMM"] == 3 and math.isclose(result["spokeAngleDegrees"], -12)
        assert result["windowInnerDiameterMM"] == 22 and result["windowOuterDiameterMM"] == 38 and result["windowCornerRadiusMM"] == 1
        s.cancel(windows)
        for invalid in (dict(teeth=17), dict(boreDiameter=0.001), dict(boreDiameter=42.9), dict(formulas={"teeth": "24.5"}),
                        dict(toothThinning=0.51), dict(formulas={"phaseDegrees": "-361 deg"})):
            s.preview("spur_gear", "failed", **dict(solid, **invalid))
        invalid_angle = client.request("tools/call", name="maccad_spur_gear", arguments=dict(
            solid, document=s.id, revision=s.model()["document"]["revision"], phaseDegrees=-361))
        assert invalid_angle["error"]["code"] == -32602, invalid_angle
        shaft = lambda diameter: param("shaft_diameter", diameter)
        steps = [
            step("set_parameters", parameters=[shaft(10)]),
            step("spur_gear", "pinion", teeth=20, module=1, faceWidth=4, boreDiameter=6, formulas={"teeth": "12 * 2", "module": "2 mm", "faceWidth": "8 mm", "boreDiameter": "shaft_diameter"}),
        ]
        plan = s.steps(steps)
        gear = plan["results"][-1]
        assert gear["teeth"] == 24 and gear["moduleMM"] == 2 and gear["faceWidthMM"] == 8 and gear["boreDiameterMM"] == 10, gear
        assert gear["pitchDiameterMM"] == 48 and gear["rootDiameterMM"] == 43 and gear["outsideDiameterMM"] == 52, gear
        assert math.isclose(gear["pressureAngleDegrees"], 20) and math.isclose(gear["maximumBoreDiameterMM"], 42.8)
        assert gear["profileShift"] == gear["profileShiftMM"] == 0
        assert gear["helixAngleDegrees"] == gear["faceTwistDegrees"] == 0
        assert gear["toothThinningMM"] == gear["phaseDegrees"] == 0 and math.isclose(gear["pitchToothThicknessMM"], math.pi)
        applied = s.apply(plan)
        (pinion,) = applied["bodies"]
        assert pinion["id"] == gear["bodyID"] and pinion["solidCount"] == 1
        # OCCT expands spline bounds by its 1e-7 mm shape tolerance.
        assert_body_bounds(pinion, [-26, -26, 0], [26, 26, 8], tolerance=2e-7)
        changed = s.set_params(shaft(12))
        (opened,) = changed["bodies"]
        assert opened["id"] == pinion["id"]
        assert math.isclose(pinion["volumeMM3"] - opened["volumeMM3"], 8 * math.pi * (6**2 - 5**2), abs_tol=1e-5)
        fit = s.preview("spur_gear", replace=gear["featureID"], boreDiameter=12, toothThinning=0.05, phaseDegrees=0,
                      formulas={"toothThinning": "0.1 mm", "phaseDegrees": "-7.5 deg"}, **solid)
        dimensions = fit["results"][0]
        assert math.isclose(dimensions["toothThinningMM"], 0.1) and math.isclose(dimensions["phaseDegrees"], -7.5)
        assert math.isclose(dimensions["pitchToothThicknessMM"], math.pi - 0.1)
        (thinned,) = fit["bodies"]
        # Half a tooth pitch puts a gap on +X. Thinning removes a 0.1/24 radian sector from each tooth.
        assert thinned["id"] == opened["id"] and thinned["maximumMM"][0] < 26
        removed = 24 * 8 * (26**2 - 21.5**2) / 2 * (0.1 / 24)
        assert math.isclose(opened["volumeMM3"] - thinned["volumeMM3"], removed, abs_tol=1e-4)
        s.cancel(fit)

        # Converting to a solid gear requires explicitly clearing the saved bindings.
        s.preview("spur_gear", "failed", replace=gear["featureID"], **solid)
        proposal = s.preview("spur_gear", replace=gear["featureID"], formulas={}, **solid)
        assert proposal["results"][0]["featureID"] == gear["featureID"]
        replaced = s.apply(proposal)
        (blank,) = replaced["bodies"]
        assert blank["id"] == pinion["id"]
        assert math.isclose(blank["volumeMM3"] - opened["volumeMM3"], 8 * math.pi * 6**2, abs_tol=1e-5)
        assert s.undo()["bodies"] == [opened]
        saved = s.reopen(scratch / "Spur gear.maccad")
        assert saved["bodies"] == [opened]
        feature = s.features()[-1]
        assert feature["id"] == gear["featureID"] and len(feature["expressions"]) == 4


def assert_gear_tip(call, gear, z, turn, x=0):
    # The involute roll fixes the upper tip vertex at each rim. Check the actual B-rep there.
    pressure = math.radians(gear["pressureAngleDegrees"])
    radius = gear["tipDiameterMM"] / 2
    tip = math.acos(gear["pitchDiameterMM"] * math.cos(pressure) / (2 * radius))
    # The ring's involutes bound the space between teeth, so the correction changes sign.
    roll = math.tan(pressure) - pressure - (math.tan(tip) - tip)
    half = gear["pitchToothThicknessMM"] / gear["pitchDiameterMM"] + (-roll if gear["style"] == "internal" else roll)
    angle = math.radians(gear["phaseDegrees"]) + turn + half
    point = [x + radius * math.cos(angle), radius * math.sin(angle), z]
    call("get_topology", body=gear["bodyID"], kind="vertex", expectedCount=1,
         filter=dict(nearPointMM=point, withinMM=1e-5))


def check_helical_gears(client, scratch):
    with Doc.new(client) as s:
        parameters = lambda degrees: [param("helix", degrees, "angle")]
        gear = dict(teeth=20, module=2, faceWidth=8, boreDiameter=8, toothThinning=0.1)
        invalid = client.request("tools/call", name="maccad_spur_gear", arguments=dict(
            gear, document=s.id, revision=0, helixAngleDegrees=-45.1))
        assert invalid["error"]["code"] == -32602
        for bad in [dict(faceWidth=40, helixAngleDegrees=45), dict(formulas={"helixAngleDegrees": "46 deg"}),
                    dict(formulas={"helixAngleDegrees": "20 mm"})]:
            s.preview("spur_gear", "failed", **dict(gear, **bad))
        steps = [
            step("set_parameters", parameters=parameters(20)),
            step("spur_gear", "drive", **gear, formulas={"helixAngleDegrees": "helix"}),
            step("spur_gear", "mate", **gear, phaseDegrees=9, formulas={"helixAngleDegrees": "-helix"}),
            step("move_body", body="$mate.bodyID", translationMM=[40, 0, 0])]
        plan = s.steps(steps)
        drive, mate = plan["results"][1:3]
        twist = 8 * math.tan(math.radians(20)) / 20
        assert drive["phaseDegrees"] == 0 and math.isclose(mate["phaseDegrees"], 9)
        for result, sign in [(drive, 1), (mate, -1)]:
            assert math.isclose(result["helixAngleDegrees"], sign * 20)
            assert not result["herringbone"] and math.isclose(result["centerTwistDegrees"], sign * math.degrees(twist) / 2)
            assert math.isclose(result["faceTwistDegrees"], sign * math.degrees(twist))
            assert math.isclose(result["maximumHelixAngleDegrees"], 45)
            assert result["pitchDiameterMM"] == 40 and math.isclose(result["pressureAngleDegrees"], 20)
        s.apply(plan)
        assert_gear_tip(s.call, drive, 8, twist)
        assert_gear_tip(s.call, mate, 8, -twist, x=40)
        opened = s.reopen(scratch / "Helical gear pair.maccad")
        features = {f["id"]: f for f in s.features()}
        for result, sign in [(drive, 1), (mate, -1)]:
            feature = features[result["featureID"]]
            assert math.isclose(feature["parameters"]["helixAngle"], sign * math.radians(20))
            assert len(feature["expressions"]) == 1
        straight = s.edit("set_parameters", parameters=parameters(0))
        assert_gear_tip(s.call, drive, 8, 0)
        assert_gear_tip(s.call, mate, 8, 0, x=40)
        edited = s.call("spur_gear", **gear, revision=straight["revision"], replace=drive["featureID"],
                      helixAngleDegrees=-10, formulas={})
        replacement = s.wait_plan(edited, "ready")["results"][0]
        assert replacement["bodyID"] == drive["bodyID"] and math.isclose(replacement["helixAngleDegrees"], -10)
        s.apply(edited)
        assert_gear_tip(s.call, drive, 8, 8 * math.tan(math.radians(-10)) / 20)
        s.save()


def check_herringbone_gears(client, scratch):
    with Doc.new(client) as s:
        parameters = lambda degrees: [param("helix", degrees, "angle")]
        gear = dict(teeth=20, module=2, faceWidth=40, boreDiameter=8, phaseDegrees=4)
        s.preview("spur_gear", "failed", **dict(gear, faceWidth=70, helixAngleDegrees=45, herringbone=True))
        steps = [
            step("set_parameters", parameters=parameters(28)),
            step("spur_gear", **gear, herringbone=True, formulas={"helixAngleDegrees": "helix"})]
        plan = s.steps(steps)
        wheel = plan["results"][-1]
        twist = gear["faceWidth"] * math.tan(math.radians(28)) / wheel["pitchDiameterMM"]
        assert wheel["herringbone"] and wheel["faceTwistDegrees"] == 0
        assert math.isclose(wheel["phaseDegrees"], 4) and math.isclose(wheel["helixAngleDegrees"], 28)
        assert math.isclose(wheel["centerTwistDegrees"], math.degrees(twist))
        assert math.isclose(wheel["maximumHelixAngleDegrees"], 45)
        stock, = s.apply(plan)["bodies"]
        assert stock["solidCount"] == 1 and stock["id"] == wheel["bodyID"]
        for z, turn in [(0, 0), (20, twist), (40, 0)]:
            assert_gear_tip(s.call, wheel, z, turn)
        opened = s.reopen(scratch / "Herringbone gear.maccad")
        assert s.features()[-1]["parameters"]["herringbone"]
        flipped = s.edit("set_parameters", parameters=parameters(-28))
        assert_gear_tip(s.call, wheel, 20, -twist)
        assert_gear_tip(s.call, wheel, 40, 0)
        straight = s.edit("set_parameters", parameters=parameters(0))
        assert s.features()[-1]["parameters"]["herringbone"]
        assert_gear_tip(s.call, wheel, 40, 0)
        edited = s.call("spur_gear", revision=straight["revision"], replace=wheel["featureID"], **gear,
                      herringbone=False, helixAngleDegrees=-28, formulas={})
        single = s.wait_plan(edited, "ready")["results"][0]
        assert single["bodyID"] == stock["id"] and not single["herringbone"]
        assert math.isclose(single["maximumHelixAngleDegrees"], math.degrees(math.atan(math.pi / 4)))
        assert math.isclose(single["faceTwistDegrees"], -2 * math.degrees(twist))
        s.apply(edited)
        assert_gear_tip(s.call, wheel, 40, -2 * twist)
        s.save()


def check_gear_profile_shift(client, scratch):
    with Doc.new(client) as s:
        shift = lambda x: dict(name="pinion_shift", kind="number", formula=dict(text=str(x), lengthUnit="mm"))
        pinion = dict(teeth=12, module=2, faceWidth=8, boreDiameter=8, toothThinning=0.05)
        steps = [
            step("set_parameters", parameters=[shift(0.30)]),
            step("spur_gear", "pinion", **pinion, profileShift=0.4, formulas={"profileShift": "pinion_shift"})]
        ready = s.steps(steps)
        gear = ready["results"][-1]
        assert gear["profileShift"] == 0.3 and gear["profileShiftMM"] == 0.6
        assert gear["pitchDiameterMM"] == 24 and math.isclose(gear["tipDiameterMM"], 29.2)
        assert math.isclose(gear["rootDiameterMM"], 20.2)
        assert math.isclose(gear["pitchToothThicknessMM"], math.pi + 1.2 * math.tan(math.radians(20)) - 0.05)
        (body,) = s.apply(ready)["bodies"]
        assert_body_bounds(body, [-14.6, -14.6, 0], [14.6, 14.6, 8], tolerance=1e-6)
        saved = s.reopen(scratch / "Shifted pinion.maccad")
        changed = s.set_params(shift(0.45))
        (larger,) = changed["bodies"]
        assert larger["id"] == body["id"] and larger["featureID"] == gear["featureID"]
        edges = s.call("get_topology", body=body["id"], kind="edge", filter=dict(curve="circle"), limit=500)
        assert {round(e["radiusMM"], 6) for e in edges["items"]} == {4, 10.4, 14.9}
        # A shift below the undercut limit or one with length units must leave the saved binding intact.
        for formula in ["0.29", "0.4 mm"]:
            s.preview("spur_gear", "failed", **pinion, replace=gear["featureID"], profileShift=0.4, formulas={"profileShift": formula})
        proposal = s.edit("spur_gear", replace=gear["featureID"], teeth=36, module=2, faceWidth=8, profileShift=-0.45, formulas={})
        wheel = s.wait_plan(proposal, "ready")["results"][0]
        assert wheel["bodyID"] == body["id"] and math.isclose(wheel["profileShiftMM"], -0.9)
        assert math.isclose(wheel["tipDiameterMM"], 74.2)
        s.cancel(proposal)
        s.save()


def check_internal_spur_gear(client, scratch):
    with Doc.new(client) as s:
        gear = lambda expected="ready", **args: s.preview("spur_gear", expected, **args)

        rim = lambda mm: param("ring_wall", mm)
        blank = dict(teeth=36, module=2, faceWidth=8)
        ring = dict(blank, rimThickness=2)
        for bad in [dict(teeth=33), dict(boreDiameter=1), dict(formulas={"boreDiameter": "0 mm"}),
                    dict(profileShift=0.1), dict(formulas={"profileShift": "0"}),
                    dict(faceWidth=60, helixAngleDegrees=45), dict(formulas={"helixAngleDegrees": "5 mm"}),
                    dict(formulas={"rimThickness": "0.05 mm"})]:
            gear("failed", **dict(ring, **bad))
        gear("failed", **blank, formulas={"rimThickness": "3 mm"})
        steps = [
            step("set_parameters", parameters=[rim(3)]),
            step("spur_gear", "ring", **ring, formulas={"rimThickness": "ring_wall", "toothThinning": "0.1 mm", "phaseDegrees": "-5 deg"})]
        plan = s.steps(steps)
        record = plan["results"][-1]
        assert record["style"] == "internal" and record["rimThicknessMM"] == 3
        assert "profileShift" not in record and "profileShiftMM" not in record
        assert record["helixAngleDegrees"] == record["faceTwistDegrees"] == record["centerTwistDegrees"] == 0
        assert not record["herringbone"] and math.isclose(record["maximumHelixAngleDegrees"], 45)
        assert "boreDiameterMM" not in record and "maximumBoreDiameterMM" not in record
        assert record["pitchDiameterMM"] == 72 and record["tipDiameterMM"] == 68
        assert record["rootDiameterMM"] == 77 and record["outsideDiameterMM"] == 83
        assert math.isclose(record["phaseDegrees"], -5) and math.isclose(record["pitchToothThicknessMM"], math.pi - 0.1)
        applied = s.apply(plan)
        (body,) = applied["bodies"]
        assert body["solidCount"] == 1 and body["id"] == record["bodyID"]
        assert_body_bounds(body, [-41.5, -41.5, 0], [41.5, 41.5, 8], tolerance=1e-6)
        # Check the modeled tooth tips, roots and rim independently of the preview dimensions.
        edges = s.call("get_topology", body=body["id"], kind="edge", filter=dict(curve="circle"), limit=500)
        assert {round(e["radiusMM"], 6) for e in edges["items"]} == {34, 38.5, 41.5}
        saved = s.reopen(scratch / "Internal spur gear.maccad")
        assert saved["bodies"] == [body]
        (thicker,) = s.set_params(rim(5))["bodies"]
        assert thicker["id"] == body["id"]
        added = 8 * math.pi * (43.5**2 - 41.5**2)
        assert math.isclose(thicker["volumeMM3"] - body["volumeMM3"], added, abs_tol=1e-4)

        # Switch to external teeth without carrying the old rim binding into the bore.
        edit = gear(replace=record["featureID"], **blank, boreDiameter=10, formulas={})
        external = edit["results"][0]
        assert external["style"] == "external" and "rimThicknessMM" not in external and external["boreDiameterMM"] == 10
        assert external["tipDiameterMM"] == external["outsideDiameterMM"] == 76
        (wheel,) = s.apply(edit)["bodies"]
        assert wheel["id"] == body["id"] and wheel["featureID"] == record["featureID"]
        feature = s.features()[-1]
        assert "rimThickness" not in feature["parameters"] and not feature.get("expressions")
        s.save()


def check_helical_ring_gear(client, scratch):
    with Doc.new(client) as s:
        parameters = lambda degrees: [param("helix", degrees, "angle")]
        common = dict(module=2, faceWidth=20, toothThinning=0.14, herringbone=True, formulas={"helixAngleDegrees": "helix"})
        ring = dict(common, teeth=54, rimThickness=10.5)
        steps = [
            step("set_parameters", parameters=parameters(25)),
            step("spur_gear", "ring", **ring),
            step("spur_gear", "planet", **common, teeth=18, boreDiameter=9, phaseDegrees=10),
            step("move_body", body="$planet.bodyID", translationMM=[36, 0, 0]),
            step("spur_gear", "sun", **dict(common, teeth=18, boreDiameter=10, formulas={"helixAngleDegrees": "-helix"})),
        ]
        plan = s.steps(steps)
        _, rim, planet, _, sun = plan["results"]
        assert rim["style"] == "internal" and rim["pitchDiameterMM"] == 108 and rim["outsideDiameterMM"] == 134
        assert "boreDiameterMM" not in rim and "profileShift" not in rim
        turn = 10 * math.tan(math.radians(25)) / 54
        model = s.apply(plan)
        assert len(model["bodies"]) == 3
        for gear, factor, x in [(rim, 1, 0), (planet, 3, 36), (sun, -3, 0)]:
            assert gear["herringbone"] and gear["faceTwistDegrees"] == 0
            assert math.isclose(gear["helixAngleDegrees"], math.copysign(25, factor))
            assert math.isclose(gear["centerTwistDegrees"], math.degrees(factor * turn))
            assert_gear_tip(s.call, gear, 10, factor * turn, x=x)
        assert_gear_tip(s.call, rim, 20, 0)
        opened = s.reopen(scratch / "Helical ring gear.maccad")
        flipped = s.edit("set_parameters", parameters=parameters(-25))
        assert_gear_tip(s.call, rim, 10, -turn)
        assert_gear_tip(s.call, planet, 10, -3 * turn, x=36)
        single = dict(ring, herringbone=False, helixAngleDegrees=-25, formulas={})
        change = s.call("spur_gear", revision=flipped["revision"], replace=rim["featureID"], **single)
        edited, = s.wait_plan(change, "ready")["results"]
        assert edited["bodyID"] == rim["bodyID"] and edited["featureID"] == rim["featureID"]
        assert not edited["herringbone"] and math.isclose(edited["faceTwistDegrees"], -2 * math.degrees(turn))
        s.apply(change)
        assert_gear_tip(s.call, rim, 20, -2 * turn)
        s.save()


def check_gear_rack(client, scratch):
    with Doc.new(client) as s:
        travel = lambda value: param("rack_offset", value)
        rack = dict(teeth=16, module=2, faceWidth=8, baseThickness=4, toothThinning=0.1)
        s.preview("gear_rack", "failed", **dict(rack, toothThinning=0.51))
        s.preview("gear_rack", "failed", **rack, formulas={"travel": "10001 mm"})
        steps = [
            step("set_parameters", parameters=[travel(-3)]),
            step("gear_rack", "rack", teeth=12, module=1, faceWidth=5, baseThickness=3, formulas={"teeth": "8 * 2", "module": "2 mm", "faceWidth": "8 mm", "baseThickness": "4 mm",
                             "travel": "rack_offset", "toothThinning": "0.1 mm"}),
        ]
        plan = s.steps(steps)
        record = plan["results"][-1]
        length = 16 * 2 * math.pi
        assert record["teeth"] == 16 and record["travelMM"] == -3 and record["baseThicknessMM"] == 4, record
        assert not record["herringbone"] and record["helixAngleDegrees"] == record["spanShiftMM"] == 0
        assert math.isclose(record["lengthMM"], length) and math.isclose(record["circularPitchMM"], 2 * math.pi)
        assert math.isclose(record["pitchToothThicknessMM"], math.pi - 0.1) and record["overallHeightMM"] == 8.5
        applied = s.apply(plan)
        (original,) = applied["bodies"]
        assert original["id"] == record["bodyID"] and original["solidCount"] == 1
        assert_body_bounds(original, [-3 - length/2, -6.5, 0], [-3 + length/2, 2, 8])
        # The mean width of a trapezoidal tooth occurs 0.25 mm below its pitch line.
        tooth_area = 4.5 * (math.pi - 0.1 + 0.5 * math.tan(math.radians(20)))
        assert math.isclose(original["volumeMM3"], 8 * (length * 4 + 16 * tooth_area))
        (moved,) = s.set_params(travel(7.5))["bodies"]
        assert moved["id"] == original["id"] and math.isclose(moved["volumeMM3"], original["volumeMM3"])
        assert_body_bounds(moved, [7.5 - length/2, -6.5, 0], [7.5 + length/2, 2, 8])
        s.preview("spur_gear", "failed", replace=record["featureID"], teeth=24, module=2, faceWidth=8, formulas={})
        replacement = dict(rack, baseThickness=6, travel=7.5, replace=record["featureID"])
        s.preview("gear_rack", "failed", **replacement)
        proposal = s.preview("gear_rack", **replacement, formulas={})
        assert proposal["results"][0]["featureID"] == record["featureID"]
        accepted = s.apply(proposal)
        (thicker,) = accepted["bodies"]
        assert thicker["id"] == moved["id"] and math.isclose(thicker["volumeMM3"] - moved["volumeMM3"], 2 * length * 8)
        assert s.undo()["bodies"] == [moved]
        saved = s.reopen(scratch / "Gear rack.maccad")
        assert saved["bodies"] == [moved]
        feature = s.features()[-1]
        assert feature["type"] == "gearRack" and feature["id"] == record["featureID"] and len(feature["expressions"]) == 6


def check_gear_rack_extensions(client, scratch):
    with Doc.new(client) as s:
        pad = lambda value: param("mount_pad", value)
        rack = dict(teeth=9, module=2, faceWidth=8, baseThickness=4, travel=4)
        for bad in [dict(leftExtension="-1 mm"), dict(rightExtension="1001 mm")]:
            s.preview("gear_rack", "failed", **rack, formulas=bad)
        steps = [
            step("set_parameters", parameters=[pad(12)]),
            step("gear_rack", **rack, leftExtension=8, rightExtension=14)]
        plan = s.steps(steps)
        record = plan["results"][-1]
        length = 18 * math.pi
        left, right = 4 - length / 2, 4 + length / 2
        assert record["leftExtensionMM"] == 8 and record["rightExtensionMM"] == 14
        assert math.isclose(record["toothedLengthMM"], length) and math.isclose(record["lengthMM"], length + 22)
        assert math.isclose(record["leftEndMM"], left - 8) and math.isclose(record["rightEndMM"], right + 14)
        applied = s.apply(plan)
        (stock,) = applied["bodies"]
        assert_body_bounds(stock, [left - 8, -6.5, 0], [right + 14, 2, 8])

        # The center tooth and its selection reference must stay put as one end grows.
        def center_tip():
            return s.call("get_topology", body=record["bodyID"], kind="face", expectedCount=1,
                        filter=dict(surface="plane", nearPointMM=[4, 2, 4], withinMM=0.001))["items"][0]["selector"]

        tip = center_tip()
        edit = s.preview("gear_rack", replace=record["featureID"], **rack, formulas=dict(leftExtension="mount_pad", rightExtension="14 mm"))
        assert edit["results"][0]["leftExtensionMM"] == 12 and edit["results"][0]["rightExtensionMM"] == 14
        s.apply(edit)
        saved = s.reopen(scratch / "Rack mounting extensions.maccad")
        (longer,) = s.set_params(pad(18))["bodies"]
        assert longer["id"] == stock["id"] and longer["featureID"] == record["featureID"]
        assert_body_bounds(longer, [left - 18, -6.5, 0], [right + 14, 2, 8])
        assert math.isclose(longer["volumeMM3"] - stock["volumeMM3"], 10 * 4 * 8)
        assert center_tip() == tip
        s.save()


def check_helical_rack(client, scratch):
    with Doc.new(client) as s:
        parameters = lambda angle: [param("helix", angle, "angle")]
        rack = dict(teeth=9, module=2, faceWidth=12, baseThickness=4, travel=4, leftExtension=6, rightExtension=10)
        invalid = client.request("tools/call", name="maccad_gear_rack", arguments=dict(
            rack, document=s.id, revision=0, helixAngleDegrees=45.1))
        assert invalid["error"]["code"] == -32602
        for bad in ["-46 deg", "24 mm"]:
            s.preview("gear_rack", "failed", **rack, formulas=dict(helixAngleDegrees=bad))
        steps = [
            step("set_parameters", parameters=parameters(24)),
            step("gear_rack", **rack, herringbone=True, formulas=dict(helixAngleDegrees="helix"))]
        ready = s.steps(steps)
        gear = ready["results"][-1]
        shift = 6 * math.tan(math.radians(24))
        start, end = 4 - 9 * math.pi - 6, 4 + 9 * math.pi + 10
        assert gear["herringbone"] and math.isclose(gear["helixAngleDegrees"], 24)
        assert math.isclose(gear["spanShiftMM"], shift) and math.isclose(gear["toothedLengthMM"], 18 * math.pi)
        assert math.isclose(gear["lengthMM"], end - start + shift)
        assert math.isclose(gear["leftEndMM"], start) and math.isclose(gear["rightEndMM"], end + shift)

        def check(result, dx, chevron=True):
            body, = result["bodies"]
            assert body["id"] == gear["bodyID"] and body["solidCount"] == 1
            left, right = start + min(0, dx), end + max(0, dx)
            assert_body_bounds(body, [left, -6.5, 0], [right, 2, 12], tolerance=1e-6)
            slope = math.tan(math.radians(20))
            tooth_area = 4.5 * (math.pi + 0.5 * slope)
            assert math.isclose(body["volumeMM3"], 12 * (4 * (right - left) + 9 * tooth_area), rel_tol=1e-7)
            # The middle tooth returns to its initial X at the back face only in chevron mode.
            stations = [(0, 0), (12, 0 if chevron else dx)]
            if chevron and dx:
                stations.append((6, dx))
            for z, delta in stations:
                point = [4 + delta + math.pi / 2 - 2 * slope, 2, z]
                s.call("get_topology", body=body["id"], kind="vertex", expectedCount=1,
                     filter=dict(nearPointMM=point, withinMM=1e-5))

        check(s.apply(ready), shift)
        opened = s.reopen(scratch / "Herringbone rack.maccad")
        definition = s.features()[-1]["parameters"]
        assert definition["herringbone"] and math.isclose(definition["helixAngle"], math.radians(24))
        straight = s.edit("set_parameters", parameters=parameters(0))
        check(straight, 0)
        flipped = s.edit("set_parameters", parameters=parameters(-24))
        check(flipped, -shift)
        edit = s.call("gear_rack", **rack, revision=flipped["revision"], replace=gear["featureID"],
                    helixAngleDegrees=-24, herringbone=False, formulas={})
        single = s.wait_plan(edit, "ready")["results"][0]
        assert not single["herringbone"] and math.isclose(single["spanShiftMM"], -2 * shift)
        assert math.isclose(single["leftEndMM"], start - 2 * shift) and math.isclose(single["rightEndMM"], end)
        check(s.apply(edit), -2 * shift, chevron=False)
        s.save()


def check_gear_pressure_angle(client, scratch):
    with Doc.new(client) as s:
        angle = lambda value: param("mesh_angle", value, "angle")
        pinion = dict(teeth=24, module=2, faceWidth=8, toothThinning=0.1)
        rack = dict(teeth=16, module=2, faceWidth=8, baseThickness=4, toothThinning=0.1)
        binding = dict(pressureAngleDegrees="mesh_angle")
        steps = [
            step("set_parameters", parameters=[angle(25)]),
            step("gear_rack", **rack, formulas=binding),
            step("spur_gear", "pinion", **pinion, formulas=binding),
            step("move_body", body="$pinion.bodyID", translationMM=[0, 24, 0])]
        ready = s.steps(steps)
        rail, gear = ready["results"][1:3]
        for result in [gear, rail]:
            assert math.isclose(result["pressureAngleDegrees"], 25)
            assert math.isclose(result["basePitchMM"], 2 * math.pi * math.cos(math.radians(25)))
        assert gear["pitchDiameterMM"] == 48 and math.isclose(rail["circularPitchMM"], 2 * math.pi)
        applied = s.apply(ready)
        original = {b["id"]: b["volumeMM3"] for b in applied["bodies"]}
        saved = s.reopen(scratch / "Rack and pinion pressure angle.maccad")
        updated = s.set_params(angle(20))
        changed = {b["id"]: b["volumeMM3"] for b in updated["bodies"]}
        assert not math.isclose(original[gear["bodyID"]], changed[gear["bodyID"]])
        # The average rack tooth width increases by 0.5 mm times the difference in flank slopes.
        delta = 8 * 16 * 4.5 * 0.5 * (math.tan(math.radians(25)) - math.tan(math.radians(20)))
        assert math.isclose(original[rail["bodyID"]] - changed[rail["bodyID"]], delta, abs_tol=1e-5)

        def edit(tool, result, status="failed", **args):
            trial = s.call(tool, revision=updated["revision"], replace=result["featureID"], **args)
            return s.wait_plan(trial, status)

        edit("spur_gear", gear, **pinion, pressureAngleDegrees=14.5, formulas={})
        ring = dict(pinion, teeth=36, rimThickness=3)
        edit("spur_gear", gear, **ring, formulas={"pressureAngleDegrees": "15 deg"})
        edit("gear_rack", rail, **rack, formulas={"pressureAngleDegrees": "25.1 deg"})
        lower = edit("gear_rack", rail, "ready", **rack, pressureAngleDegrees=14.5, formulas={})
        assert math.isclose(lower["results"][0]["pressureAngleDegrees"], 14.5)
        s.cancel(lower)
        replacement = edit("spur_gear", gear, "ready", **ring, pressureAngleDegrees=25, formulas={})
        record = replacement["results"][0]
        assert record["style"] == "internal" and record["bodyID"] == gear["bodyID"]
        assert math.isclose(record["pressureAngleDegrees"], 25) and math.isclose(record["basePitchMM"], rail["basePitchMM"])
        s.cancel(replacement)
        s.save()


def check_helical_coil(client, scratch):
    with Doc.new(client) as s:
        preview = lambda status="ready", **args: s.preview("helical_coil", status, **args)

        turns = lambda value: dict(name="winding", kind="number", formula=dict(text=str(value), lengthUnit="mm"))
        coil = dict(meanDiameter=20, wireDiameter=2, pitch=5, turns=1.25)
        for bad in [dict(wireDiameter=11, pitch=30), dict(pitch=2), dict(pitch=400, turns=30),
                    dict(formulas={"turns": "0.1"})]:
            preview("failed", **dict(coil, **bad))
        steps = [
            step("set_parameters", parameters=[turns(1.25)]),
            step("helical_coil", "coil", meanDiameter=16, wireDiameter=1, pitch=4, turns=1, formulas={"meanDiameter": "20 mm", "wireDiameter": "2 mm", "pitch": "5 mm",
                             "turns": "winding", "phaseDegrees": "90 deg"})]
        plan = s.steps(steps)
        record = plan["results"][-1]
        per_turn = math.hypot(20 * math.pi, 5)
        axial = 20 * math.pi / per_turn
        assert record["turns"] == 1.25 and record["hand"] == "right" and math.isclose(record["phaseDegrees"], 90)
        assert record["outerDiameterMM"] == 22 and record["innerDiameterMM"] == 18 and record["riseMM"] == 6.25
        assert math.isclose(record["wireLengthMM"], 1.25 * per_turn)
        assert math.isclose(record["overallHeightMM"], 6.25 + 2 * axial)
        applied = s.apply(plan)
        (body,) = applied["bodies"]
        assert body["id"] == record["bodyID"] and body["solidCount"] == 1
        assert math.isclose(body["volumeMM3"], math.pi * 1.25 * per_turn, rel_tol=2e-4), body

        # Both quarter turns start on +Y. Their end centers land on opposite sides of X.
        changed = s.set_params(turns(0.25))
        (right,) = changed["bodies"]
        across = 5 / per_turn
        assert_body_bounds(right, [-11, -across, -axial], [across, 11, 1.25 + axial], tolerance=0.002)
        replacement = dict(coil, turns=0.25, hand="left", phaseDegrees=90, replace=record["featureID"])
        preview("failed", **replacement)
        edit = preview(**replacement, formulas={})
        assert edit["results"][0]["hand"] == "left"
        accepted = s.apply(edit)
        (left,) = accepted["bodies"]
        assert left["id"] == right["id"] == body["id"] and left["featureID"] == record["featureID"]
        assert_body_bounds(left, [-across, -across, -axial], [11, 11, 1.25 + axial], tolerance=0.002)
        assert math.isclose(left["volumeMM3"], math.pi * 0.25 * per_turn, rel_tol=2e-4), left
        assert s.undo()["bodies"] == [right]
        saved = s.reopen(scratch / "Helical coil.maccad")
        assert saved["bodies"] == [right]
        feature = s.features()[-1]
        assert feature["type"] == "helicalCoil" and feature["id"] == record["featureID"] and len(feature["expressions"]) == 5


def check_hollow_coil(client, scratch):
    with Doc.new(client) as s:
        coil = dict(meanDiameter=20, wireDiameter=2, pitch=5, turns=1.25)
        wall = lambda value: param("tube_wall", value)
        for bad in [dict(wallThickness=1), dict(formulas={"wallThickness": "0.25 mm"}),
                    dict(wallThickness=0.25, formulas={"wallThickness": "1 mm"})]:
            s.preview("helical_coil", "failed", **coil, **bad)
        steps = [
            step("set_parameters", parameters=[wall(0.25)]),
            step("helical_coil", **coil, wallThickness=0.2, formulas={"wallThickness": "tube_wall"})]
        plan = s.steps(steps)
        tube = plan["results"][-1]
        assert tube["section"] == "hollowTube" and tube["wallThicknessMM"] == 0.25 and tube["tubeInnerDiameterMM"] == 1.5
        assert tube["outerDiameterMM"] == 22 and tube["innerDiameterMM"] == 18
        solid_volume = math.pi * math.hypot(20 * math.pi, 5) * 1.25
        applied = s.apply(plan)
        (body,) = applied["bodies"]
        assert body["solidCount"] == 1 and math.isclose(body["volumeMM3"], solid_volume * (1 - 0.75**2), rel_tol=2e-4)
        saved = s.reopen(scratch / "Hollow coil.maccad")
        assert saved["bodies"] == [body]
        thicker = s.set_params(wall(0.5))
        (updated,) = thicker["bodies"]
        assert math.isclose(updated["volumeMM3"], solid_volume * (1 - 0.5**2), rel_tol=2e-4)

        # Dropping both the wall and its formula restores solid wire in the same body.
        edit = s.preview("helical_coil", replace=tube["featureID"], **coil, formulas={})
        wire = edit["results"][0]
        assert wire["section"] == "solidWire" and "wallThicknessMM" not in wire and "tubeInnerDiameterMM" not in wire
        (solid,) = s.apply(edit)["bodies"]
        assert solid["id"] == updated["id"] == body["id"] and solid["featureID"] == tube["featureID"]
        assert math.isclose(solid["volumeMM3"], solid_volume, rel_tol=2e-4)
        feature = s.features()[-1]
        assert "wallThickness" not in feature["parameters"] and not feature.get("expressions")
        s.save()


def assert_coil_geometry(call, model, definition, receipt=None):
    (body,) = model["bodies"]
    assert body["solidCount"] == 1
    turns, width = definition["turns"], definition["wireDiameter"]
    if "stripThickness" in definition:
        depth = definition["stripThickness"]
        area = width * depth
    else:
        depth = width
        bore = width / 2 - definition.get("wallThickness", width / 2)
        area = math.pi * ((width / 2)**2 - bore**2)
    start_d = definition["meanDiameter"]
    end_d = definition.get("endMeanDiameter", start_d)
    pitch = definition["pitch"]
    end_pitch = definition.get("endPitch", pitch)
    average = (pitch + end_pitch) / 2
    rise = turns * average
    radial = (end_d - start_d) / (2 * turns)

    # Integrate axial, radial and tangential travel per turn at interval midpoints.
    def speed(fraction):
        diameter = start_d + (end_d - start_d) * fraction
        return math.hypot(pitch + (end_pitch - pitch) * fraction, radial, math.pi * diameter)

    samples = 2048
    length = turns * math.fsum(speed((i + 0.5) / samples) for i in range(samples)) / samples
    assert math.isclose(body["volumeMM3"], area * length, rel_tol=2e-4), body

    # Each end is cut normal to the local tangent.
    lower = -depth / 2 * math.hypot(math.pi * start_d, radial) / speed(0)
    upper = rise + depth / 2 * math.hypot(math.pi * end_d, radial) / speed(1)
    assert math.isclose(body["minimumMM"][2], lower, abs_tol=0.002)
    assert math.isclose(body["maximumMM"][2], upper, abs_tol=0.002)
    sign = -1 if definition.get("hand") == "left" else 1
    angle = math.radians(definition.get("phaseDegrees", 0)) + sign * 2 * math.pi * turns
    end = [end_d / 2 * math.cos(angle), end_d / 2 * math.sin(angle), rise]
    call("get_topology", body=body["id"], kind="face", expectedCount=1,
         filter=dict(surface="plane", nearPointMM=end, withinMM=0.002))
    if receipt:
        assert math.isclose(receipt["wireLengthMM"], length, rel_tol=1e-7)
        assert math.isclose(receipt["overallHeightMM"], upper - lower, abs_tol=1e-7)
        assert math.isclose(receipt["averagePitchMM"], average) and math.isclose(receipt["riseMM"], rise)
    return body


def check_conical_coil(client, scratch):
    with Doc.new(client) as s:
        coil = dict(meanDiameter=20, wireDiameter=2, pitch=5, turns=1.25)
        diameter = lambda mm: param("end_size", mm)
        for bad in [dict(endMeanDiameter=3), dict(formulas={"endMeanDiameter": "12 mm"}),
                    dict(endMeanDiameter=12, formulas={"endMeanDiameter": "501 mm"})]:
            s.preview("helical_coil", "failed", **coil, **bad)
        steps = [
            step("set_parameters", parameters=[diameter(12)]),
            step("helical_coil", **coil, wallThickness=0.25, endMeanDiameter=16, formulas={"endMeanDiameter": "end_size"})]
        plan = s.steps(steps)
        tube = plan["results"][-1]
        assert tube["section"] == "hollowTube" and tube["tubeInnerDiameterMM"] == 1.5
        assert tube["meanDiameterMM"] == 20 and tube["endMeanDiameterMM"] == 12
        assert tube["innerDiameterMM"] == 10 and tube["outerDiameterMM"] == 22 and tube["riseMM"] == 6.25

        def check(model, end, wall, receipt=None):
            definition = dict(coil, endMeanDiameter=end)
            if wall:
                definition["wallThickness"] = wall
            body = assert_coil_geometry(s.call, model, definition, receipt)
            assert body["id"] == tube["bodyID"] and body["featureID"] == tube["featureID"]

        check(s.apply(plan), 12, 0.25, tube)
        saved = s.reopen(scratch / "Tapered coil.maccad")
        wider = s.set_params(diameter(28))
        check(wider, 28, 0.25)
        edit = s.preview("helical_coil", replace=tube["featureID"], **coil, endMeanDiameter=28, formulas={})
        solid = edit["results"][0]
        assert solid["section"] == "solidWire" and solid["innerDiameterMM"] == 18 and solid["outerDiameterMM"] == 30
        applied = s.apply(edit)
        check(applied, 28, 0, solid)
        reset = s.preview("helical_coil", replace=tube["featureID"], **coil)
        assert "endMeanDiameterMM" not in reset["results"][0]
        check(s.apply(reset), 20, 0)
        s.save()


def check_variable_pitch_coil(client, scratch):
    with Doc.new(client) as s:
        coil = dict(meanDiameter=20, wireDiameter=2, pitch=5, turns=1.25)
        pitch = lambda value: param("exit_pitch", value)

        # Constant-diameter winding with insufficient end clearance or excessive change over a quarter turn.
        for bad in [dict(endPitch=2), dict(turns=0.25, endPitch=115), dict(formulas={"endPitch": "13 mm"}),
                    dict(endPitch=13, formulas={"endPitch": "501 mm"})]:
            s.preview("helical_coil", "failed", **dict(coil, **bad))
        tube = dict(coil, endMeanDiameter=12, wallThickness=0.25)
        steps = [
            step("set_parameters", parameters=[pitch(13)]),
            step("helical_coil", **tube, endPitch=9, formulas={"endPitch": "exit_pitch"})]
        plan = s.steps(steps)
        record = plan["results"][-1]
        assert record["pitchMM"] == 5 and record["endPitchMM"] == 13 and record["riseMM"] == 11.25
        applied = s.apply(plan)
        original = assert_coil_geometry(s.call, applied, dict(tube, endPitch=13), record)
        saved = s.reopen(scratch / "Variable pitch coil.maccad")
        tighter = s.set_params(pitch(3))
        changed = assert_coil_geometry(s.call, tighter, dict(tube, endPitch=3))
        assert changed["id"] == original["id"]

        # Explicit equality keeps the editable end dimension. Omitting it restores a single pitch.
        equal = s.preview("helical_coil", replace=record["featureID"], **tube, endPitch=5, formulas={})
        assert equal["results"][0]["endPitchMM"] == equal["results"][0]["averagePitchMM"] == 5
        s.cancel(equal)
        reset = s.preview("helical_coil", replace=record["featureID"], **tube, formulas={})
        receipt = reset["results"][0]
        assert "endPitchMM" not in receipt and receipt["endMeanDiameterMM"] == 12 and receipt["section"] == "hollowTube"
        restored = assert_coil_geometry(s.call, s.apply(reset), tube, receipt)
        assert restored["id"] == original["id"] and restored["featureID"] == record["featureID"]
        feature = s.features()[-1]
        assert "endPitch" not in feature["parameters"] and not feature.get("expressions")
        s.save()


def check_strip_coil(client, scratch):
    with Doc.new(client) as s:
        coil = dict(meanDiameter=30, wireDiameter=6, pitch=4, turns=1.25)
        gauge = lambda value: param("gauge", value)

        # A strip can be wider than the pitch. Its thickness still needs clearance.
        strip = dict(coil, stripThickness=1)
        for bad in [dict(wallThickness=0.5), dict(endPitch=4), dict(endMeanDiameter=30),
                    dict(formulas={"stripThickness": "4 mm"})]:
            s.preview("helical_coil", "failed", **strip, **bad)
        wire = dict(coil, wireDiameter=2)
        s.preview("helical_coil", "failed", **wire, formulas={"stripThickness": "1 mm"})
        steps = [
            step("set_parameters", parameters=[gauge(1.25)]),
            step("helical_coil", **strip, formulas={"stripThickness": "gauge"})]
        plan = s.steps(steps)
        record = plan["results"][-1]
        assert record["section"] == "rectangularStrip" and record["stripThicknessMM"] == 1.25
        assert record["stripWidthMM"] == record["wireDiameterMM"] == 6 and record["innerDiameterMM"] == 24
        assert "wallThicknessMM" not in record and "tubeInnerDiameterMM" not in record
        corner = math.hypot(36, 1.25 * 4 / math.hypot(30 * math.pi, 4))
        assert math.isclose(record["outerDiameterMM"], corner)
        applied = s.apply(plan)
        original = assert_coil_geometry(s.call, applied, dict(coil, stripThickness=1.25), record)
        saved = s.reopen(scratch / "Strip coil.maccad")
        thicker = s.set_params(gauge(1.5))
        changed = assert_coil_geometry(s.call, thicker, dict(coil, stripThickness=1.5))
        assert changed["id"] == original["id"] == record["bodyID"]
        reset = s.preview("helical_coil", replace=record["featureID"], **wire, formulas={})
        receipt = reset["results"][0]
        assert receipt["section"] == "solidWire" and "stripWidthMM" not in receipt and "stripThicknessMM" not in receipt
        restored = assert_coil_geometry(s.call, s.apply(reset), wire, receipt)
        assert restored["id"] == original["id"] and restored["featureID"] == record["featureID"]
        feature = s.features()[-1]
        assert "stripThickness" not in feature["parameters"] and not feature.get("expressions")
        s.save()


def check_fitted_parts(client, scratch):
    with Doc.new(client) as s:
        preview = lambda expected='ready', **args: s.preview("fitted_part", expected, **args)

        def move(distance):
            source = next(b for b in s.bodies() if b["id"] == body)
            target = dict(kind="body", role="target", bodyId=body, featureId=source["featureID"])
            return s.edit("edit_feature", action="append", feature=dict(type="transform", name="Slide source",
                        inputs=[target], parameters=dict(rotation=[0, 0, 0], translation=[distance, 0, 0])))

        def dimensions(depth):
            return s.edit("set_parameters", parameters=[
                param(name, value)
                for name, value in [("source_depth", depth), ("gap", 2), ("wall", 2)]])

        dimensions(5)
        profile = s.edit("create_sketch", plane="XY", shape="rectangle", width=20, height=10)
        seed = s.edit("extrude", sketch=profile["feature"]["id"], distance=5, distanceFormula="source_depth")["bodies"][0]
        body = seed["id"]
        args = dict(source=body, featureID=seed["featureID"], clearance=1, thickness=1,
                    formulas=dict(clearance="gap", thickness="wall"))
        baseline = s.manifest()
        preview("failed", kind="enclosure", **dict(args, thickness=0))
        preview("failed", kind="sleeve", **dict(args, featureID=profile["feature"]["id"]))
        trial = preview(kind="bracket", **args)
        s.cancel(trial)
        assert s.manifest() == baseline
        fit = None
        for kind, volume in [("enclosure", 2520), ("bracket", 1400), ("sleeve", 1512)]:
            plan = preview(kind=kind, **args)
            record = plan["results"][0]
            assert record["fit"] == dict(kind=kind, clearanceMM=2, thicknessMM=2, followsSource=True)
            if fit:
                assert record["featureID"] == fit["featureID"] and record["bodyID"] == fit["bodyID"]
            fit = record
            applied = s.apply(plan)
            actual = body_by_id(applied, fit["bodyID"])
            assert math.isclose(actual["volumeMM3"], volume)
            model = s.model()
            assert set(model["groupMoveRestrictedIDs"]) == {body, fit["bodyID"]}
            targets = [dict(body=item["id"], featureID=item["featureID"]) for item in applied["bodies"]]
            s.preview("move_bodies", "failed", targets=targets, translationMM=[1, 0, 0])
            gap = s.call("measure", body=body, kind="clearance", otherBody=fit["bodyID"])
            assert math.isclose(gap["distanceMM"], 2) and gap["overlapMM3"] == 0
            args["replace"] = fit["featureID"]
        sleeve = lambda model: body_by_id(model, fit["bodyID"])
        shifted = move(30)
        assert_body_bounds(sleeve(shifted), [26, -4, -2], [54, 14, 7])
        freeze = preview(kind="sleeve", followsSource=False, **args)
        frozen = s.apply(freeze)
        assert sleeve(frozen) == sleeve(shifted)
        assert sleeve(move(40)) == sleeve(frozen)
        changed = dimensions(8)
        assert_body_bounds(sleeve(changed), [26, -4, -2], [54, 14, 10])
        s.undo()
        assert sleeve(s.redo()) == sleeve(changed)
        reopened = s.reopen(scratch / "Fitted sleeve.maccad")
        assert reopened["bodies"] == changed["bodies"]


def check_historical_insertion(client, scratch):
    with Doc.new(client) as s:
        stock = s.steps([
            step("create_sketch", "blank", shape="rectangle", plane="XY", width=40, height=20),
            step("extrude", "plate", sketch="$blank", distance=8),
            step("linked_instance", "copy", body="$plate.bodyID", translationMM=[50, 0, 0]),
            step("create_sketch", "pilot", shape="circle", plane="XY", origin=[5, 5], radius=1),
            step("extrude", "local", sketch="$pilot", target="$plate.bodyID", mode="cut", distance=4)])
        _, plate, instance, _, cut = stock["results"]
        anchor = instance["featureID"]
        source = plate["bodyID"]
        s.apply(stock)
        baseline = s.manifest()
        insert = lambda tool, alias, **args: dict(step(tool, alias, **args), beforeFeatureID=anchor)
        steps = [insert("get_topology", "face", body=source, kind="face", filter=dict(extrusionCap="end"), expectedCount=1),
                 insert("create_face_sketch", "profile", support="$face.items.0.selector", shape="circle", radius=3),
                 insert("pocket", "shared", sketch="$profile", target=source, distance=2)]
        s.steps([dict(steps[0], beforeFeatureID=plate["featureID"])], "failed")
        s.steps(steps[:-1] + [dict(steps[-1], arguments=dict(sketch="$profile", target=instance["bodyID"], distance=2))], "failed")
        refused = s.edit("preview_plan", steps=[dict(step("set_units", "unit", unit="mm"), beforeFeatureID=anchor)], error=True)
        assert "historical insertion" in refused
        s.steps(steps[:-1] + [dict(steps[-1], continueBodyHistory=False)], "failed")
        assert s.manifest() == baseline
        trial = s.steps(steps)
        assert trial["results"][0]["featureID"] == plate["featureID"]
        assert trial["results"][-1]["continuedFeatureID"] == cut["featureID"]
        s.cancel(trial)
        assert s.manifest() == baseline
        ready, applied = s.run_steps(steps)
        shared = ready["results"][-1]["featureID"]
        assert applied["revision"] == baseline["revision"] + 1
        volumes = {b["id"]: b["volumeMM3"] for b in applied["bodies"]}
        assert math.isclose(volumes[source], 6400 - 22 * math.pi)
        assert math.isclose(volumes[instance["bodyID"]], 6400 - 18 * math.pi)
        features = s.features()
        assert [f["id"] for f in features[2:5]] == [ready["results"][1]["featureID"], shared, anchor]
        assert features[4]["inputs"][0]["featureId"] == features[-1]["inputs"][1]["featureId"] == shared
        s.undo()
        assert s.features() == baseline["features"]
        s.redo()
        reopened = s.reopen(scratch / "Historical pocket.maccad")
        assert reopened["bodies"] == applied["bodies"]


def check_linked_instances(client, scratch):
    with Doc.new(client) as s:
        accept = lambda plan: s.apply(plan)
        named = lambda **values: s.edit("set_parameters", parameters=[param(k, v) for k, v in values.items()])
        named(height=4, pitch=30)
        sketch = s.edit("create_sketch", plane="XY", shape="rectangle", width=8, height=6)
        seed = s.edit("extrude", sketch=sketch["feature"]["id"], distance=4, distanceFormula="height")["bodies"][0]
        source = dict(body=seed["id"], featureID=seed["featureID"])
        placement = dict(**source, translationMM=[25, 0, 0], rotationDegrees=[0, 0, 90], pivot="centroid",
                         formulas=dict(translationX="pitch"), name="Linked tab")
        s.preview("linked_instance", "failed", **source, pivot="custom")
        s.preview("linked_instance", "failed", body=seed["id"], featureID=sketch["feature"]["id"])
        s.preview("linked_instance", "failed", **source, formulas=dict(pivotX="pitch"))
        plan = s.preview("linked_instance", **placement)
        link = plan["results"][0]
        placed = link["bodyID"]
        assert placed != seed["id"] and link["targetVersions"] == [dict(bodyID=seed["id"], featureID=seed["featureID"])]
        initial = accept(plan)
        copy = lambda model: body_by_id(model, placed)
        assert_body_bounds(copy(initial), [31, -1, 0], [37, 7, 4])
        update = dict(**source, replace=link["featureID"], translationMM=[40, 0, 0], pivot="custom",
                      pivotMM=[0, 0, 0], rotationDegrees=[0, 0, 90])
        s.preview("linked_instance", "failed", **update)
        moved = accept(s.preview("linked_instance", **update, formulas={}))
        assert_body_bounds(copy(moved), [34, 0, 0], [40, 8, 4])
        assert_body_bounds(copy(named(height=7, pitch=32)), [34, 0, 0], [40, 8, 7])
        before = s.manifest()
        s.preview("make_independent", "failed", featureID=seed["featureID"])
        branch = s.preview("make_independent", featureID=link["featureID"])
        proof = branch["results"][0]
        assert proof["bodyID"] == placed and len(proof["copiedFeatureIDs"]) == 2
        assert proof["copiedParameters"] == ["height_copy"], proof
        s.cancel(branch)
        assert s.manifest() == before
        accept(s.preview("make_independent", featureID=link["featureID"]))
        assert len(s.call("parts_list")["rows"]) == 2
        s.undo()
        assert s.features() == before["features"]
        s.redo()
        changed = named(height=3, pitch=32, height_copy=9)
        assert_body_bounds(copy(changed), [34, 0, 0], [40, 8, 9])
        assert math.isclose(next(b["volumeMM3"] for b in changed["bodies"] if b["id"] == seed["id"]), 144)
        reopened = s.reopen(scratch / "Independent tab.maccad")
        assert reopened["bodies"] == changed["bodies"]


def check_parts_list(client, scratch):
    with Doc.new(client) as s:
        profile = s.edit("create_sketch", plane="XY", shape="rectangle", width=12, height=8)
        stock = s.edit("extrude", sketch=profile["feature"]["id"], distance=3)
        body = stock["bodies"][0]
        source = {"role": "target", "kind": "body", "bodyId": body["id"], "featureId": body["featureID"]}
        link = s.edit("edit_feature", action="append", feature={"type": "bodyInstance", "name": "Second", "inputs": [source],
                                    "parameters": {"rotation": [0, 0, 0], "translation": [40, 0, 0]}})
        second = next(b["id"] for b in link["bodies"] if b["id"] != body["id"])
        named = s.edit("set_body", body=body["id"], name='=Shim, "A"')
        hidden = s.edit("set_body", body=second, visible=False)
        before = s.manifest()
        report = s.call("parts_list")
        rev = report["revision"]
        assert rev == hidden["revision"] and report["complete"] and not report["incompleteReasons"]
        assert report["totalQuantity"] == 2 and report["hiddenQuantity"] == 1 and math.isclose(report["totalVolumeMM3"], 576)
        assert not report["hasDensities"] and report["missingDensityCount"] == 2 and report["totalMassKg"] is None
        row, = report["rows"]
        assert row["memberIDs"] == [body["id"], second] and row["sourceFeatureID"] == body["featureID"]
        assert row["part"] == '=Shim, "A"' and row["quantity"] == 2 and row["hiddenQuantity"] == 1
        path = scratch / "Parts.csv"
        path.write_bytes(b"preserve")
        def export(revision, **args):
            return s.call("export_parts_list_csv", revision=revision, path=str(path), **args)

        export(rev, error=True)
        export(rev - 1, overwrite=True, error=True)
        assert path.read_bytes() == b"preserve"
        saved = export(rev, overwrite=True)
        assert saved["rowCount"] == 1 and saved["totalQuantity"] == 2
        with path.open(newline="") as stream:
            item, = csv.DictReader(stream)
        assert item["part"] == "'" + row["part"] and item["quantity"] == "2" and item["hidden_quantity"] == "1"
        assert math.isclose(float(item["unit_volume_mm3"]), 288) and item["source_body_id"] == body["id"]
        assert len(item) == 8 and "total_mass_kg" not in item
        assert s.manifest() == before
        restored = s.undo()
        assert s.call("parts_list")["hiddenQuantity"] == 0

        def weigh(revision, member, density, **changes):
            updated = s.call("set_body", revision=revision, body=member, densityKgM3=density, **changes)
            report = s.call("parts_list")
            assert report["revision"] == updated["revision"] and report["complete"] and report["hasDensities"]
            group, = report["rows"]
            assert group["memberIDs"] == row["memberIDs"] and group["hiddenQuantity"] == 1
            receipt = export(report["revision"], overwrite=True)
            for key in ("totalMassKg", "missingDensityCount", "hasDensities"):
                assert receipt[key] == report[key]
            assert report["totalMassKg"] == group["totalMassKg"]
            with path.open(newline="") as stream:
                record, = csv.DictReader(stream)
            assert int(record["missing_density_count"]) == group["missingDensityCount"] == report["missingDensityCount"]
            for field, column in [("densityKgM3", "density_kg_m3"), ("unitMassKg", "unit_mass_kg"), ("totalMassKg", "total_mass_kg")]:
                if group[field] is None:
                    assert record[column] == ""
                else:
                    assert math.isclose(float(record[column]), group[field])
            return report["revision"], group

        rev, missing = weigh(restored["revision"], second, 2700, visible=False)
        assert missing["missingDensityCount"] == 1 and not missing["hasMixedDensities"]
        assert missing["unitMassKg"] is missing["densityKgM3"] is missing["totalMassKg"] is None
        rev, uniform = weigh(rev, body["id"], 2700)
        assert uniform["densityKgM3"] == 2700 and not uniform["hasMixedDensities"]
        assert math.isclose(uniform["unitMassKg"], 288e-9 * 2700)
        assert math.isclose(uniform["totalMassKg"], 576e-9 * 2700)
        rev, mixed = weigh(rev, second, 7800)
        assert mixed["hasMixedDensities"] and mixed["missingDensityCount"] == 0
        assert mixed["unitMassKg"] is mixed["densityKgM3"] is None
        assert math.isclose(mixed["totalMassKg"], 288e-9 * (2700 + 7800))
        measured = s.edit("measure", kind="mass", bodyIDs=mixed["memberIDs"], useBodyDensities=True)
        assert math.isclose(mixed["totalMassKg"], measured["massKg"])
        s.save(scratch / "Inventory.maccad")


def check_manufacturing(client, scratch):
    with Doc.new(client) as s:
        check = lambda action, **options: s.call("manufacturing_checks", action=action, **options)
        profile = s.edit("create_sketch", plane="XY", shape="rectangle", width=30, height=20)
        stock = s.edit("extrude", sketch=profile["feature"]["id"], distance=16)
        body = stock["bodies"][0]["id"]
        rev = stock["revision"]
        check("run", process="cnc", toolDiameterMM=0, revision=rev, error=True)
        check("run", process="laser", overhangDegrees=45, revision=rev, error=True)
        assert not check("status")["open"]
        for process in ["fdm", "laser"]:
            stage = check("run", process=process, revision=rev)
            report = stage["report"]
            assert report["complete"] and report["scope"] and not report["incompleteReasons"]
            if process == "laser":
                assert report["laserVerifiedBodyIDs"] == [body]
            else:
                assert report["trianglesChecked"] > 0
            assert not check("cancel", sessionID=stage["sessionID"])["open"]
        _, drilled = s.run("hole", diameter=2.5, name="Pilot", depth={"type": "blind", "distance": 12}, placement={"type": "face", "face": {"body": body, "cap": "end"},
                                      "origin": "faceCentroid", "center": [0, 0]})
        rev = drilled["revision"]
        before = s.manifest()
        check("run", process="cnc", revision=rev - 1, error=True)
        report = check("run", process="cnc", revision=rev, toolDiameterMM=4)
        findings = {item["kind"]: item for item in report["report"]["findings"]}
        assert math.isclose(findings["holeReach"]["measuredValue"], 4.8)
        assert findings["holeReach"]["measuredUnit"] == "ratio"
        assert findings["holeDiameter"]["thresholdUnit"] == "mm"
        assert findings["holeDiameter"]["correction"]["valueMM"] == 4
        params = dict(reportID=report["reportID"], findingID=findings["holeDiameter"]["id"])
        check("preview", reportID=report["reportID"], findingID=findings["holeReach"]["id"], error=True)
        check("fit", **params)
        reviewed = check("preview", **params)
        assert reviewed["showingProposed"] and not reviewed["proposed"]["findings"]
        token = dict(reportID=report["reportID"], previewID=reviewed["previewID"])
        assert not check("current", **token)["showingProposed"]
        check("apply", **token, error=True)
        assert check("proposed", **token)["showingProposed"]
        check("cancel", sessionID=report["sessionID"])
        assert s.manifest() == before
        rerun = check("run", process="cnc", revision=rev, toolDiameterMM=4)
        check("apply", **token, error=True)
        params["reportID"] = rerun["reportID"]
        verified = check("preview", **params)
        applied = check("apply", reportID=rerun["reportID"], previewID=verified["previewID"])
        assert not applied["open"] and applied["revision"] == rev + 1
        changed = s.bodies()[0]
        assert changed["id"] == body and changed["volumeMM3"] < drilled["bodies"][0]["volumeMM3"]
        undo = s.undo()
        assert undo["bodies"] == drilled["bodies"]
        s.redo()
        reopened = s.reopen(scratch / "Corrected pilot.maccad")
        final = check("run", process="cnc", revision=reopened["revision"], toolDiameterMM=4)
        assert not final["report"]["findings"]
        check("cancel", sessionID=final["sessionID"])


def check_assembly_mass(client, scratch):
    with Doc.new(client) as s:
        mass = lambda **args: s.call("measure", kind="mass", **args)
        mass(visible=True, error=True)
        square = dict(plane="XY", shape="rectangle", width=10, height=10)
        steps = [
            step("create_sketch", "base", **square),
            step("extrude", sketch="$base", distance=10),
            step("create_component", "arm", name="Arm"),
            step("create_sketch", "pad", **square, componentID="$arm"),
            step("extrude", sketch="$pad", distance=10),
            step("place_component", componentID="$arm", translationMM=[20, 8, -6]),
        ]
        plan = s.steps(steps)
        a, b = [plan["results"][i]["bodyID"] for i in (1, 4)]
        revision = s.apply(plan)["revision"]
        single = mass(body=b)
        assert set(single) == {"volumeMM3", "surfaceAreaMM2", "centroidMM", "inertiaDiagonalMM5", "inertiaOffDiagonalMM5"}
        assert math.dist(single["centroidMM"], [25, 13, -1]) < 1e-8
        pair = mass(visible=True, revision=revision, densityKgM3=2700)
        assert set(pair["bodyIDs"]) == {a, b} and pair["bodyCount"] == 2 and pair["revision"] == revision
        assert math.isclose(pair["volumeMM3"], 2000) and math.isclose(pair["surfaceAreaMM2"], 1200)
        assert pair["densityKgM3"] == 2700 and math.isclose(pair["massKg"], 0.0054)
        assert math.dist(pair["centroidMM"], [15, 9, 2]) < 1e-8
        # Each cube sits ±(10, 4, -3) mm from the shared center. Include the cube's own side²/6 moment.
        for component, moments in [("Diagonal", [100/6 + d for d in (25, 109, 116)]),
                                   ("OffDiagonal", [-40, 30, 12])]:
            assert math.dist(pair[f"inertia{component}MM5"], [2000 * m for m in moments]) < 1e-6
            assert math.dist(pair[f"inertia{component}KgM2"], [0.0054e-6 * m for m in moments]) < 1e-15
        hidden = s.edit("set_body", body=b, visible=False)
        visible = mass(visible=True, revision=hidden["revision"], densityKgM3=2700)
        assert visible["bodyIDs"] == [a] and math.isclose(visible["massKg"], 0.0027)
        selected = mass(bodyIDs=[b, a])
        assert selected["bodyIDs"] == [b, a] and "massKg" not in selected
        assert math.dist(selected["centroidMM"], pair["centroidMM"]) < 1e-8
        for invalid in [{}, dict(visible=False), dict(body=a, visible=True), dict(visible=True, bodyIDs=[a]),
                        dict(bodyIDs=[a, a]), dict(bodyIDs=[a, str(uuid4())]), dict(visible=True, revision=revision)]:
            mass(error=True, **invalid)
        mass(body=a, densityKgM3=0, schema_error=True)
        mass(visible=True, densityKgM3=-1, schema_error=True)
        s.call("measure", kind="clearance", body=a, otherBody=b, densityKgM3=2700, error=True)
        s.save(scratch / "Assembly mass.maccad")


def check_saved_densities(client, scratch):
    with Doc.new(client) as s:
        saved = lambda **args: s.call("measure", kind="mass", useBodyDensities=True, **args)
        steps = []
        for label, origin in [("left", [0, 0]), ("right", [20, 8])]:
            steps.extend([
                step("create_sketch", label, plane="XY", origin=origin, shape="rectangle", width=10, height=10),
                step("extrude", label + "Block", sketch="$" + label, distance=10)])
        steps.append(step("set_body", body="$leftBlock.bodyID", densityKgM3=1000))
        plan = s.steps(steps)
        a, b = [plan["results"][i]["bodyID"] for i in (1, 3)]
        assert plan["results"][-1]["densityKgM3"] == 1000
        revision = s.apply(plan)["revision"]
        assert b in saved(visible=True, error=True)
        assert math.isclose(saved(body=a)["massKg"], 0.001)
        for density in (0, -1):
            s.call("set_body", body=b, revision=revision, densityKgM3=density, schema_error=True)
        s.call("set_body", body=b, revision=revision, densityKgM3=3000, clearDensity=True, error=True)
        revision = s.edit("set_body", body=b, densityKgM3=3000)["revision"]
        saved(visible=True, densityKgM3=2700, error=True)
        result = saved(visible=True)
        assert result["useBodyDensities"] and math.isclose(result["massKg"], 0.004)
        assert {"densityKgM3", "inertiaDiagonalMM5", "inertiaOffDiagonalMM5"}.isdisjoint(result)
        assert math.dist(result["centroidMM"], [20, 11, 5]) < 1e-8
        # The parallel-axis term for two masses is their reduced mass times separation squared.
        expected = [(0.004 * 100 / 6 + 0.00075 * square) * 1e-6 for square in (64, 400, 464)]
        assert math.dist(result["inertiaDiagonalKgM2"], expected) < 1e-15
        assert math.dist(result["inertiaOffDiagonalKgM2"], [-1.2e-7, 0, 0]) < 1e-15
        uniform = s.call("measure", kind="mass", visible=True, densityKgM3=2700)
        assert math.dist(uniform["centroidMM"], [15, 9, 5]) < 1e-8
        s.edit("set_body", body=b, name="Insert", visible=False, appearance="steel", additionalBodies=[a])
        s.reopen(scratch / "Saved densities.maccad")
        model = s.model()
        records = {r["id"]: r for r in model["manifest"]["bodies"]}
        assert records[a]["densityKgM3"] == 1000 and records[b]["densityKgM3"] == 3000
        assert records[a]["appearance"] == records[b]["appearance"] == "steel" and records[b]["name"] == "Insert"
        assert math.isclose(saved(visible=True)["massKg"], 0.001)
        assert math.dist(saved(bodyIDs=[b, a])["centroidMM"], result["centroidMM"]) < 1e-8
        s.call("set_body", body=b, revision=model["document"]["revision"], clearDensity=True)
        assert "Insert" in saved(bodyIDs=[a, b], error=True)
        assert math.isclose(s.call("measure", kind="mass", body=b, densityKgM3=3000)["massKg"], 0.003)
        s.save()


def check_geometry_measurements(client, scratch):
    with Doc.new(client) as s:
        steps = []
        for i, origin in enumerate([[0, 0], [28, 0], [-40, 0], [-30, 10], [-20, 0]]):
            shape = dict(shape="rectangle", width=20, height=10) if i < 2 else dict(shape="circle", radius=3)
            steps.extend([step("create_sketch", f"s{i}", plane="XY", origin=origin, **shape),
                          step("extrude", f"b{i}", sketch=f"$s{i}", distance=4)])
        for i in range(2):
            steps.append(step("get_topology", f"top{i}", body=f"$b{i}.bodyID", kind="face", filter={"extrusionCap": "end"}, expectedCount=1))
        steps.append(step("measure_geometry", mode="distance", selections=[dict(kind="face", selector=f"$top{i}.items.0.selector") for i in range(2)]))
        plan = s.edit("preview_plan", steps=steps)
        proof = s.wait_plan(plan, "ready")
        assert math.isclose(proof["results"][-1]["distanceMM"], 8)
        model = s.apply(plan)
        before = s.manifest()
        ids = [proof["results"][2*i + 1]["bodyID"] for i in range(5)]

        def pick(i, kind, point, **filters):
            result = s.call("get_topology", body=ids[i], kind=kind, expectedCount=1,
                                 filter=dict(nearPointMM=point, withinMM=0.001, **filters))
            return dict(kind=kind, selector=result["items"][0]["selector"])

        def measure(mode, *items, **options):
            return s.call("measure_geometry", revision=model["revision"],
                               mode=mode, selections=list(items), **options)

        top = pick(0, "face", [10, 5, 4])
        side = pick(0, "face", [20, 5, 2])
        edge = pick(0, "edge", [20, 5, 4])
        corner = pick(0, "vertex", [20, 0, 4])
        other = pick(1, "face", [38, 5, 4])
        far_edge = pick(1, "edge", [28, 5, 4])
        far_corner = pick(1, "vertex", [28, 0, 4])
        for first, second in [(edge, far_edge), (edge, other), (corner, other), (corner, far_edge), (corner, far_corner)]:
            for a, b, dx in [(first, second, 8), (second, first, -8)]:
                span = measure("distance", a, b)
                assert math.isclose(span["distanceMM"], 8) and math.isclose(span["deltaMM"][0], dx), span
        assert math.isclose(measure("angle", top, side)["angleDegrees"], 90)
        assert math.isclose(measure("angle", edge, far_edge)["angleDegrees"], 0, abs_tol=1e-7)
        assert math.isclose(measure("wallThickness", top, pointMM=[10, 5, 4])["distanceMM"], 4)
        rims = [pick(i, "edge", p, curve="circle") for i, p in enumerate([[-40, 0, 4], [-30, 10, 4], [-20, 0, 4]], 2)]
        assert math.isclose(measure("diameter", rims[0])["diameterMM"], 6)
        cylinder = pick(2, "face", [-40, 0, 2], surface="cylinder")
        assert math.isclose(measure("diameter", cylinder)["diameterMM"], 6)
        cap = pick(2, "face", [-40, 0, 4], surface="plane")
        measure("diameter", cap, error=True)
        assert math.isclose(measure("centerDistance", rims[0], rims[2])["distanceMM"], 20)
        pitch = measure("pitchCircle", *rims)
        assert math.isclose(pitch["diameterMM"], 20) and math.dist(pitch["centerMM"], [-30, 0, 4]) < 1e-7
        measure("distance", top, top, error=True)
        measure("angle", corner, edge, error=True)
        measure("diameter", edge, error=True)
        measure("wallThickness", side, error=True)
        scan = measure("wallMap", top, resolution=16, minimumWallMM=4)
        assert scan["sampled"] and scan["measured"] == 128 and scan["belowLimit"] == scan["unresolved"] == 0
        assert math.isclose(scan["sampledMinimumMM"], 4) and math.isclose(scan["sampledMaximumMM"], 4)
        assert measure("wallMap", top, minimumWallMM=4.1)["belowLimit"] == 48 * 24
        bore = measure("wallMap", cylinder, resolution=16)
        assert bore["surface"] == "cylinder" and math.isclose(bore["sampledMinimumMM"], 6)
        measure("wallMap", edge, error=True)
        measure("wallMap", top, minimumWallMM=0, error=True)
        measure("diameter", cylinder, resolution=16, error=True)
        for ext in ["csv", "png"]:
            file = scratch / ("Wall." + ext)
            args = dict(selector=top["selector"], path=str(file), resolution=16)
            result = s.edit("export_wall_map", **args)
            assert result["measured"] == 128 and result["path"] == str(file)
            if ext == "csv":
                rows = list(csv.DictReader(file.read_text().splitlines()))
                assert len(rows) == 128 and all(math.isclose(float(r["thickness_mm"]), 4) for r in rows)
            else:
                assert file.read_bytes().startswith(PNG_SIGNATURE)
            s.edit("export_wall_map", error=True, **args)
        measure("distance", dict(top, selector=dict(top["selector"], featureID=str(uuid4()))), other, error=True)
        assert s.manifest() == before
        s.save(scratch / "Measured geometry.maccad")


def check_recover_turning(client, scratch):
    source = EXAMPLES / "exchange/231-proxima.step"
    with Doc.new(client) as src:
        imported = src.edit("import_step", path=str(source))
        body_id = imported["bodies"][0]["id"]
        recovered = src.edit("recognize_turning", includeSteps=True, body=body_id)
        assert recovered["verified"] and len(recovered["segments"]) == 60
        assert len(recovered["stationsMM"]) == 36
        ribs = lambda r: {seg["fromDiameter"] for seg in r["segments"] if seg["kind"] == "land" and seg["fromMM"][1] == 66}
        driver, = ribs(recovered)
        assert recovered["diametersMM"][driver] == 66
        assert len(ribs(src.edit("recognize_turning", linkEqualLands=False, body=body_id))) == 3
        original = client.call("list_documents", compact=True)
        src.call("recover_turning", error=True, revision=0, body=body_id)
        assert client.call("list_documents", compact=True) == original
        separate = src.edit("recover_turning", linkEqualLands=False, body=body_id)
        assert separate["id"] != src.id and separate["sourceBody"] == body_id
        assert separate["sourceRevision"] == src.revision and separate["revision"] == 0
        assert separate["parameters"] > 67 and not separate["linkEqualLands"]
        with Doc(client, separate) as sep:
            ready = sep.wait_plan(separate, "ready")
            assert sep.call("plan_status", compact=True) == {k: v for k, v in ready.items() if k not in ("bodies", "results")}
            sep.cancel(ready)
        assert client.call("list_documents", compact=True) == original

        # Clients can still customize the generated recipe before previewing it.
        with Doc.new(client) as generated:
            generated.cancel(generated.steps(recovered["steps"]))
        plan = src.edit("recover_turning", body=body_id)
        assert plan["linkEqualLands"] and plan["segments"] == 60 and plan["parameters"] == 67
        assert "steps" not in plan and "results" not in plan
        assert math.isclose(plan["volumeMM3"], recovered["volumeMM3"])
        assert src.manifest()["revision"] == imported["revision"]
        src.save(scratch / "Imported spindle.maccad")
    with Doc(client, plan) as s:
        s.apply(s.wait_plan(plan, "ready"))
        body = s.bodies()[0]["id"]
        rebuilt = s.edit("recognize_turning", body=body)
        assert rebuilt["segments"] == recovered["segments"] and "steps" not in rebuilt
        destination = scratch / "Turned section.html"
        report = s.edit("export_turning", body=body, path=str(destination),
                        focusParameter=driver, title="</title><script>unsafe()</script>")
        assert report["parameters"] == 67 and report["segments"] == 60
        html = destination.read_text()
        assert "unsafe()" not in html and "__STUDY_DATA__" not in html and "__NONCE__" not in html
        assert math.isclose(rebuilt["volumeMM3"], recovered["volumeMM3"])
        s.run("edit_parameter", action="set", name=driver, formula=formula("67 mm"))
        changed = s.edit("recognize_turning", body=body)
        lands = [seg for seg in changed["segments"] if seg["kind"] == "land" and seg["fromMM"][1] == 67]
        assert len(lands) == 3 and changed["volumeMM3"] > rebuilt["volumeMM3"]
        assert any(seg["fromMM"] == [23, 66] for seg in changed["segments"])
        s.save(scratch / "Editable spindle.maccad")


def check_assembly_lens(client, scratch):
    scratch = scratch / 'Lens'
    scratch.mkdir()

    def inspect(number, mode, **args):
        path = next(EXAMPLES.glob(f"{number} *.maccad"))
        with Doc.open_copy(client, path, scratch) as s:
            ids = {b["name"]: b["id"] for b in s.manifest()["bodies"]}
            if "names" in args:
                args["bodyIDs"] = [ids[name] for name in args.pop("names")]
            if "fixed" in args:
                args["fixedBodyIDs"] = [ids[name] for name in args.pop("fixed")]
            image = mode == "dependencies"
            reply = s.call_with_content("assembly_lens", revision=s.revision, mode=mode, includeImage=image, **args)
            if image:
                png, = [b["data"] for b in reply["content"] if b["type"] == "image"]
                assert base64.b64decode(png)[:8] == PNG_SIGNATURE
            return reply["structuredContent"]["rows"]

    assert len(inspect(237, "dependencies", parameter="lift")) == 10
    gaps = inspect(235, "clearance", names=["Stepped coupling"], thresholdMM=0.1)
    shafts = [row for row in gaps if "journal" in row["name"]]
    assert len(shafts) == 2 and all(math.isclose(row["gapMM"], .03, abs_tol=1e-5) for row in shafts)
    stages = inspect(228, "power")
    assert len(stages) == 3 and stages[1]["driver"] == stages[0]["bodyID"]
    order = inspect(230, "assembly", names=["Captive slide"], fixed=["Foot", "Lapped bed"])
    assert order[0]["name"] == "Captive slide" and "Cross key" in [row["name"] for row in order]


def check_engineering(client):
    records = client.call("engineering")["calculations"]
    expected = dict(transmission=("outputTorqueNm", 43.32), spinUp=("startMarginNm", 2.52), gears=("outputTorqueNm", 90), bearing=("lifeMillionRev", 1000),
                    shaft=("midspanMM", 0.00875927561923), spring=("rateNPerMM", 2.46875),
                    beltLength=("lengthMM", 300), beltCenters=("centersMM", 100),
                    fastener=("requiredAreaMM2", 15), expansion=("growthMM", 0.072),
                    runningFit=("radialGapMM", 0.018), rotor=("rightN", 300), toothContact=("tangentialN", 500))
    assert {r["calculation"] for r in records} == set(expected)
    for record in records:
        kind = record["calculation"]
        args = dict(calculation=kind, inputs={f["key"]: f["sample"] for f in record["fields"]})
        if record["needsBearingCode"]:
            args["code"] = "7208BW"
        if kind == "transmission":
            response = client.call_with_content("engineering", diagramFraction=1, **args)
            report = response["structuredContent"]
            png = base64.b64decode(next(item["data"] for item in response["content"] if item["type"] == "image"))
            assert struct.unpack(">II", png[16:24]) == (1200, 640)
            assert math.isclose(min(row["runningMarginMM"] for row in report["trace"]), report["results"]["runningMarginMM"])
            client.call("engineering", diagramFraction=1.5, error=True, **args)
        else:
            report = client.call("engineering", **args)
        if kind == "spinUp":
            assert len(report["trace"]) == 101 and not report["stalled"]
            assert report["trace"][-1]["kineticJ"] == report["results"]["kineticJ"]
        key, value = expected[kind]
        assert math.isclose(report["results"][key], value) and report["equation"] and report["assumptions"]
    pulleys = dict(firstMM=28, secondMM=55)
    length = client.call("engineering", calculation="beltLength", inputs=dict(pulleys, centersMM=72))["results"]
    spacing = client.call("engineering", calculation="beltCenters", inputs=dict(pulleys, lengthMM=length["lengthMM"]))
    assert math.isclose(spacing["results"]["centersMM"], 72)
    client.call("engineering", calculation="beltCenters", inputs=dict(pulleys, lengthMM=75), error=True)
    client.call("engineering", calculation="bearing", code="6202", inputs=dict(loadN=0, rpm=20), error=True)
    client.call("engineering", calculation="shaft", inputs=dict(spanMM=10, diameterMM=6, boreMM=7, loadN=5, modulusGPa=200), error=True)


def check_drive_stock(client, scratch):
    with Doc.new(client) as s:
        rows = client.call("mechanical_catalog")["items"]
        assert len({row["code"] for row in rows}) == len(rows)
        for index, row in enumerate(rows):
            if row["family"] == "bearing":
                continue
            args = dict(document=s.id, revision=0, code=row["code"], centerMM=[3, 4, 5],
                        axis="xyz"[index % 3], preview=True)
            preview = client.call("insert_mechanical_part", **args, part="detailed")
            ready = s.wait_plan(preview, "ready")
            assert len(ready["bodies"]) == row.get("bodyCount", {"C48": 3, "BS16": 3}.get(row["code"], 1))
            s.cancel(preview)
        s.call("insert_mechanical_part", revision=0, code="BS16", lengthMM=20, error=True)


def check_bearing_carrier(client, scratch):
    row, = client.call("mechanical_catalog", query="angular", boreMM=40)["items"]
    assert row["code"] == "7208BW" and row["maxHousingAbutmentMM"] == 73
    with Doc.new(client) as s:
        s.run_steps([step("create_sketch", "rim", shape="circle", plane="YZ", radius=20, offset=-10, origin=[23, -5]),
                     step("extrude", sketch="$rim", distance=26)])
        body, = s.bodies()
        edges = s.call("get_topology", body=body["id"], kind="edge", filter=dict(curve="circle"))
        rim = min(edges["items"], key=lambda e: e["centerMM"][0])
        req = dict(code=row["code"], part="detailed", shaftEnd=rim["selector"], insetMM=4)
        s.edit("insert_mechanical_part", **dict(req, code="6204"), error=True)
        s.edit("insert_mechanical_part", **dict(req, insetMM=9), error=True)
        report = s.edit("insert_mechanical_part", **req)
        assert "planId" not in report and math.dist(report["centerMM"], [3, 23, -5]) < 1e-6
        s.run("insert_mechanical_part", **req, preview=True)
        carrier = s.edit("insert_mechanical_part", code="7208BW", centerMM=[3, 23, -5], axis="x",
                         part="housing", reverse=True, wallMM=7, preview=True)
        assert math.isclose(carrier["seatDiameterMM"], 80.04)
        s.apply(s.wait_plan(carrier, "ready"))
        report = s.edit("check_assembly")
        assert report["passed"] and report["bodyCount"] == 20
        assert "overlaps" in s.preview("insert_mechanical_part", "failed", **dict(req, part="envelope"), preview=True)["message"]
        s.save(scratch / "Bearing trial.maccad")


def check_coupling(client, scratch):
    with Doc.new(client) as s:
        steps = [st for index, (r, z) in enumerate(((7, -31), (9, 4))) for st in (
            step("create_sketch", f"shaft{index}", shape="circle", plane="XY", radius=r, offset=z, origin=[0, 0]),
            step("extrude", f"shaft{index}stock", sketch=f"$shaft{index}", distance=31),
            step("move_body", body=f"$shaft{index}stock.bodyID", pivot="origin", translationMM=[45, 13, -6], rotationDegrees=[12, -32, 8]))]
        s.run_steps(steps)
        rims = lambda row: s.call("get_topology", body=row["id"], kind="edge", filter=dict(curve="circle"))["items"]
        a, b = [rims(row) for row in s.bodies()]
        first, second = min(((x, y) for x in a for y in b), key=lambda p: math.dist(p[0]["centerMM"], p[1]["centerMM"]))
        req = dict(first=first["selector"], second=second["selector"], engagementMM=16, radialClearanceMM=.03, wallMM=5)
        for bad in (dict(engagementMM=32), dict(second=req["first"]), dict(radialClearanceMM=0)):
            s.edit("design_coupling", **dict(req, **bad), error=True)
        report = s.edit("design_coupling", **req)
        assert math.isclose(report["lengthMM"], 36) and "planId" not in report
        s.run("design_coupling", **req, preview=True)
        assert len(s.bodies()) == 3
        # A second sleeve clears both shafts but runs through the first sleeve.
        assert "overlaps" in s.preview("design_coupling", "failed", **req, preview=True, prefix="other")["message"]
        s.undo()
        assert len(s.bodies()) == 2
        s.save(scratch / "Coupling trial.maccad")


def check_linked_dimensions(client, scratch):
    folder = scratch / "Linked dimensions"
    folder.mkdir()
    ref = lambda d: dict(document=d.id, revision=d.revision)
    with (Doc.open_copy(client, EXAMPLES / "233 Chertan Fixture Plate.maccad", folder) as a,
          Doc.open_copy(client, EXAMPLES / "234 Kraz Adapter.maccad", folder) as b):
        edit = lambda value: a.run("edit_parameter", action="set", name="pitch_diameter_1", formula=formula(value))
        status = lambda d=b: {item["target"]: item for item in d.call("list_dimension_links")["items"]}
        refresh = lambda: b.preview("edit_dimension_links", source=ref(a), action="refresh")["planId"]
        assert len(status()) == 3 and all(i["status"] == "current" for i in status().values())
        b.run("edit_dimension_links", action="detach", targets=["front_pitch"])
        assert len(status()) == 2
        b.run("edit_dimension_links", action="link", source=ref(a),
              bindings=[dict(target="front_pitch", source="pitch_diameter_1")])
        edit("79 mm")
        assert status()["front_pitch"]["status"] == "changed"
        plan = refresh()
        edit("80 mm")
        assert "source" in b.call("apply_plan", planId=plan, error=True).lower()
        plan = refresh()
        assert b.edit("verify_design", planId=plan, requirements="saved")["failed"] == ["Front mounting pattern"]
        assert "Front mounting" in b.call("apply_plan", planId=plan, requirements="saved", error=True)
        b.cancel(plan)
        edit("78.2 mm")
        plan = refresh()
        b.apply(plan, requirements="saved")
        assert math.isclose(status()["front_pitch"]["value"], 78.2)
        a.save()
        b.save()
    with Doc.open(client, folder / "234 Kraz Adapter.maccad", compact=True) as b:
        links = {item["target"]: item for item in b.call("list_dimension_links")["items"]}
        assert links["front_pitch"]["status"] == "closed" and math.isclose(links["front_pitch"]["value"], 78.2)


def check_match_plate(client, scratch):
    name = "233 Chertan Fixture Plate.maccad"
    with Doc.open_copy(client, EXAMPLES / name, scratch) as s:
        manifest = s.manifest()
        body = manifest["bodies"][0]["id"]
        for suffix in ("c", "b"):
            with Doc.new(client) as ref:
                loaded = ref.edit("import_step", path=str(EXAMPLES / f"exchange/233-chertan-{suffix}.step"))
                ref_body = loaded["bodies"][0]["id"]
                if suffix == "b":
                    ref.run("move_body", body=ref_body, pivot="origin", translationMM=[51, 20, -19], rotationDegrees=[23, -18, 14])
                target = dict(document=ref.id, revision=ref.revision, body=ref_body)
                s.edit("match_plate", body=body, target=dict(target, revision=0), error=True)
                proposal = s.edit("match_plate", body=body, target=target)
                changes = {item["name"]: item["to"] for item in proposal["changes"]}
                ready = s.wait_plan(proposal, "ready")
                proof, = ready["results"]
                assert proof["verified"] and proof["extraMM3"] == proof["missingMM3"] == 0
                assert proof["targetRevision"] == target["revision"]
                if suffix == "c":
                    assert changes == {"pitch_diameter_1": 84, "phase_1": 12}
                    delta = s.edit("material_difference", planId=ready["planId"], body=body, includeImage=False)
                    assert abs(delta["netChangeMM3"]) < 1e-6 and delta["removedMM3"] > 3800
                    assert "Dial" in s.call("apply_plan", planId=ready["planId"], requirements="saved", error=True)
                    s.cancel(ready)
                    assert s.manifest() == manifest
                    # The alternative leaves both source plates alone and preserves their
                    # bolt circles in a third document with independent pin fixtures.
                    adapter = s.edit("design_adapter", body=body, other=target, outsideDiameterMM=100, boreDiameterMM=52,
                                     thicknessMM=12, minimumWebMM=2, frontCounterbore=dict(diameterMM=10.5, depthMM=5.5),
                                     clocking="maximizeGap", preservePatterns=dict(radialAllowanceMM=.25, landWidthMM=1.5),
                                     preview=True)
                    assert adapter["fixturePins"] == 24 and adapter["backTurnDegrees"] == -12 and adapter["feasible"]
                    assert adapter["id"] not in (s.id, ref.id)
                    with Doc(client, adapter) as fresh:
                        ready = fresh.wait_plan(adapter, "ready")
                        assert math.isclose(ready["bodies"][0]["volumeMM3"], adapter["volumeMM3"])
                        fresh.apply(ready, requirements="saved")
                        assert len(fresh.call("get_requirements")["requirements"]) == 2
                        fresh.save(scratch / "New adapter.maccad")
                    assert s.manifest() == manifest
                else:
                    assert changes == {"hole_2_diameter": 9.5, "hole_4_diameter": 5.8, "hole_5_diameter": 46}
                    s.apply(ready, requirements="saved")
                    same = s.edit("match_plate", body=body, target=target)
                    assert same["status"] == "unchanged" and same["verified"] and "planId" not in same
                assert ref.manifest()["revision"] == target["revision"]
                ref.save(scratch / f"Revision {suffix}.maccad")
        s.save()


def check_recover_plate(client, scratch):
    with Doc.new(client) as src:
        body = src.edit("import_step", path=str(EXAMPLES / "exchange/233-chertan.step"))["bodies"][0]["id"]
        src.run("move_body", body=body, pivot="origin", rotationDegrees=[23, -18, 14], translationMM=[51, 20, -19])
        src.call("recover_plate", error=True, revision=0, body=body)
        plan = src.edit("recover_plate", body=body)
        assert plan["verified"] and plan["sourceBody"] == body and plan["sourceRevision"] == src.revision
        assert plan["holes"] == 39 and plan["holeGroups"] == 7 and "steps" not in plan
        circle, = plan["boltCircles"]
        assert circle["count"] == 12 and circle["diameterMM"] == 78 and circle["phaseDegrees"] == 15
        assert plan["id"] != src.id and src.manifest()["revision"] == src.revision
        src.save(scratch / "Imported plate.maccad")
    with Doc(client, plan) as s:
        s.apply(s.wait_plan(plan, "ready"))
        body = s.bodies()[0]["id"]
        sizing = dict(body=body, diameterMM=88, phaseDegrees=0)
        fit = s.edit("fit_bolt_circle", **sizing, minimumWebMM=2)
        assert fit["feasible"] and math.isclose(fit["requested"]["webMM"], -3.25)
        low, high = fit["windowsDegrees"][0]
        assert 13.96 < low < 13.97 and 16.03 < high < 16.04 and fit["best"]["phaseDegrees"] == 15
        assert fit["best"]["limiting"]["otherDiameterMM"] == 18
        robust = s.edit("fit_bolt_circle", **sizing, minimumWebMM=2, diameterToleranceMM=0.5, phaseToleranceDegrees=0.5)
        assert robust["feasible"] and math.isclose(robust["best"]["webMM"], 2.2000414, abs_tol=1e-6)
        assert math.isclose(robust["best"]["nominalWebMM"], fit["best"]["webMM"])
        assert robust["best"]["limiting"]["atDiameterMM"] == 88.5
        blocked = s.edit("fit_bolt_circle", **sizing, minimumWebMM=2, diameterToleranceMM=0.5, phaseToleranceDegrees=1)
        assert not blocked["feasible"] and math.isclose(blocked["best"]["webMM"], 1.8791058, abs_tol=1e-6)
        s.edit("fit_bolt_circle", **sizing, minimumWebMM=2, diameterToleranceMM=88, error=True)
        destination = scratch / "Clocking.html"
        exported = s.edit("export_bolt_circle", **sizing, minimumWebMM=2, path=str(destination),
                          title="</title><script>unsafe()</script>")
        assert exported["windowsDegrees"] == fit["windowsDegrees"]
        html = destination.read_text()
        assert "unsafe()" not in html and "__STUDY_DATA__" not in html and "__NONCE__" not in html
        captured = s.edit("capture_fixture", body=body, group=4, pinDiameterMM=5,
                          landInsideDiameterMM=6, landWidthMM=1.5, name="Dial")
        assert captured["passed"] and captured["fixture"]["pinCount"] == 12
        assert math.isclose(captured["fixture"]["minimumGapMM"], 0.25)
        pins = [captured["requirement"]]
        assert math.isclose(pins[0]["fixture"]["entryReliefMM"], 2.5)
        ready = s.steps(fit["bestStepsForRecoveredCopy"])
        checked = s.edit("fit_bolt_circle", body=body, planId=ready["planId"], minimumWebMM=4)
        assert math.isclose(checked["actual"]["webMM"], fit["best"]["webMM"], abs_tol=1e-6)
        assert not checked["feasible"] and "bestStepsForRecoveredCopy" not in checked
        # The clocking is clear but moving the ring would break its mating pattern.
        proof = s.call_with_content("verify_design", revision=s.revision, planId=ready["planId"],
                                    requirements=pins, includeFailureImage=True)
        blocked = proof["structuredContent"]
        assert blocked["failureImage"]["fixtureInspection"]["pin"] == 1
        assert any(block["type"] == "image" and block["mimeType"] == "image/png" for block in proof["content"])
        assert blocked["failed"] == ["Dial"] and blocked["results"][0]["fixture"]["failedCount"] == 12
        assert "Dial" in s.call("apply_plan", planId=ready["planId"], requirements=pins, error=True)
        assert s.manifest()["revision"] == s.revision
        s.cancel(ready)
        s.run_steps([step("edit_parameter", action="set", name=name, formula=formula(expr)) for name, expr in
                     [(circle["diameterParameter"], "84 mm"), ("blank_width", "200 mm")]])
        result = s.edit("recognize_plate", body=body, includeSteps=True)
        assert result["steps"][-1]["command"] == "maccad_hole"
        assert result["dimensionsMM"] == [200, 120, 16] and result["boltCircles"][0]["diameterMM"] == 84
        assert math.isclose(result["volumeMM3"] - plan["volumeMM3"], 20 * 120 * 16)
        back = [g for g in result["groups"] if g["side"] == "bottom"]
        assert {(g["entrance"]["type"], g["depth"]["type"], len(g["positions"])) for g in back} == {
            ("counterbore", "blind", 4), ("countersink", "throughAll", 2)}
        s.save(scratch / "Recovered plate.maccad")

    # No circles and eight or more corners can also describe a notched blank.
    with Doc.new(client) as s:
        points = [[0, 0], [40, 0], [40, 30], [20, 30], [20, 20], [0, 20]]
        edges = [dict(type="line", id=f"e{i}", start=p, end=points[(i + 1) % len(points)]) for i, p in enumerate(points)]
        s.run_steps([step("create_sketch_geometry", "s", plane="XY", entities=edges), step("extrude", sketch="$s", distance=8)])
        body = s.bodies()[0]["id"]
        before = client.call("list_documents", compact=True)
        assert "differs" in s.edit("recover_plate", body=body, error=True)
        assert client.call("list_documents", compact=True) == before
        s.save(scratch / "Notched.maccad")


def check_recover_family(client, scratch):
    root = EXAMPLES / "exchange"
    labels = ["Standard", "Extended", "Heavy"]
    docs, sources, volumes = [], [], []
    try:
        for name in labels:
            s = Doc.new(client)
            docs.append(s)
            part = s.edit("import_step", path=str(root / f"232-shaula-{name.lower()}.step"))
            request = dict(document=s.id, revision=part["revision"], body=part["bodies"][0]["id"])
            volumes.append(client.call("recognize_turning", **request)["volumeMM3"])
            sources.append(request)
            s.save(scratch / f"Shaula {name}.maccad")
        before = client.call("list_documents", compact=True)
        variants = [dict(doc, name=label) for doc, label in zip(sources[1:], labels[1:])]
        client.call("recover_turning", **sources[0], variants=[dict(variants[0], revision=0)], error=True)
        assert client.call("list_documents", compact=True) == before
        plan = client.call("recover_turning", **sources[0], baseName=labels[0], variants=variants, inferOffsets=True)
        assert plan["inferredFormulas"]["station_29"] == "station_35 - 26 mm"
        assert plan["inferredFormulas"]["corner_diameter_8"] == "land_diameter_8 - 2 mm"
        assert plan["splitDiameters"] == {"land_diameter_1": ["land_diameter_1", "land_diameter_8"]}
        assert plan["configurations"][1]["changesMM"]["land_diameter_8"] == 20
        assert plan["configurations"][2]["changesMM"]["land_diameter_1"] == 28
        with Doc(client, plan) as s:
            s.wait_plan(plan, "ready")
            # The base fits. A different saved configuration in the preview is too long.
            limits = [dict(name="Fixture", constraints=[dict(metric="widthMM", maximum=110)])]
            gate = dict(planId=plan["planId"], configurations="all", requirements=limits)
            report = s.call("verify_design", revision=0, **gate)
            assert report["primaryPassed"] and report["failed"] == ["Extended / Fixture"]
            assert "Extended" in s.call("apply_plan", error=True, **gate)
            assert s.call("plan_status", compact=True)["status"] == "ready"
            limits[0]["constraints"][0]["maximum"] = 115
            s.apply(plan, configurations="all", requirements=limits)
            configurations = s.call("list_configurations")["configurations"]
            assert [row["name"] for row in configurations] == labels
            rows = s.edit("compare_configurations", configurationIDs=[row["id"] for row in configurations])["rows"]
            assert len(rows) == 3 and all(math.isclose(row["bodies"][0]["volumeMM3"], v) for row, v in zip(rows, volumes))
            # Primary size already fits. Repair Extended without installing it.
            limits[0]["constraints"][0]["maximum"] = 110
            target = configurations[1]["id"]
            task = s.edit("repair_design", configurationID=target, requirements=limits,
                          drivers=[dict(name="station_35", step=2, decrease=2, increase=0)])
            solved = wait_for_study(s.call, task)
            assert solved["configurationID"] == target and solved["rankedIndices"] == [2]
            assert solved["rows"][0]["values"] == [114] and solved["rows"][2]["values"] == [110]
            initial = s.manifest()["parameters"]
            ready = s.preview("preview_study", studyID=task["studyID"], index=2)
            assert ready["results"][0]["configurationID"] == target
            change = s.edit("review_changes", planId=ready["planId"], allowedBodyIDs=[])
            assert change["configurationID"] == target and not change["withinBodyScope"]
            s.call("apply_plan", planId=ready["planId"], allowedBodyIDs=[], error=True)
            tighter = [dict(name="Fixture", constraints=[dict(metric="widthMM", maximum=108)])]
            s.call("apply_plan", planId=ready["planId"], requirements=tighter, error=True)
            guard = dict(planId=ready["planId"], requirements=limits, configurations="all")
            assert s.edit("verify_design", **guard)["passed"]
            s.call("apply_plan", **guard)
            now = s.call("list_configurations")["configurations"]
            assert now[0] == configurations[0] and now[2] == configurations[2] and now[1] != configurations[1]
            assert s.manifest()["parameters"] == initial
            s.save(scratch / "Shaula family.maccad")
        assert client.call("list_documents", compact=True) == before
    finally:
        for s in docs:
            s.close()


def check_hole_table(client, scratch):
    with Doc.open_copy(client, EXAMPLES / "16 Spindle Cartridge.maccad", scratch, "Hole map.maccad") as s:
        layout, = s.manifest()["shopDrawings"]
        body = layout["bodyId"]

        def drawing(action, **kwargs):
            return s.call("shop_drawing", action=action, body=body, **kwargs)

        layout["holeTable"] = dict(view="top", datum="center", ordinates="both")
        initial = drawing("holeTable", settings=layout)
        assert len(initial["rows"]) == 14 and not initial["reservedTags"]
        assert initial["rows"][0]["cut"]["counterboreDepthMM"] == 5
        sheet, = initial["ordinateSheets"]
        assert len(sheet["x"]) == 9 and len(sheet["y"]) == 7
        assert sheet["x"][4]["valueMM"] == 0 and set(sheet["x"][4]["tags"]) == {"H03", "H07"}
        assert set(sheet["y"][3]["tags"]) == {"H01", "H05", "H09", "H12"}
        assert math.isclose(sheet["x"][-1]["valueMM"], 44)
        saved = drawing("saveLayout", settings=layout, revision=s.revision)
        assert saved["settings"]["holeTable"] == initial["settings"]["holeTable"]
        assert not s.reopen(compact=True)["rebuildIssues"]
        assert drawing("holeTable")["rows"] == initial["rows"]
        path = scratch / "template.csv"
        sheet = drawing("inspectionTemplate", revision=s.revision, path=str(path))
        template = sheet["templateCSV"]
        assert template.encode() == path.read_bytes()
        filled = template.replace(",,,,,,,", ",44.03,0.04,12.01,0.1,11.98,12.02,", 1)
        report = scratch / "inspection.pdf"
        proof = drawing("inspectHoles", revision=s.revision, readingsCSV=filled, path=str(report))
        assert report.read_bytes().startswith(PDF_SIGNATURE)
        assert proof["within"] == 1 and proof["pending"] == 13 and not proof["outside"]
        assert math.isclose(proof["rows"][0]["positionErrorMM"], .1)
        fixture = dict(fixtureOrigin="H01", fixtureDirection="H05")
        assert drawing("inspectHoles", revision=s.revision, readingsCSV=filled, **fixture, error=True)
        assert drawing("inspectionTemplate", revision=s.revision, **fixture, error=True)
        readings = []
        for i, row in enumerate(template.splitlines()):
            if i == 0:
                readings.append(row)
                continue
            values = row.split(",")
            x, y, opening = map(float, values[1:4])
            values[4:10] = map(str, [100 - y, 200 + x, opening, .1, opening - .01, opening + .01])
            readings.append(",".join(values))
        aligned = drawing("inspectHoles", revision=s.revision, readingsCSV="\n".join(readings), **fixture)
        assert math.isclose(aligned["alignment"]["rotationDegrees"], -90)
        assert aligned["within"] == 12 and aligned["pending"] == 2
        assert [r["tag"] for r in aligned["rows"] if r["reference"]] == ["H01", "H05"]
        assert all(math.isclose(r["alignedYMM"], r["yMM"], abs_tol=1e-8) for r in aligned["rows"])
        assert drawing("inspectHoles", revision=s.revision, readingsCSV=filled, path=str(report), error=True)
        assert drawing("inspectHoles", revision=s.revision, readingsCSV=filled.replace("H02,", "H01,"), error=True)
        s.run("edit_parameter", action="set", name="mounting_pcd", formula=formula("90 mm"))
        edited = drawing("holeTable")
        assert drawing("inspectHoles", revision=s.revision, readingsCSV=filled, error=True)
        assert math.isclose(edited["ordinateSheets"][0]["x"][-1]["valueMM"], 45)
        for before, after in zip(initial["rows"], edited["rows"], strict=True):
            assert before["tag"] == after["tag"] and before["center"] == after["center"]
            radius = math.hypot(before["xMM"], before["yMM"])
            assert math.isclose(math.hypot(after["xMM"], after["yMM"]), 45 if math.isclose(radius, 44) else 26)
        target = scratch / "housing.csv"
        drawing("export", path=str(target))
        with target.open(newline="") as stream:
            rows = list(csv.DictReader(stream))
        assert len(rows) == 14 and rows[0]["Tag"] == "H01" and float(rows[0]["X_mm"]) == 45
        assert float(rows[8]["Countersink_deg"]) == 90
        assert drawing("export", path=str(target), error=True)
        layout["holeTable"].update(datum="hole", reference=initial["rows"][0]["center"])
        layout["holeTable"]["ordinates"] = "x"
        shifted = drawing("holeTable", settings=layout)
        assert shifted["rows"][4]["xMM"] == -90
        assert not shifted["ordinateSheets"][0]["y"]
        assert shifted["ordinateSheets"][0]["x"][0] == {"valueMM": -90, "tags": ["H05"]}
        pdf = scratch / "housing-table.pdf"
        drawing("export", path=str(pdf))
        assert pdf.read_bytes().startswith(PDF_SIGNATURE)
        s.save()


def check_turning_fit(client, scratch):
    with Doc.new(client, template="Stepped Shaft") as s:
        body, = s.bodies()
        layout = dict(bodyId=body["id"], sectionFraction=0.5, turningAxis="x")
        drawing = lambda action, **kw: s.call("shop_drawing", body=body["id"], action=action, **kw)
        schedule = drawing("turningSchedule", settings=layout)
        rim = next(r for st in schedule["stations"] if math.isclose(st["coordinateMM"], 40)
                   for r in st["rims"] if math.isclose(r["diameterMM"], 40))
        layout["turningTolerances"] = {rim["reference"]: dict(upper=0.01, lower=0.02)}
        control = dict(datum="A", control="circularity", toleranceMM=0.01, raMicrometers=0.8)
        layout.update(shaftDimensions=True, rimCallouts={rim["reference"]: control})
        saved = drawing("saveLayout", settings=layout, revision=schedule["revision"])
        schedule = drawing("turningSchedule")
        journal, = [r for st in schedule["stations"] for r in st["rims"] if r.get("reference") == rim["reference"]]
        assert journal["callout"] == control
        iso = client.call("iso_fit", pair="H7/g6", diameterMM=40)
        assert iso["fit"] == "clearance" and math.isclose(iso["minimumClearanceMM"], 0.009)
        client.call("iso_fit", pair="H7/k6", diameterMM=121, error=True)
        limits = client.call("tolerance_stack", terms=[dict(direction="add", nominalMM=50, lowerMM=-0.05),
                                                       dict(direction="subtract", nominalMM=49.9, upperMM=0.01)])
        assert math.isclose(limits["minimumMM"], 0.04) and math.isclose(limits["maximumMM"], 0.1)
        contact = client.call("tolerance_stack", terms=[dict(direction="add", nominalMM=0.3),
                                                       dict(direction="subtract", nominalMM=0.1),
                                                       dict(direction="subtract", nominalMM=0.2)])
        assert contact["minimumMM"] == contact["nominalMM"] == contact["maximumMM"] == 0
        # Drawing tolerances use magnitudes. The fit tool takes signed deviations.
        shaft = dict(diameterMM=journal["diameterMM"], lowerMM=-journal["lowerMM"], upperMM=journal["upperMM"])
        fit = client.call("shaft_fit", shaft=shaft, bore=dict(diameterMM=40, upperMM=0.025))
        assert fit["fit"] == "transition" and math.isclose(fit["minimumClearanceMM"], -0.01)
        assert math.isclose(fit["maximumClearanceMM"], 0.045)
        assert s.model()["document"]["revision"] == saved["revision"]
        s.save(scratch / "Shaft limits.maccad")


def check_exploded_view(client, scratch):
    with Doc.new(client) as s:
        view = lambda action, **args: s.call("exploded_view", action=action, **args)
        drawing = lambda action, **args: s.call("assembly_drawing", action=action, **args)
        export = lambda style, path, revision, **args: s.call("export_exploded_pdf", revision=revision, style=style, path=str(path), **args)
        steps = [st for name, z in [("base", 0), ("cover", 4)] for st in (
            step("create_sketch", name, plane="XY", offset=z, shape="rectangle", width=30, height=20),
            step("extrude", sketch="$" + name, distance=4))]
        ready, _ = s.run_steps(steps)
        cover = ready["results"][-1]["bodyID"]
        assert not drawing("status")["saved"]
        drawing("save", revision=s.revision, layout={"offsets": {"width": 12}}, error=True)
        cross = {"id": "C", "axis": "x"}
        proposed = {"number": "GA-101", "axis": "y", "offsets": {"width": -2}, "additionalSections": [cross]}
        faces = s.call("get_topology", body=cover, kind="face")["items"]
        cap = next(f["reference"] for f in faces if f.get("extrusionCap") == "end")
        proposed["auxiliary"] = dict(bodyID=cover, face=cap)
        base = ready["results"][1]["bodyID"]
        base_cap = next(f["reference"] for f in s.call("get_topology", body=base, kind="face")["items"] if f.get("extrusionCap") == "end")
        pair = dict(first=dict(bodyID=base, face=base_cap), second=proposed["auxiliary"])
        measured = dict(proposed, quality="exact", hiddenEdges=True, projection="firstAngle", faceDimensions=[pair])
        exact = drawing("preview", revision=s.revision, layout=measured)
        assert not exact["issues"] and exact["quality"] == "exact" and exact["projection"] == "firstAngle" and exact["hiddenEdges"]
        assert exact["faceDimensions"] == [dict(sheet=5, distanceMM=4)] and exact["sheets"] == 6
        alignment = dict(pivotXMM=12, angleDegrees=35)
        skew = drawing("preview", revision=s.revision, layout=dict(measured, alignment=alignment))
        assert not skew["issues"] and skew["sections"][0]["alignment"] == alignment
        drawing("preview", revision=s.revision, layout=dict(measured, alignment=dict(alignment, angleDegrees=0)), error=True)
        drawing("preview", revision=s.revision, layout=dict(measured, alignment=dict(alignment, pivotXMM=100)), error=True)
        jog = dict(splitMM=5, stationMM=2)
        probe = dict(measured, jog=jog, clouds="capture")
        omitted = dict(lowerMM=5, upperMM=13)
        cropped = drawing("preview", revision=s.revision, layout=dict(measured, breakRange=omitted, revolved=True))
        assert not cropped["issues"] and cropped["sections"][0]["breakRange"] == omitted and cropped["sections"][0]["revolved"]
        drawing("preview", revision=s.revision, layout=dict(probe, breakRange=omitted), error=True)
        drawing("preview", revision=s.revision, layout=dict(probe, revolved=True), error=True)
        preview = drawing("preview", revision=s.revision, layout=probe)
        assert preview["sections"][0]["jog"] == jog and preview["clouds"]["changedBodyIDs"] == []
        assert preview["clouds"]["baselineRevision"] == s.revision and not preview["saved"]
        drawing("preview", revision=s.revision, layout=dict(measured, clouds="keep"), error=True)
        drawing("preview", revision=s.revision, layout=dict(measured, jog=dict(splitMM=85, stationMM=2)), error=True)
        styled = drawing("preview", revision=s.revision, layout=drawing("status")["template"])
        assert styled["quality"] == "sampled" and not styled["issues"]
        drawing("save", revision=s.revision, layout=dict(measured, quality="sampled"), error=True)
        stale = dict(proposed, auxiliary=dict(bodyID=cover, face="shape/missing"))
        issue = drawing("preview", revision=s.revision, layout=stale)
        assert issue["auxiliary"]["sheet"] == 4 and issue["auxiliary"]["issue"] in issue["issues"]
        drawing("save", revision=s.revision, layout=stale, error=True)
        drawing("save", revision=s.revision, layout=dict(proposed, additionalSections=[cross, cross]), error=True)
        broken = dict(proposed, additionalSections=[dict(cross, detailBodyID=str(uuid4()))])
        review = drawing("preview", revision=s.revision, layout=broken)
        assert review["revision"] == s.revision and not review["saved"] and "Detail D" in review["issues"][0]
        assert review["sections"][1]["detailSheet"] == 4
        drawing("save", revision=s.revision, layout=broken, error=True)
        stale_rev = s.revision
        layout = drawing("save", revision=s.revision, layout=proposed)
        pdf = scratch / "Assembled.pdf"
        drawing("export", revision=stale_rev, path=str(pdf), error=True)
        assert not pdf.exists()
        package = drawing("export", revision=s.revision, path=str(pdf))
        assert package["auxiliary"]["sheet"] == 4 and package["auxiliary"]["face"] == cap
        assert package["auxiliary"]["sizeMM"] == [30, 20] and package["auxiliary"]["normal"] == [0, 0, 1]
        assert package["sheets"] == 5 and cover in package["cutBodyIDs"] and pdf.read_bytes().startswith(b"%PDF")
        assert package["sections"] == layout["sections"] and not package["issues"]
        assert [(sec["id"], sec["sheet"]) for sec in package["sections"]] == [("A", 2), ("C", 3)] and cover in package["sections"][1]["cutBodyIDs"]
        current = drawing("status")["layout"]
        assert current["auxiliary"] == proposed["auxiliary"] and current["number"] == "GA-101" and current["additionalSections"][0]["id"] == "C"
        drawing("clear", revision=s.revision)
        pinned = dict(number="GA-102", axis="y", stationMM=2, additionalSections=[dict(id="C", axis="z", stationMM=5)])
        cut = drawing("save", revision=s.revision, layout=pinned)
        assert [sec["cutPositionMM"] for sec in cut["sections"]] == [2, 5]
        drawing("preview", revision=s.revision, layout=dict(pinned, stationMM=500), error=True)
        restored = drawing("status")["layout"]
        assert restored["stationMM"] == 2 and restored["additionalSections"][0]["stationMM"] == 5
        drawing("clear", revision=s.revision)
        rev = s.revision
        group = dict(name="Cover", bodyIDs=[cover], direction=[0, 0, 5], distanceMM=12)
        for invalid in [[group, group], [dict(group, direction=[0, 0, 0])], [dict(group, bodyIDs=[str(uuid4())])]]:
            view("preview", revision=rev, groups=invalid, error=True)
        assert not view("status")["editing"]
        view("preview", revision=rev - 1, groups=[group], error=True)
        draft = view("preview", revision=rev, groups=[group])
        assert draft["shown"] and not draft["groups"] and draft["revision"] == rev
        assert_body_bounds(body_by_id(draft, cover), [0, 0, 16], [30, 20, 20])
        assert not view("cancel", previewID=draft["previewID"])["shown"]
        proposal = view("preview", revision=rev, groups=[group])
        view("apply", previewID=draft["previewID"], error=True)
        saved = view("apply", previewID=proposal["previewID"])
        assert saved["groups"] == proposal["proposedGroups"] and saved["revision"] == rev + 1
        s.reopen(scratch / "Exploded cover.maccad")
        search = s.call("navigator", action="search", query="cover visible")
        assert search["bodyIDs"] == search["isolatableBodyIDs"] == [cover] and not search["isolated"]
        s.call("navigator", action="isolate", revision=rev, query="cover", error=True)
        isolated = s.edit("navigator", action="isolate", query="cover")
        assert isolated["isolated"] and isolated["visibleBodyIDs"] == [cover]
        s.edit("navigator", action="isolate", query="missing", error=True)
        assert s.call("navigator", action="search")["visibleBodyIDs"] == [cover]
        restored = s.call("navigator", action="restore")
        assert not restored["isolated"] and len(restored["visibleBodyIDs"]) == 2 and restored["revision"] == search["revision"]
        assert body_by_id(view("show", fraction=0.5), cover)["offsetMM"] == [0, 0, 6]
        assert view("play")["playing"]
        paused = view("pause")
        assert not paused["playing"] and 0.5 <= paused["fraction"] <= 1 and paused["revision"] == restored["revision"]
        view("show", fraction=1.2, schema_error=True)
        shown = view("show")
        assert shown["groups"] == saved["groups"] and shown["shown"] and shown["fraction"] == 1
        for style in ["engineering", "presentation", "partsList"]:
            pdf = scratch / (style + ".pdf")
            export(style, pdf, rev, error=True)
            assert not pdf.exists()
            export(style, pdf, s.revision)
            contents = pdf.read_bytes()
            assert contents.startswith(PDF_SIGNATURE)
            export(style, pdf, s.revision, error=True)
            assert pdf.read_bytes() == contents
        assert not view("model")["shown"]
        s.call("set_view", section={"axis": "y", "offset": 10, "keepPositive": False})
        assert view("show")["shown"]
        s.call("set_view", orientation="front")
        s.call("set_view", markSectionCentroid=True, error=True)
        s.call("set_view", section=None)
        assert not view("model")["shown"]
        assert_body_bounds(body_by_id(s.model()["document"], cover), [0, 0, 4], [30, 20, 8])
        updated = view("apply", previewID=view("preview", revision=s.revision, groups=[dict(shown["groups"][0], distanceMM=25)])["previewID"])
        assert updated["groups"][0]["id"] == saved["groups"][0]["id"]
        assert not view("apply", previewID=view("preview", revision=s.revision, groups=[])["previewID"])["groups"]
        s.undo()
        assert view("status")["groups"] == updated["groups"]
        s.save()


def check_component_insertion(client, scratch):
    with Doc.new(client) as s:
        sketch = s.edit("create_sketch", plane="XY", shape="circle", radius=5)["feature"]
        source_path = scratch / "MCP Reusable Sketch.maccad"
        s.save(source_path)
        manifest = s.manifest()
        owners = manifest.get("components") or []
        source_component = owners[0]["id"] if owners else manifest["documentId"]
    with Doc.new(client) as dest:
        request = dict(path=str(source_path), sourceComponent=source_component)
        assert "only one" in dest.edit("insert_reusable_part", error=True, **request, body=sketch["id"])
        proposal = dest.edit("insert_reusable_part", **request, preview=True)
        assert proposal["preview"] and not proposal["insertedBodies"]
        assert len(proposal["insertedSketches"]) == 1 and len(proposal["insertedComponents"]) == 1 and dest.features() == []
        inserted = dest.edit("insert_reusable_part", **request)
        (component,), (copy,) = inserted["insertedComponents"], inserted["insertedSketches"]
        assert copy["componentId"] == component["id"] and copy["id"] != sketch["id"] and component["id"] != source_component and inserted["revision"] == 1
        dest.undo()
        assert dest.features() == []
        dest.redo()
        assert dest.features()[0]["id"] == copy["id"]
        dest.save(scratch / "MCP Copied Sketch.maccad")


def check_part_library(client, scratch):
    call = client.call
    if not call("list_library_parts")["temporary"]:
        raise RuntimeError("The library exercise requires an isolated Debug library")
    # Create only a new, disposable store. Never replace a library supplied by the caller.
    fixture = Path(os.environ["MACCAD_TEST_SCRATCH"]) / "Part Library" / "library.json"
    with fixture.open("x") as output:
        json.dump({"format": "maccad-component-library-store", "version": 1, "entries": [{}, {}]}, output)
    damaged = call("list_library_parts")
    first, second = damaged["damaged"]
    call("remove_damaged_library_part", damagedID=first["id"], confirmLabel="Wrong label", error=True)
    call("remove_damaged_library_part", damagedID=first["id"], confirmLabel=first["label"])
    call("reset_library", recoveryID=damaged["recoveryID"], confirmDeleteAll=True, error=True)
    current = call("list_library_parts")
    assert len(current["damaged"]) == 1 and second["id"] != current["damaged"][0]["id"]
    call("reset_library", recoveryID=current["recoveryID"], confirmDeleteAll=False, error=True)
    call("reset_library", recoveryID=current["recoveryID"], confirmDeleteAll=True)
    assert "recoveryID" not in call("list_library_parts")
    with Doc.new(client) as src:
        sketch = src.edit("create_sketch", plane="XY", shape="circle", radius=4)
        drawing = src.edit("save_library_part", componentID="root", name="Round profile")
        stock = src.edit("extrude", sketch=sketch["feature"]["id"], distance=8)
        body = stock["bodies"][0]["id"]
        src.edit("save_library_part", name="Post", bodies=[body, body], error=True)
        src.edit("save_library_part", name="Post", bodies=[body], componentID="root", error=True)
        post = src.edit("save_library_part", name="Post", bodies=[body])
        assert post["scope"] == "bodies" and drawing["scope"] == "component" and src.model()["document"]["revision"] == stock["revision"]
        src.save(scratch / "Library source.maccad")
    call("rename_library_part", partID=post["id"], name="Guide post")
    call("remove_library_part", partID=post["id"], confirmName="Post", error=True)
    saved, = call("list_library_parts", search="GUIDE")["parts"]
    assert saved["id"] == post["id"]
    exported = str(scratch / "Guide post.maccad")
    call("export_library_part", partID=saved["id"], path=exported)
    call("export_library_part", partID=saved["id"], path=exported, error=True)
    with Doc.open(client, exported) as opened:
        assert_body_bounds(opened.opened["bodies"][0], [-4, -4, 0], [4, 4, 8])
    pack = str(scratch / "Guide.maccadlib")
    call("export_library_pack", path=pack)
    call("export_library_pack", path=pack, error=True)
    review = call("preview_library_import", path=pack)
    assert review["duplicateNames"] == 2 and set(review["names"]) == {"Round profile", "Guide post"}
    call("cancel_library_import", importID=review["importID"])
    call("apply_library_import", importID=review["importID"], error=True)
    assert call("list_library_parts")["totalCount"] == 2
    preview = call("preview_library_import", path=pack)
    added = call("apply_library_import", importID=preview["importID"])["parts"]
    call("apply_library_import", importID=preview["importID"], error=True)
    assert len(added) == 2 and {p["id"] for p in added}.isdisjoint({post["id"], drawing["id"]})
    with Doc.new(client) as dest:
        dest.preview("insert_library_part", "failed", partID=saved["id"], originMM=[100001, 0, 0])
        proof = dest.preview("insert_library_part", partID=saved["id"], originMM=[-10, 0, 0])
        assert_body_bounds(proof["bodies"][0], [-14, -4, 0], [-6, 4, 8])
        dest.cancel(proof)
        assert not dest.features()
        steps = [step("insert_library_part", partID=p["id"], originMM=[x, 0, 0]) for p, x in [(saved, -10), (saved, 10), (drawing, 0)]]
        proof = dest.steps(steps)
        left, right, profile = proof["results"]
        assert len(profile["insertedSketches"]) == 1 and not profile["insertedBodies"]
        assert_body_bounds(right["insertedBodies"][0], [6, -4, 0], [14, 4, 8])
        ids = {row["insertedBodies"][0]["id"] for row in (left, right)}
        assert len(ids) == 2 and body not in ids
        for item in [saved, drawing, *added]:
            call("remove_library_part", partID=item["id"], confirmName=item["name"])
        assert not call("list_library_parts")["parts"]
        assert {b["id"] for b in dest.apply(proof)["bodies"]} == ids
        dest.undo()
        assert not dest.features()
        dest.redo()
        assert {b["id"] for b in dest.reopen(scratch / "Guide assembly.maccad")["bodies"]} == ids


def check_component_placement(client, scratch):
    with Doc.new(client) as s:
        def preview(tool, status="ready", **args):
            response = s.call(tool, revision=0, **args)
            return s.wait_plan(response, status)

        original = s.call("list_components")
        assert original["revision"] == 0 and len(original["components"]) == 1 and original["components"][0]["root"]
        canceled = preview("create_component", name="Temporary")
        s.cancel(canceled)
        assert s.call("list_components") == original
        steps = [
            step("create_component", "arm", name="Arm"),
            step("create_sketch", "pad", componentID="$arm", plane="XY", shape="rectangle", width=20, height=6),
            step("extrude", "bar", sketch="$pad", distance=4),
            step("place_component", componentID="$arm", translationMM=[30, 0, 8], rotationDegrees=[0, 0, 90]),
            step("list_components"),
        ]
        for invalid in ({"rotationDegrees": [0, 0, 361]}, {"translationMM": [1, 2]}, {"componentID": str(uuid4())}):
            failed = preview("preview_plan", "failed", steps=steps[:3] + [
                step("place_component", **{"componentID": "$arm", "translationMM": [1, 0, 0], **invalid})])
            assert "Step 4" in failed["message"], failed
            assert s.call("list_components") == original and not s.features()
        ready = preview("preview_plan", steps=steps)
        arm = ready["results"][-1]["components"][1]
        assert arm["id"] == ready["results"][0]["id"] and arm["bodyIDs"] == [ready["results"][2]["bodyID"]]
        assert_body_bounds(ready["results"][3]["bodies"][0], [24, 0, 8], [30, 20, 12])
        assert s.call("list_components") == original
        applied = s.apply(ready)
        assert applied["revision"] == 1 and s.call("list_components")["components"][1] == arm
        s.call("place_component", componentID=arm["id"], revision=0, translationMM=[0, 0, 0], error=True)
        undone = s.undo()
        assert s.call("list_components")["components"] == original["components"]
        redone = s.redo()
        rename = s.edit("rename_component", componentID=arm["id"], name="Index arm")
        s.wait_plan(rename, "ready")
        edited = s.apply(rename)
        move = s.edit("place_component", componentID=arm["id"], rotationDegrees=[0, 0, 0])
        s.wait_plan(move, "ready")
        s.apply(move)
        reopened = s.reopen(scratch / "MCP Placement.maccad")
        assert_body_bounds(reopened["bodies"][0], [30, 0, 8], [50, 6, 12])
        components = s.call("list_components")["components"]
        assert arm["localTranslationMM"] == [30, 0, 8] and arm["localRotationDegrees"] == arm["rotationDegrees"]
        assert components[1] == {**arm, "name": "Index arm", "rotationDegrees": [0, 0, 0],
                                 "localRotationDegrees": [0, 0, 0]}, components[1]


def check_configurations(client, scratch):
    with Doc.new(client) as s:
        def apply(tool, **args):
            plan = s.preview(tool, **args)
            s.apply(plan)
            return plan["results"][0]

        s.preview("capture_configuration", "failed", name="Empty")
        profile = s.edit("create_sketch", plane="XY", shape="rectangle", width=6, height=10)
        params = s.set_params(param("depth", "4 mm"))
        s.edit("extrude", sketch=profile["feature"]["id"], distance=4, distanceFormula="depth")
        low = apply("capture_configuration", name="Short")["id"]
        tall = apply("capture_configuration", name="Tall")
        high = tall["id"]
        change = dict(parameterID=tall["overrides"][0]["parameterID"], formula=formula("0 mm"))
        s.preview("edit_configuration", "failed", configurationID=high, overrides=[change, change])
        apply("edit_configuration", configurationID=high, overrides=[change])
        before = s.manifest()
        rev = s.call("list_configurations")["revision"]
        s.call("compare_configurations", revision=rev - 1, configurationIDs=[low], error=True)
        s.call("compare_configurations", revision=rev, configurationIDs=[low, low], error=True)
        invalid, valid = s.edit("compare_configurations", configurationIDs=[high, low])["rows"]
        assert invalid["diagnostic"] and "bodies" not in invalid
        assert math.isclose(valid["bodies"][0]["volumeMM3"], 240)
        protected = scratch / "Do not replace.zip"
        protected.write_bytes(b"older export")
        s.call("export_configuration_stl_archive", configurationIDs=[low, high], revision=rev,
             path=str(protected), overwrite=True, error=True)
        assert protected.read_bytes() == b"older export"
        s.preview("preview_configuration", "failed", configurationID=high)
        assert s.manifest() == before
        change["formula"]["text"] = "12 mm"
        apply("edit_configuration", configurationID=high, name="Long", overrides=[change])
        proof = s.preview("preview_configuration", configurationID=high)
        assert math.isclose(proof["bodies"][0]["volumeMM3"], 720)
        s.cancel(proof)
        assert math.isclose(s.bodies()[0]["volumeMM3"], 240)
        # Export the saved configurations while the short part remains active.
        baseline = s.manifest()
        rev = s.call("list_configurations")["revision"]
        path = scratch / "Variants.zip"
        path.write_bytes(b"existing archive")
        archive = dict(path=str(path), configurationIDs=[high, low])
        s.call("export_configuration_stl_archive", revision=rev, error=True, **archive)
        s.call("export_configuration_stl_archive", revision=rev - 1, overwrite=True, error=True, **archive)
        assert path.read_bytes() == b"existing archive"
        saved = s.call("export_configuration_stl_archive", revision=rev, overwrite=True, **archive)
        assert saved["stlCount"] == 2 and saved["configurationIDs"] == [high, low]
        with ZipFile(path) as variants:
            assert variants.testzip() is None
            proof = json.loads(variants.read("manifest.json"))
            assert [v["configurationId"] for v in proof["configurations"]] == [high, low]
            for variant, volume in zip(proof["configurations"], [720, 240]):
                part, = variant["parts"]
                mesh = variants.read(part["filename"])
                assert math.isclose(part["volumeMm3"], volume) and math.isclose(part["stlVolumeMm3"], volume)
                assert len(mesh) == 84 + 50 * part["stlTriangleCount"]
        package = scratch / "Fabrication.zip"
        fabrication = dict(revision=rev, path=str(package), configurationID=high)
        s.call("export_configuration_fabrication_package", drawingBodyID=str(uuid4()), error=True, **fabrication)
        assert not package.exists()
        saved = s.call("export_configuration_fabrication_package", **fabrication)
        with ZipFile(package) as files:
            assert files.testzip() is None
            proof = json.loads(files.read("manifest.json"))
            assert proof["configuration"]["id"] == high and proof["drawing"]["bodyId"] == saved["drawingBodyID"]
            part, = proof["parts"]
            assert part["bodyId"] == saved["drawingBodyID"] and math.isclose(part["step"]["importedVolumeMm3"], 720)
            assert files.read("model.step").startswith(b"ISO-10303-21")
            assert files.read(part["filename"]) and part["bodyId"] in files.read("parts-list.csv").decode()
            assert ElementTree.fromstring(files.read("drawing.svg")).tag.endswith("svg")
            restored = scratch / "project.maccad"
            restored.mkdir()
            (restored / "manifest.json").write_bytes(files.read("project.maccad/manifest.json"))
        reopened = client.call("open_document", path=str(restored))
        assert math.isclose(reopened["bodies"][0]["volumeMM3"], 720)
        client.call("close_document", document=reopened["id"])
        assert s.manifest() == baseline
        apply("preview_configuration", configurationID=high)
        s.reopen(scratch / "Two lengths.maccad")
        assert math.isclose(s.bodies()[0]["volumeMM3"], 720)
        assert [row["name"] for row in s.call("list_configurations")["configurations"]] == ["Short", "Long"]
        updated = apply("capture_configuration", configurationID=low, name="Duplicate")
        assert updated["id"] == low and updated["overrides"] == s.call("list_configurations")["configurations"][1]["overrides"]
        apply("remove_configuration", configurationID=low)
        assert [row["id"] for row in s.call("list_configurations")["configurations"]] == [high]
        s.save()


def check_screw_drives(client, scratch):
    with Doc.new(client) as s:
        shaft = s.preview("lead_screw", family="trapezoidal", nominalDiameter=6, pitch=1, starts=1,
                        hand="right", length=7, name="Feed shaft")
        s.apply(shaft)
        shaft_id = shaft["results"][0]["bodyID"]
        assert not s.call("list_screw_drives")["availablePairs"]
        s.preview("matching_nut", "failed", shaftBodyID=shaft_id, featureID=str(uuid4()), length=5, radialClearance=0.05)
        s.preview("matching_nut", "failed", shaftBodyID=shaft_id, length=5, radialClearance=0.15)
        nut = s.preview("matching_nut", shaftBodyID=shaft_id, featureID=shaft["results"][0]["featureID"],
                      length=5, radialClearance=0.05)
        stock = s.apply(nut)
        pair = dict(shaftBodyID=shaft_id, nutBodyID=nut["results"][0]["bodyID"])
        available, = s.call("list_screw_drives")["availablePairs"]
        assert all(available[key] == value for key, value in pair.items())
        assert available["leadMM"] == 1 and available["neutralPositionMM"] == 1
        s.preview("create_screw_drive", "failed", name="Wrong pair", shaftBodyID=shaft_id, nutBodyID=shaft_id)
        new = s.preview("create_screw_drive", name="Feed", angle=math.pi / 2, **pair)
        drive = new["results"][0]
        assert drive["nutPositionMM"] == 0.75 and len(drive["bodies"]) == 2
        assert not s.call("list_screw_drives")["drives"]
        s.apply(new)
        did = drive["id"]
        assert not s.call("list_screw_drives")["availablePairs"]
        assert s.call("list_screw_drives", driveID=did)["availablePairs"] == [available]
        s.preview("create_screw_drive", "failed", name="Duplicate", **pair)
        s.preview("edit_screw_drive", "failed", driveID=did, angle=math.tau + 0.1)
        s.preview("edit_screw_drive", "failed", driveID=did, shaftBodyID=shaft_id)
        _, moved = s.run("edit_screw_drive", driveID=did, name="Feed axis", angle=-math.pi)
        saved, = s.call("list_screw_drives")["drives"]
        assert saved["id"] == did and saved["name"] == "Feed axis" and saved["nutPositionMM"] == 1.5
        s.reopen(scratch / "Feed axis.maccad")
        assert s.call("list_screw_drives")["drives"] == [saved]
        restore = s.preview("remove_screw_drive", driveID=did, keepPose=False)
        original = {b["id"]: b for b in stock["bodies"]}
        for body in restore["bodies"]:
            assert_body_bounds(body, original[body["id"]]["minimumMM"], original[body["id"]]["maximumMM"])
        s.cancel(restore)
        detach = s.preview("remove_screw_drive", driveID=did, keepPose=True)
        frozen = s.apply(detach)
        assert not s.call("list_screw_drives")["drives"]
        assert {b["featureID"] for b in frozen["bodies"]} == {detach["results"][0][k] for k in ("shaftMoveID", "nutMoveID")}
        posed = {b["id"]: b for b in moved["bodies"]}
        for body in frozen["bodies"]:
            assert_body_bounds(body, posed[body["id"]]["minimumMM"], posed[body["id"]]["maximumMM"])
        s.undo()
        assert s.call("list_screw_drives")["drives"] == [saved]
        s.save()


def wait_for_study(call, job):
    for _ in range(600):
        report = call("study_status", studyID=job["studyID"])
        if report["state"] != "running":
            return report
        time.sleep(.05)
    raise TimeoutError("Design study did not finish")


def check_indexer(client, scratch):
    goal = dict(positions=6, indexSeconds=0.4, envelopeMM=150, minimumPlayMM=0.1)
    result = client.call("design_indexer", intent=goal)
    assert result["status"] == "matched" and len(result["alternatives"]) >= 3
    first = result["alternatives"][0]
    assert first["spanMM"] <= 150 and math.isclose(first["rpm"], 50)
    assert all(a["halfIndexLagDegrees"] <= b["halfIndexLagDegrees"]
               for a, b in zip(result["alternatives"], result["alternatives"][1:]))
    too_small = client.call("design_indexer", intent=dict(goal, envelopeMM=20, minimumPlayMM=10))
    assert too_small["status"] == "unavailable" and "steps" not in too_small
    with Doc.new(client) as s:
        plan = s.steps(result["steps"])
        assert "drive" not in s.call("motor", action="status")
        s.apply(plan)
        s.reopen(scratch / "Index study.maccad", compact=True)
        status = s.call("motor", action="status")
        drive = status["drive"]
        assert drive["intent"] == goal and status["passed"]
        wheel = drive["stages"][1]
        assert "track" not in wheel and wheel["contact"]["slots"] == 6
        middle = s.call("motor", action="analyze", bodyID=wheel["body"], samples=11)["graph"]["samples"][5]
        assert middle["phase"] == "driving" and abs(middle["gapMM"]) < 1e-7
        assert math.isclose(middle["position"], first["halfIndexLagDegrees"] - 30)
        failed = s.call("motor", action="resolve", drive=dict(drive, rpm=25))
        bad, = [r for r in failed["findings"] if not r["passed"]]
        assert math.isclose(bad["actual"], 0.8) and not failed["passed"]
        assert s.call("motor", action="status")["drive"] == drive


def check_gear_train(client, scratch):
    spec = dict(layout="reverted", reduction=6, moduleMM=1.5, faceWidthMM=7,
                boreDiameterMM=8, centerDistanceMM=54, maxOutsideDiameterMM=84, stageGapMM=1.6, motorRPM=60)
    search = lambda **options: client.call("design_gear_train", **{**spec, **options})
    matched = search()
    assert matched["status"] == "matched" and matched["sameRotation"] and matched["matchingCount"] == 2
    first = matched["candidates"][0]
    assert first["sizeMM"] == [133.5, 84, 15.6] and first["errorPercent"] == 0
    assert [(st["pinionTeeth"], st["wheelTeeth"]) for st in first["stages"]] == [(18, 54), (24, 48)]
    assert search(rank=2)["steps"][0]["arguments"]["teeth"] == 24
    assert search(rank=3)["status"] == "rankUnavailable"
    miss = search(maxWidthMM=132)
    assert miss["status"] == "ratioMiss" and "steps" not in miss and not miss["candidates"][0]["accepted"]
    assert search(maxWidthMM=132, maxErrorPercent=12)["status"] == "matched"
    assert search(boreDiameterMM=80)["status"] == "noLayout"
    assert search(layout="inline")["candidates"][0]["sizeMM"] == [160.5, 84, 15.6]
    single = client.call("design_gear_train", reduction=3, moduleMM=1.5, faceWidthMM=7)
    assert not single["sameRotation"] and single["candidates"][0]["sizeMM"] == [111, 84, 7]
    with Doc.new(client) as s:
        assert "save" in s.steps([step("motor", action="play")], "failed")["message"]
        ready = s.steps(matched["steps"])
        report = ready["results"][-1]
        assert report["passed"] and report["pairCount"] == 6 and .070 < report["minimumDistanceMM"] < .071
        assert not s.manifest()["bodies"] and "drive" not in s.call("motor", action="status")
        assert ready["results"][-2]["ratios"] == [1, -1 / 3, 1 / 6]
        # The output shaft makes one turn. Nine full-range samples step by six
        # teeth each, so a client needs to see the repeated phase and resample.
        ids = [ready["results"][i]["bodyID"] for i in (6, 8)]
        plan_id = ready["planId"]
        pair = dict(bodyIDs=ids, samples=3, oneTooth=True, minimumClearanceMM=.07)
        scan = s.edit("check_drive", planId=plan_id, **pair)
        assert scan["sampledOnly"] and scan["samplesPassed"] and len(scan["samples"]) == 3
        assert math.isclose(scan["endFraction"], 1 / 48) and scan["toothPitchesPerStep"] == .5
        assert .07 < scan["tightest"]["distanceMM"] <= scan["widest"]["distanceMM"] < .071
        assert math.isclose(scan["samples"][-1]["inputDegrees"], 45)
        s.edit("check_drive", planId=plan_id, **pair, endFraction=1, error=True)
        s.edit("check_drive", planId=plan_id, **dict(pair, bodyIDs=ids[:1] + [ready["results"][0]["bodyID"]]), error=True)
        # The proposed motor only exists on the ready plan. A tight case must block applying it.
        space = s.edit("drive_envelope", planId=plan_id, bodyIDs=ids, intervals=8, clearanceMM=2, includeMembers=True)
        assert space["movingBodyCount"] == len(space["members"]) == 2 and not space["interferenceChecked"]
        inside = {key: space["guardInterior"][key] for key in ("minimumMM", "maximumMM")}
        envelope = dict(inside=inside, bodyIDs=ids, intervals=8, clearanceMM=2)
        fits = s.edit("verify_design", planId=plan_id, requirements=[dict(name="Travel", driveEnvelope=envelope)])
        assert fits["passed"] and fits["results"][0]["fit"]["status"] == "contained"
        too_tight = [dict(name="Travel", driveEnvelope=dict(envelope, clearanceMM=12))]
        miss = s.call_with_content("verify_design", planId=plan_id, revision=s.revision,
                                   requirements=too_tight, includeFailureImage=True)
        assert "driveEnvelopeInspection" in miss["structuredContent"]["failureImage"]
        assert any(frame["type"] == "image" for frame in miss["content"])
        s.call("apply_plan", planId=plan_id, requirements=too_tight, error=True)
        strict = [dict(name="Running fit", drive=dict(pair, minimumClearanceMM=.071))]
        summary = s.edit("verify_design", planId=plan_id, requirements=strict, includeSamples=False)
        assert summary["failed"] == ["Running fit"] and "samples" not in summary["results"][0]["drive"]
        assert summary["results"][0]["inspection"]["bodyIDs"] == ids
        loose = s.edit("check_drive", planId=plan_id, **dict(pair, minimumClearanceMM=0, maximumClearanceMM=.06))
        assert loose["failedSamples"] == 3 and loose["inspection"]["motorFraction"] == loose["widest"]["motorFraction"]
        s.call("apply_plan", planId=plan_id, requirements=strict, error=True)
        assert "drive" not in s.call("motor", action="status")
        s.apply(ready, requirements=[dict(name="Running fit", drive=pair)])
        repeated = s.edit("check_drive", bodyIDs=ids, samples=9)
        assert repeated["toothPitchesPerStep"] == 6 and "oneTooth" in repeated["warning"]
        assert [j["kind"] for j in s.call("list_joints")["joints"]] == ["gearMesh"] * 2
        motor = s.call("motor", action="status")
        assert motor["durationSeconds"] == 6 and [st["ratio"] for st in motor["stages"]] == [1, -1 / 3, 1 / 6]
        s.undo()
        assert not s.manifest()["bodies"] and "drive" not in s.call("motor", action="status")
        s.save(scratch / "Reducer.maccad")


def check_planetary(client, scratch):
    design = dict(reduction=4, moduleMM=2, faceWidthMM=8, boreDiameterMM=10,
                  planetCount=5, rimThicknessMM=8, motorRPM=40)
    result = client.call("design_planetary", **design)
    assert result["status"] == "matched" and result["matchingCount"] == 1
    best = result["candidates"][0]
    assert [best[key] for key in ("sunTeeth", "planetTeeth", "ringTeeth")] == [20, 20, 60]
    assert best["planetSpinPerCarrierTurn"] == -2 and best["outsideDiameterMM"] == 141
    assert client.call("design_planetary", **design, maxOutsideDiameterMM=136)["status"] == "noLayout"
    assert client.call("design_planetary", **dict(design, reduction=5))["status"] == "ratioMiss"
    assert result["steps"][-2]["arguments"]["drive"]["stages"][1]["fixedRing"] == "$ring.bodyID"
    source = EXAMPLES / "229 Hyperion Planetary Drive.maccad"
    with Doc.open_copy(client, source, scratch) as s:
        motor = lambda action, **options: s.call("motor", action=action, **options)
        status = motor("status")
        assert status["durationSeconds"] == 6 and [st["ratio"] for st in status["stages"]] == [1, .25] + [-.5] * 5
        drive = status["drive"]
        carrier, planet = drive["stages"][1:3]
        position = motor("show", fraction=.25)["stages"][2]
        assert math.dist(position["currentPivot"], [0, 40, 4]) < 1e-6 and math.isclose(position["spinRadians"], -math.pi)
        motor("close")
        scan = s.edit("check_drive", samples=3, oneTooth=True, bodyIDs=[carrier["fixedRing"], planet["body"]], minimumClearanceMM=.09)
        assert math.isclose(scan["endFraction"], 1 / 60) and scan["samplesPassed"]
        rule, = s.call("get_requirements")["requirements"]
        assert rule["drive"]["bodyIDs"][0] == planet["body"]
        gap = s.edit("check_drive", **rule["drive"])
        assert gap["driveStatus"] == "clear" and gap["sampleCount"] == 2
        assert gap["fixedSeparation"]["axis"] == "z" and math.isclose(gap["fixedSeparation"]["minimumMM"], 4, abs_tol=1e-6)
        carrier["fixedRing"] = planet["body"]
        motor("resolve", drive=drive, error=True)


def check_tolerance_study(client, scratch):
    source = EXAMPLES / "225 Achernar Spindle.maccad"
    with Doc.open_copy(client, source, scratch, "Journal fit.maccad") as s:
        manifest = s.manifest()
        ids = [next(b["id"] for b in manifest["bodies"] if b["name"] == name) for name in ("Spindle journal", "Bronze liner")]
        rule, = s.call("get_requirements")["requirements"]
        gap = s.edit("check_drive", **rule["drive"])
        assert gap["driveStatus"] == "clear" and gap["sampleCount"] == 2 and gap["axialSymmetry"] == dict(axis="x", bodyID=ids[0])
        sheet = scratch / "Running journal.pdf"
        request = dict(path=str(sheet), **rule["drive"])
        exported = s.edit("export_drive_pdf", **request)
        assert exported["sectionIncluded"] and exported["driveStatus"] == "clear"
        previous = sheet.read_bytes()
        assert previous.startswith(PDF_SIGNATURE)
        s.edit("export_drive_pdf", **request, error=True)
        assert sheet.read_bytes() == previous
        journal, = s.edit("drive_envelope", bodyIDs=ids[:1], intervals=1, includeMembers=True)["members"]
        assert journal["curvatureAllowanceMM"] == [0, 0, 0] and math.dist(journal["sweptBounds"]["sizeMM"], [105, 40, 40]) < 1e-6
        stack_checks = json.loads((source.parent / "requirements/225-achernar-stack.json").read_text())["requirements"]
        assert s.edit("verify_design", requirements=stack_checks)["passed"]
        axis, radial = stack_checks
        assert not axis["stack"]["expected"]
        gauge, = json.loads((source.parent / "requirements/225-achernar-passage.json").read_text())["requirements"]
        gauge_check = s.edit("verify_design", requirements=[gauge])
        fit = gauge_check["results"][0]["stack"]["passage"]
        assert gauge_check["passed"] and fit["status"] == "clear" and math.isclose(fit["radialMarginMM"], .2)
        assert math.isclose(math.dist(fit["axisPointMM"], fit["bodyPointMM"]), fit["limitingDiameterMM"] / 2)
        measure = lambda diameter, y=0, **options: s.edit(
            "probe_stack", fromMM=[-55, y, 0], toMM=[82, y, 0], allBodies=True, diameterMM=diameter, includeImage=False, **options)
        assert measure(19)["requirement"]["stack"] == gauge["stack"]
        contact = measure(19.4)["passage"]
        assert contact["passed"] and contact["status"] == "touching"
        assert measure(19, 13)["passage"]["status"] == "blocked"  # axis follows a collet boundary
        offset = measure(19, .3)["passage"]
        assert not offset["passed"] and math.isclose(offset["limitingDiameterMM"], 18.8)
        centered = measure(19, .3, searchRadiusMM=1)
        search = centered["alignment"]
        assert search["converged"] and search["initialPassage"] == offset
        assert math.isclose(search["distanceMM"], .3, abs_tol=.001) and math.isclose(search["diameterUpperBoundMM"], 19.4, abs_tol=.001)
        assert "searchRadiusMM" not in centered["requirement"]["stack"]
        assert s.edit("verify_design", requirements=[centered["requirement"]])["passed"]
        limited = measure(19, .3, searchRadiusMM=.05)
        assert not limited["passage"]["passed"] and math.isclose(limited["alignment"]["diameterUpperBoundMM"], 18.9)
        s.edit("probe_stack", **gauge["stack"], searchRadiusMM=.3, error=True)
        measure(19, toleranceMM=.01, error=True)
        failed = s.edit("verify_design", requirements=[measure(20)["requirement"]], includeFailureImage=True)
        assert not failed["passed"] and failed["failureImage"]["stackInspection"]["diameterMM"] == 20
        assert math.isclose(failed["results"][0]["stack"]["passage"]["radialMarginMM"], -.3)
        radial["deviations"] = [dict(name="bore", lower=-.01, upper=.02)]
        report = s.edit("verify_design", requirements=[radial], includeFailureImage=True)
        low, high = report["results"][0]["corners"]
        assert low["passed"] and not high["passed"] and math.isclose(high["stack"]["maxShiftMM"], .01)
        assert report["failureImage"]["cornerIndex"] == 1 and "imageUnavailable" not in report
        assert s.edit("probe_stack", **report["failureImage"]["stackInspection"], includeImage=False)["comparison"] == high["stack"]
        view = next(v for v in s.call("saved_view", action="list")["views"] if v["name"] == "Headstock")
        s.call("saved_view", action="recall", viewID=view["id"])
        studio = s.call("studio", action="status")
        detail = s.call_with_content("inspect_clearance", revision=s.revision, bodyIDs=ids, minimumClearanceMM=.035)
        info = detail["structuredContent"]
        assert info["status"] == "belowMinimum" and math.isclose(info["distanceMM"], .03)
        assert math.isclose(math.dist(info["firstPointMM"], info["secondPointMM"]), info["distanceMM"]) and math.isclose(info["detailWidthMM"], .18)
        for key in ("firstPointMM", "secondPointMM"):
            delta = [a - b for a, b in zip(info[key], info["sectionOriginMM"])]
            assert abs(sum(a * b for a, b in zip(delta, info["sectionNormal"]))) < 1e-8
        image, = detail["content"][1:]
        assert image["mimeType"] == "image/png" and struct.unpack(">II", base64.b64decode(image["data"])[16:24]) == (1680, 1100)
        assert s.call("studio", action="status") == studio
        s.call("inspect_clearance", revision=s.revision + 1, bodyIDs=ids, error=True)
        probe = dict(objective="gapMM", bodyIDs=ids, clearancePair=ids)
        scan = s.edit("probe_drivers", **probe)
        readings = wait_for_study(s.call, scan)
        compact = s.call("study_status", studyID=scan["studyID"], includeRows=False)
        assert readings["mode"] == "drivers" and len(readings["rows"]) == 4 and "rankedIndices" not in readings
        assert compact["effects"] == readings["effects"] and "rows" not in compact
        slopes = {e["name"]: e["slope"] for e in compact["effects"]}
        assert math.isclose(slopes["journal"], -.5) and math.isclose(slopes["bore"], .5)
        s.edit("preview_study", studyID=scan["studyID"], index=0, error=True)
        s.edit("probe_drivers", **probe, stepMM=.01, probes=[dict(name="journal", step=.01)], error=True)
        assert s.manifest() == manifest
        # Both edits meet the nominal gap. Reject the first solution if it cuts a protected liner.
        fixed_liner = [dict(body=ids[1], maximumAddedMM3=0, maximumRemovedMM3=0)]
        fit_target = [dict(name="Running gap", clearancePair=ids, constraints=[dict(metric="gapMM", minimum=.039, maximum=.041)])]
        repair = s.edit("repair_design", requirements=fit_target, materialLimits=fixed_liner,
                        drivers=[dict(name="bore", step=.02, decrease=0), dict(name="journal", step=.02, increase=0)])
        result = wait_for_study(s.call, repair)
        assert result["rankedIndices"] == [2] and result["edits"][0]["to"] == 39.98
        assert result["rows"][1]["requirements"][0]["passed"] and not result["rows"][1]["withinMaterialLimits"]
        protected = s.preview("preview_study", studyID=repair["studyID"], index=2)
        assert protected["results"][0]["withinMaterialLimits"]
        s.cancel(protected)
        assert s.manifest() == manifest
        # A prescribed liner volume fixes the bore. Both diameters affect the gap.
        expected = math.pi * 84 * (26**2 - (40.07 / 2)**2)
        pair = s.edit("solve_pair", bodyIDs=ids[1:], clearancePair=ids,
                      drivers=[dict(name="journal", lower=39.9, upper=40.1), dict(name="bore", lower=40.04, upper=40.2)],
                      targets=[dict(metric="gapMM", target=.04, tolerance=1e-6), dict(metric="volumeMM3", target=expected, tolerance=.001)])
        solved = wait_for_study(s.call, pair)
        assert solved["termination"] == "converged" and solved["mode"] == "paired"
        winner, = solved["rankedIndices"]
        journal, bore = solved["rows"][winner]["values"]
        assert abs(journal - 39.99) < .00001 and abs(bore - 40.07) < .00001 and max(map(abs, solved["rows"][winner]["normalizedErrors"])) <= 1
        ready = s.preview("preview_study", studyID=pair["studyID"], index=winner)
        assert abs(ready["results"][0]["metrics"]["volumeMM3"] - expected) <= .001
        comparison = dict(body=ids[1], planId=ready["planId"])
        cut = s.edit("material_difference", **comparison, includeImage=False)
        assert math.isclose(cut["removedMM3"], math.pi * 84 * (bore**2 - 40.06**2) / 4, abs_tol=1e-6)
        assert cut["addedMM3"] == 0 and cut["removedSolidCount"] == 1 and "addedBoundsMM" not in cut
        assert math.isclose(cut["retainedMM3"], expected, abs_tol=.001) and math.isclose(cut["netChangeMM3"], -cut["removedMM3"], abs_tol=1e-6)
        s.cancel(ready)
        s.edit("material_difference", **comparison, error=True)
        assert s.manifest() == manifest
        for shaft, bore, passes in [(.02, .02, False), (.01, .01, True)]:
            bands = [dict(name=name, lower=-v, upper=v) for name, v in zip(("journal", "bore"), (shaft, bore))]
            report = wait_for_study(s.call, s.edit("tolerance_study", objective="gapMM", deviations=bands,
                                                   bodyIDs=ids, clearancePair=ids, constraints=[dict(metric="gapMM", minimum=.015, maximum=.045)]))
            assert report["state"] == "completed" and report["current"] and "rankedIndices" not in report
            assert math.isclose(report["baseline"]["gapMM"], .03)
            summary = report["corners"]
            assert summary["complete"] and summary["nominalPassed"] and summary["allSamplesPassed"] == passes
            assert summary["rejectedIndices"] == ([] if passes else [1, 2]) and summary["minimumIndex"] == 2 and summary["maximumIndex"] == 1
            # The fit calculator reports diametral clearance. The kernel measures the radial gap.
            fit = client.call("shaft_fit", shaft=dict(diameterMM=40, lowerMM=-shaft, upperMM=shaft),
                              bore=dict(diameterMM=40.06, lowerMM=-bore, upperMM=bore))
            for side in ("minimum", "maximum"):
                assert math.isclose(summary[side] * 2, fit[side + "ClearanceMM"], abs_tol=1e-8)
                for effect, expected in zip(summary["effects"], (-shaft, bore), strict=True):
                    assert math.isclose(effect[side + "Change"], expected, abs_tol=1e-8)
            s.edit("preview_study", studyID=report["studyID"], index=0, error=True)
            if not passes:
                corner = dict(studyID=report["studyID"], index=summary["minimumIndex"])
                inspection = s.edit("inspect_clearance", **corner, bodyIDs=ids, minimumClearanceMM=.015, detailWidthMM=.18)
                assert inspection["detailWidthMM"] == .18 and inspection["status"] == "belowMinimum" and math.isclose(inspection["distanceMM"], .01)
                changes = s.edit("review_changes", **corner, allowedBodyIDs=ids[:1])
                assert changes["unexpectedBodyIDs"] == ids[1:] and not changes["withinBodyScope"] and {item["id"] for item in changes["changes"]} == set(ids)
                s.edit("review_changes", **corner, planId=str(uuid4()), error=True)
        assert s.manifest() == manifest
        endpoints = dict(bodyIDs=ids, clearancePair=ids, deviations=[dict(name=n, lower=-.015, upper=.015) for n in ("journal", "bore")])
        boundary = s.edit("check_design", **endpoints, constraints=[dict(metric="gapMM", minimum=.015, maximum=.045)])
        assert boundary["passed"] and len(boundary["corners"]) == 4
        tight = s.edit("check_design", **endpoints, constraints=[dict(metric="gapMM", maximum=.044999)])
        assert not tight["passed"] and not tight["corners"][1]["passed"]
        # Both bore sizes pass nominally. The larger one loses on the loose corner.
        grid = s.edit("design_study", objective="volumeMM3", bodyIDs=ids[1:], axes=[dict(name="bore", values=[40.07, 40.08])],
                      clearancePair=ids, constraints=[dict(metric="gapMM", minimum=.015, maximum=.045)],
                      deviations=[dict(name=n, lower=-.01, upper=.01) for n in ("journal", "bore")])
        ranked = wait_for_study(s.call, grid)
        assert ranked["cornerAxes"] == ["journal", "bore"] and ranked["rankedIndices"] == [0]
        assert all(not row["metrics"]["problems"] for row in ranked["rows"])
        loose = ranked["rows"][1]["corners"][1]
        assert not loose["passed"] and math.isclose(loose["metrics"]["gapMM"], .05)
        selection = dict(studyID=grid["studyID"])
        sheet = s.edit("render_study", **selection, indices=[0, 1], includeBaseline=False)
        assert [panel["cornersPassed"] for panel in sheet["panels"]] == [4, 3] and sheet["panels"][1]["status"] == "rejected"
        path = scratch / "Spindle limits.html"
        unsafe = "Fit </template><script>throw 42</script> ± 0.01"
        export = dict(selection, title=unsafe, path=str(path), indices=[0, 1])
        path.write_bytes(b"existing")
        s.edit("export_study", **export, error=True)
        s.edit("export_study", **dict(export, indices=[0, 0]), overwrite=True, error=True)
        s.call("export_study", **dict(export, revision=s.revision + 1), overwrite=True, error=True)
        assert path.read_bytes() == b"existing"
        assert s.edit("export_study", **export, overwrite=True)["imageCount"] == 3
        html = path.read_text()
        assert unsafe not in html and "Content-Security-Policy" in html and str(scratch) not in html
        payload = json.loads(base64.b64decode(html.split('<template id="data">', 1)[1].split('</template>', 1)[0], validate=True))
        assert payload["title"] == unsafe and payload["cornerAxes"] == ["journal", "bore"]
        assert [p["status"] for p in payload["panels"]] == ["baseline", "feasible", "rejected"]
        assert not payload["panels"][2]["corners"][1]["passed"]
        assert all(base64.b64decode(p["jpeg"], validate=True).startswith(b"\xff\xd8") for p in payload["panels"])
        s.edit("preview_study", **selection, index=1, error=True)
        bounds = dict(bodyIDs=ids, minimumClearanceMM=.015, maximumClearanceMM=.045, detailWidthMM=.18)
        limit = s.edit("inspect_clearance", **selection, **bounds, index=0, cornerIndex=1)
        assert limit["status"] == "clear" and math.isclose(limit["distanceMM"], .045)
        inspection = s.edit("inspect_clearance", **selection, **bounds, index=1, cornerIndex=1)
        assert inspection["status"] == "aboveMaximum" and math.isclose(inspection["distanceMM"], .05)
        assert inspection["cornerIndex"] == 1 and inspection["maximumClearanceMM"] == .045
        changes = s.edit("review_changes", **selection, index=1, cornerIndex=1, allowedBodyIDs=ids[1:])
        assert changes["unexpectedBodyIDs"] == ids[:1] and changes["cornerIndex"] == 1
        s.edit("review_changes", cornerIndex=1, error=True)
        s.edit("inspect_clearance", **selection, **bounds, index=1, cornerIndex=4, error=True)
        s.edit("inspect_clearance", **selection, index=1, **dict(bounds, maximumClearanceMM=.01), error=True)
        assert s.manifest() == manifest

        def guarded_bore(diameter, tolerance, expected):
            limits = dict(bodyIDs=ids, clearancePair=ids, constraints=[dict(metric="gapMM", minimum=.015, maximum=.045)],
                          deviations=[dict(name=n, lower=-tolerance, upper=tolerance) for n in ("journal", "bore")])
            return s.steps([step("edit_parameter", action="set", name="bore", formula=formula(f"{diameter} mm")),
                            step("check_design", **limits)], expected)

        failed = guarded_bore(40.08, .02, "failed")
        assert "corner 1" in failed["message"] and "gapMM" in failed["message"] and s.manifest() == manifest
        safe = guarded_bore(40.07, .01, "ready")
        metrics = safe["results"][-1]
        assert metrics["passed"] and math.isclose(metrics["metrics"]["gapMM"], .035)
        assert all(row["passed"] for row in metrics["corners"]) and math.isclose(metrics["corners"][1]["metrics"]["gapMM"], .045)
        assert math.isclose(s.edit("inspect_clearance", planId=safe["planId"], bodyIDs=ids)["distanceMM"], .035)
        s.cancel(safe)
        assert s.manifest() == manifest
        fit = dict(name="Journal fit", clearancePair=ids, constraints=[dict(metric="gapMM", minimum=.015, maximum=.045)])
        limits = dict(fit, deviations=[dict(name=n, lower=-.01, upper=.01) for n in ("journal", "bore")])
        liner = dict(name="Liner length", bodyIDs=ids[1:], constraints=[dict(metric="widthMM", minimum=83.99, maximum=84.01)])
        tests = [liner, limits]
        assert s.edit("verify_design", requirements=tests)["passed"]
        recipe = json.loads((source.parent / "requirements" / "225-achernar-budget.json").read_text())
        budget = s.edit("tolerance_budget", **recipe)
        assert budget["status"] == "bracketed" and budget["passingMultiple"] == 15 and budget["failingMultiple"] == 16
        assert budget["passing"]["passed"] and not budget["failing"]["passed"] and len(budget["trials"]) * budget["cornersPerTrial"] <= 32
        assert s.edit("verify_design", requirements=budget["requirements"])["passed"]
        ready = s.preview("edit_parameter", action="set", name="bore", formula=formula("40.08 mm"))
        plan = dict(revision=s.revision, planId=ready["planId"])
        review = s.call_with_content("review_changes", allowedBodyIDs=ids[1:], includeImages=True, **plan)
        info = review["structuredContent"]
        assert info["withinBodyScope"] and [item["id"] for item in info["changes"]] == ids[1:]
        assert info["imageFrames"] == ["before", "proposed"] and len(review["content"]) == 3
        stock = dict(body=ids[1], maximumAddedMM3=0, maximumRemovedMM3=110)
        limited = s.call("review_changes", **plan, materialLimits=[stock])
        material, = limited["materialChecks"]
        assert limited["withinMaterialLimits"] and material["passed"]
        assert math.isclose(material["removedMM3"], math.pi * 84 * (40.08**2 - 40.06**2) / 4)
        assert material["addedRegions"] == [] and len(material["removedRegions"]) == 1
        stock["zones"] = material["removedRegions"]
        outside = [dict(stock, zones=[dict(minimumMM=[-1, -1, -1], maximumMM=[1, 1, 1])])]
        assert not s.call("review_changes", **plan, materialLimits=outside)["withinMaterialLimits"]
        for invalid in [outside, [dict(stock, maximumRemovedMM3=100)], [stock, stock], [dict(body=ids[1])]]:
            s.call("apply_plan", planId=ready["planId"], materialLimits=invalid, error=True)
        assert s.call("plan_status")["status"] == "ready" and s.manifest() == manifest
        s.call("inspect_clearance", bodyIDs=ids, detailWidthMM=.04, error=True, **plan)
        gap = s.call("inspect_clearance", bodyIDs=ids, minimumClearanceMM=.035, detailWidthMM=.18, **plan)
        assert gap["detailWidthMM"] == .18 and gap["status"] == "clear" and math.isclose(gap["distanceMM"], .04)
        result = s.call("verify_design", **plan, requirements=tests)
        assert not result["passed"] and result["failed"] == [fit["name"]], result
        fit_check = result["results"][1]
        assert math.isclose(fit_check["metrics"]["gapMM"], .04) and math.isclose(fit_check["corners"][1]["metrics"]["gapMM"], .05)
        assert fit_check["corners"][1]["metrics"]["clearance"] == "aboveMaximum" and fit_check["corners"][1]["inspection"]["maximumClearanceMM"] == .045
        issue = s.call("apply_plan", planId=ready["planId"], requirements=tests, error=True)
        assert "Journal fit" in issue and "corner 1" in issue
        revised = s.call("tolerance_budget", **plan, **recipe)
        assert revised["passingMultiple"] == 5 and revised["failingMultiple"] == 6
        assert not s.call("verify_design", **plan, requirements=budget["requirements"])["passed"]
        s.call("apply_plan", planId=ready["planId"], allowedBodyIDs=ids[:1], error=True)
        assert s.call("plan_status")["status"] == "ready" and s.manifest() == manifest
        s.apply(ready, allowedBodyIDs=ids[1:], materialLimits=[stock], requirements=[liner, *revised["requirements"]])
        s.call("review_changes", **plan, error=True)
        assert math.isclose(s.edit("check_clearances", bodyIDs=ids)["minimumDistanceMM"], .04)
        s.undo()
        assert s.manifest()["parameters"] == manifest["parameters"]
        s.save()


def check_study_catalog(client, scratch):
    initialize(client)
    names = {t["name"] for t in client.request("tools/list")["result"]["tools"]}
    assert {"maccad_repair_design", "maccad_probe_drivers", "maccad_goal_seek", "maccad_preview_plan", "maccad_export_study"} <= names
    assert not {"maccad_hole", "maccad_new_document", "maccad_studio"} & names
    assert client.request("tools/call", name="maccad_new_document", arguments={})["error"]["code"] == -32602
    steps = [step("hole")]
    plan = client.request("tools/call", name="maccad_preview_plan", arguments=dict(document="d", revision=1, steps=steps))
    assert plan["error"]["code"] == -32602
    assert client.call("list_documents") == {"documents": []}
    check_goal_seek(client, scratch)


def check_goal_seek(client, scratch):
    with Doc.open_copy(client, EXAMPLES / "176 Wasat Balance Beam.maccad", scratch, "Balanced.maccad") as s:
        bodies = s.manifest()["bodies"]
        ids = [next(b["id"] for b in bodies if b["name"] == name) for name in ("Left weight", "Right weight")]
        for body, rho in zip(ids, (2700, 4500)):
            s.edit("set_body", body=body, densityKgM3=rho)
        measure = lambda: s.edit("measure", kind="mass", bodyIDs=ids, useBodyDensities=True)
        initial = measure()
        assert math.isclose(initial["centroidMM"][0], 21)
        before = s.manifest()
        limits = dict(bodyIDs=ids, constraints=[dict(metric="centerXMM", minimum=-.001, maximum=.001), dict(metric="massGrams", maximum=130)])
        diagnosis = s.edit("check_design", **limits)
        assert not diagnosis["passed"] and math.isclose(diagnosis["metrics"]["centerXMM"], 21)
        s.edit("check_design", requirePass=True, error=True, **limits)
        assert client.request("tools/call", name="maccad_check_design",
                              arguments=dict(document=s.id, revision=s.revision, constraints=[]))["error"]["code"] == -32602
        repair = dict(requirements=[dict(name="Balance", **limits)], drivers=[dict(name="slider", step=16.8, decrease=2, increase=0)])
        limited = wait_for_study(s.call, s.edit("repair_design", maxTrials=2, **repair))
        assert limited["termination"] == "trialLimit" and not limited["rankedIndices"]
        fixed = wait_for_study(s.call, s.edit("repair_design", **repair))
        assert fixed["termination"] == "verifiedEdit" and fixed["rankedIndices"] == [2]
        assert fixed["edits"][0]["steps"] == -2 and math.isclose(fixed["edits"][0]["to"], 50.4)
        s.edit("preview_study", index=1, studyID=fixed["studyID"], error=True)
        proposed = s.preview("preview_study", index=2, studyID=fixed["studyID"])
        assert proposed["results"][0]["requirements"][0]["passed"]
        s.cancel(proposed)
        assert s.manifest() == before
        guarded = lambda slider, expected, **opts: s.steps([
            step("edit_parameter", action="set", name="slider", formula=formula(f"{slider} mm")),
            step("check_design", **limits, **opts)], expected)
        failure = guarded(51, "failed")
        assert failure["completedSteps"] == 1 and "centerXMM" in failure["message"]
        s.call("apply_plan", planId=failure["planId"], error=True)
        assert s.manifest() == before
        advisory = guarded(51, "ready", requirePass=False)
        assert not advisory["results"][-1]["passed"]
        s.cancel(advisory)
        verified = guarded(50.4, "ready")
        assert verified["results"][-1]["passed"]
        s.cancel(verified)
        s.edit("review_changes", planId=verified["planId"], error=True)
        assert s.manifest() == before
        alternatives = s.edit("design_study", bodyIDs=ids, axes=[dict(name="slider", values=[40, 46, 50.4, 55, 60])],
                              objective="centerXMM", direction="target", target=0,
                              tradeoff=dict(metric="inertiaZZKgM2", direction="minimize"),
                              constraints=[dict(metric="centerXMM", maximum=5)])
        choices = wait_for_study(s.call, alternatives)
        assert choices["frontierIndices"] == [2, 1, 0] and choices["rankedIndices"] == [2, 1, 3, 0]
        assert choices["rows"][3]["dominatedBy"] == [2, 1] and choices["rows"][1]["dominatedBy"] == []
        assert choices["rows"][4]["status"] == "rejected" and "dominatedBy" not in choices["rows"][4]
        sheet = s.call_with_content("render_study", revision=s.revision, studyID=alternatives["studyID"], indices=[0, 2, 3], includeBaseline=False)
        assert [p["onFrontier"] for p in sheet["structuredContent"]["panels"]] == [True, True, False]
        assert struct.unpack(">II", base64.b64decode(sheet["content"][1]["data"])[16:24]) == (2208, 941) and s.manifest() == before
        job = s.edit("goal_seek", parameter="slider", lower=40, upper=84, bodyIDs=ids, objective="centerXMM", target=0, tolerance=.001)
        report = wait_for_study(s.call, job)
        assert report["termination"] == "converged" and report["current"], report
        winner, = report["rankedIndices"]
        row = report["rows"][winner]
        assert abs(row["values"][0] - 84 * 2700 / 4500) < .002 and math.isclose(initial["inertiaDiagonalKgM2"][2], report["baseline"]["inertiaZZKgM2"])
        sheet = dict(studyID=job["studyID"], revision=s.revision)
        s.call("render_study", indices=[0, 0], error=True, **sheet)
        s.call("render_study", indices=[winner], includeBaseline=False, error=True, **sheet)
        response = s.call_with_content("render_study", indices=[0, winner], **sheet)
        panels = response["structuredContent"]["panels"]
        assert [p["status"] for p in panels] == ["baseline", "outsideTolerance", "feasible"]
        assert panels[0]["values"] == [84] and panels[2]["values"] == row["values"] and abs(panels[2]["metrics"]["centerXMM"]) <= .001
        image, = response["content"][1:]
        assert image["mimeType"] == "image/png" and struct.unpack(">II", base64.b64decode(image["data"])[16:24]) == (2208, 529)
        choice = dict(index=winner, **sheet)
        ready = s.preview("preview_study", **choice)
        assert s.manifest() == before
        s.apply(ready)
        actual = measure()
        assert abs(actual["centroidMM"][0]) <= .001 and math.isclose(actual["massKg"], initial["massKg"])
        assert math.isclose(actual["inertiaDiagonalKgM2"][2], row["metrics"]["inertiaZZKgM2"])
        s.call("preview_study", error=True, **choice)
        s.call("render_study", indices=[winner], error=True, **sheet)
        s.undo()
        assert math.isclose(measure()["centroidMM"][0], 21)
        s.redo()
        s.reopen(compact=True)
        assert abs(measure()["centroidMM"][0]) <= .001


def check_design_history(client, scratch):
    source = EXAMPLES / "224 Mirzam Slotted Crank.maccad"
    with Doc.open_copy(client, source, scratch, "History.maccad", compact=False) as s:
        initial = s.manifest()
        request = dict(objective="volumeMM3", direction="maximize",
                       axes=[dict(name="long_grip", values=[0, 1]), dict(name="shallow_case", values=[0, 1])],
                       constraints=[dict(metric="heightMM", maximum=76.5)])
        checks = json.loads((source.parent / "requirements/224-mirzam.json").read_text())
        nominal = s.edit("verify_design", **checks)
        assert nominal["passed"] and math.isclose(nominal["results"][0]["fit"]["slackMM"], 1)
        job = s.edit("design_study", **request)
        report = wait_for_study(s.call, job)
        assert report["state"] == "completed" and report["rankedIndices"] == [2, 0, 1] and "excludes" in report["rows"][3]["error"], report
        selection = dict(studyID=job["studyID"])
        s.edit("preview_study", index=3, error=True, **selection)
        s.edit("render_study", indices=[3], error=True, **selection)
        ready = s.preview("preview_study", index=2, **selection)
        assert math.isclose(ready["results"][0]["metrics"]["volumeMM3"], report["rows"][2]["metrics"]["volumeMM3"])
        image = s.call_with_content("verify_design", revision=s.revision, planId=ready["planId"], includeFailureImage=True, **checks)
        result = image["structuredContent"]
        fit = result["results"][0]["fit"]
        assert not result["passed"] and fit["status"] == "outside" and fit["limitingFace"] == "+Z"
        assert math.isclose(fit["slackMM"], -5) and fit["body"] == "Upper cuff" and image["content"][1]["mimeType"] == "image/png"
        assert result["failureImage"]["envelopeInspection"] == checks["requirements"][0]["envelope"]
        assert "+Z" in s.call("apply_plan", planId=ready["planId"], error=True, **checks)
        s.cancel(ready)
        assert s.manifest() == initial
        saved = s.edit("capture_snapshot", name="Long throw")
        key = dict(snapshotID=saved["snapshotID"])
        try:
            assert s.manifest() == initial
            stale_rev = s.revision
            joint = next(j for j in s.call("list_motions")["motions"] if j["name"] == "Crank throw")
            s.run("set_motion", motionID=joint["motionID"], target=-14)
            edited = s.manifest()
            s.call("restore_snapshot_copy", revision=stale_rev, error=True, **key)
            s.reopen()
            listing = s.call("list_snapshots")
            assert saved in listing["snapshots"]
            result = s.call_with_content("compare_snapshot", revision=s.revision, includeImages=True, **key)
            data = result["structuredContent"]
            assert data["imageFrames"] == ["snapshot", "current"]
            left, right = result["content"][1:]
            assert left["type"] == right["type"] == "image" and left["data"] != right["data"]
            changes = data["comparison"]["changes"]
            assert len(changes) == 8 and all(c["reasons"] == ["Moved"] for c in changes) and data["comparison"]["diagnostics"] == []
            assert all(math.dist(c["translationMM"], [-28, 0, 0]) < 1e-6 for c in changes)
            restored = s.edit("restore_snapshot_copy", **key)
            assert restored["dirty"] and restored["path"] is None and restored["documentID"] != s.opened["documentID"]
            save = scratch / "Restored.maccad"
            with Doc(client, restored) as copy:
                assert copy.manifest()["assemblyJoints"] == initial["assemblyJoints"]
                copy.edit("compare_snapshot", error=True, **key)
                copy.save(save)
            assert s.manifest() == edited and json.loads((save / "manifest.json").read_bytes())["assemblyJoints"] == initial["assemblyJoints"]
            s.edit("delete_snapshot", confirm=False, error=True, **key)
        finally:
            s.call("delete_snapshot", revision=s.call("list_snapshots")["revision"], confirm=True, **key)
        assert saved not in s.call("list_snapshots")["snapshots"]


def check_independent_motion(client, scratch):
    with Doc.open_copy(client, EXAMPLES / "224 Mirzam Slotted Crank.maccad", scratch, compact=False) as s:
        motions = lambda: {v["name"]: v for v in s.call("list_motions")["motions"]}
        original = motions()
        pin, sleeve, pivot = (original[k]["motionID"] for k in ("Crank throw", "Grip lift", "Main pivot"))
        shot = s.edit("joint_playback", action="open", axis="spin", motionID=sleeve)
        assert shot["unit"] == "rad" and shot["axis"] == "spin" and math.isclose(shot["maximum"], math.tau)
        session = dict(sessionID=shot["sessionID"], revision=s.revision)
        s.call("joint_playback", action="show", target=7, error=True, **session)
        assert s.call("joint_playback", action="show", target=1.4, **session)["position"] == 1.4
        s.call("joint_playback", action="close", **session)
        travel = s.edit("check_travel", motionID=pin, axis="spin", target=-1, adaptive=False)
        assert travel["samples"][0]["position"] == .4 and travel["samples"][-1]["position"] == -1
        assert travel["unit"] == "rad" and travel["samplesComplete"] and motions() == original
        shoe = dict(motionID=pin, axis="spin", target=-math.pi / 4)
        sweep = s.edit("check_travel", **shoe)
        assert sweep["travelStatus"] == "clear" and sweep["intervals"] and all(span["status"] == "clear" for span in sweep["intervals"])
        s.cancel(s.preview("set_motion", stopAtContact=True, **shoe))
        arm = original["Crank throw"]["parentBodyID"]
        gap = s.edit("check_travel", minimumClearanceMM=0.01, clearanceBodyID=arm, **shoe)
        assert gap["travelStatus"] == "belowMinimum" and gap["firstSampledOverlap"] is None
        assert any({pair["firstBody"], pair["secondBody"]} == {arm, original["Crank throw"]["childBodyID"]}
                   for pair in gap["samples"][0]["shortfalls"])
        assert motions() == original
        s.preview("set_motion", "failed", motionID=pin, axis="v", target=1)
        s.preview("set_motion", "failed", motionID=sleeve, target=6.1)
        s.preview("set_motion", "failed", motionID=pin, axis="spin", target=4)
        s.run_steps([step("set_motion", motionID=pin, target=-14),
                     step("set_motion", motionID=sleeve, axis="spin", target=1.4),
                     step("set_motion", motionID=pivot, target=math.pi / 2)])
        moved = motions()
        assert moved["Crank throw"]["position"] == -14 and moved["Crank throw"]["axes"] == original["Crank throw"]["axes"]
        assert moved["Grip lift"]["position"] == 2 and moved["Grip lift"]["axes"]["spin"]["position"] == 1.4
        model = s.model()
        grip = body_by_id(model["document"], moved["Grip lift"]["childBodyID"])
        center = [(a + b) * .5 for a, b in zip(grip["minimumMM"], grip["maximumMM"])]
        assert all(math.isclose(a, b, abs_tol=1e-5) for a, b in zip(center, [-49, -35, 53])), center
        s.reopen()
        assert motions() == moved and s.bodies() == model["document"]["bodies"]
        options = s.call("list_configurations")
        low, high = [v["id"] for v in options["configurations"]]
        assert len(options["rules"]) == 2
        compare = lambda: s.edit("compare_configurations", configurationIDs=[low, high])["rows"]
        rows = compare()
        assert all("diagnostic" not in row for row in rows)
        change = dict(parameterID=model["manifest"]["parameterIdentities"]["shallow_case"], formula=formula("1"))
        s.run("edit_configuration", configurationID=high, overrides=[change])
        valid, blocked = compare()
        assert valid == rows[0] and "excludes" in blocked["diagnostic"]
        s.preview("preview_configuration", "failed", configurationID=high)
        target = scratch / "blocked.zip"
        target.write_bytes(b"keep")
        s.edit("export_configuration_stl_archive", configurationIDs=[low, high], path=str(target), overwrite=True, error=True)
        assert target.read_bytes() == b"keep"
        candidate = s.preview("set_configuration_rules", rules=options["rules"][1:])
        assert "headroom" in candidate["results"][0]["incompatible"][0]["diagnostic"]
        s.cancel(candidate)
        assert s.call("list_configurations")["rules"] == options["rules"]
        s.undo()
        assert compare() == rows
        s.save()


def check_joint_definitions(client, scratch):
    with Doc.new(client) as s:
        def preview(tool, expected="ready", **args):
            response = s.call(tool, revision=s.call("list_joints")["revision"], **args)
            return s.wait_plan(response, expected)

        steps = []
        for name, x, width, height, depth in [("base", 0, 20, 10, 5), ("arm", 60, 12, 4, 3)]:
            steps.extend([
                step("create_sketch", name + "Sketch", plane="XY", shape="rectangle", origin=[x, 0], width=width, height=height),
                step("extrude", name, sketch="$" + name + "Sketch", distance=depth),
            ])
        stock = preview("preview_plan", steps=steps)
        s.apply(stock)
        base, arm = [stock["results"][i]["bodyID"] for i in (1, 3)]

        def cap(body, end):
            return s.call("get_topology", body=body, kind="face", space="authored", expectedCount=1,
                        filter={"extrusionCap": end})["items"][0]["selector"]

        matches = s.call("suggest_joints", parentBody=base, childBody=arm)
        assert matches["items"][0]["arguments"]["kind"] == "fixed"
        assert not s.call("list_joints")["joints"]
        top, bottom = cap(base, "end"), cap(arm, "start")
        edges = s.call("get_joint_edges", face=bottom)["items"]
        assert len(edges) == 4 and edges[0]["direction"] == [1, 0, 0]
        cross = next(e for e in edges if e["direction"] == [0, 1, 0])["reference"]
        joint = dict(name="Swivel", kind="hinge", parent=top, child=bottom, childEdge=cross)
        before = s.manifest()
        preview("create_joint", "failed", **{**joint, "child": {**bottom, "featureID": top["featureID"]}})
        preview("create_joint", "failed", **{**joint, "child": top})
        canceled = preview("create_joint", **joint)
        s.cancel(canceled)
        assert s.manifest() == before
        ready = preview("create_joint", **joint)
        jid = ready["results"][0]["id"]
        assert not s.call("list_joints")["joints"]
        s.apply(ready)
        saved, = s.call("list_joints")["joints"]
        assert saved["id"] == jid and saved["unit"] == "rad" and saved["parent"] == top and saved["child"] == bottom
        assert saved["childEdge"] == cross and saved["parentEdge"] == s.call("get_joint_edges", face=top)["items"][0]["reference"]
        preview("edit_joint", "failed", jointID=jid, childEdge=saved["parentEdge"])
        aligned = preview("edit_joint", jointID=jid, childEdge="auto")
        assert aligned["results"][0]["childEdge"] == edges[0]["reference"]
        assert_body_bounds(aligned["results"][0]["bodies"][0], [4, 3, 5], [16, 7, 8])
        s.cancel(aligned)
        replacement = cap(arm, "end")
        changed = preview("edit_joint", jointID=jid, child=replacement)
        assert changed["results"][0]["child"] == replacement
        assert changed["results"][0]["parent"] == top
        s.cancel(changed)
        preview("create_joint", "failed", name="Cycle", kind="fixed", parent=bottom, child=top)
        preview("edit_joint", "failed", jointID=jid, minimum=1)
        assert s.call("list_joints")["joints"] == [saved]
        # The second coordinate must survive a partial update on another axis.
        preview("edit_joint", "failed", jointID=jid, kind="ball", axes={"spin": {"position": 1}})
        preview("edit_joint", "failed", jointID=jid, kind="cylindrical", axes={"spin": {"position": 2, "maximum": 1}})
        s.apply(preview("edit_joint", jointID=jid, kind="planar", position=2,
                      axes={"v": {"position": 1, "minimum": -4, "maximum": 4}, "spin": {"position": math.pi/2}}))
        s.apply(preview("edit_joint", jointID=jid, axes={"v": {"position": 3}}))
        stage, = s.call("list_motions")["motions"]
        assert stage["primaryAxis"] == "u" and stage["unit"] == "mm" and stage["axisUnits"] == {"v": "mm", "spin": "rad"}
        assert stage["axes"]["v"] == {"position": 3, "minimum": -4, "maximum": 4}
        assert math.isclose(stage["axes"]["spin"]["position"], math.pi/2)
        assert s.call("list_joints")["joints"][0]["axes"] == stage["axes"]
        applied = s.apply(preview("edit_joint", jointID=jid, name="Lift", kind="slider", position=6))
        lift, = s.call("list_motions")["motions"]
        assert lift["motionID"] == jid and lift["unit"] == "mm" and lift["maximum"] == 10
        moved = body_by_id(applied, arm)
        assert_body_bounds(moved, [8, -1, 11], [12, 11, 14])
        playing = s.edit("joint_playback", action="open", motionID=jid)
        token = dict(revision=applied["revision"], sessionID=playing["sessionID"])
        assert playing["position"] == 6 and playing["movingBodyIDs"] == [arm]
        s.call("joint_playback", action="show", target=11, error=True, **token)
        assert s.call("joint_playback", action="show", target=3, **token)["position"] == 3
        assert s.call("joint_playback", action="cycle", speed=2, **token)["playing"]
        assert not s.call("joint_playback", action="pause", **token)["playing"]
        assert not s.call("joint_playback", action="close", **token)["active"]
        s.call("joint_playback", action="cycle", error=True, **token)
        assert s.call("list_motions")["motions"] == [lift]
        guarded = s.edit("joint_playback", action="open", motionID=jid, stopAtContact=True)
        assert guarded["stopAtContact"]
        token["sessionID"] = guarded["sessionID"]
        frame = s.call("joint_playback", action="show", target=3, **token)
        for _ in range(250):
            if not frame["checking"]:
                break
            time.sleep(0.02)
            frame = s.call("joint_playback", action="status", **token)
        assert not frame["checking"] and frame["position"] == 3 and "stoppedBy" not in frame, frame
        s.call("joint_playback", action="close", **token)
        guarded_plan = preview("set_motion", motionID=jid, target=3, stopAtContact=True)
        s.cancel(guarded_plan)
        request = dict(motionID=jid, target=2, revision=applied["revision"])
        s.call("check_travel", **request, minimumClearanceMM=-1, error=True)
        s.call("check_travel", **request, clearanceBodyID=arm, error=True)
        s.call("check_travel", **request, minimumClearanceMM=1, clearanceBodyID=jid, error=True)
        clear = s.call("check_travel", **request, minimumClearanceMM=2)
        assert clear["travelStatus"] == "clear" and clear["firstSampledViolation"] is None
        assert clear["clearanceBodyID"] is None
        warning = s.call("check_travel", **request, minimumClearanceMM=3, clearanceBodyID=base)
        assert warning["clearanceBodyID"] == base
        assert warning["travelStatus"] == "belowMinimum" and warning["firstSampledOverlap"] is None
        assert warning["minimumClearanceMM"] == 3 and 2.999 <= warning["firstSampledViolation"] < 3
        assert len(warning["samples"][-1]["shortfalls"]) == 1
        gap = warning["samples"][-1]["shortfalls"][0]
        assert {gap["firstBody"], gap["secondBody"]} == {base, arm} and math.isclose(gap["distanceMM"], 2)
        assert s.call("list_motions")["motions"] == [lift]
        s.reopen(scratch / "Joint definition.maccad")
        assert s.call("list_motions")["motions"] == [lift]
        assert s.call("list_joints")["joints"][0]["childEdge"] == cross
        restore = preview("remove_joint", jointID=jid, keepPose=False)
        assert_body_bounds(restore["results"][0]["bodies"][0], [60, 0, 0], [72, 4, 3])
        s.cancel(restore)
        detached = s.apply(preview("remove_joint", jointID=jid, keepPose=True))
        assert not s.call("list_joints")["joints"]
        frozen = body_by_id(detached, arm)
        assert frozen["featureID"] != moved["featureID"]
        assert_body_bounds(frozen, moved["minimumMM"], moved["maximumMM"])
        s.undo()
        assert s.call("list_motions")["motions"] == [lift]
        s.save()


def check_component_alignment(client, scratch):
    with Doc.new(client) as s:
        steps = [
            step("create_sketch", "base", plane="XY", shape="rectangle", width=24, height=12),
            step("extrude", sketch="$base", distance=4),
            step("create_component", "jaw", name="Jaw"),
            step("create_sketch", "profile", componentID="$jaw", plane="XY", shape="rectangle", width=12, height=6),
            step("extrude", sketch="$profile", distance=8),
            step("place_component", componentID="$jaw", translationMM=[40, 0, 0]),
        ]
        plan = s.edit("preview_plan", steps=steps)
        s.wait_plan(plan, "ready")
        initial = s.apply(plan)
        base, jaw = s.call("list_components")["components"]

        def selector(component, kind, point):
            return s.call("get_topology", body=component["bodyIDs"][0], kind=kind, expectedCount=1,
                        filter={"nearPointMM": point, "withinMM": 1e-5})["items"][0]["selector"]

        def align(kind, source, destination, expected="ready", **options):
            preview = s.call("align_component", revision=initial["revision"], componentID=jaw["id"],
                           kind=kind, source=source, destination=destination, **options)
            return s.wait_plan(preview, expected)

        left = selector(jaw, "face", [40, 3, 4])
        right = selector(base, "face", [24, 6, 2])
        align("face", {**left, "featureID": right["featureID"]}, right, "failed")
        align("face", left, left, "failed")
        align("edge", left, right, "failed")
        corner = selector(jaw, "vertex", [40, 0, 0])
        target = selector(base, "vertex", [24, 12, 4])
        align("vertex", corner, target, "failed", gapMM=1)
        points = align("vertex", corner, target)
        assert_body_bounds(points["results"][0]["bodies"][0], [24, 12, 4], [36, 18, 12])
        s.cancel(points)
        source = selector(jaw, "edge", [46, 0, 0])
        destination = selector(base, "edge", [12, 0, 4])
        edge_rotations = []
        for flip in (False, True):
            edges = align("edge", source, destination, flip=flip)
            edge_rotations.append(edges["results"][0]["rotationDegrees"])
            body = edges["results"][0]["bodies"][0]
            assert math.isclose((body["minimumMM"][0] + body["maximumMM"][0]) / 2, 12, abs_tol=1e-7)
            assert min(abs(body[k][2] - 4) for k in ("minimumMM", "maximumMM")) < 1e-7
            s.cancel(edges)
        assert edge_rotations[0] != edge_rotations[1]
        outside = selector(jaw, "face", [52, 3, 4])
        matched = align("face", outside, right, gapMM=15, flip=True)
        assert_body_bounds(matched["results"][0]["bodies"][0], [27, 0, 0], [39, 6, 8])
        s.cancel(matched)
        assert s.call("list_components")["components"] == [base, jaw]
        ready = align("face", left, right, gapMM=2.5)
        assert_body_bounds(ready["results"][0]["bodies"][0], [26.5, 0, 0], [38.5, 6, 8])
        applied = s.apply(ready)
        undone = s.undo()
        assert s.call("list_components")["components"] == [base, jaw]
        s.redo()
        s.reopen(scratch / "Aligned jaw.maccad")
        assert s.call("list_components")["components"][1]["translationMM"] == [26.5, 0, 0]


def wait_for_reference_repair(repair, receipt, expected):
    repair_id = receipt["repairId"]
    deadline = time.monotonic() + 15
    while receipt["status"] == "working" and time.monotonic() < deadline:
        time.sleep(0.02)
        receipt = repair("status", repairId=repair_id)
    assert receipt["repairId"] == repair_id, receipt
    assert receipt["status"] == expected, receipt
    return receipt


def assert_body_bounds(body, minimum, maximum, *, tolerance=1e-7):
    for key, expected in (("minimumMM", minimum), ("maximumMM", maximum)):
        assert len(body[key]) == len(expected) and all(
            math.isclose(actual, target, abs_tol=tolerance) for actual, target in zip(body[key], expected)
        ), body


def check_feature_repeat(client, scratch):
    with Doc.new(client) as s:
        def parameters(diameter, count, slope=16):
            return s.edit("set_parameters", parameters=[
                param("bore", diameter),
                dict(name="stations", kind="number", formula=dict(text=str(count), lengthUnit="mm")),
                param("slope", slope, "angle")])

        profile = s.edit("create_sketch", plane="XY", shape="circle", radius=30)["feature"]["id"]
        stock = s.edit("extrude", sketch=profile, distance=6)["bodies"][0]
        body = stock["id"]
        parameters(4, 6)
        hole = s.preview("hole", placement=dict(type="face", face=dict(body=body, cap="end"),
                                             origin="faceCentroid", center=[18, 0]),
                       diameter=4, formulas=dict(diameter="bore"), depth=dict(type="throughAll"))
        source = hole["results"][0]["featureID"]
        s.apply(hole)
        ring = dict(source=source, arrangement="circular", count=4, center=[0, 0], sweepDegrees=360,
                    formulas={"count": "stations"})
        baseline = s.manifest()
        for invalid in [dict(source=stock["featureID"]), dict(spacing=2), dict(formulas={"spacing": "bore"}),
                        dict(angleDegrees=0), dict(formulas={"gridAngle": "slope"}), dict(sweepDegrees=5), dict(count=33)]:
            s.preview("repeat_feature", "failed", **{**ring, **invalid})
        proposed = s.preview("repeat_feature", **ring)
        proof = proposed["results"][0]
        assert proof["targetVersions"] == [dict(bodyID=body, featureID=source)]
        assert proof["count"] == 6 and proof["mode"] == "cut" and proof["source"] == source
        assert proof["arrangement"] == "circular" and "gridAngleDegrees" not in proof and "spacingMM" not in proof
        change, = proof["changes"]
        assert change["copyIndices"] == list(range(1, 6)) and math.isclose(change["volumeChangeMM3"], -120 * math.pi)
        s.cancel(proposed)
        assert s.manifest() == baseline

        def volume(model, expected):
            result, = model["bodies"]
            assert result["id"] == body and math.isclose(result["volumeMM3"], expected * math.pi), result

        saved = s.preview("repeat_feature", **ring)
        repeat = saved["results"][0]["featureID"]
        volume(s.apply(saved), 5400 - 144)
        volume(parameters(6, 4), 5400 - 216)
        line = dict(source=source, replace=repeat, arrangement="linearX", count=3, spacing=-12)
        s.preview("repeat_feature", "failed", **line)
        s.edit("repeat_feature", **line, angleDegrees=-361, formulas={}, schema_error=True)
        s.preview("repeat_feature", "failed", **line, formulas={"gridAngle": "bore"})
        linear = s.preview("repeat_feature", **line, formulas={})
        assert linear["results"][0]["featureID"] == repeat
        assert linear["results"][0]["gridAngleDegrees"] == 0 and linear["results"][0]["spacingMM"] == -12
        volume(s.apply(linear), 5400 - 162)
        volume(s.undo(), 5400 - 216)
        volume(s.redo(), 5400 - 162)
        for mode, x, z, depth, delta in [("cut", -12, 0, 2, -16), ("join", 12, 5, 4, 24)]:
            sketch = s.edit("create_sketch", plane="XY", offset=z, shape="circle", radius=2, origin=[x, 8])
            seed = s.edit("extrude", mode=mode, target=body, sketch=sketch["feature"]["id"], distance=depth)
            angle = dict(formulas={"gridAngle": "slope"}) if mode == "cut" else dict(angleDegrees=-16)
            copies = s.preview("repeat_feature", source=seed["feature"]["id"], arrangement="linearY", count=3,
                             spacing=6, **angle)
            step = copies["results"][0]
            assert step["mode"] == mode and math.isclose(step["changes"][0]["volumeChangeMM3"], delta * math.pi)
            assert step["arrangement"] == "linearY" and math.isclose(step["gridAngleDegrees"], 16 if mode == "cut" else -16)
            s.apply(copies)

        def check_last_copy(x, z, degrees):
            # The local +Y direction turns toward −X. Check a real edge because the volume is angle-independent.
            theta = math.radians(degrees)
            center = [x - 12*math.sin(theta), 8 + 12*math.cos(theta), z]
            s.call("get_topology", body=body, kind="edge", expectedCount=1,
                 filter=dict(curve="circle", radiusMM=2, nearPointMM=center, withinMM=0.001))

        check_last_copy(-12, 2, 16)
        check_last_copy(12, 9, -16)
        reopened = s.reopen(scratch / "Associative repeats.maccad")
        volume(reopened, 5400 - 162 - 24 + 36)
        parameters(6, 4, 0)
        check_last_copy(-12, 2, 0)
        volume(parameters(6, 4, -16), 5400 - 162 - 24 + 36)
        check_last_copy(-12, 2, -16)
        check_last_copy(12, 9, -16)
        s.save()


def check_vertex_plane(client, scratch):
    with Doc.new(client) as s:
        profile = s.edit("create_sketch", plane="XY", shape="rectangle", width=20, height=16)["feature"]["id"]
        stock = s.edit("extrude", sketch=profile, distance=12)["bodies"][0]
        body = stock["id"]

        def corner(x, y, z, **args):
            page = s.call("get_topology", body=body, kind="vertex", filter={"nearPointMM": [x, y, z], "withinMM": 1e-5},
                        expectedCount=1, **args)
            return page["items"][0]["selector"]

        a, b, c = corner(0, 0, 12), corner(20, 0, 12), corner(0, 16, 12)
        circle = [dict(id="pad", type="circle", center=[10, 5], radius=1)]
        s.preview("create_sketch_geometry", "failed", vertices=[a, a, c], entities=circle)
        s.preview("create_sketch_geometry", "failed", vertices=[a, b, c], plane="XY", entities=circle)
        created = s.preview("create_sketch_geometry", vertices=[a, b, c], entities=circle, offset=7)
        sketch = created["results"][0]["featureID"]
        s.apply(created)
        boss = s.edit("extrude", sketch=sketch, distance=2)
        pad = next(x["id"] for x in boss["bodies"] if x["id"] != body)
        cut = s.edit("create_sketch", plane="XY", shape="circle", radius=1, origin=[15, 10])
        s.edit("extrude", sketch=cut["feature"]["id"], mode="cut", target=body, termination={"type": "throughAll"})
        original = s.manifest()
        low = corner(0, 16, 0, beforeFeatureID=sketch)
        assert low["featureID"] == stock["featureID"]
        s.call("get_topology", body=body, kind="vertex", beforeFeatureID=profile, error=True)
        s.call("get_topology", body=body, kind="vertex", beforeFeatureID=sketch, space="assembled", error=True)
        s.preview("replace_vertex_plane", "failed", sketch=sketch, vertices=[a, b, corner(0, 16, 0)])
        s.preview("replace_vertex_plane", "failed", sketch=sketch, vertices=[a, b, c])
        tilt = s.preview("replace_vertex_plane", sketch=sketch, vertices=[a, b, low])
        assert s.manifest() == original
        s.cancel(tilt)
        tilt = s.preview("replace_vertex_plane", sketch=sketch, vertices=[a, b, low])

        def check_height(model, z):
            shape = body_by_id(model, pad)
            assert math.isclose(shape["maximumMM"][2], z, abs_tol=1e-5), shape
            assert math.isclose(shape["volumeMM3"], 2 * math.pi, abs_tol=1e-5)

        check_height(s.apply(tilt), 16.8)
        check_height(s.undo(), 21)
        check_height(s.redo(), 16.8)
        reopened = s.reopen(scratch / "Three vertex plane.maccad")
        check_height(reopened, 16.8)


def check_target_capture(client, scratch):
    with Doc.new(client) as s:
        def stock(z):
            profile = s.edit("create_sketch", plane="XY", offset=z, shape="rectangle", width=20, height=16)
            block = s.edit("extrude", sketch=profile["feature"]["id"], distance=4)
            return next(b for b in block["bodies"] if b["featureID"] == block["feature"]["id"])

        low, high = stock(0), stock(8)
        s.edit("set_body", body=high["id"], visible=False)
        circle = s.edit("create_sketch", plane="XY", shape="circle", radius=2, origin=[5, 5])["feature"]["id"]
        through = dict(sketch=circle, mode="cut", termination={"type": "throughAll"})
        s.preview("extrude", "failed", **through, captureTargets=True, target=low["id"])
        s.preview("extrude", "failed", **through, captureTargets=True, primaryTarget=high["id"])
        captured = s.preview("extrude", **through, captureTargets=True)
        targets = [{"bodyID": b["id"], "featureID": b["featureID"]} for b in (low, high)]
        assert captured["results"][0]["targetVersions"] == targets
        s.cancel(captured)
        cut = s.edit("extrude", **through, target=low["id"])
        later = stock(16)
        baseline = s.manifest()
        s.preview("capture_targets", "failed", featureID=later["featureID"])
        changed = s.preview("capture_targets", featureID=cut["feature"]["id"])
        assert changed["results"][0]["targetVersions"] == targets
        assert s.manifest() == baseline
        applied = s.apply(changed)
        assert applied["revision"] == baseline["revision"] + 1
        volumes = {b["id"]: b["volumeMM3"] for b in applied["bodies"]}
        assert all(math.isclose(volumes[b["id"]], 1280 - 16 * math.pi) for b in (low, high))
        assert math.isclose(volumes[later["id"]], 1280)
        s.preview("capture_targets", "failed", featureID=cut["feature"]["id"])
        s.undo()
        assert s.features() == baseline["features"]
        s.redo()
        post = s.edit("create_sketch", plane="XY", shape="circle", radius=2, origin=[14, 5])["feature"]["id"]
        join = dict(sketch=post, mode="join", distance=13, captureTargets=True)
        s.preview("extrude", "failed", **join, primaryTarget=later["id"])
        joined = s.preview("extrude", **join, primaryTarget=high["id"])
        assert [r["bodyID"] for r in joined["results"][0]["targetVersions"]] == [high["id"], low["id"]]
        assert {b["id"] for b in joined["bodies"]} == {high["id"], later["id"]}
        s.cancel(joined)
        reopened = s.reopen(scratch / "Historical stock.maccad")
        assert reopened["bodies"] == applied["bodies"]


def check_end_face_repair(client, scratch):
    with Doc.new(client) as s:
        repair = lambda action, **args: s.call("reference_repair", action=action, **args)
        settle = lambda receipt, expected='open': wait_for_reference_repair(repair, receipt, expected)

        def plate(x, height):
            profile = s.edit("create_sketch", shape="rectangle", width=30, height=24, origin=[x, 0], plane="XY")
            solid = s.edit("extrude", sketch=profile["feature"]["id"], distance=height)
            return next(b for b in solid["bodies"] if b["featureID"] == solid["feature"]["id"])

        cap = lambda body: {"body": body["id"], "cap": "end"}
        stock, low, high = plate(0, 24), plate(40, 4), plate(80, 10)
        s.run("hole", diameter=6, placement={"type": "face", "face": cap(stock),
              "origin": "faceCentroid", "center": [0, 0]}, depth={"type": "toFace", "face": cap(low), "endOffset": 2})
        original = s.features()[-1]
        suppressed = s.edit("edit_feature", action="suppress", featureID=low["featureID"], allowDownstreamProblems=True)
        assert s.model()["featureStates"][-1]["state"] == "Blocked"
        session = repair("open", referenceRole="endFace", revision=suppressed["revision"], featureID=original["id"])
        assert session["kind"] == "endFace" and "choiceId" not in session
        caps = {i["bodyID"]: i["id"] for i in session["choices"] if i.get("extrusionCap") == "end"}
        assert set(caps) == {stock["id"], high["id"]}
        token = dict(repairId=session["repairId"])
        settle(repair("select", choiceId=caps[stock["id"]], **token))
        failure = settle(repair("preview", **token), "failed")
        assert "proofId" not in failure
        settle(repair("select", choiceId=caps[high["id"]], **token))
        proof = settle(repair("preview", **token), "ready")
        part = body_by_id(proof, stock["id"])
        assert math.isclose(part["volumeMM3"], 30 * 24 * 24 - 12 * 9 * math.pi)
        assert s.features()[-1] == original
        applied = repair("apply", proofId=proof["proofId"], **token)
        updated = s.features()[-1]
        assert updated["inputs"][:2] == original["inputs"][:2] and updated["parameters"] == original["parameters"]
        assert updated["inputs"][2]["bodyId"] == high["id"]
        undo = s.undo()
        assert s.features()[-1] == original
        assert s.model()["featureStates"][-1]["state"] == "Blocked"
        s.redo()
        s.reopen(scratch / "Depth stops.maccad")
        assert s.features()[-1] == updated
        assert s.model()["featureStates"][-1]["state"] == "Valid"


def check_hole_entry_repair(client, scratch):
    with Doc.new(client) as s:
        repair = lambda action, **args: s.call("reference_repair", action=action, **args)
        settle = lambda receipt, expected='open': wait_for_reference_repair(repair, receipt, expected)
        profile = s.edit("create_sketch", shape="rectangle", width=30, height=24, plane="XY")
        blank = s.edit("extrude", sketch=profile["feature"]["id"], distance=10)
        body = blank["bodies"][0]["id"]
        _, drilled = s.run("hole", diameter=4, placement={"type": "face", "face": {"body": body, "cap": "end"},
                               "origin": "faceCentroid", "center": [0, 0]}, depth={"type": "blind", "distance": 6}, entrance={"type": "counterbore", "diameter": 8, "depth": 2})
        before = s.manifest()
        feature = before["features"][-1]
        args = dict(featureID=feature["id"], revision=drilled["revision"])
        repair("open", edgeSlot=0, error=True, **args)
        session = repair("open", **args)
        assert session["kind"] == "holeEntry" and all(i["kind"] == "face" for i in session["choices"])
        assert all(i["featureID"] == blank["feature"]["id"] for i in session["choices"])
        caps = {i["extrusionCap"]: i for i in session["choices"] if "extrusionCap" in i}
        token = dict(repairId=session["repairId"])
        settle(repair("select", choiceId=caps["start"]["id"], **token))
        proof = settle(repair("preview", **token), "ready")
        assert s.manifest() == before
        settle(repair("select", choiceId=caps["end"]["id"], **token))
        repair("apply", proofId=proof["proofId"], error=True, **token)
        settle(repair("preview", **token), "failed")
        settle(repair("select", choiceId=caps["start"]["id"], **token))
        preview = settle(repair("preview", **token), "ready")
        applied = repair("apply", proofId=preview["proofId"], **token)
        assert applied["status"] == "closed" and applied["revision"] == args["revision"] + 1
        updated = s.features()[-1]
        assert updated["inputs"][1]["provenanceKey"] == caps["start"]["reference"]
        assert updated["parameters"]["entranceDiameter"] == 8 and updated["parameters"]["frame"]["origin"][2] == 0
        assert math.isclose(s.bodies()[0]["volumeMM3"], 7200 - 48 * math.pi)
        undo = s.undo()
        assert s.features()[-1] == feature
        s.redo()
        s.reopen(scratch / "Reversed entry.maccad")
        assert s.features()[-1] == updated


def check_face_reference_repair(client, scratch):
    with Doc.new(client) as s:
        repair = lambda action, **arguments: s.call("reference_repair", action=action, **arguments)
        assert repair("status")["status"] == "closed"
        outline = s.edit("create_sketch", plane="XY", shape="rectangle", width=20, height=12)
        original = s.edit("extrude", sketch=outline["feature"]["id"], distance=5, name="Original Stock")
        (stock,) = original["bodies"]
        spare_outline = s.edit("create_sketch", plane="XY", shape="rectangle", width=20, height=12, offset=10)
        spare = s.edit("extrude", sketch=spare_outline["feature"]["id"], distance=4, name="Replacement Stock")
        spare_body = next(body for body in spare["bodies"] if body["featureID"] == spare["feature"]["id"])
        top = s.call("get_planar_face", body=spare_body["id"], cap="end")
        bottom = s.call("get_planar_face", body=spare_body["id"], cap="start")
        face = s.edit("create_face_sketch", support={"body": stock["id"], "cap": "end"}, shape="rectangle", width=8, height=6, name="Mounted Outline")
        feature = face["feature"]
        mounted = s.edit("extrude", sketch=feature["id"], distance=3, name="Mounted Part")
        mounted_body = next(body for body in mounted["bodies"] if body["featureID"] == mounted["feature"]["id"])
        assert_body_bounds(mounted_body, [6, 3, 5], [14, 9, 8])
        later = s.edit("extrude", sketch=outline["feature"]["id"], distance=1, name="Later Timeline Body")
        later_body = next(body for body in later["bodies"] if body["featureID"] == later["feature"]["id"])
        suppressed = s.edit("edit_feature", action="suppress", featureID=original["feature"]["id"], allowDownstreamProblems=True)
        blocked = s.model()
        states = {item["id"]: item["state"] for item in blocked["featureStates"]}
        assert states[feature["id"]] == states[mounted["feature"]["id"]] == "Blocked", states
        repair("open", revision=later["revision"], featureID=feature["id"], error=True)
        opened = repair("open", revision=suppressed["revision"], featureID=feature["id"], limit=1)
        assert opened["status"] == "open" and opened["kind"] == "face" and opened["featureID"] == feature["id"], opened
        assert len(opened["choices"]) == 1 and 1 < opened["total"] <= 100, opened
        repair_id = opened["repairId"]
        remaining = repair("status", repairId=repair_id, offset=1, limit=100)
        choices = opened["choices"] + remaining["choices"]
        assert len({entry["id"] for entry in choices}) == opened["total"] == remaining["total"], choices
        assert all(entry.get("bodyID") != later_body["id"] for entry in choices), choices
        options = {entry["reference"]: entry["id"] for entry in choices
                   if entry["kind"] == "face" and entry.get("bodyID") == spare_body["id"]
                   and entry.get("featureID") == spare_body["featureID"]}
        first, second = options[top["reference"]], options[bottom["reference"]]
        assert first != second
        repair("select", repairId=repair_id, choiceId=max(entry["id"] for entry in choices) + 1, error=True)
        repair("status", repairId=repair_id, revision=suppressed["revision"], error=True)
        selected = wait_for_reference_repair(repair, repair("select", repairId=repair_id, choiceId=first), "open")
        assert selected["choiceId"] == first and not selected.get("proofId"), selected

        def assert_mounted_part(bodies):
            part = next(body for body in bodies if body["id"] == mounted_body["id"])
            assert part["featureID"] == mounted_body["featureID"] and part["solidCount"] == 1, part
            assert math.isclose(part["volumeMM3"], 144, abs_tol=1e-7), part
            assert_body_bounds(part, [6, 3, 14], [14, 9, 17])

        ready = wait_for_reference_repair(repair, repair("preview", repairId=repair_id), "ready")
        assert_mounted_part(ready["bodies"])
        assert ready["revision"] == suppressed["revision"], ready
        assert s.manifest() == blocked["manifest"]
        stale = ready["proofId"]
        wait_for_reference_repair(repair, repair("select", repairId=repair_id, choiceId=second), "open")
        selected = wait_for_reference_repair(repair, repair("select", repairId=repair_id, choiceId=first), "open")
        assert not selected.get("proofId"), selected
        repair("apply", repairId=repair_id, proofId=stale, error=True)
        ready = wait_for_reference_repair(repair, repair("preview", repairId=repair_id), "ready")
        assert ready["proofId"] != stale, ready
        assert repair("cancel", repairId=repair_id)["status"] == "closed"
        assert s.manifest() == blocked["manifest"]
        reopened_repair = repair("open", revision=suppressed["revision"], featureID=feature["id"])
        assert reopened_repair["repairId"] != repair_id
        repair("cancel", repairId=repair_id, error=True)
        repair_id = reopened_repair["repairId"]
        replacement = next(entry["id"] for entry in reopened_repair["choices"]
                           if entry.get("bodyID") == spare_body["id"] and entry.get("reference") == top["reference"])
        wait_for_reference_repair(repair, repair("select", repairId=repair_id, choiceId=replacement), "open")
        ready = wait_for_reference_repair(repair, repair("preview", repairId=repair_id), "ready")
        assert repair("apply", repairId=repair_id, proofId=ready["proofId"])["status"] == "closed"
        applied = s.model()
        assert applied["document"]["revision"] == suppressed["revision"] + 1
        assert_mounted_part(applied["document"]["bodies"])
        assert [item["id"] for item in applied["manifest"]["features"]] == [item["id"] for item in blocked["manifest"]["features"]]
        repaired = next(item for item in applied["manifest"]["features"] if item["id"] == feature["id"])
        assert repaired["inputs"][0]["provenanceKey"] == top["reference"]
        assert repaired["parameters"]["constraints"] == feature["parameters"]["constraints"]
        assert repaired["parameters"]["entities"] == feature["parameters"]["entities"]
        undone = s.call("history", revision=applied["document"]["revision"], action="undo")
        assert s.features() == blocked["manifest"]["features"]
        assert all(body["id"] != mounted_body["id"] for body in undone["bodies"])
        redone = s.redo()
        assert_mounted_part(redone["bodies"])
        reopened = s.reopen(scratch / "MCP Repaired Face.maccad")
        assert_mounted_part(reopened["bodies"])


def check_edge_reference_repair(client, scratch):
    with Doc.new(client) as s:
        repair = lambda action, **arguments: s.call("reference_repair", action=action, **arguments)
        outline = s.edit("create_sketch", plane="XY", shape="rectangle", width=60, height=40)
        stock = s.edit("extrude", sketch=outline["feature"]["id"], distance=8)
        (body,) = stock["bodies"]
        circle = s.edit("create_sketch", plane="XY", shape="circle", origin=[30, 20], radius=6)
        pocket = s.edit("extrude", sketch=circle["feature"]["id"], distance=6, mode="cut", target=body["id"])
        (pocket_body,) = pocket["bodies"]
        topology = s.call("get_topology", body=body["id"], kind="edge")
        (floor,) = [edge["reference"] for edge in topology["items"] if edge["curve"] == "circle"
                    and math.isclose(edge["centerMM"][2], 6, abs_tol=1e-7)]
        version = {"bodyId": body["id"], "featureId": pocket_body["featureID"]}
        fillet = s.edit("edit_feature", action="append", feature={"type": "fillet", "name": "Fillet the pocket floor",
                                      "inputs": [{"role": "target", "kind": "body", **version},
                                                 {"role": "edge", "kind": "subshape", "subshapeType": "edge",
                                                  "provenanceKey": floor, **version}],
                                      "parameters": {"radius": 0.4}})
        shorter = {**stock["feature"], "parameters": {**stock["feature"]["parameters"], "distance": 5}}
        reduced = s.edit("edit_feature", action="replace", featureID=stock["feature"]["id"], feature=shorter, allowDownstreamProblems=True)
        blocked = s.model()
        fillet_id = fillet["feature"]["id"]
        assert next(item["state"] for item in blocked["featureStates"] if item["id"] == fillet_id) == "Blocked"
        current = s.call("get_topology", body=body["id"], kind="edge")["items"]
        assert all(edge["reference"] != floor for edge in current)
        front_top = None
        for edge in current:
            if edge["curve"] != "line":
                continue
            reading = s.call("measure", body=body["id"], kind="length", reference=edge["reference"])
            if math.isclose(reading["lengthMM"], 60, abs_tol=1e-7) and all(
                    math.isclose(actual, expected, abs_tol=1e-7)
                    for actual, expected in zip(reading["pointMM"], [30, 0, 5])):
                assert front_top is None, reading
                front_top = edge["reference"]
        assert front_top is not None
        opened = repair("open", revision=reduced["revision"], featureID=fillet_id, edgeSlot=0)
        assert opened["status"] == "open" and opened["kind"] == "edge" and opened["featureID"] == fillet_id, opened
        replacement = next(entry["id"] for entry in opened["choices"] if entry["reference"] == front_top
                           and entry["bodyID"] == body["id"] and entry["featureID"] == pocket_body["featureID"])
        repair_id = opened["repairId"]
        wait_for_reference_repair(repair, repair("select", repairId=repair_id, choiceId=replacement), "open")
        ready = wait_for_reference_repair(repair, repair("preview", repairId=repair_id), "ready")
        (repaired,) = ready["bodies"]
        assert repaired["id"] == body["id"] and repaired["featureID"] == fillet_id and repaired["solidCount"] == 1, repaired
        assert_body_bounds(repaired, [0, 0, 0], [60, 40, 5])
        expected_volume = 12000 - 180 * math.pi - 60 * 0.4**2 * (1 - math.pi / 4)
        assert math.isclose(repaired["volumeMM3"], expected_volume, abs_tol=1e-6), repaired
        assert s.manifest() == blocked["manifest"]
        assert repair("apply", repairId=repair_id, proofId=ready["proofId"])["status"] == "closed"
        model = s.model()
        assert model["document"]["revision"] == reduced["revision"] + 1
        assert model["document"]["bodies"] == [repaired]
        committed = next(item for item in model["manifest"]["features"] if item["id"] == fillet_id)
        assert committed["inputs"][1]["provenanceKey"] == front_top and committed["parameters"]["radius"] == 0.4, committed
        undone = s.call("history", revision=model["document"]["revision"], action="undo")
        assert s.features() == blocked["manifest"]["features"]
        redone = s.redo()
        assert redone["bodies"] == [repaired]
        s.save(scratch / "MCP Repaired Fillet.maccad")


def construction_support(body, reference, *, edge=False):
    return {"role": "edge" if edge else "support", "kind": "subshape", "subshapeType": "edge" if edge else "face",
            "bodyId": body["id"], "featureId": body["featureID"], "provenanceKey": reference}


def construction_stock(s, sketch, depth, name):
    result = s.edit("extrude", sketch=sketch, distance=depth, name=name)
    return next(body for body in result["bodies"] if body["featureID"] == result["feature"]["id"])


def repair_choice(choices, support):
    (choice,) = [entry["id"] for entry in choices
                 if entry["kind"] == support["subshapeType"] and entry["bodyID"] == support["bodyId"]
                 and entry["featureID"] == support["featureId"] and entry["reference"] == support["provenanceKey"]]
    return choice


def assert_construction_repair_persists(s, scratch, repair, ready, blocked, repaired, original, supports, filename):
    assert s.manifest() == blocked["manifest"]
    assert repair("apply", repairId=ready["repairId"], proofId=ready["proofId"])["status"] == "closed"
    applied = s.model()
    assert applied["document"]["revision"] == blocked["document"]["revision"] + 1
    assert applied["document"]["bodies"] == ready["bodies"]
    assert [item["id"] for item in applied["manifest"]["features"]] == [item["id"] for item in blocked["manifest"]["features"]]
    feature = next(item for item in applied["manifest"]["features"] if item["id"] == original["id"])
    assert feature["inputs"] == supports, feature
    for field in ("entities", "constraints", "planeOffset", "planeAngle"):
        assert feature["parameters"].get(field) == original["parameters"].get(field), feature
    assert feature.get("expressions") == original.get("expressions"), feature
    undone = s.undo()
    assert s.features() == blocked["manifest"]["features"]
    assert all(body["id"] != repaired["id"] for body in undone["bodies"]), undone
    assert s.redo()["bodies"] == ready["bodies"]
    reopened = s.reopen(scratch / filename)
    assert reopened["bodies"] == ready["bodies"]
    assert next(item for item in s.features() if item["id"] == original["id"]) == feature


def construction_sketch(s, corners, invalid, **values):
    entities = [dict(id=f"e{i}", type="line", start=a, end=b)
                for i, (a, b) in enumerate(zip(corners, corners[1:] + corners[:1]))]
    for args in invalid:
        s.preview("create_sketch_geometry", "failed", entities=entities, **args)
    ready, _ = s.run("create_sketch_geometry", entities=entities, **values)
    sketch = ready["results"][0]["featureID"]
    return next(item for item in s.features() if item["id"] == sketch)


def check_midplane_reference_repair(client, scratch):
    with Doc.new(client) as s:
        repair = lambda action, **arguments: s.call("reference_repair", action=action, **arguments)
        outline = s.edit("create_sketch", plane="XY", shape="rectangle", width=14, height=10)
        stocks = [construction_stock(s, outline["feature"]["id"], depth, name)
                  for depth, name in [(4, "First Original"), (10, "Second Original"), (8, "First Spare"), (18, "Second Spare")]]
        top = [construction_support(body, s.call("get_planar_face", body=body["id"], cap="end")["reference"]) for body in stocks]
        faces = s.call("get_topology", body=stocks[2]["id"], kind="face")["items"]
        vertical = construction_support(stocks[2], next(face["reference"] for face in faces
                                                        if face["surface"] == "plane" and "extrusionCap" not in face))
        pair = [dict(body=b["id"], featureID=b["featureID"], cap="end") for b in stocks[:2]]
        side = dict(body=vertical["bodyId"], reference=vertical["provenanceKey"])
        feature = construction_sketch(s, [[2, 3], [10, 3], [10, 9], [2, 9]],
            [dict(midplane=[pair[0], side]), dict(midplane=[pair[0], pair[0]]), dict(plane="XY", midplane=pair)],
            midplane=pair, offset=-1.25, name="Bridge Outline")
        assert feature["inputs"] == top[:2]
        bridge = construction_stock(s, feature["id"], 3, "Bridge")
        assert_body_bounds(bridge, [2, 3, 5.75], [10, 9, 8.75])
        for body in stocks[:2]:
            s.edit("edit_feature", action="suppress", featureID=body["featureID"], allowDownstreamProblems=True)
        blocked = s.model()
        states = {item["id"]: item["state"] for item in blocked["featureStates"]}
        assert states[feature["id"]] == states[bridge["featureID"]] == "Blocked", states
        opened = repair("open", revision=s.revision, featureID=feature["id"], limit=1)
        assert opened["status"] == "open" and opened["kind"] == "midplane"
        assert opened["choiceIds"] == [None, None] and "choiceId" not in opened
        repair_id = opened["repairId"]
        rest = repair("status", repairId=repair_id, offset=1, limit=100)
        choices = opened["choices"] + rest["choices"]
        assert len({item["id"] for item in choices}) == rest["total"] == opened["total"]
        first, second = (repair_choice(choices, support) for support in top[2:])
        side = repair_choice(choices, vertical)
        repair("select", repairId=repair_id, choiceId=first, error=True)
        repair("select", repairId=repair_id, choiceIds=[first, first], error=True)
        failed = wait_for_reference_repair(repair, repair("select", repairId=repair_id, choiceIds=[first, side]), "failed")
        assert not failed.get("proofId") and "parallel" in failed["error"].lower()
        repair("preview", repairId=repair_id, error=True)
        selected = wait_for_reference_repair(repair, repair("select", repairId=repair_id, choiceIds=[first, second]), "open")
        assert selected["choiceIds"] == [first, second]
        ready = wait_for_reference_repair(repair, repair("preview", repairId=repair_id), "ready")
        stale = ready["proofId"]
        selected = wait_for_reference_repair(repair, repair("select", repairId=repair_id, choiceIds=[second, first]), "open")
        assert selected["choiceIds"] == [second, first] and not selected.get("proofId")
        repair("apply", repairId=repair_id, proofId=stale, error=True)
        wait_for_reference_repair(repair, repair("select", repairId=repair_id, choiceIds=[first, second]), "open")
        ready = wait_for_reference_repair(repair, repair("preview", repairId=repair_id), "ready")
        assert ready["proofId"] != stale and ready["revision"] == s.revision
        assert repair("cancel", repairId=repair_id)["status"] == "closed"
        assert s.manifest() == blocked["manifest"]
        reopened = repair("open", revision=s.revision, featureID=feature["id"])
        assert reopened["repairId"] != repair_id
        repair("apply", repairId=repair_id, proofId=ready["proofId"], error=True)
        repair_id = reopened["repairId"]
        pair = [repair_choice(reopened["choices"], support) for support in top[2:]]
        wait_for_reference_repair(repair, repair("select", repairId=repair_id, choiceIds=pair), "open")
        ready = wait_for_reference_repair(repair, repair("preview", repairId=repair_id), "ready")
        repaired = body_by_id(ready, bridge["id"])
        assert repaired["featureID"] == bridge["featureID"] and repaired["solidCount"] == 1
        assert_body_bounds(repaired, [2, 3, 11.75], [10, 9, 14.75])
        assert math.isclose(repaired["volumeMM3"], 144, abs_tol=1e-7), repaired
        original = next(item for item in blocked["manifest"]["features"] if item["id"] == feature["id"])
        assert_construction_repair_persists(s, scratch, repair, ready, blocked, repaired, original, top[2:],
                                            "MCP Repaired Midplane.maccad")


def check_angled_reference_repair(client, scratch):
    with Doc.new(client) as s:
        repair = lambda action, **arguments: s.call("reference_repair", action=action, **arguments)
        s.set_params(param("tab_angle", "30 deg", "angle"))
        outline = s.edit("create_sketch", plane="XY", shape="rectangle", width=14, height=9)
        source = construction_stock(s, outline["feature"]["id"], 6, "Original Hinge")
        pierced = s.edit("create_sketch", plane="XY", shape="rectangle", width=14, height=9, name="Spare Stock Outline")
        pierced_feature = pierced["feature"]
        pierced_feature["parameters"]["entities"].append(
            {"id": str(uuid4()), "kind": "circle", "center": [7, 4], "radius": 1, "construction": False})
        s.edit("edit_feature", action="replace", featureID=pierced_feature["id"], feature=pierced_feature)
        spare = construction_stock(s, pierced_feature["id"], 14, "Spare Hinge")
        cap = lambda body, end: construction_support(body, s.call("get_planar_face", body=body["id"], cap=end)["reference"])

        def front_top_edge(body, height):
            for edge in s.call("get_topology", body=body["id"], kind="edge")["items"]:
                if edge["curve"] != "line":
                    continue
                sample = s.call("measure", body=body["id"], kind="length", reference=edge["reference"])
                if math.isclose(sample["lengthMM"], 14, abs_tol=1e-7) and all(
                    math.isclose(v, e, abs_tol=1e-7) for v, e in zip(sample["pointMM"], [7, 0, height])
                ):
                    return construction_support(body, edge["reference"], edge=True)
            raise AssertionError("The stock's straight front top edge must be selectable.")

        original_supports = [cap(source, "end"), front_top_edge(source, 6)]
        replacements = [cap(spare, "end"), front_top_edge(spare, 14)]
        faces = s.call("get_topology", body=spare["id"], kind="face")["items"]
        side_faces = [s.call("get_planar_face", body=spare["id"], reference=face["reference"])
                      for face in faces if face["surface"] == "plane" and "extrusionCap" not in face]
        front_face, = [face["reference"] for face in side_faces if face["normal"] == [0, -1, 0]]
        other_face = construction_support(spare, front_face)
        hinges = lambda offset: s.call("get_planar_face", body=source["id"], cap="end", hinges=dict(limit=2, offset=offset))["hinges"]
        first, second = hinges(0), hinges(2)
        assert first["total"] == second["total"] == 4 and second["offset"] == 2
        edges = first["items"] + second["items"]
        assert len({item["selector"]["reference"] for item in edges}) == 4
        hinge, = [item["selector"] for item in edges if sorted([item["startMM"], item["endMM"]]) == [[0, 0, 6], [14, 0, 6]]]
        assert hinge["reference"] == original_supports[1]["provenanceKey"]
        angle = dict(face=dict(body=source["id"], cap="end"), hinge=hinge, angleDegrees=30, angleFormula="tab_angle")
        feature = construction_sketch(s, [[2, 1], [8, 1], [8, 5], [2, 5]],
            [dict(angled=dict(angle, face=dict(body=source["id"], cap="start"))),
             dict(angled=dict(angle, hinge=dict(hinge, featureID=spare["featureID"])))],
            angled=angle, offset=-1.5, name="Angled Tab Outline")
        assert feature["inputs"] == original_supports and feature["expressions"][0]["formula"]["text"] == "tab_angle"
        assert math.isclose(feature["parameters"]["planeAngle"], math.pi / 6)
        tab = construction_stock(s, feature["id"], 2, "Angled Tab")
        s.edit("edit_feature", action="suppress", featureID=source["featureID"], allowDownstreamProblems=True)
        blocked = s.model()
        states = {item["id"]: item["state"] for item in blocked["featureStates"]}
        assert states[feature["id"]] == states[tab["featureID"]] == "Blocked", states
        opened = repair("open", revision=s.revision, featureID=feature["id"])
        assert opened["status"] == "open" and opened["kind"] == "angled" and opened["choiceIds"] == [None, None], opened
        assert all(entry["kind"] == "face" for entry in opened["choices"])
        repair_id = opened["repairId"]
        face = repair_choice(opened["choices"], replacements[0])
        other = repair_choice(opened["choices"], other_face)

        def select_face(choice):
            result = wait_for_reference_repair(repair, repair("select", repairId=repair_id, choiceIds=[choice]), "open")
            assert result["choiceIds"] == [choice, None], result
            items = [entry for entry in result["choices"] if entry["kind"] == "edge"]
            assert len(items) == 4 and all(entry["faceChoiceId"] == choice and entry["bodyID"] == spare["id"] for entry in items)
            return items

        top_hinges = select_face(face)
        hinge = repair_choice(top_hinges, replacements[1])
        repair("preview", repairId=repair_id, error=True)
        front_hinges = select_face(other)
        # The same physical edge has a different directed use on this face.
        assert repair_choice(front_hinges, replacements[1]) != hinge
        assert {entry["id"] for entry in top_hinges}.isdisjoint(entry["id"] for entry in front_hinges)
        repair("select", repairId=repair_id, choiceIds=[other, hinge], error=True)
        assert repair_choice(select_face(face), replacements[1]) == hinge
        selected = wait_for_reference_repair(repair, repair("select", repairId=repair_id, choiceIds=[face, hinge]), "open")
        assert selected["choiceIds"] == [face, hinge]
        ready = wait_for_reference_repair(repair, repair("preview", repairId=repair_id), "ready")
        repaired = body_by_id(ready, tab["id"])
        assert repaired["featureID"] == tab["featureID"] and repaired["solidCount"] == 1
        assert math.isclose(repaired["volumeMM3"], 48, abs_tol=1e-7), repaired
        assert_body_bounds(repaired, [*tab["minimumMM"][:2], tab["minimumMM"][2] + 8],
                           [*tab["maximumMM"][:2], tab["maximumMM"][2] + 8])
        original = next(item for item in blocked["manifest"]["features"] if item["id"] == feature["id"])
        assert_construction_repair_persists(s, scratch, repair, ready, blocked, repaired, original, replacements,
                                            "MCP Repaired Angled Sketch.maccad")


def wait_for_plan(client, document, preview, expected, *, timeout=15, interval=0.02):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        receipt = client.call("plan_status", document=document)
        assert receipt["planId"] == preview["planId"], receipt
        if receipt["status"] != "preparing":
            assert receipt["status"] == expected, receipt
            return receipt
        time.sleep(interval)
    raise TimeoutError("Modeling plan did not finish in the visible app")


def check_modeling_plan(client, scratch):
    with Doc.new(client) as s:
        assert s.call("plan_status") == {"status": "idle"}
        steps = [
            step("create_sketch", "outline", shape="rectangle", plane="XY", width=30, height=20),
            step("extrude", "stock", sketch="$outline", distance=4),
            step("set_body", body={"$result": {"step": 1, "path": ["bodies", 0, "id"]}}, name="MCP Planned Plate", appearance="aluminum"),
        ]
        begin = lambda use_steps: s.edit("preview_plan", label="Build a plate", steps=use_steps)
        forbidden = [step("export_model")]
        rejected = client.request("tools/call", name="maccad_preview_plan",
                                  arguments={"document": s.id, "revision": 0, "steps": forbidden})
        assert rejected["error"]["code"] == -32602, rejected
        invalid_step = step("extrude", sketch="$outline.featureID", distance=-1)
        failed = s.wait_plan(begin([steps[0], invalid_step]), "failed")
        assert failed["completedSteps"] == 1 and "Step 2" in failed["message"], failed
        assert s.features() == []
        canceled = s.wait_plan(begin(steps), "ready")
        assert s.cancel(canceled)["status"] == "canceled"
        client.call("apply_plan", error=True, document=s.id, planId=canceled["planId"])
        preview = begin(steps)
        assert preview["status"] == "preparing"
        ready = s.wait_plan(preview, "ready")
        (proof,) = ready["bodies"]
        assert proof["solidCount"] == 1 and math.isclose(proof["volumeMM3"], 2400, abs_tol=1e-7), ready
        assert proof["id"] == ready["results"][1]["bodyID"]
        assert ready["results"][2]["bodyID"] == proof["id"]
        model = s.model()
        assert model["document"]["revision"] == 0 and not model["document"]["dirty"] and not model["document"]["canUndo"]
        assert model["manifest"]["features"] == []
        client.call("apply_plan", error=True, document=s.id, planId=canceled["planId"])
        applied = s.apply(ready)
        assert applied["revision"] == 1 and applied["canUndo"] and applied["bodies"] == [proof]
        assert s.call("plan_status")["status"] == "applied"
        undone = s.undo()
        assert not undone["bodies"] and not undone["canUndo"] and undone["canRedo"]
        redone = s.redo()
        assert redone["bodies"] == [proof]
        reopened = s.reopen(scratch / "MCP Modeling Plan.maccad")
        assert reopened["bodies"] == [proof]
        model = s.call("get_model")
        (record,) = model["manifest"]["bodies"]
        assert record["name"] == "MCP Planned Plate" and record["appearance"] == "aluminum"


def check_staged_candidate_discovery(client, scratch):
    with Doc.new(client) as s:
        empty = s.manifest()
        outline = [[0, 0], [60, 0], [60, 12], [0, 12]]
        geometry = [{"id": f"side{index}", "type": "line", "start": start, "end": end}
                    for index, (start, end) in enumerate(zip(outline, outline[1:] + outline[:1]))]
        geometry.append({"id": "divider", "type": "line", "start": [20, -5], "end": [20, 17]})
        steps = [
            step("create_sketch_geometry", "profile", plane="XY", entities=geometry, name="Divided stock outline"),
            step("get_sketch_regions", "left", sketch="$profile", expectedCount=2, limit=1),
            step("get_sketch_regions", "right", sketch="$profile", expectedCount=2, offset=1, limit=1),
            step("extrude", "stock", sketch="$profile", profileRegion="$left.items.0.reference", distance=8),
            step("get_topology", "edgePage", body="$stock.bodyID", featureID="$stock.featureID", kind="edge", expectedCount=12, filter={"curve": "line"}, offset=5, limit=2),
            step("get_topology", "front", body="$stock.bodyID", featureID="$stock.featureID", kind="edge", expectedCount=1, filter={"curve": "line", "nearPointMM": [10, 0, 8], "withinMM": 1e-5}),
            step("get_topology", "top", body="$stock.bodyID", kind="face", expectedCount=1, filter={"surface": "plane", "extrusionCap": "end"}),
            step("get_planar_face", "topPlane", body="$top.items.0.selector.body", featureID="$top.items.0.selector.featureID", reference="$top.items.0.selector.reference"),
            step("chamfer", "bevel", target="$stock.bodyID", featureID="$stock.featureID", edges=["$front.items.0.reference"], face="$topPlane.selector", distance=3, otherDistance=1, name="Discovered front bevel"),
        ]
        def preview(requested, status):
            response = s.edit("preview_plan", label="Discover and bevel new stock", steps=requested)
            return s.wait_plan(response, status)

        for index, wrong_count in ((1, 1), (5, 2)):
            item = steps[index]
            invalid = {**item, "arguments": {**item["arguments"], "expectedCount": wrong_count}}
            failed = preview(steps[:index] + [invalid] + steps[index + 1:], "failed")
            assert failed["completedSteps"] == index and f"Step {index + 1}" in failed["message"], failed
            s.call("apply_plan", planId=failed["planId"], error=True)
            assert s.manifest() == empty
        stale = step("get_topology", body="$stock.bodyID", featureID="$stock.featureID", kind="edge")
        failed = preview(steps + [stale], "failed")
        assert failed["completedSteps"] == len(steps) and f"Step {len(steps) + 1}" in failed["message"], failed
        s.call("apply_plan", planId=failed["planId"], error=True)
        assert s.manifest() == empty

        def verify_private(candidate):
            profile = candidate["results"][0]["featureID"]
            (body,) = candidate["bodies"]
            s.call("get_sketch_regions", sketch=profile, error=True)
            s.call("get_topology", body=body["id"], kind="edge", error=True)
            s.call("get_planar_face", body=body["id"], cap="end", error=True)
            current = s.model()
            assert current["manifest"] == empty and current["document"]["revision"] == 0, current
            assert not current["document"]["dirty"] and not current["document"]["canUndo"], current

        canceled = preview(steps, "ready")
        verify_private(canceled)
        assert s.cancel(canceled)["status"] == "canceled"
        verify_private(canceled)
        s.call("apply_plan", planId=canceled["planId"], error=True)
        ready = preview(steps, "ready")
        verify_private(ready)
        profile, left, right, stock, edge_page, front, top, plane, bevel = ready["results"]
        for page, offset, area in ((left, 0, 240), (right, 1, 480)):
            assert page["sketch"] == profile["featureID"] and page["total"] == 2 and page["offset"] == offset, page
            (item,) = page["items"]
            assert item["index"] == offset and math.isclose(item["areaMM2"], area, abs_tol=1e-8), page
        assert left["items"][0]["reference"] != right["items"][0]["reference"]
        (plate,) = stock["bodies"]
        assert math.isclose(plate["volumeMM3"], 1920, abs_tol=1e-6), plate
        assert_body_bounds(plate, [0, 0, 0], [20, 12, 8])
        assert edge_page["total"] == 12 and edge_page["offset"] == 5 and len(edge_page["items"]) == 2, edge_page
        for query in (edge_page, front, top):
            assert query["body"] == stock["bodyID"] and query["featureID"] == stock["featureID"], query
            assert query["references"] == [item["reference"] for item in query["items"]], query
        assert all("revision" not in query for query in (left, right, edge_page, front, top, plane))
        (edge,) = front["items"]
        (face,) = top["items"]
        assert front["total"] == 1 and edge["curve"] == "line", front
        assert all(math.isclose(a, b, abs_tol=1e-8) for a, b in zip(edge["pointMM"], [10, 0, 8])), edge
        assert math.isclose(edge["distanceToPointMM"], 0, abs_tol=1e-8), edge
        assert top["total"] == 1 and face["extrusionCap"] == "end" and face["surface"] == "plane", top
        assert plane["selector"] == face["selector"] and plane["reference"] == face["reference"], plane
        assert plane["normal"] == [0, 0, 1] and math.isclose(plane["originMM"][2], 8), plane
        assert all(math.isclose(a, b, abs_tol=1e-8) for a, b in zip(plane["centroidMM"], [10, 6, 8])), plane
        (body,) = ready["bodies"]
        assert body["id"] == stock["bodyID"] and body["featureID"] == bevel["featureID"] and body["solidCount"] == 1, ready
        assert math.isclose(body["volumeMM3"], 1890, abs_tol=1e-6), body
        applied = s.apply(ready)
        assert applied["revision"] == 1 and applied["bodies"] == [body] and applied["canUndo"], applied
        committed_regions = s.call("get_sketch_regions", sketch=profile["featureID"])
        assert committed_regions["revision"] == 1 and committed_regions["items"] == left["items"] + right["items"], committed_regions
        s.call("get_topology", body=body["id"], featureID=stock["featureID"], kind="edge", error=True)
        committed_edges = s.call("get_topology", body=body["id"], featureID=bevel["featureID"],
                                      kind="edge", space="authored", limit=1)
        assert committed_edges["total"] == 15 and len(committed_edges["items"]) == 1 and committed_edges["space"] == "authored", committed_edges
        undone = s.undo()
        assert not undone["bodies"] and not undone["canUndo"] and undone["canRedo"], undone
        redone = s.redo()
        assert redone["bodies"] == [body], redone
        reopened = s.reopen(scratch / "MCP Discovered Front Bevel.maccad")
        assert reopened["bodies"] == [body], reopened
        saved_profile, saved_stock, saved_bevel = s.call("get_model")["manifest"]["features"]
        assert [saved_profile["id"], saved_stock["id"], saved_bevel["id"]] == [profile["featureID"], stock["featureID"], bevel["featureID"]]
        assert saved_stock["parameters"]["profileRegion"] == left["items"][0]["reference"], saved_stock
        assert [item["provenanceKey"] for item in saved_bevel["inputs"][1:]] == [face["reference"], edge["reference"]], saved_bevel


def check_face_boundary(client, scratch):
    with Doc.new(client) as s:
        def stage(tool, expected="ready", **args):
            revision = s.model()["document"]["revision"]
            plan = s.call(tool, revision=revision, **args)
            return s.wait_plan(plan, expected)

        sketch = lambda: next(f for f in s.features() if f["id"] == profile)
        corners = [[0, 0], [60, 0], [60, 40], [0, 40]]
        entities = [dict(type="line", id=f"side{i}", start=pt, end=corners[(i + 1) % 4]) for i, pt in enumerate(corners)]
        entities.append(dict(type="circle", id="bore", center=[30, 20], radius=5))
        source = stage("create_sketch_geometry", plane="XY", entities=entities)
        plate = s.call("extrude", revision=s.apply(source)["revision"], sketch=source["results"][0]["id"], distance=8)
        body = plate["bodies"][0]["id"]
        top, bottom = ({"body": body, "cap": cap} for cap in ("end", "start"))
        projection = stage("create_sketch_geometry", plane="XY", offset=12, boundaryFace=top, entities=[])
        profile = projection["results"][0]["id"]
        ids = projection["results"][0]["projectedEntityIDs"]
        assert len(set(ids)) == 5
        extruded = s.call("extrude", revision=s.apply(projection)["revision"], sketch=profile, distance=3)
        expected = (2400 - 25 * math.pi) * 3
        assert math.isclose(next(b for b in extruded["bodies"] if b["id"] != body)["volumeMM3"], expected)
        original = sketch()

        def edit(kind, expected="ready", **options):
            return stage("edit_sketch_geometry", expected, sketch=profile, edits=[dict(type=kind, **options)])

        edit("replaceFaceBoundary", "failed", entities=ids, face=top)
        edit("replaceFaceBoundary", "failed", entities=ids[:-1], face=bottom)
        edit("projectFaceBoundary", "failed", face=bottom)
        edit("detachProjections", "failed", entities=[str(uuid4())])
        assert sketch() == original
        repair = edit("replaceFaceBoundary", entities=ids[::-1], face=bottom)
        assert repair["results"][0]["projectedEntityIDs"] == ids
        assert sketch() == original
        result = s.apply(repair)
        updated = sketch()
        assert updated["inputs"] != original["inputs"] and updated["parameters"] == original["parameters"]
        assert math.isclose(next(b for b in result["bodies"] if b["id"] != body)["volumeMM3"], expected)
        released = s.apply(edit("detachProjections", entities=ids))
        assert not any(i["role"] == "projection" for i in sketch()["inputs"])
        s.undo()
        assert sketch() == updated
        reopened = s.reopen(scratch / "Linked plate.maccad")
        assert sketch() == updated
        assert math.isclose(next(b for b in reopened["bodies"] if b["id"] != body)["volumeMM3"], expected)


def check_typed_sketch_geometry(client, scratch):
    radius_parameter = param("window_radius", "2 mm")
    resize_parameter = param("resize_radius", "3 mm")
    entities = [
        {"id": "spline", "type": "spline", "start": [0, 0], "control1": [10, 20], "control2": [20, 20], "end": [30, 0]},
        {"id": "chord", "type": "line", "start": [30, 0], "end": [0, 0]},
        {"id": "window", "type": "circle", "center": [15, 6], "radius": 2},
        {"id": "arc", "type": "arc", "center": [40, 10], "radius": 5, "startAngleDegrees": 20, "sweepDegrees": -120, "construction": True},
        {"id": "datum", "type": "point", "position": [45, 20], "construction": True},
    ]
    constraints = [
        {"id": "closeLeft", "type": "coincident", "references": [{"entity": "spline", "role": "start"}, {"entity": "chord", "role": "end"}]},
        {"id": "closeRight", "type": "coincident", "references": [{"entity": "spline", "role": "end"}, {"entity": "chord", "role": "start"}]},
        {"id": "chordLeft", "type": "coincident", "references": [{"entity": "chord", "role": "end"}, {"role": "origin"}]},
        {"id": "chordRight", "type": "fixPoint", "references": [{"entity": "chord", "role": "start"}], "value": [30, 0]},
        {"id": "windowCenter", "type": "fixPoint", "references": [{"entity": "window", "role": "center"}]},
        {"id": "windowRadius", "type": "radius", "references": [{"entity": "window", "role": "entity"}], "value": 2, "formula": "window_radius"},
    ]
    sketch_step = step("create_sketch_geometry", "outline", plane="XY", name="Spline plate outline", entities=entities, constraints=constraints)
    parameter_step = step("set_parameters", parameters=[radius_parameter, resize_parameter])
    extrusion_step = step("extrude", sketch="$outline", distance=8)
    with Doc.new(client) as s:
        bad_constraint = {"id": "orphan", "type": "fixPoint", "references": [{"entity": "missing", "role": "point"}]}
        invalid_sketch = {**sketch_step, "arguments": {**sketch_step["arguments"], "constraints": [bad_constraint]}}
        empty = s.manifest()
        failed = s.steps([parameter_step, invalid_sketch, extrusion_step], "failed")
        assert failed["completedSteps"] == 1 and "Step 2" in failed["message"], failed
        s.call("apply_plan", planId=failed["planId"], error=True)
        assert s.manifest() == empty
        steps = [parameter_step, sketch_step, extrusion_step]
        canceled = s.steps(steps)
        s.cancel(canceled)
        s.call("apply_plan", planId=canceled["planId"], error=True)
        assert s.manifest() == empty
        ready = s.steps(steps)
        _, sketch, extrusion = ready["results"]
        (body,) = ready["bodies"]
        assert extrusion["bodyID"] == body["id"] and body["solidCount"] == 1, ready
        assert math.isclose(body["volumeMM3"], 2400 - 32 * math.pi, abs_tol=1e-6), body
        assert set(sketch["entityIDs"]) == {entity["id"] for entity in entities}, sketch
        assert set(sketch["constraintIDs"]) == {constraint["id"] for constraint in constraints}, sketch
        assert s.manifest() == empty
        applied = s.apply(ready)
        assert applied["revision"] == 1 and applied["canUndo"] and applied["bodies"] == [body], applied
        undone = s.undo()
        assert undone["bodies"] == [] and not undone["canUndo"] and undone["canRedo"], undone
        assert s.redo()["bodies"] == [body]
        path = scratch / "MCP Spline Plate.maccad"
        assert s.reopen(path)["bodies"] == [body]
        wider_window = edit_saved_spline_outline(s, sketch, body, radius_parameter, resize_parameter)

        # Offset the native planar support to prove face sketches use the committed body reference and frame.
        face = s.call("get_planar_face", body=body["id"], cap="end")
        support = {"body": body["id"], "featureID": face["featureID"], "reference": face["reference"]}
        prev_rev = s.revision
        face_ready, committed = s.run("create_sketch_geometry", support=support, offset=2, entities=[
            {"id": "first", "type": "point", "position": [0, 0]},
            {"id": "second", "type": "point", "position": [3, 0]},
        ])
        (layout,) = face_ready["results"]
        assert committed["revision"] == prev_rev + 1 and committed["bodies"] == [wider_window], committed
        points = {alias: {"sketch": layout["featureID"], "point": layout["entityIDs"][alias]} for alias in ("first", "second")}
        span = s.call("measure_sketch_points", **points)
        assert math.isclose(span["distanceMM"], 3), span
        assert all(math.isclose(span[key][2], 10) for key in ("firstPointMM", "secondPointMM")), span
        check_projected_anchor_protection(client, s.id, s.revision, wider_window)
        model = s.model()
        outline, _, face_sketch, _ = model["manifest"]["features"]
        assert outline["id"] == sketch["featureID"] and face_sketch["id"] == layout["featureID"], model
        assert {entry["id"] for entry in outline["parameters"]["entities"]} == set(sketch["entityIDs"].values()), outline
        assert {entry["id"] for entry in outline["parameters"]["constraints"]} == set(sketch["constraintIDs"].values()), outline
        assert outline["expressions"][0]["formula"]["text"] == "resize_radius", outline
        assert face_sketch["inputs"][0]["provenanceKey"] == face["reference"], face_sketch
        assert s.reopen()["bodies"] == [wider_window]
        assert s.features() == model["manifest"]["features"]


def edit_saved_spline_outline(s, sketch, body, radius_parameter, resize_parameter):
    sketch_id = sketch["featureID"]
    radius_id, window_id = sketch["constraintIDs"]["windowRadius"], sketch["entityIDs"]["window"]
    edit = lambda edits, status="ready": s.preview("edit_sketch_geometry", status, sketch=sketch_id, edits=edits)

    def check_window(receipt, radius):
        (result,) = receipt["bodies"]
        assert result["id"] == body["id"] and result["featureID"] == body["featureID"] and result["solidCount"] == 1, result
        assert math.isclose(result["volumeMM3"], 2400 - 8 * math.pi * radius**2, abs_tol=1e-6), result
        return result

    binding = {"type": "setDimension", "constraint": radius_id, "field": "scalar", "formula": resize_parameter["name"]}
    fixed_point = {"type": "addConstraint", "definition": {
        "id": "fixDatum", "type": "fixPoint", "references": [{"entity": sketch["entityIDs"]["datum"], "role": "point"}]}}
    before = s.manifest()
    abandoned = edit([binding, fixed_point])
    check_window(abandoned, 3)
    s.cancel(abandoned)
    assert s.manifest() == before
    prev_rev = s.revision
    ready = edit([binding, fixed_point])
    new_window = check_window(ready, 3)
    (receipt,) = ready["results"]
    fixed_id = receipt["constraintIDs"]["fixDatum"]
    assert receipt["featureID"] == sketch_id and fixed_id not in sketch["constraintIDs"].values(), receipt
    assert s.manifest() == before
    applied = s.apply(ready)
    assert applied["revision"] == prev_rev + 1 and applied["bodies"] == [new_window], applied
    outline = s.features()[0]
    assert {entity["id"] for entity in outline["parameters"]["entities"]} == set(sketch["entityIDs"].values()), outline
    assert {constraint["id"] for constraint in outline["parameters"]["constraints"]} == set(sketch["constraintIDs"].values()) | {fixed_id}, outline
    assert outline["expressions"][0]["formula"]["text"] == resize_parameter["name"], outline
    assert s.undo()["bodies"] == [body] and s.features() == before["features"]
    assert s.redo()["bodies"] == [new_window]
    construction_window = {"type": "setConstruction", "entity": window_id, "construction": True}
    construction_chord = {"type": "setConstruction", "entity": sketch["entityIDs"]["chord"], "construction": True}
    staged = step("edit_sketch_geometry", sketch=sketch_id, edits=[construction_window])
    baseline = s.manifest()
    for invalid in (fixed_point, construction_chord):
        invalid_step = {**staged, "arguments": {**staged["arguments"], "edits": [invalid]}}
        failed = s.steps([staged, invalid_step], "failed")
        assert failed["completedSteps"] == 1 and "Step 2" in failed["message"], failed
        s.call("apply_plan", planId=failed["planId"], error=True)
        assert s.manifest() == baseline
    assert s.apply(edit([{"type": "removeConstraint", "constraint": fixed_id}]))["bodies"] == [new_window]
    assert {c["id"] for c in s.features()[0]["parameters"]["constraints"]} == set(sketch["constraintIDs"].values())
    resize_parameter = {**resize_parameter, "formula": formula("4 mm")}
    wide_window = check_window(s.set_params(radius_parameter, resize_parameter), 4)
    literal = {"type": "setDimension", "constraint": radius_id, "field": "scalar", "value": 3}
    check_window(s.apply(edit([literal])), 3)
    assert not s.features()[0].get("expressions")
    assert s.undo()["bodies"] == [wide_window]
    arc_id = sketch["entityIDs"]["arc"]
    fix_arc = {"type": "addConstraint", "definition": {"id": "fixArc", "type": "fixPoint", "references": [{"entity": arc_id, "role": "center"}]}}
    construction = edit([construction_window, fix_arc])
    closed = check_window(construction, 0)
    assert s.bodies() == [wide_window]
    assert s.apply(construction)["bodies"] == [closed]
    with_arc = s.features()[0]["parameters"]
    assert next(entity for entity in with_arc["entities"] if entity["id"] == window_id)["construction"]
    arc_constraint = construction["results"][0]["constraintIDs"]["fixArc"]
    assert s.apply(edit([{"type": "deleteEntities", "entities": [arc_id]}]))["bodies"] == [closed]
    remaining = s.features()[0]["parameters"]
    assert {e["id"] for e in remaining["entities"]} == {e["id"] for e in with_arc["entities"]} - {arc_id}
    assert {r["id"] for r in remaining["constraints"]} == {r["id"] for r in with_arc["constraints"]} - {arc_constraint}
    s.undo()
    assert s.features()[0]["parameters"] == with_arc
    assert s.undo()["bodies"] == [wide_window]
    return wide_window


def check_projected_anchor_protection(client, document, revision, body):
    topology = client.call("get_topology", document=document, body=body["id"], kind="edge", filter={"curve": "circle"})
    (rim,) = [edge for edge in topology["items"] if math.isclose(edge["centerMM"][2], 8, abs_tol=1e-7)]
    curve_id, lock_id = str(uuid4()), str(uuid4())
    projection = client.call("edit_feature", document=document, revision=revision, action="append", feature={
        "type": "sketch", "name": "Projected window guide",
        "inputs": [{"role": "support", "kind": "datum", "plane": "XY"},
                   {"role": "projection", "kind": "subshape", "subshapeType": "edge", "bodyId": body["id"],
                    "featureId": body["featureID"], "provenanceKey": rim["reference"], "entityId": curve_id}],
        "parameters": {
            "frame": {"origin": [0, 0, 0], "xDirection": [1, 0, 0], "yDirection": [0, 1, 0]}, "planeOffset": 12,
            "entities": [{"id": curve_id, "kind": "circle", "center": [15, 6], "radius": 4, "construction": True}],
            "constraints": [{"id": lock_id, "kind": "lockCurve", "refs": [{"entityId": curve_id, "role": "entity"}]}],
            "worldProjectedEdgeIDs": [curve_id],
        },
    })
    assert projection["bodies"] == [body], projection
    original = client.call("get_model", document=document)["manifest"]
    preview = client.call("edit_sketch_geometry", document=document, revision=projection["revision"],
                          sketch=projection["feature"]["id"], edits=[{"type": "removeConstraint", "constraint": lock_id}])
    failed = wait_for_plan(client, document, preview, "failed")
    assert failed["completedSteps"] == 0 and "projected" in failed["message"].lower(), failed
    client.call("apply_plan", document=document, planId=failed["planId"], error=True)
    assert client.call("get_model", document=document)["manifest"] == original


def check_typed_edge_finishes(client, scratch):
    with Doc.new(client) as s:
        outline = s.edit("create_sketch", plane="XY", shape="rectangle", width=20, height=12)
        plate = s.edit("extrude", sketch=outline["feature"]["id"], distance=8)
        (stock,) = plate["bodies"]
        body, revision = stock["id"], plate["revision"]
        top = {"body": body, "featureID": stock["featureID"], "cap": "end"}
        edges = s.call("get_topology", body=body, kind="edge")["items"]
        edge_lengths = [(edge["reference"], s.call("measure", body=body, kind="length",
                                                       reference=edge["reference"])) for edge in edges if edge["curve"] == "line"]
        (front_top,) = [reference for reference, reading in edge_lengths if math.isclose(reading["lengthMM"], 20)
                        and all(math.isclose(a, b, abs_tol=1e-8) for a, b in zip(reading["pointMM"], [10, 0, 8]))]
        stock_model = s.manifest()

        def proof(tool, status="ready", **settings):
            request = {"target": body, "featureID": stock["featureID"], "edges": [front_top], **settings}
            preview = client.call(tool, document=s.id, revision=revision, **request)
            return s.wait_plan(preview, status)

        for settings in ({"edges": [front_top, front_top]}, {"edges": ["ordinal:1"]}, {"featureID": outline["feature"]["id"]}):
            failed = proof("fillet", "failed", radius=1, **settings)
            assert failed["completedSteps"] == 0, failed
            s.call("apply_plan", planId=failed["planId"], error=True)
        station = {"radius": 2, "percent": 25}
        for rows in ([], [{"radius": 2, "percent": i * 10} for i in range(1, 10)]):
            arguments = dict(document=s.id, revision=revision, target=body, edges=[front_top],
                             radius=1, endRadius=1, stations=rows)
            rejected = client.request("tools/call", name="maccad_fillet", arguments=arguments)
            assert rejected["error"]["code"] == -32602, rejected
        for settings in ({"middleRadius": 2}, {"middlePercent": 40, "endRadius": 1},
                         {"stations": [station]},
                         {"stations": [station], "middleRadius": 2, "endRadius": 1},
                         {"stations": [station], "formulas": {"middlePercent": "40"}, "endRadius": 1},
                         {"stations": [station, station], "endRadius": 1}):
            failed = proof("fillet", "failed", radius=1, **settings)
            assert failed["completedSteps"] == 0, failed
        failed = proof("chamfer", "failed", distance=3, otherDistance=1, face={**top, "cap": "start"})
        assert failed["completedSteps"] == 0, failed
        assert s.manifest() == stock_model
        vertices = s.call("get_topology", body=body, kind="vertex")["items"]
        points = [(s.call("measure", body=body, kind="vertex",
                               reference=vertex["reference"])["positionMM"], vertex["reference"]) for vertex in vertices]
        start, end = [reference for point, reference in sorted(points) if all(
            math.isclose(a, b, abs_tol=1e-8) for a, b in zip(point[1:], [0, 8]))]
        roundover_factor = 1 - math.pi / 4
        # Even with matching ends the interior radius must change the volume.
        crown = proof("fillet", radius=1, endRadius=1, middleRadius=2, middlePercent=40,
                      startVertex=start, endVertex=end)
        (rounded,) = crown["bodies"]
        assert rounded["id"] == body and rounded["solidCount"] == 1, crown
        # Integral of (1 + 3u² − 2u³)² from zero to one is 83/35 on each interval.
        assert math.isclose(rounded["volumeMM3"], 1920 - 20 * (83 / 35) * roundover_factor, abs_tol=0.02), crown
        s.cancel(crown)

        # The second station's formulas move it to 65% and change its radius to 3 mm.
        profile = proof("fillet", radius=1, endRadius=1, startVertex=start, endVertex=end,
                        stations=[station, {"radius": 2, "percent": 50,
                                            "formulas": {"radius": "3 mm", "percent": "65"}}])
        (rounded,) = profile["bodies"]
        # Over an interval from radius a to b the mean squared radius is a*b + 13/35*(b-a)^2.
        integrated = sum(length * (a*b + (13/35)*(b-a)**2) for length, a, b in [(5, 1, 2), (8, 2, 3), (7, 3, 1)])
        assert math.isclose(rounded["volumeMM3"], 1920 - integrated * roundover_factor, abs_tol=0.03), profile
        s.cancel(profile)
        for tool, settings, removed in (
            ("fillet", {"radius": 1}, 20 * roundover_factor),
            ("fillet", {"radius": 1, "endRadius": 2, "startVertex": start, "endVertex": end}, (20 / 3) * 7 * roundover_factor),
            ("chamfer", {"distance": 1}, 10),
            ("chamfer", {"distance": 1, "angleDegrees": 45, "face": top}, 10),
        ):
            ready = proof(tool, **settings)
            (finished,) = ready["bodies"]
            assert finished["id"] == body and finished["solidCount"] == 1, ready
            assert math.isclose(finished["volumeMM3"], 1920 - removed, abs_tol=1e-3 if "endRadius" in settings else 1e-6), ready
            s.cancel(ready)
        assert s.manifest() == stock_model
        side = param("side_setback", "1 mm")
        steps = [
            step("set_parameters", parameters=[side]),
            step("chamfer", "bevel", target=body, featureID=stock["featureID"], edges=[front_top], face=top, distance=3, otherDistance=1, formulas={"otherDistance": "side_setback"}, name="Oriented bevel"),
        ]
        ready = s.preview("preview_plan", steps=steps)
        (beveled,) = ready["bodies"]
        bevel = ready["results"][-1]
        assert beveled["id"] == body and beveled["featureID"] == bevel["featureID"], ready
        assert math.isclose(beveled["volumeMM3"], 1890, abs_tol=1e-6), ready
        assert s.manifest() == stock_model
        applied = s.apply(ready)
        assert applied["revision"] == revision + 1 and applied["bodies"] == [beveled], applied
        undone = s.undo()
        assert undone["bodies"] == [stock], undone
        redone = s.redo()
        assert redone["bodies"] == [beveled], redone
        side = {**side, "formula": formula("2 mm")}
        updated = s.set_params(side)
        (deeper,) = updated["bodies"]
        assert deeper["id"] == body and deeper["featureID"] == bevel["featureID"], deeper
        assert math.isclose(deeper["volumeMM3"], 1860, abs_tol=1e-6), deeper
        reopened = s.reopen(scratch / "MCP Oriented Chamfer.maccad")
        assert reopened["bodies"] == [deeper], reopened
        record = s.call("get_model")["manifest"]["features"][-1]
        assert record["id"] == bevel["featureID"] and record["type"] == "chamfer", record
        assert record["parameters"]["distance"] == 3 and record["parameters"]["otherDistance"] == 2, record
        assert record["expressions"][0]["formula"]["text"] == "side_setback", record


def check_sketch_entrances(client, scratch):
    with Doc.new(client) as s:
        parameters = lambda diameter: [param("seat_diameter", diameter)]
        plate = dict(plane="XY", shape="rectangle", width=48, height=24)
        layout = dict(plane="XY", offset=15, entities=[dict(id="left", type="point", position=[12, 12]),
                                                     dict(id="right", type="point", position=[36, 12])])
        placement = dict(type="sketchPlane", sketch="$layout", direction="reverse")
        drill = dict(diameter=6, depth=dict(type="throughAll"), formulas=dict(entranceDiameter="seat_diameter"))
        steps = [
            step("set_parameters", parameters=parameters(10)),
            step("create_sketch", "base", **plate),
            step("extrude", "lower", sketch="$base", distance=6),
            step("create_sketch", "lid", **plate, offset=9),
            step("extrude", "upper", sketch="$lid", distance=6),
            step("create_sketch_geometry", "layout", **layout),
            step("hole", **drill, captureTargets=True, placement=dict(placement, centers=["$layout.entityIDs.left"]), entrance=dict(type="counterbore", diameter=10, depth=4)),
            step("hole", **drill, targets=["$upper.bodyID"], placement=dict(placement, centers=["$layout.entityIDs.right"]), entrance=dict(type="countersink", diameter=10, angleDegrees=90)),
        ]
        plan = s.steps(steps)
        lower, upper = [plan["results"][i]["bodyID"] for i in (2, 4)]
        bore, sink = plan["results"][-2:]
        assert {v["bodyID"] for v in bore["targetVersions"]} == {lower, upper}
        assert sink["targetVersions"] == [dict(bodyID=upper, featureID=bore["featureID"])]

        def check(model, diameter, lower_holes):
            volumes = {body["id"]: body["volumeMM3"] for body in model["bodies"]}
            plate_volume = 48 * 24 * 6
            radius = diameter / 2
            height = radius - 3  # 90° included angle
            counterbore = 4 * radius**2 + 2 * 3**2
            countersink = height * (radius**2 + radius * 3 + 3**2) / 3 + (6 - height) * 3**2
            assert math.isclose(volumes[upper], plate_volume - math.pi * (counterbore + countersink), abs_tol=1e-5)
            # The seat starts once at Z=15. Across the 3 mm gap only the Ø6 shafts reach the lower plate.
            assert math.isclose(volumes[lower], plate_volume - lower_holes * math.pi * 3**2 * 6, abs_tol=1e-5)
            return volumes

        initial = s.apply(plan)
        check(initial, 10, 1)
        ready = s.preview("capture_targets", featureID=sink["featureID"])
        check(s.apply(ready), 10, 2)
        opened = s.reopen(scratch / "Sketch plane entrances.maccad")
        changed = s.edit("set_parameters", parameters=parameters(13))
        before = check(changed, 13, 2)

        # A blind sink 1 mm above stock starts cutting at Ø8 and reaches only 4 mm into the upper plate.
        args = dict(diameter=6, targets=[upper], entrance=dict(type="countersink", diameter=10, angleDegrees=90),
                    placement=dict(type="sketchPlane", sketch="$air", centers=["$air.entityIDs.p"], direction="reverse"))
        for distance, status in [(2, "failed"), (5, "ready")]:
            steps = [
                step("create_sketch_geometry", "air", plane="XY", offset=16, entities=[dict(id="p", type="point", position=[24, 12])]),
                step("hole", **args, depth=dict(type="blind", distance=distance)),
            ]
            result = s.steps(steps, status)
            if status == "ready":
                after = next(b["volumeMM3"] for b in result["bodies"] if b["id"] == upper)
                assert math.isclose(before[upper] - after, math.pi * (37 / 3 + 27), abs_tol=1e-5)
                s.cancel(result)
        assert s.model()["document"]["revision"] == changed["revision"]
        s.save()


def check_typed_revolve_and_hole(client, scratch):
    with Doc.new(client) as s:
        center_indices = [2, 0, 3, 1]
        layout_points = [[12, 0], [0, 12], [-12, 0], [0, -12], [9, 9], [30, 0]]
        layout = {
            "plane": "XY", "offset": 20, "name": "Flange hole layout",
            "entities": [{"id": f"p{index}", "type": "point", "position": point}
                         for index, point in enumerate(layout_points)],
        }
        axis = {"type": "sketchY"}
        steps = [
            step("create_sketch", "lowerProfile", plane="XZ", shape="rectangle", origin=[5, 0], width=15, height=8),
            step("revolve", "lower", sketch="$lowerProfile", axis=axis, angleDegrees=360, name="Lower flange"),
            step("create_sketch", "upperProfile", plane="XZ", shape="rectangle", origin=[5, 11], width=15, height=5),
            step("revolve", "upper", sketch="$upperProfile", axis=axis, angleDegrees=360, name="Upper flange"),
            step("create_sketch", "hubProfile", plane="XY", shape="circle", radius=3),
            step("extrude", "hub", sketch="$hubProfile", distance=16, name="Clearance hub"),
            step("create_sketch_geometry", "layout", **layout),
            step("hole", "drilled", placement={"type": "sketchPlane", "sketch": "$layout", "direction": "reverse",
                                         "centers": [f"$layout.entityIDs.p{index}" for index in center_indices]}, diameter=4, depth={"type": "throughAll"}, targets=["$upper.bodyID", "$lower.bodyID"], name="Four flange holes"),
        ]
        preview = lambda: s.preview("preview_plan", label="Revolve and drill two flanges", steps=steps)
        abandoned = preview()
        assert s.cancel(abandoned)["status"] == "canceled"
        s.call("apply_plan", planId=abandoned["planId"], error=True)
        assert s.features() == []
        ready = preview()
        lower_profile, lower, _, upper, _, hub, hole_layout, drill = ready["results"]
        point_ids = [hole_layout["entityIDs"][f"p{index}"] for index in range(len(layout_points))]
        hole_centers = [point_ids[index] for index in center_indices]
        expected_stock = [{"bodyID": entry["bodyID"], "featureID": entry["featureID"]} for entry in (upper, lower)]
        assert drill["targetVersions"] == expected_stock, drill
        final_bodies = {body["id"]: body for body in ready["bodies"]}
        assert set(final_bodies) == {lower["bodyID"], upper["bodyID"], hub["bodyID"]}, ready
        for stock, original_volume, drilled_volume, z_min, z_max in (
            (lower, 3000, 2872, 0, 8),
            (upper, 1875, 1795, 11, 16),
        ):
            (revolved,) = stock["bodies"]
            assert math.isclose(revolved["volumeMM3"], original_volume * math.pi, abs_tol=1e-6), revolved
            body = final_bodies[stock["bodyID"]]
            assert body["featureID"] == drill["featureID"] and body["solidCount"] == 1, body
            assert math.isclose(body["volumeMM3"], drilled_volume * math.pi, abs_tol=1e-6), body
            assert_body_bounds(body, [-20, -20, z_min], [20, 20, z_max])
        assert final_bodies[hub["bodyID"]] == hub["bodies"][0]
        original = s.model()
        assert original["document"]["revision"] == 0 and not original["document"]["canUndo"]
        assert original["manifest"]["features"] == [] and original["document"]["bodies"] == []
        applied = s.apply(ready)
        assert applied["revision"] == 1 and applied["canUndo"] and applied["bodies"] == ready["bodies"]

        def verify_saved_hole(model):
            feature = next(item for item in model["manifest"]["features"] if item["id"] == drill["featureID"])
            assert feature["type"] == "hole" and feature["parameters"]["depthKind"] == "throughAll", feature
            assert feature["parameters"]["sketchDirection"] == "reverse" and feature["parameters"]["multipleTargets"], feature
            assert feature["parameters"]["sketchCenters"] == hole_centers, feature
            assert feature["inputs"] == [
                {"role": "target", "kind": "body", "bodyId": stock["bodyID"], "featureId": stock["featureID"]}
                for stock in expected_stock
            ] + [{"role": "profile", "kind": "feature", "featureId": hole_layout["featureID"]}], feature

        verify_saved_hole(s.model())
        undone = s.undo()
        assert not undone["canUndo"] and undone["canRedo"] and undone["bodies"] == []
        assert s.features() == []
        redone = s.redo()
        assert redone["bodies"] == ready["bodies"]
        reopened = s.reopen(scratch / "MCP Revolved and Drilled Flanges.maccad")
        assert reopened["bodies"] == ready["bodies"]
        revision = reopened["revision"]
        verify_saved_hole(s.model())
        half = s.preview("revolve", sketch=lower_profile["featureID"], axis=axis, angleDegrees=180)
        assert len(half["results"]) == 1, half
        (half_flange,) = half["results"][0]["bodies"]
        assert math.isclose(half_flange["volumeMM3"], 1500 * math.pi, abs_tol=1e-6), half_flange
        s.cancel(half)

        def capture_hole(point):
            return s.edit("hole", diameter=4, depth={"type": "throughAll"}, captureTargets=True, placement={"type": "sketchPlane", "sketch": hole_layout["featureID"],
                                                               "centers": [point], "direction": "reverse"})

        miss = s.wait_plan(capture_hole(point_ids[5]), "failed")
        assert miss["completedSteps"] == 0, miss
        s.call("apply_plan", planId=miss["planId"], error=True)
        capture = s.wait_plan(capture_hole(point_ids[4]), "ready")
        (captured,) = capture["results"]
        assert captured["targetVersions"] == [
            {"bodyID": stock["bodyID"], "featureID": drill["featureID"]} for stock in (lower, upper)
        ], captured
        for body in captured["bodies"]:
            expected = 2840 if body["id"] == lower["bodyID"] else 1775
            assert math.isclose(body["volumeMM3"], expected * math.pi, abs_tol=1e-6), body
        assert body_by_id(capture, hub["bodyID"]) == hub["bodies"][0]
        s.cancel(capture)
        current = s.model()["document"]
        assert current["revision"] == revision and current["bodies"] == reopened["bodies"] and not current["dirty"]
        trim_steps = [
            step("set_parameters", parameters=[param("trim_angle", "360 deg", "angle")]),
            step("create_sketch", "collar", plane="XZ", shape="rectangle", origin=[17, -1], width=6, height=18),
            step("revolve", sketch="$collar", axis=axis, angleDegrees=180, angleFormula="trim_angle", mode="cut", captureTargets=True),
        ]
        trimmed = s.preview("preview_plan", steps=trim_steps)
        cut = trimmed["results"][-1]
        assert cut["targetVersions"] == [
            {"bodyID": stock["bodyID"], "featureID": drill["featureID"]} for stock in (lower, upper)
        ], cut
        for stock, volume, thickness, z_min in ((lower, 2872, 8, 0), (upper, 1795, 5, 11)):
            body = body_by_id(cut, stock["bodyID"])
            assert body["featureID"] == cut["featureID"], body
            assert math.isclose(body["volumeMM3"], (volume - (400 - 289) * thickness) * math.pi, abs_tol=1e-6), body
            assert_body_bounds(body, [-17, -17, z_min], [17, 17, z_min + thickness])
        assert body_by_id(trimmed, hub["bodyID"]) == hub["bodies"][0]
        assert s.bodies() == reopened["bodies"]
        committed_trim = s.apply(trimmed)
        assert committed_trim["revision"] == revision + 1 and committed_trim["bodies"] == trimmed["bodies"]
        model = s.model()
        revolve = next(feature for feature in model["manifest"]["features"] if feature["id"] == cut["featureID"])
        assert revolve["expressions"][0]["formula"]["text"] == "trim_angle", revolve
        undone_trim = s.undo()
        assert undone_trim["bodies"] == reopened["bodies"]
        s.save()


def check_typed_face_hole(client, scratch):
    with Doc.new(client) as s:
        outline = s.edit("create_sketch", plane="XY", shape="rectangle", width=40, height=30)
        plate = s.edit("extrude", sketch=outline["feature"]["id"], distance=8)
        (stock,) = plate["bodies"]
        named = s.set_params(param("drill_diameter", "4 mm"))
        ready = s.preview("hole", name="Counterbore bolt circle", placement={"type": "face", "face": {"body": stock["id"], "cap": "end"},
                                         "origin": "faceCentroid", "pitchCircle": {"diameter": 16, "seedAngleDegrees": 0}}, diameter=3, formulas={"diameter": "drill_diameter"}, entrance={"type": "counterbore", "diameter": 6, "depth": 2}, depth={"type": "blind", "distance": 4}, pattern={"type": "circular", "count": 4, "center": [0, 0], "sweepDegrees": 360})
        (proof,) = ready["results"]
        (drilled,) = ready["bodies"]
        assert proof["targetVersions"] == [{"bodyID": stock["id"], "featureID": stock["featureID"]}], proof
        assert drilled["id"] == stock["id"] and drilled["featureID"] == proof["featureID"], drilled
        assert math.isclose(drilled["volumeMM3"], 9600 - 104 * math.pi, abs_tol=1e-6), drilled
        assert s.bodies() == [stock]
        applied = s.apply(ready)
        assert applied["revision"] == named["revision"] + 1 and applied["bodies"] == [drilled]
        (feature,) = [item for item in s.features() if item["id"] == proof["featureID"]]
        assert feature["parameters"]["entrance"] == "counterbore"
        assert feature["parameters"]["pattern"]["count"] == 4 and feature["parameters"]["pitchCircle"]["diameter"] == 16
        assert feature["expressions"][0]["formula"]["text"] == "drill_diameter"
        undone = s.undo()
        assert undone["bodies"] == [stock]
        redone = s.redo()
        assert redone["bodies"] == [drilled]
        s.save(scratch / "MCP Face Counterbore Pattern.maccad")


def check_workflow(client, scratch):
    with Doc.new(client) as s:
        s.call("start_workflow_recording")
        profile = s.edit("create_sketch", plane="XY", shape="rectangle", width=30, height=20)
        stock = s.edit("extrude", sketch=profile["feature"]["id"], distance=4)
        source = stock["bodies"][0]["id"]
        bore = s.call("create_sketch", revision=2, plane="XY", shape="circle", radius=3, origin=[15, 10])
        s.call("extrude", revision=3, sketch=bore["feature"]["id"], target=source, distance=12, mode="cut")
        s.call("set_view", orientation="Isometric")
        s.call("set_body", revision=4, body=source, name="$Shop Plate", appearance="steel")
        captured = s.call("stop_workflow_recording")
        assert len(captured["steps"]) == 5 and captured["message"] is None, captured
        saved = s.call("save_workflow_recording", name="Drilled Plate")
        client.call("save_workflow", error=True, workflow=saved)
        workflow = saved["id"]
        adjusted = client.call("configure_workflow_input", workflowId=workflow, step=1,
                               path=["feature", "parameters", "distance"], name="thickness")
        assert adjusted["variables"] == [{"name": "thickness", "type": "number", "defaultValue": 4}], adjusted
        output = scratch / "Drilled Plate Workflow.json"
        client.call("export_workflow", workflowId=workflow, path=str(output))
        assert json.loads(output.read_bytes()) == adjusted
        client.call("export_workflow", error=True, workflowId=workflow, path=str(output))
        imported = client.call("import_workflow", path=str(output))
        assert imported["id"] != workflow and imported["steps"] == adjusted["steps"], imported
        assert len(client.call("list_workflows")["workflows"]) == 2
        client.call("delete_workflow", workflowId=workflow)
        with Doc.new(client) as replay:
            replay.edit("preview_workflow", error=True, workflowId=imported["id"], values={"thickness": True})
            ready = replay.preview("preview_workflow", workflowId=imported["id"], values={"thickness": 8})
            (body,) = ready["bodies"]
            assert body["id"] != source and body["solidCount"] == 1, body
            assert math.isclose(body["volumeMM3"], 8 * (600 - 9 * math.pi), abs_tol=1e-6), body
            assert replay.features() == []
            replay.cancel(ready)
            _, applied = replay.run("preview_workflow", workflowId=imported["id"], values={"thickness": 8})
            assert applied["revision"] == 1
            model = replay.model()
            assert model["manifest"]["bodies"][0]["name"] == "$Shop Plate"
            assert model["manifest"]["bodies"][0]["appearance"] == "steel"
            undo = replay.undo()
            assert not undo["bodies"] and not undo["canUndo"]
            replay.redo()
            replay.save(scratch / "MCP Workflow Replay.maccad")
        s.save(scratch / "MCP Workflow Source.maccad")


def check_sketch_region(client, scratch):
    with Doc.new(client) as s:
        created = s.edit("create_sketch", plane="XY", shape="rectangle", width=60, height=40)
        feature = created["feature"]
        sketch = feature["id"]
        divider = {"id": str(uuid4()), "kind": "line", "start": [20, -5], "end": [20, 45], "construction": False}
        feature["parameters"]["entities"].append(divider)
        divided = s.edit("edit_feature", action="replace", featureID=sketch, feature=feature)
        options = s.call("get_sketch_regions", sketch=sketch)
        assert options["total"] == 2, options
        left, right = options["items"]
        assert [left["areaMM2"], right["areaMM2"]] == [800, 1600], options
        steps = [step("extrude", sketch=sketch, distance=6, profileRegion=left["reference"])]
        request = {"document": s.id, "revision": divided["revision"], "steps": steps}
        ready = s.wait_plan(client.call("preview_plan", **request), "ready")
        assert math.isclose(ready["bodies"][0]["volumeMM3"], 4800, abs_tol=1e-6), ready
        s.cancel(ready)
        assert s.bodies() == []
        ready = s.wait_plan(client.call("preview_plan", **request), "ready")
        applied = s.apply(ready)
        origin = applied["bodies"][0]
        divider["start"] = [30, 0]
        divider["end"] = [30, 40]
        resized = s.edit("edit_feature", action="replace", featureID=sketch, feature=feature)
        (body,) = resized["bodies"]
        assert body["id"] == origin["id"] and body["featureID"] == origin["featureID"]
        assert math.isclose(body["volumeMM3"], 7200, abs_tol=1e-6), body
        assert s.call("get_sketch_regions", sketch=sketch)["items"][0]["reference"] == left["reference"]
        removed = json.loads(json.dumps(feature))
        removed["parameters"]["entities"].pop()
        error = s.call("edit_feature", revision=resized["revision"], action="replace",
                            featureID=sketch, feature=removed, error=True)
        assert "selected sketch region changed" in error, error
        cut = s.edit("extrude", sketch=sketch, mode="cut", target=body["id"], profileRegion=left["reference"], distance=2)
        (cut_body,) = cut["bodies"]
        assert cut_body["id"] == body["id"] and math.isclose(cut_body["volumeMM3"], 4800, abs_tol=1e-6), cut_body
        reopened = s.reopen(scratch / "MCP Selected Sketch Region.maccad")
        assert reopened["bodies"] == [cut_body]


def check_curved_sketch_region(client, scratch):
    with Doc.new(client) as s:
        created = s.edit("create_sketch", plane="XY", shape="circle", radius=10, origin=[15, 20])
        feature = created["feature"]
        sketch = feature["id"]
        second = {"id": str(uuid4()), "kind": "circle", "center": [25, 20], "radius": 10, "construction": False}
        feature["parameters"]["entities"].append(second)
        edited = s.edit("edit_feature", action="replace", featureID=sketch, feature=feature)
        options = s.call("get_sketch_regions", sketch=sketch)
        assert options["total"] == 3, options
        lens = min(options["items"], key=lambda region: region["areaMM2"])
        expected = 200 * math.pi / 3 - 50 * math.sqrt(3)
        assert math.isclose(lens["areaMM2"], expected, abs_tol=1e-8), lens
        assert all(math.isclose(actual, expected, abs_tol=1e-8)
                   for actual, expected in zip(lens["minimumLocalMM"], [15, 20 - math.sqrt(75)])), lens
        extruded = s.edit("extrude", sketch=sketch, distance=6, profileRegion=lens["reference"])
        (first,) = extruded["bodies"]
        assert math.isclose(first["volumeMM3"], 6 * expected, abs_tol=1e-7), first
        second["radius"] = 12
        resized = s.edit("edit_feature", action="replace", featureID=sketch, feature=feature)
        (body,) = resized["bodies"]
        assert body["id"] == first["id"] and body["featureID"] == first["featureID"], body
        assert math.isclose(body["volumeMM3"], 6 * (100 * math.acos(0.28) + 144 * math.acos(0.6) - 96),
                            abs_tol=1e-6), body
        reopened = s.reopen(scratch / "MCP Curved Sketch Region.maccad")
        assert reopened["bodies"] == [body], reopened
        result = s.call("get_sketch_regions", sketch=sketch)
        assert any(item["reference"] == lens["reference"] for item in result["items"]), result


def check_sketch_dxf(client, scratch):
    # An inch-scale slot with an internal bore and a separate circular contour.
    scale = 25.4
    slot_area = (4 + math.pi * (1 - .25 ** 2)) * scale ** 2
    pairs = [
        (0, "SECTION"), (2, "HEADER"), (9, "$INSUNITS"), (70, 1), (0, "ENDSEC"),
        (0, "SECTION"), (2, "ENTITIES"),
        (0, "LINE"), (10, 1), (20, 0), (11, 3), (21, 0),
        (0, "ARC"), (10, 3), (20, 1), (40, 1), (50, 270), (51, 90),
        (0, "LINE"), (10, 3), (20, 2), (11, 1), (21, 2),
        (0, "ARC"), (10, 1), (20, 1), (40, 1), (50, 90), (51, 270),
        (0, "CIRCLE"), (10, 2), (20, 1), (40, .25),
        (0, "CIRCLE"), (10, 7), (20, 1), (40, .25),
        (0, "ENDSEC"), (0, "EOF"),
    ]
    source = scratch / "MCP Slotted Layout.dxf"
    source.write_text("".join(f"{code}\n{value}\n" for code, value in pairs), encoding="ascii")
    with Doc.new(client) as s:
        import_request = {"path": str(source), "plane": "XZ", "name": "MCP Slotted Layout"}
        ready = s.preview("import_sketch_dxf", **import_request)
        assert ready["stepCount"] == ready["completedSteps"] == 1 and not ready["bodies"] and s.features() == [], ready
        assert s.cancel(ready)["status"] == "canceled"
        s.call("apply_plan", planId=ready["planId"], error=True)
        assert s.features() == []
        ready, applied = s.run("import_sketch_dxf", **import_request)
        sketch = ready["results"][0]["featureID"]
        assert applied["revision"] == 1 and applied["canUndo"] and not applied["bodies"], applied
        model = s.model()
        (feature,) = model["manifest"]["features"]
        assert feature["id"] == sketch and feature["name"] == "MCP Slotted Layout", feature
        assert feature["inputs"] == [{"role": "support", "kind": "datum", "plane": "XZ"}], feature
        curves = feature["parameters"]["entities"]
        assert [curve["kind"] for curve in curves] == ["line", "arc", "line", "arc", "circle", "circle"], curves
        for arc in [curve for curve in curves if curve["kind"] == "arc"]:
            assert math.isclose(arc["radius"], scale, abs_tol=1e-8) and math.isclose(abs(arc["sweep"]), math.pi, abs_tol=1e-9), arc
        assert model["featureStates"][0]["state"] == "Valid", model
        s.call("import_sketch_dxf", revision=0, **import_request, error=True)
        undone = s.undo()
        assert not undone["canUndo"] and undone["canRedo"] and s.features() == [], undone
        s.redo()
        s.reopen(scratch / "MCP Slotted Layout.maccad")
        (saved_sketch,) = s.features()
        assert saved_sketch["id"] == sketch and saved_sketch["parameters"]["entities"] == curves, saved_sketch
        slot = max(s.call("get_sketch_regions", sketch=sketch)["items"], key=lambda item: item["areaMM2"])
        assert math.isclose(slot["areaMM2"], slot_area, abs_tol=1e-6), slot
        assert all(math.isclose(actual, expected, abs_tol=1e-8) for actual, expected in zip(slot["maximumLocalMM"], [4 * scale, 2 * scale])), slot
        destination = scratch / "MCP Slotted Contour.dxf"
        sentinel = b"Keep existing contents"
        destination.write_bytes(sentinel)
        chosen = [curve["id"] for curve in curves[:-1]]
        export_request = {"revision": s.revision, "path": str(destination), "sketch": sketch, "units": "cm"}
        for overrides in [{"revision": s.revision - 1, "overwrite": True, "profileRegion": slot["reference"]},
                          {"overwrite": True, "profileCurves": chosen, "profileRegion": slot["reference"]},
                          {"overwrite": True, "profileCurves": [str(uuid4())]},
                          {"overwrite": True, "profileCurves": chosen[:1]},
                          {"profileRegion": slot["reference"]}]:
            s.call("export_sketch_dxf", **(export_request | overrides), error=True)
            assert destination.read_bytes() == sentinel

        def verify_export(**scope):
            exported = s.call("export_sketch_dxf", **export_request, overwrite=True, **scope)
            assert exported["path"] == str(destination) and exported["curves"] == 5, exported
            data = destination.read_bytes()
            assert b"$INSUNITS\n70\n5" in data and data.rstrip().endswith(b"0\nEOF"), data
            fields = data.decode("ascii").splitlines()
            groups = list(zip(fields[::2], fields[1::2]))
            assert sorted(v for c, v in groups if c == "0" and v in ("LINE", "ARC", "CIRCLE")) == ["ARC", "ARC", "CIRCLE", "LINE", "LINE"]
            radii = sorted(float(v) for c, v in groups if c == "40")
            assert len(radii) == 3 and all(math.isclose(a, e, abs_tol=1e-8) for a, e in zip(radii, [.635, 2.54, 2.54])), radii
            return data

        verify_export(profileCurves=chosen)
        region_dxf = verify_export(profileRegion=slot["reference"])
        assert s.model()["document"]["revision"] == export_request["revision"]

    # Reimport the selected region without declared units and use its plan alias.
    unitless = scratch / "MCP Unitless Slotted Contour.dxf"
    unitless.write_bytes(region_dxf.replace(b"$INSUNITS\n70\n5", b"$INSUNITS\n70\n0", 1))
    with Doc.new(client) as s:
        arguments = {"path": str(unitless), "plane": "XZ"}
        failure = s.preview("import_sketch_dxf", "failed", **arguments)
        assert "units" in failure["message"].lower() and s.features() == [], failure
        ready = s.steps([step("import_sketch_dxf", "contour", **arguments, units="cm"), step("extrude", sketch="$contour", distance=3)])
        (body,) = ready["bodies"]
        assert body["solidCount"] == 1 and math.isclose(body["volumeMM3"], 3 * slot_area, abs_tol=1e-6), body
        assert_body_bounds(body, [0, -3, 0], [4 * scale, 0, 2 * scale], tolerance=1e-7)
        s.cancel(ready)
        assert s.features() == []


def check_world_sketch_point_measurement(client, scratch):
    with Doc.new(client) as s:
        points = []
        for plane, offset, position in [("XY", 0, [2, 3]), ("XZ", -7, [5, 12])]:
            feature = s.edit("create_sketch", plane=plane, offset=offset, shape="circle", radius=2)["feature"]
            point = str(uuid4())
            feature["parameters"]["entities"] = [{"id": point, "kind": "point", "position": position, "construction": False}]
            feature["parameters"]["constraints"] = []
            s.edit("edit_feature", action="replace", featureID=feature["id"], feature=feature)
            points.append({"sketch": feature["id"], "point": point})
        first, second = points
        result = s.call("measure_sketch_points", first=first, second=second)
        assert math.isclose(result["distanceMM"], 13), result
        for key, expected in [("firstPointMM", [2, 3, 0]), ("secondPointMM", [5, 7, 12]), ("deltaMM", [3, 4, 12])]:
            assert all(math.isclose(a, b, abs_tol=1e-9) for a, b in zip(result[key], expected)), result
        s.call("measure_sketch_points", first=first, second=first, error=True)
        assert s.manifest()["revision"] == s.revision
        s.save(scratch / "MCP Measured Layout.maccad")


def check_face_modeling(client, scratch):
    with Doc.new(client) as s:
        profile = s.edit("create_sketch", plane="XY", shape="rectangle", width=40, height=30)
        stock = s.edit("extrude", sketch=profile["feature"]["id"], distance=12)
        (stock_body,) = stock["bodies"]
        target = stock_body["id"]
        support = s.call("get_planar_face", body=target, cap="end")
        assert support["normal"] == [0, 0, 1] and support["featureID"] == stock["feature"]["id"], support
        assert all(math.isclose(a, e, abs_tol=1e-7) for a, e in zip(support["centroidMM"], [20, 15, 12])), support
        s.call("get_planar_face", body=target, cap="end", featureID=profile["feature"]["id"], error=True)
        locator = {"body": target, "reference": support["reference"], "featureID": support["featureID"]}
        sketch_preview = s.edit("create_face_sketch", support=locator, shape="circle", radius=3, preview=True)
        assert sketch_preview["revision"] == stock["revision"] and sketch_preview["preview"]
        assert sketch_preview["feature"]["inputs"][0]["provenanceKey"] == support["reference"]
        steps = [step("create_face_sketch", "pocket_profile", support=locator, shape="circle", radius=3),
                 step("pocket", sketch="$pocket_profile", target=target, distance=6)]
        outside = [step("create_face_sketch", "pocket_profile", **steps[0]["arguments"], origin=[100, 100]), steps[1]]
        failed = s.steps(outside, "failed", label="Pocket the top face")
        assert failed["completedSteps"] == 1 and s.model()["document"]["revision"] == stock["revision"]
        ready = s.steps(steps, label="Pocket the top face")
        assert ready["bodies"][0]["id"] == target and math.isclose(ready["bodies"][0]["volumeMM3"], 14400 - 54 * math.pi, abs_tol=1e-6), ready
        assert len(s.features()) == 2
        s.cancel(ready)
        ready, _ = s.run_steps(steps, label="Pocket the top face")
        pocket_id = ready["results"][1]["featureID"]
        assert s.undo()["bodies"] == [stock_body]
        assert s.redo()["bodies"][0]["featureID"] == pocket_id
        depth = dict(featureID=pocket_id, distance=8)
        preview = s.edit("set_extrusion_depth", preview=True, **depth)
        assert preview["revision"] == s.revision and preview["bodies"][0]["id"] == target
        assert math.isclose(preview["bodies"][0]["volumeMM3"], 14400 - 72 * math.pi, abs_tol=1e-6)
        s.edit("set_extrusion_depth", **depth)
        resized = s.edit("set_extrusion_depth", featureID=stock["feature"]["id"], distance=14)
        assert resized["bodies"][0]["featureID"] == pocket_id and resized["bodies"][0]["id"] == target
        assert math.isclose(resized["bodies"][0]["volumeMM3"], 16800 - 72 * math.pi, abs_tol=1e-6)
        assert s.reopen(scratch / "MCP Face Pocket.maccad")["bodies"] == resized["bodies"]
    with Doc.new(client) as s:
        steps = [
            step("create_sketch", "roof_profile", plane="XY", shape="rectangle", width=40, height=30, offset=20),
            step("extrude", "roof", sketch="$roof_profile", direction="reverse", distance=6),
            step("create_sketch", "post_profile", plane="XY", shape="rectangle", origin=[12, 10], width=8, height=8),
            step("extrude", "post", sketch="$post_profile", termination={"type": "toFace",
                 "face": {"body": "$roof.bodyID", "cap": "end"}, "endOffset": 1, "requiresEndFaceCoverage": True}),
            step("set_extrusion_depth", featureID="$roof.featureID", distance=4),
        ]
        ready, _ = s.run_steps(steps)
        post = body_by_id(ready, ready["results"][3]["bodyID"])
        assert math.isclose(post["maximumMM"][2], 15, abs_tol=1e-7) and math.isclose(ready["results"][3]["bodies"][0]["maximumMM"][2], 13, abs_tol=1e-7), post
        s.reopen(scratch / "MCP Associative To Face.maccad")
        post_id = post["featureID"]
        model = s.model()
        assert next(item for item in model["manifest"]["features"] if item["id"] == post_id)["parameters"]["requiresEndFaceCoverage"] is True
        repair = lambda action, **args: s.call("reference_repair", action=action, **args)
        opened = repair("open", referenceRole="endFace", revision=s.revision, featureID=post_id)
        assert opened["kind"] == "endFace"
        top = next(c for c in opened["choices"] if c.get("extrusionCap") == "start")
        token = dict(repairId=opened["repairId"])
        repair("select", choiceId=top["id"], **token)
        proof = wait_for_reference_repair(repair, repair("preview", **token), "ready")
        assert math.isclose(body_by_id(proof, post["id"])["maximumMM"][2], 19, abs_tol=1e-7)
        repair("select", choiceId=top["id"], **token)
        repair("apply", proofId=proof["proofId"], error=True, **token)
        repair("cancel", **token)
        assert s.manifest() == model["manifest"]
        fixed_post = body_by_id(s.edit("set_extrusion_depth", featureID=post_id, distance=10), post["id"])
        assert fixed_post["featureID"] == post_id and math.isclose(fixed_post["maximumMM"][2], 10, abs_tol=1e-7)
        s.save()
    with Doc.new(client) as s:
        steps = [
            step("create_sketch", "lower_profile", plane="XY", shape="rectangle", width=30, height=20, offset=2),
            step("extrude", "lower", sketch="$lower_profile", distance=4),
            step("create_sketch", "upper_profile", plane="XY", shape="rectangle", width=30, height=20, offset=12),
            step("extrude", "upper", sketch="$upper_profile", distance=5),
            step("create_sketch", "bore", plane="XY", shape="circle", radius=3, origin=[15, 10]),
            step("extrude", sketch="$bore", mode="cut", targets=["$lower.bodyID", "$upper.bodyID"], termination={"type": "throughAll"}),
        ]
        ready, _ = s.run_steps(steps)
        for idx, thickness in [(1, 4), (3, 5)]:
            body = body_by_id(ready, ready["results"][idx]["bodyID"])
            assert math.isclose(body["volumeMM3"], thickness * (600 - 9 * math.pi), abs_tol=1e-6), body
        s.save(scratch / "MCP Scoped Through Cut.maccad")


def stl_triangle_count(data):
    count, = struct.unpack_from("<I", data, 80)
    assert count > 0 and len(data) == 84 + 50 * count
    return count


def check_stl_quality(client, scratch):
    with Doc.new(client) as s:
        profile = s.edit("create_sketch", plane="XY", shape="circle", radius=12)
        s.edit("extrude", sketch=profile["feature"]["id"], distance=20)
        stock = s.save(scratch / "STL cylinder.maccad")
        body, = stock["bodies"]

        def export(name, linear, angular, **options):
            path = scratch / f"cylinder-{name}.stl"
            receipt = s.call("export_model", format="stl", path=str(path), bodies=[body["id"]], **options)
            assert path.samefile(receipt["path"]) and receipt["bodies"] == 1 and receipt["revision"] == stock["revision"]
            assert receipt["stlQuality"] == options.get("stlQuality", "standard")
            assert receipt["linearDeflectionMM"] == linear and receipt["angularDeflectionRadians"] == angular
            data = path.read_bytes()
            return stl_triangle_count(data), data

        standard = export("default", 0.1, 0.25)
        fine = export("fine", 0.025, 0.125, stlQuality="fine", revision=stock["revision"])
        protected = scratch / "protected.stl"
        protected.write_bytes(b"keep")
        for invalid in [dict(revision=stock["revision"] + 1), dict(bodies=[body["id"], body["id"]])]:
            s.call("export_model", format="stl", path=str(protected), overwrite=True, error=True, **invalid)
            assert protected.read_bytes() == b"keep"
        assert fine[0] > standard[0], (standard[0], fine[0])
        # A finer mesh on the same solid must not leak into the next standard export.
        assert export("standard", 0.1, 0.25, stlQuality="standard") == standard
        for suffix, quality in [("step", "fine"), ("stl", "unknown"), ("stl", None)]:
            destination = scratch / f"invalid-quality.{suffix}"
            destination.write_bytes(b"keep")
            invalid = client.request("tools/call", name="maccad_export_model", arguments=dict(
                document=s.id, format=suffix, path=str(destination), overwrite=True, stlQuality=quality))
            if suffix == "step":
                assert invalid["result"]["isError"] and "stlQuality" in invalid["result"]["content"][0]["text"]
            else:
                assert invalid["error"]["code"] == -32602, invalid
            assert destination.read_bytes() == b"keep"
        after = s.model()["document"]
        assert after["revision"] == stock["revision"] and not after["dirty"]


def check_export_print(client, scratch):
    with Doc.new(client) as s:
        steps = []
        for name, x in [("left", 0), ("right", 5), ("far", 30)]:
            steps.extend([
                step("create_sketch", name, plane="XY", shape="rectangle", width=10, height=10, origin=[x, 0]),
                step("extrude", sketch="$" + name, distance=10),
            ])
        plan = s.steps(steps)
        a, b, c = [result["bodyID"] for result in plan["results"][1::2]]
        model = s.apply(plan)
        s.edit("set_body", body=c, visible=False)
        label = 'Porte & axe <Ø10> "A"'
        s.edit("set_body", body=a, name=label, appearance="anodizedBlue")
        revision = s.save(scratch / "Print cubes.maccad")["revision"]

        def export(action, **args):
            return s.call("export_print", action=action, revision=args.pop("revision", revision), **args)

        def write(filename, volume, **args):
            path = scratch / filename
            result = export("write", path=str(path), **args)
            assert path.samefile(result["path"]) and result["revision"] == revision
            assert set(result["bodyIDs"]) == set(args.get("bodies", [a, b]))
            assert result["mode"] == args.get("mode", "perBody") and result["stlQuality"] == args.get("stlQuality", "standard")
            if path.suffix == ".zip":
                with ZipFile(path) as archive:
                    names = archive.namelist()
                    assert len(set(names)) == 2 and all(name.endswith(".stl") for name in names)
                    meshes = [archive.read(name) for name in names]
            else:
                meshes = [path.read_bytes()]
            assert result["fileCount"] == len(meshes) and result["triangleCount"] == sum(map(stl_triangle_count, meshes))
            assert math.isclose(result["volumeMM3"], volume)
            # Independently integrate signed tetrahedra on the actual float32 triangles.
            total = 0
            for mesh in meshes:
                for x, y, z, u, v, w, p, q, r in struct.iter_unpack("<12x9f2x", mesh[84:]):
                    total += x * (v * r - w * q) + y * (w * p - u * r) + z * (u * q - v * p)
            assert math.isclose(total / 6, volume)

        write("Visible cubes.zip", 2000)
        write("Hidden cube.stl", 1000, bodies=[c], stlQuality="fine")
        target = scratch / "Overlapping shells.stl"
        export("inspect", path=str(target), error=True)
        export("inspect", bodies=[a, a], error=True)
        earlier = export("inspect")
        review = export("inspect")
        assert not target.exists() and review["revision"] == revision and set(review["bodyIDs"]) == {a, b}
        assert review["findingCount"] == 1 and review["omittedChecks"] == 0 and review["needsAcknowledgment"]
        pair, = review["sample"]
        assert pair["first"] and pair["second"] and pair["finding"] == "overlap"
        approval = dict(reviewID=review["reviewID"], acknowledgeWarnings=True)
        target.write_bytes(b"keep")
        shells = dict(mode="separateShells", path=str(target), overwrite=True)
        for fields in [{}, dict(acknowledgeWarnings=True), dict(reviewID=review["reviewID"]),
                       dict(approval, reviewID=earlier["reviewID"]), dict(approval, bodies=[a, c]),
                       dict(approval, mode="nativeUnion")]:
            export("write", error=True, **dict(shells, **fields))
            assert target.read_bytes() == b"keep"
        write(target.name, 2000, mode="separateShells", overwrite=True, **approval)
        package = scratch / "Fixture.3mf"
        package.write_bytes(b"keep")
        export("write", mode="3mf", path=str(target), error=True, **approval)
        for fields in [{}, dict(reviewID=review["reviewID"]), dict(approval, bodies=[a, c])]:
            export("write", mode="3mf", path=str(package), overwrite=True, error=True, **fields)
            assert package.read_bytes() == b"keep"
        write("Fused cubes.stl", 1500, mode="nativeUnion")
        clean = export("inspect", bodies=[a, c])
        assert not clean["needsAcknowledgment"] and not clean["findingCount"] and not clean["omittedChecks"]
        write("Separated cubes.stl", 2000, mode="separateShells", bodies=[a, c], reviewID=clean["reviewID"])
        job = dict(mode="3mf", path=str(package), bodies=[a, c], reviewID=clean["reviewID"])
        export("write", error=True, **job)
        receipt = export("write", overwrite=True, **job)
        assert receipt["fileCount"] == 1 and receipt["triangleCount"] == 24 and math.isclose(receipt["volumeMM3"], 2000)
        with ZipFile(package) as archive:
            assert archive.testzip() is None
            rel, = ElementTree.fromstring(archive.read("_rels/.rels"))
            assert rel.get("Type").endswith("/3dmodel") and rel.get("Target") == "/3D/3dmodel.model"
            types = ElementTree.fromstring(archive.read("[Content_Types].xml"))
            assert {e.get("Extension") for e in types} == {"rels", "model"}
            model = ElementTree.fromstring(archive.read(rel.get("Target")[1:]))
        ns = "{http://schemas.microsoft.com/3dmanufacturing/core/2015/02}"
        assert model.tag == ns + "model" and model.get("unit") == "millimeter"
        objects = model.findall(".//" + ns + "object")
        colors = model.find(".//" + ns + "basematerials")
        assert [o.get("partnumber") for o in objects] == [a, c]
        assert objects[0].get("name") == label and objects[0].get("pid") == colors.get("id")
        assert colors[int(objects[0].get("pindex"))].get("displaycolor") == "#1761C2FF"
        assert [e.get("objectid") for e in model.find(ns + "build")] == [o.get("id") for o in objects]
        for part, x in zip(objects, [0, 30]):
            vertices = part.findall(".//" + ns + "vertex")
            assert len(vertices) == 8 and {float(v.get("x")) for v in vertices} == {x, x + 10}
            assert len(part.findall(".//" + ns + "triangle")) == 12
        single = export("write", mode="3mf", path=str(package), overwrite=True, bodies=[c])
        assert single["triangleCount"] == 12 and single["bodyIDs"] == [c]
        with ZipFile(package) as archive:
            assert len(ElementTree.fromstring(archive.read("3D/3dmodel.model")).find(ns + "build")) == 1
        plate = dict(width=33, depth=20, height=10, margin=5, gap=3)
        options = dict(mode="3mf", path=str(package), overwrite=True)
        original = package.read_bytes()
        export("layout", plate=plate, path=str(package), error=True)
        export("write", plate=plate, reviewID=clean["reviewID"], error=True, **options)
        export("write", mode="perBody", path=str(package), plate=plate, error=True)
        for changes in [dict(width=32.9), dict(height=9), dict(margin=10), dict(gap=3.1)]:
            export("write", plate=dict(plate, **changes), error=True, **options)
        layout = export("layout", plate=plate)
        assert package.read_bytes() == original
        placed = export("write", plate=plate, **options)
        assert placed["placements"] == layout["placements"] and placed["bodyIDs"] == [a, b]
        assert math.isclose(placed["volumeMM3"], 2000) and placed["triangleCount"] == 24
        with ZipFile(package) as archive:
            model = ElementTree.fromstring(archive.read("3D/3dmodel.model"))
        for index, (obj, item, bounds) in enumerate(zip(model.findall(".//" + ns + "object"),
                                                       model.find(ns + "build"), placed["placements"], strict=True)):
            assert bounds["bodyID"] == obj.get("partnumber")
            matrix = list(map(float, item.get("transform").split()))
            assert matrix[:9] == [1, 0, 0, 0, 1, 0, 0, 0, 1]
            for i, axis in enumerate("xyz"):
                positions = [float(v.get(axis)) + matrix[9+i] for v in obj.findall(".//" + ns + "vertex")]
                assert math.isclose(min(positions), [5 + 13 * index, 5, 0][i], abs_tol=1e-6)
                assert math.isclose(min(positions), bounds["minimumMM"][i], abs_tol=1e-6)
                assert math.isclose(max(positions) - min(positions), 10)
        # Even the same body IDs require a fresh review after an edit.
        review = export("inspect")
        renamed = s.edit("set_body", body=a, name="Renamed cube")
        original = target.read_bytes()
        for rev in [revision, renamed["revision"]]:
            export("write", revision=rev, reviewID=review["reviewID"], acknowledgeWarnings=True, error=True, **shells)
            assert target.read_bytes() == original
        s.save()


def check_thread(client, scratch):
    s = Doc.new(client)
    profile = s.edit("create_sketch", plane="XY", shape="circle", radius=5)
    stock = s.edit("extrude", sketch=profile["feature"]["id"], distance=6)
    (body,) = stock["bodies"]
    wall, = s.call("get_topology", body=body["id"], kind="face", space="authored",
                   filter=dict(surface="cylinder"), expectedCount=1)["items"]
    rims = s.call("get_thread_rims", wall=wall["selector"])
    assert rims["total"] == 2 and all(item["matchingSizes"] == ["m10"] for item in rims["items"])
    bottom, top = sorted(rims["items"], key=lambda item: item["centerMM"][2])
    assert bottom["inward"][2] == 1 and top["inward"][2] == -1
    assert not bottom["isInternal"] and math.isclose(bottom["availableLengthMM"], 6)
    support = bottom["selector"]
    for bad in (dict(size="m8", length=3), dict(size="m10", length=6),
                dict(size="m10", length=3, pitch=1.5), dict(size="m10", length=3, formulas=dict(pitch="1.5 mm")),
                dict(support=dict(support, featureID=profile["feature"]["id"]), size="m10", length=3)):
        s.preview("thread", "failed", **{"support": support, **bad})
    s.cancel(s.preview("thread", support=support, size="m10", length=3, hand="left", startOffset=0.5))
    assert s.model()["document"]["revision"] == stock["revision"]
    ready, result = s.run_steps([
        step("get_thread_rims", "starts", wall=wall["selector"]),
        step("thread", support=f"$starts.items.{rims['items'].index(bottom)}.selector", nominalDiameter=10, pitch=1.5, length=6, name="M10 × 1.5 thread")])
    thread = ready["results"][-1]
    assert thread["bodyID"] == body["id"] and thread["targetVersions"][0]["featureID"] == body["featureID"]
    s.call("get_thread_rims", wall=wall["selector"], error=True)
    assert s.call("get_thread_rims", wall=wall["selector"], beforeFeatureID=thread["featureID"]) == rims
    assert math.isclose(result["bodies"][0]["volumeMM3"], math.pi * 25 * 6 - 83.9075640312, abs_tol=.02)
    s.save(scratch / "MCP Thread.maccad")
    pdf_path = scratch / "MCP Thread Drawing.pdf"
    drawing = {"body": body["id"], "action": "export", "path": str(pdf_path),
               "settings": {"bodyId": body["id"], "sectionFraction": 0.5, "paperSize": "Tabloid",
                            "hiddenEdges": True, "isometricView": True}}
    assert s.call("shop_drawing", **drawing) == {"path": str(pdf_path), "revision": result["revision"]}
    contents = pdf_path.read_bytes()
    assert contents.startswith(PDF_SIGNATURE) and contents.rstrip().endswith(b"%%EOF")
    s.call("shop_drawing", error=True, **drawing)
    assert pdf_path.read_bytes() == contents
    return s.id


def create_pocket_part(client):
    s = Doc.new(client)
    base = s.edit("create_sketch", plane="XY", shape="rectangle", width=80, height=60)
    s.set_params(param("pocket_depth", "8 mm"))
    stock = s.edit("extrude", sketch=base["feature"]["id"], distance=20, name="Stock")
    (body,) = stock["bodies"]
    faces = s.call("get_topology", body=body["id"], kind="face")["items"]
    (top,) = [face["reference"] for face in faces if face.get("extrusionCap") == "end"]
    temporary = s.edit("create_sketch", plane="XY", shape="rectangle", origin=[18, 16], width=32, height=20, name="Pocket outline")
    feature = temporary["feature"]
    feature["inputs"] = [{"role": "support", "kind": "subshape", "subshapeType": "face", "provenanceKey": top,
                          "bodyId": body["id"], "featureId": body["featureID"]}]
    feature["parameters"]["frame"]["origin"] = [0, 0, 20]
    s.edit("edit_feature", action="replace", featureID=feature["id"], feature=feature)
    cut = s.edit("extrude", sketch=feature["id"], distance=8, direction="reverse", mode="cut",
                 target=body["id"], distanceFormula="pocket_depth", name="Mounting recess")
    assert math.isclose(cut["bodies"][0]["volumeMM3"], 90880)
    return s, body["id"], cut, feature["parameters"]["entities"][0]["id"]


def check_pocket(client, scratch):
    s, body, cut, edge = create_pocket_part(client)
    with s:
        cut_id = cut["feature"]["id"]
        dimensions = [
            {"id": str(uuid4()), "view": "top", "kind": "width", "cutId": cut_id, "edgeId": edge},
            {"id": str(uuid4()), "view": "front", "kind": "depth", "cutId": cut_id},
        ]
        settings = {"bodyId": body, "sectionFraction": 0.5, "pocketDimensions": dimensions}
        save_layout = {"body": body, "action": "saveLayout", "revision": cut["revision"],
                       "settings": settings, "useCurrentSection": True}
        assert "Turn on Section" in s.call("shop_drawing", error=True, **save_layout)
        s.call("set_view", section={"axis": "y", "offset": 22.375, "keepPositive": False})
        saved = s.call("shop_drawing", **save_layout)
        assert saved["settings"]["sectionAxis"] == "y" and saved["settings"]["sectionCoordinate"] == 22.375
        assert saved["settings"]["sectionReversed"] and saved["settings"]["pocketDimensions"] == dimensions
        requests = []
        for extension in ("pdf", "svg", "dxf"):
            output = scratch / f"MCP Pocket Drawing.{extension}"
            request = {"body": body, "action": "export", "path": str(output)}
            s.call("shop_drawing", **request)
            requests.append((request, output, output.read_bytes()))
        assert requests[0][2].startswith(PDF_SIGNATURE)
        svg = ElementTree.fromstring(requests[1][2])
        assert svg.get("width") == "420mm"
        assert any("PD2" in (element.text or "") for element in svg.iter("{http://www.w3.org/2000/svg}text"))
        dxf = requests[2][2].replace(b"\r\n", b"\n")
        assert b"$INSUNITS\n70\n4" in dxf and b"PD2" in dxf
        s.edit("edit_feature", action="suppress", featureID=cut_id)
        for request, output, exported in requests:
            issue = s.call("shop_drawing", error=True, overwrite=True, **request)
            assert "PD1" in issue and "PD2" in issue, issue
            assert output.read_bytes() == exported
        restored = s.undo()
        for request, _, _ in requests:
            s.call("shop_drawing", overwrite=True, **request)
        assert s.manifest()["shopDrawings"][0]["pocketDimensions"] == dimensions
        assert restored["revision"] > saved["revision"]
        s.save(scratch / "MCP Pocket.maccad")


def check_png_sources(client, scratch, document, revision, sketch, body):
    before = client.call("get_model", document=document)

    def export(subject, name, **args):
        path = scratch / (name + ".png")
        result = client.call("export_image", document=document, subject=subject, path=str(path), **args)
        if args.get("error"):
            assert not path.exists()
            return
        assert result["revision"] == revision and result.get("sourceID") == args.get("sourceID")
        data = path.read_bytes()
        assert data.startswith(b"\x89PNG\r\n\x1a\n")
        assert struct.unpack(">II", data[16:24]) == ((1800, 1320) if subject == "sketch" else (1920, 1080))
        return data

    export("sketch", "missing-revision", sourceID=sketch, error=True)
    export("sketch", "invalid-sketch", sourceID=body, revision=revision, error=True)
    export("sketch", "scaled-sketch", sourceID=sketch, resolution="hd", revision=revision, error=True)
    export("selectedPart", "invalid-body", sourceID=sketch, revision=revision, error=True)
    export("viewport", "extra-source", sourceID=body, revision=revision, error=True)
    export("viewport", "stale-view", revision=revision-1, error=True)
    outline = export("sketch", "profile", sourceID=sketch, revision=revision)
    assert client.call("get_model", document=document)["document"] == before["document"]
    scene = export("viewport", "section", resolution="hd", revision=revision)
    isolated = export("selectedPart", "selection", resolution="hd")
    assert isolated != scene
    client.call("select", document=document, feature=sketch)
    assert export("selectedPart", "isolated", sourceID=body, resolution="hd", revision=revision) == isolated
    assert export("sketch", "selected-profile") == outline
    after = client.call("get_model", document=document)
    assert after["document"]["selectedFeature"] == sketch and after["manifest"] == before["manifest"]
    client.call("select", document=document, body=body)


def check_studio(client, scratch, document, revision):
    path = scratch / "Studio Section.png"
    export = dict(document=document, subject="studio", path=str(path), resolution="hd")
    client.call("export_image", error=True, **export)
    invalid = client.request("tools/call", name="maccad_studio", arguments={
        "document": document, "action": "show", "settings": {"exposure": 3},
    })
    assert invalid["error"]["code"] == -32602
    client.call("studio", document=document, action="show", settings={"framesForHD": False}, frameFill=0.85, error=True)
    assert not client.call("studio", document=document, action="status")["active"]
    state = client.call("studio", document=document, action="show", preset="showcase", orientation="Isometric",
                        settings={"exposure": -0.2, "reflections": 62}, frameFill=0.88)
    assert state["active"] and state["revision"] == revision and state["orientation"] == "Isometric"
    assert state["preset"] == "custom"
    assert state["settings"]["backdrop"] == "slateGradient" and state["settings"]["showsAmbientOcclusion"]
    assert state["settings"]["exposure"] == -0.2 and state["settings"]["reflections"] == 62
    assert state["settings"]["framesForHD"]
    assert not state["settings"]["rayTracing"] and state["settings"]["reflectionDepth"] == 1
    assert state["settings"]["shadowSoftness"] == 100 and state["settings"]["shadowQuality"] == "standard"
    assert state["settings"]["reflectionQuality"] == "mirror"
    assert state["settings"]["occlusionRadiusMM"] == 0
    assert state["settings"]["colorBounce"] == 0
    assert state["settings"]["softboxShape"] == "tall"
    assert state["settings"]["softboxSize"] == 100 and state["settings"]["softboxLift"] == 0
    assert state["settings"]["reflectionShadows"] is False
    state = client.call("studio", document=document, action="show", settings={"softboxShape": "strip", "softboxSize": 150, "softboxLift": 55})
    lights = ("keyIntensity", "fillIntensity", "rimIntensity")
    assert all(state["settings"][key] == 100 for key in lights)
    filters = ("keyFilter", "fillFilter", "rimFilter")
    assert all(state["settings"][key] == "#FFFFFF" for key in filters)
    client.call("studio", document=document, action="show", settings={"fillFilter": "#2277cc", "rimFilter": "#fe9181"})
    client.call("studio", document=document, action="show", settings={"keyFilter": "#0000"}, error=True)
    state = client.call("studio", document=document, action="show", settings={"keyFilter": "#ffc544"})
    assert [state["settings"][key] for key in filters] == ["#FFC544", "#2277CC", "#FE9181"]
    client.call("studio", document=document, action="show", settings=dict.fromkeys(filters, "#FFFFFF"))
    state = client.call("studio", document=document, action="show", settings={"fillIntensity": 0, "rimIntensity": 240})
    state = client.call("studio", document=document, action="show", settings={"keyIntensity": 75})
    assert [state["settings"][key] for key in lights] == [75, 0, 240]
    assert state["settings"]["softboxShape"] == "strip"
    assert state["settings"]["softboxSize"] == 150 and state["settings"]["softboxLift"] == 55
    state = client.call("studio", document=document, action="show", settings={
        "backdrop": "customGradient", "gradientStart": "#103a5b", "gradientEnd": "#ffa500"})
    client.call("studio", document=document, action="show", settings={"gradientStart": "red"}, error=True)
    state = client.call("studio", document=document, action="show", settings={"gradientAngle": -46})
    assert state["settings"]["gradientStart"] == "#103A5B" and state["settings"]["gradientEnd"] == "#FFA500"
    assert state["settings"]["gradientAngle"] == -46 and state["settings"]["backdrop"] == "customGradient"
    for bad in [{"softboxSize": 24}, {"softboxSize": 201}, {"softboxLift": -46}, {"softboxLift": 106},
                {"gradientAngle": 181}, {"fillIntensity": -1}, {"rimIntensity": 301}, {"keyIntensity": 450}, {"colorBounce": -1}, {"colorBounce": 101}, {"occlusionRadiusMM": -1}, {"occlusionRadiusMM": 101}, {"softboxShape": "round"}, {"reflectionQuality": "max"}, {"reflectionDepth": 3}, {"shadowSoftness": -1}, {"shadowSoftness": 201}, {"shadowQuality": "max"}]:
        invalid = client.request("tools/call", name="maccad_studio", arguments={
            "document": document, "action": "show", "settings": bad,
        })
        assert invalid["error"]["code"] == -32602
    if state["rayTracingSupported"]:
        state = client.call("studio", document=document, action="show", settings={
            "rayTracing": True, "reflectionDepth": 2, "reflectionShadows": True, "reflectionQuality": "fine", "occlusionRadiusMM": 15, "colorBounce": 90, "shadowSoftness": 170, "shadowQuality": "fine"})
        assert state["settings"]["shadowSoftness"] == 170 and state["settings"]["shadowQuality"] == "fine"
        assert state["settings"]["rayTracing"] and state["settings"]["framesForHD"]
        assert state["settings"]["reflectionDepth"] == 2
        assert state["settings"]["reflectionQuality"] == "fine"
        assert state["settings"]["reflectionShadows"] is True
        assert state["settings"]["occlusionRadiusMM"] == 15 and state["settings"]["colorBounce"] == 90
    else:
        client.call("studio", document=document, action="show", settings={"rayTracing": True}, error=True)
    assert client.call("export_image", **export)["revision"] == revision
    data = path.read_bytes()
    assert data.startswith(b"\x89PNG\r\n\x1a\n") and struct.unpack(">II", data[16:24]) == (1920, 1080)
    client.call("export_image", error=True, **export)
    assert path.read_bytes() == data
    gallery = client.call("studio", document=document, action="show", preset="gallery")
    assert gallery["preset"] == "gallery" and gallery["settings"]["lightRig"] == "gallery"
    assert gallery["settings"]["backdrop"] == "customGradient" and gallery["settings"]["showsGroundShadow"]
    assert gallery["settings"]["showsAmbientOcclusion"] and not gallery["settings"]["rayTracing"]
    client.call("export_image", overwrite=True, **export)
    assert path.read_bytes() != data
    precision = client.call("studio", document=document, action="show", preset="precision")
    assert precision["preset"] == "precision" and precision["settings"]["showsModelEdges"]
    assert all(precision["settings"][key] == 100 for key in lights)
    assert precision["settings"]["shadowSoftness"] == 100 and precision["settings"]["shadowQuality"] == "standard"
    assert precision["settings"]["reflectionQuality"] == "mirror"
    assert precision["settings"]["softboxShape"] == "tall"
    assert precision["settings"]["occlusionRadiusMM"] == 0 and precision["settings"]["colorBounce"] == 0
    assert not precision["settings"]["rayTracing"] and precision["settings"]["reflectionDepth"] == 1
    client.call("export_image", overwrite=True, **export)
    assert path.read_bytes() != data
    assert not client.call("studio", document=document, action="model")["active"]
    assert client.call("get_model", document=document)["document"]["revision"] == revision


def studio_hd_png(call, output):
    call("export_image", subject="studio", resolution="hd", path=str(output))
    data = output.read_bytes()
    assert data.startswith(b"\x89PNG\r\n\x1a\n") and struct.unpack(">II", data[16:24]) == (1920, 1080)
    return data


def check_studio_review(client, scratch):
    source = EXAMPLES / "217 Capella Bearing Carrier.maccad"
    with Doc.open_copy(client, source, scratch, compact=False) as s:
        views = s.call("saved_view", action="list")["views"]
        shot = next(view for view in views if view["name"] == "Capella • North light")
        s.call("saved_view", action="recall", viewID=shot["id"])
        state = s.call("studio", action="status")
        assert state["settings"]["matchEnvironment"] and state["environmentGain"] > 1
        mark = state["decal"]
        assert mark["widthMM"] == 18 and mark["offsetY"] == -22 and "pixels" not in mark
        for fmt in ("glb", "usdz"):
            args = dict(format=fmt, path=str(scratch / f"Capella.{fmt}"), revision=s.revision)
            assert s.call("export_model", **args)["bodies"] == 9
            s.call("export_model", error=True, **args)
        data = (scratch / "Capella.glb").read_bytes()
        length = struct.unpack_from("<I", data, 12)[0]
        root = json.loads(data[20:20 + length])
        image = root["bufferViews"][root["images"][0]["bufferView"]]
        start = 28 + length + image["byteOffset"]
        with ZipFile(scratch / "Capella.usdz") as archive:
            assert archive.read("Decal.png") == data[start:start + image["byteLength"]]
        assert s.call("studio", action="status") == state
        assert state["settings"]["filmStrength"] == 0 and mark["finish"] == "inherit" and mark["opacity"] == 100
        cinema = s.call("studio", action="show", preset="cinema", decal=dict(finish="foil", opacity=76, angle=180, offsetY=22))
        assert cinema["preset"] == "cinema" and cinema["settings"]["environment"] == "atelier" and cinema["settings"]["filmStrength"] > 0
        assert cinema["decal"]["angle"] == 180 and cinema["decal"]["finish"] == "foil" and cinema["decal"]["opacity"] == 76
        for bad in [dict(settings=dict(filmStrength=101)), dict(decal=dict(opacity=-1)), dict(decal=dict(finish="unknown"))]:
            assert client.request("tools/call", name="maccad_studio", arguments=dict(document=s.id, action="show", **bad))["error"]["code"] == -32602
        assert s.call("studio", action="status") == cinema
        assert not s.call("studio", action="show", removeDecal=True)["decal"]


def check_studio_zebra(client, scratch):
    with Doc.new(client) as s:
        capture = lambda name: studio_hd_png(s.call, scratch / f"Zebra {name}.png")
        sketch = s.edit("create_sketch", plane="XY", shape="circle", radius=10)
        solid = s.edit("extrude", sketch=sketch["feature"]["id"], distance=22)
        body = solid["bodies"][0]["id"]
        stock = s.edit("set_body", body=body, appearance="racingEnamel")
        state = s.call("studio", action="show", preset="showcase", orientation="Isometric",
                     projection="Orthographic", frameFill=0.82)
        defaults = dict(zebraStripes=False, zebraAngle=0, zebraCount=16)
        assert defaults.items() <= state["settings"].items()
        for bad in [dict(zebraStripes=1), dict(zebraAngle=-181), dict(zebraAngle=181),
                    dict(zebraCount=3), dict(zebraCount=65), dict(zebraCount=12.5)]:
            response = client.request("tools/call", name="maccad_studio",
                                      arguments=dict(document=s.id, action="show", settings=bad))
            assert response["error"]["code"] == -32602

        # Hold camera and lighting fixed. Each control must affect the native image.
        normal = capture("enamel")
        s.call("studio", action="show", settings=dict(zebraStripes=True))
        horizontal = capture("horizontal")
        s.call("studio", action="show", settings=dict(zebraAngle=45))
        diagonal = capture("diagonal")
        state = s.call("studio", action="show", settings=dict(zebraCount=24))
        expected = dict(zebraStripes=True, zebraAngle=45, zebraCount=24)
        assert expected.items() <= state["settings"].items() and state["revision"] == stock["revision"]
        assert len({normal, horizontal, diagonal, capture("dense")}) == 4
        saved = s.edit("saved_view", action="save", name="Check curvature")
        s.call("studio", action="show", settings=dict(zebraStripes=False))
        assert capture("restored") == normal
        s.reopen(scratch / "Zebra inspection.maccad")
        s.call("saved_view", action="recall", viewID=saved["views"][0]["id"])
        state = s.call("studio", action="status")
        assert state["active"] and expected.items() <= state["settings"].items()
        assert s.manifest()["bodies"][0]["appearance"] == "racingEnamel"


def check_studio_draft_analysis(client, scratch):
    with Doc.new(client) as s:
        show = lambda **settings: s.call("studio", action="show", settings=settings)["settings"]
        sketch = s.edit("create_sketch", plane="XY", shape="circle", radius=12)
        solid = s.edit("extrude", sketch=sketch["feature"]["id"], distance=15, draftAngle=5)
        state = s.call("studio", action="show", preset="showcase", orientation="Isometric",
                     projection="Orthographic", frameFill=0.82, settings=dict(rimIntensity=130, zebraStripes=True))
        defaults = dict(draftAnalysis=False, draftDirection="+Z", draftAngle=3)
        assert defaults.items() <= state["settings"].items()
        for bad in [dict(draftAnalysis=1), dict(draftDirection="Z"), dict(draftAngle=0.09), dict(draftAngle=31)]:
            response = client.request("tools/call", name="maccad_studio",
                                      arguments=dict(document=s.id, action="show", settings=bad))
            assert response["error"]["code"] == -32602
        s.call("studio", action="show", settings=dict(draftAnalysis=True, zebraStripes=True), error=True)
        assert s.call("studio", action="status")["settings"] == state["settings"]

        # A five-degree conical wall clears three degrees but falls below seven.
        positive = show(draftAnalysis=True)
        assert positive == dict(state["settings"], draftAnalysis=True, zebraStripes=False)
        passes = studio_hd_png(s.call, scratch / "Draft positive.png")
        show(draftAngle=7)
        shallow = studio_hd_png(s.call, scratch / "Draft shallow.png")
        negative = show(draftDirection="-Z")
        assert negative == dict(positive, draftDirection="-Z", draftAngle=7)
        assert len({passes, shallow, studio_hd_png(s.call, scratch / "Draft reversed.png")}) == 3
        saved = s.edit("saved_view", action="save", name="Negative pull")
        assert show(zebraStripes=True) == dict(negative, zebraStripes=True, draftAnalysis=False)
        assert show(zebraStripes=False) == dict(negative, draftAnalysis=False)
        s.reopen(scratch / "Draft inspection.maccad")
        s.call("saved_view", action="recall", viewID=saved["views"][0]["id"])
        restored = s.call("studio", action="status")
        assert restored["active"] and restored["settings"] == negative


def check_saved_view(client, model, path):
    with Doc(client, model) as s:
        finish = s.edit("set_body", body=model["bodies"][0]["id"], appearance="brushedAluminum")
        angles = {"azimuth": -68.5, "elevation": 18.25}
        def check_angles(result):
            for axis, expected in angles.items():
                assert math.isclose(result["cameraAngles"][axis], expected, abs_tol=1e-4), result
        check_angles(s.call("set_view", cameraAngles=angles))
        s.call("set_view", cameraAngles=angles, orientation="Right", error=True)
        s.call("set_view", cameraAngles=angles, lookAtSection=True, error=True)
        check_angles(s.call("set_view"))
        s.call("studio", action="show", preset="showcase", cameraAngles=angles, frameFill=0.91)
        saved = s.edit("saved_view", action="save", name="Product")
        view = saved["views"][0]["id"]
        s.call("studio", action="show", orientation="Front")
        s.call("saved_view", action="recall", viewID=view)
        check_angles(s.call("studio", action="status"))
        s.call("studio", action="show", cameraAngles=angles, orientation="Left", error=True)
        check_angles(s.call("studio", action="status"))
        s.call("studio", action="show", preset="workshop", orientation="Front")
        s.call("saved_view", action="update", viewID=view, revision=finish["revision"], error=True)
        s.edit("saved_view", action="update", viewID=view)
        renamed = s.edit("saved_view", action="rename", name="Front", viewID=view)
        s.save()
    with Doc.open(client, path) as s:
        assert s.manifest()["bodies"][0]["appearance"] == "brushedAluminum"
        listed = s.call("saved_view", action="list")
        assert listed["views"] == renamed["views"] and listed["views"][0]["name"] == "Front"
        s.call("saved_view", action="recall", viewID=view)
        state = s.call("studio", action="status")
        assert state["active"] and state["orientation"] == "Front" and state["preset"] == "workshop"
        assert not s.edit("saved_view", action="delete", viewID=view)["views"]
        s.save()


def check_polygon_circle_loft(client, scratch):
    with Doc.new(client) as s:
        parameters = lambda mm: [param("wall", mm)]
        rim = dict(id="rim", shape="regularPolygon", x=0, y=0, sides=6, inscribedDiameter=24)
        steps = [
            step("set_parameters", parameters=parameters(1.5)),
            step("create_sketch_geometry", "mouth", plane="XY", entities=[], profiles=[rim]),
            step("create_sketch", "throat", plane="XY", offset=30, shape="circle", radius=9, origin=[8, 0]),
            step("create_sketch", "outlet", plane="XY", offset=60, shape="circle", radius=9, origin=[8, 0]),
            step("loft", sections=["$mouth", "$throat", "$outlet"]),
        ]
        plan = s.steps(steps)
        loft = plan["results"][-1]
        assert loft["solid"] and len(loft["sections"]) == 3
        model = s.apply(plan)

        def check(model, wall=None):
            body, = model["bodies"]
            assert body["id"] == loft["bodyID"] and body["featureID"] == loft["featureID"] and body["solidCount"] == 1
            # The wall offsets each hexagonal flat and the circular rim inward by the same distance.
            for center, radius, factor in [([0, 0, 0], 12, 2 * math.sqrt(3)), ([8, 0, 60], 9, math.pi)]:
                cap = s.call("get_topology", body=body["id"], kind="face", expectedCount=1,
                           filter=dict(surface="plane", nearPointMM=center, withinMM=1e-5))
                area = s.call("measure", body=body["id"], kind="area", reference=cap["references"][0])["areaMM2"]
                inner = radius - wall if wall else 0
                expected = factor * (radius**2 - inner**2)
                assert math.isclose(area, expected, rel_tol=1e-6), (center, area, expected)

        check(model)
        hollow = s.preview("edit_loft", featureID=loft["featureID"], wallThickness="wall")
        check(s.apply(hollow), 1.5)
        opened = s.reopen(scratch / "Polygon to circle.maccad")
        check(opened, 1.5)
        check(s.edit("set_parameters", parameters=parameters(3)), 3)
        s.save()


def check_guided_polygon_circle_loft(client, scratch):
    with Doc.new(client) as s:
        parameters = lambda mm: [param("bow", mm)]
        rim = dict(id="rim", shape="regularPolygon", x=0, y=0, sides=6, inscribedDiameter=24, angleDegrees=30)
        guide = dict(id="guide", type="spline", start=[12, 0], control1=[40, 20], control2=[40, 40], end=[12, 60])
        controls = [dict(id=name, type="fixPoint", references=[dict(entity="guide", role=role)], xFormula="12 mm + bow")
                    for name, role in [("lower", "control1"), ("upper", "control2")]]
        steps = [
            step("set_parameters", parameters=parameters(28)),
            step("create_sketch_geometry", "mouth", plane="XY", entities=[], profiles=[rim]),
            step("create_sketch", "outlet", plane="XY", offset=60, shape="circle", radius=12),
            step("create_sketch_geometry", "rail", plane="XZ", entities=[guide], constraints=controls),
            step("loft", sections=["$mouth", "$outlet"], guideRail="$rail", wallThickness=2),
        ]

        # Reject an endpoint on the wrong arc and opposite guides with mismatched control heights.
        opposite = dict(id="opposite", type="spline", start=[-12, 0], control1=[-12, 15], control2=[-12, 40], end=[-12, 60])
        for invalid in [[dict(guide, end=[-12, 60])], [guide, opposite]]:
            rail = dict(steps[3], arguments=dict(steps[3]["arguments"], entities=invalid))
            trial = s.edit("preview_plan", steps=steps[:3] + [rail, steps[4]])
            assert "Step 5" in s.wait_plan(trial, "failed")["message"]
        assert not s.features()
        plan = s.steps(steps)
        rail, loft = plan["results"][-2:]
        assert loft["guideRail"] == rail["featureID"]

        def check(model, x):
            body, = model["bodies"]
            assert body["id"] == loft["bodyID"] and body["solidCount"] == 1
            cut = s.edit("measure_section", section=dict(axis="z", offset=30))
            # The symmetric cubic places the center three quarters of the control offset from the axis.
            assert math.dist(cut["centroidMM"], [x, 0, 30]) < 1e-4, cut
            return cut["sumAreaMM2"]

        model = s.apply(plan)
        area = check(model, 21)
        changed = s.edit("set_parameters", parameters=parameters(8))
        assert math.isclose(check(changed, 6), area, rel_tol=1e-6)
        opened = s.reopen(scratch / "Guided polygon to circle.maccad")
        assert math.isclose(check(opened, 6), area, rel_tol=1e-6)


def check_paired_polygon_circle_loft(client, scratch):
    with Doc.new(client) as s:
        parameters = lambda mm: [param("pinch", mm)]
        rim = dict(id="rim", shape="regularPolygon", x=0, y=0, sides=6, inscribedDiameter=44, angleDegrees=30)
        # Draw the second rail backwards. Both touch the same section planes at matching control heights.
        rails = [dict(id="right", type="spline", start=[22, 0], control1=[6, 28], control2=[6, 64], end=[22, 92]),
                 dict(id="left", type="spline", start=[-22, 92], control1=[-6, 64], control2=[-6, 28], end=[-22, 0])]
        controls = [dict(id=side + role, type="fixPoint", references=[dict(entity=side, role=role)], xFormula=expression)
                    for side, expression in [("right", "22 mm - pinch"), ("left", "pinch - 22 mm")]
                    for role in ("control1", "control2")]
        steps = [
            step("set_parameters", parameters=parameters(16)),
            step("create_sketch_geometry", "mouth", plane="XY", entities=[], profiles=[rim]),
            step("create_sketch", "outlet", plane="XY", offset=92, shape="circle", radius=22),
            step("create_sketch_geometry", "rails", plane="XZ", entities=rails, constraints=controls),
            step("loft", sections=["$mouth", "$outlet"], guideRail="$rails", wallThickness=2),
        ]
        plan = s.steps(steps)
        mouth, outlet, pair, loft = plan["results"][-4:]
        assert loft["guideRail"] == pair["featureID"]

        def check(model, half_width, wall=2):
            body, = model["bodies"]
            assert body["id"] == loft["bodyID"] and body["solidCount"] == 1
            cut = s.edit("measure_section", section=dict(axis="z", offset=46))
            # At t=1/2 the unit profile blends the flat and its corresponding circular sector equally.
            angle = math.pi / 6
            area = (6 * math.tan(angle) + 6 * (angle / math.cos(angle) + math.sin(angle)) + math.pi) / 4
            inner = half_width - wall if wall else 0
            assert math.isclose(cut["sumAreaMM2"], area * (half_width**2 - inner**2), abs_tol=0.001), cut
            assert math.dist(cut["centroidMM"], [0, 0, 46]) < 1e-4

        model = s.apply(plan)
        check(model, 10)
        # Eleven millimeters fits both ends but closes the throat between them.
        s.preview("edit_loft", "failed", featureID=loft["featureID"], wallThickness=11)
        changed = s.edit("set_parameters", parameters=parameters(8))
        check(changed, 16)
        opened = s.reopen(scratch / "Paired polygon venturi.maccad")
        check(opened, 16)
        ready = s.preview("edit_loft", featureID=loft["featureID"], sections=[outlet["featureID"], mouth["featureID"]], solid=True)
        check(s.apply(ready), 16, wall=0)
        s.save()


def check_twisted_polygon_loft(client, scratch):
    with Doc.new(client) as s:
        parameters = lambda turn: [param("turn", turn, "angle")]

        def create(turn, status):
            steps = [step("set_parameters", parameters=parameters(turn))]
            for key, z, angle in [("base", 0, 10), ("mid", 30, "10 deg + turn"), ("top", 60, "10 deg + 2 * turn")]:
                rim = dict(id="rim", shape="regularPolygon", x=0, y=0, sides=6, inscribedDiameter=24, angleDegrees=angle)
                steps.append(step("create_sketch_geometry", key, plane="XY", offset=z, entities=[], profiles=[rim]))
            steps.append(step("loft", sections=["$base", "$mid", "$top"]))
            return s.steps(steps, status)

        failed = create(30, "failed")
        assert "Step 5" in failed["message"] and not s.features()
        plan = create(18, "ready")
        loft = plan["results"][-1]
        assert loft["solid"] and len(loft["sections"]) == 3
        model = s.apply(plan)

        def check(model, turn, inner_apothem=0):
            body, = model["bodies"]
            assert body["id"] == loft["bodyID"] and body["featureID"] == loft["featureID"]
            # Linear interpolation of corresponding vertices gives a quadratic section area.
            area = 6 * math.tan(math.pi / 6) * (12**2 - inner_apothem**2)
            volume = 60 * area * (2 + math.cos(math.radians(turn))) / 3
            assert math.isclose(body["volumeMM3"], volume, rel_tol=1e-7), (body, volume)

        check(model, 18)

        def preview(**options):
            change = s.call("edit_loft", revision=model["revision"], featureID=loft["featureID"], **options)
            return s.wait_plan(change, "ready")

        # Removing the middle station makes the 36° turn equivalent to a shorter −24° turn.
        short = preview(sections=loft["sections"][::2])
        check(short, -24)
        s.cancel(short)
        hollow = preview(wallThickness=2)
        check(s.apply(hollow), 18, 10)
        opened = s.reopen(scratch / "Twisted hexagonal loft.maccad")
        check(opened, 18, 10)
        check(s.edit("set_parameters", parameters=parameters(8)), 8, 10)
        s.save()


def check_edit_loft(client, scratch):
    with Doc.new(client) as s:
        s.set_params(param("wall", 1))
        steps = [step("create_sketch", key, plane="XY", shape="circle", radius=6, offset=z, origin=[x, 0])
                 for key, x, z in [("a", 0, 0), ("middle", 9, 15), ("b", 0, 30)]]
        steps += [step("create_sketch_geometry", "path", plane="XZ", entities=[
                      dict(id="s", type="spline", start=[6, 0], control1=[18, 10], control2=[18, 20], end=[6, 30])]),
                  step("loft", "duct", sections=["$a", "$b"], wallThickness="wall"),
                  step("body_pattern", target="$duct.bodyID", plane="XY", pattern=dict(type="rectangular", columns=2, rows=1, columnSpacing=40))]
        plan, saved = s.run_steps(steps)
        a, middle, b, path, duct = [item["featureID"] for item in plan["results"][:5]]
        ids = [body["id"] for body in saved["bodies"]]
        assert len(ids) == 2 and math.isclose(saved["bodies"][0]["volumeMM3"], 330 * math.pi)
        original = s.manifest()
        for fields in [dict(removeGuide=True, guideRail=path), dict(wallThickness=2, solid=True),
                       dict(guideRail=a), dict(wallThickness="wall + 15 mm"), dict(sections=[a, path])]:
            s.preview("edit_loft", "failed", featureID=duct, **fields)
            assert s.manifest() == original
        candidate = s.preview("edit_loft", featureID=duct, sections=[a, middle, b], guideRail=path)
        result = candidate["results"][0]
        assert result["sections"] == [a, middle, b] and result["guideRail"] == path
        assert result["mode"] == "newBody" and result["wallThickness"] == 1 and not result["solid"] and s.manifest() == original
        s.apply(candidate)
        changed = s.set_params(param("wall", 2))
        assert [body["id"] for body in changed["bodies"]] == ids and math.isclose(changed["bodies"][0]["maximumMM"][0], 15, abs_tol=1e-4)
        assert all(math.isclose(body["volumeMM3"], 600 * math.pi, abs_tol=1e-4) for body in changed["bodies"])
        _, solid = s.run("edit_loft", featureID=duct, sections=[b, a], solid=True, removeGuide=True)
        assert [body["id"] for body in solid["bodies"]] == ids and all(math.isclose(body["volumeMM3"], 1080 * math.pi) for body in solid["bodies"])
        assert s.undo()["bodies"] == changed["bodies"]
        assert s.reopen(scratch / "Edited duct.maccad")["bodies"] == changed["bodies"]

    # The active version now belongs to the loft. Editing must retain the earlier stock version.
    for mode, height in [("join", 2), ("cut", -4)]:
        with Doc.new(client) as s:
            steps = [step("create_sketch", "base", plane="XY", shape="rectangle", origin=[-15, -15], width=30, height=30),
                     step("extrude", "stock", sketch="$base", distance=10),
                     *[step("create_sketch", key, plane="XY", shape="circle", radius=6, offset=z) for key, z in [("a", 6), ("b", 12)]],
                     step("loft", "tool", sections=["$a", "$b"], mode=mode, target="$stock.bodyID"),
                     step("edit_loft", featureID="$tool", wallThickness=2)]
            plan = s.steps(steps)
            stock, original, edited = (plan["results"][i] for i in [1, 4, 5])
            assert original["featureID"] == edited["featureID"] and edited["mode"] == mode
            assert edited["targetVersions"] == [dict(bodyID=stock["bodyID"], featureID=stock["featureID"])]
            assert edited["bodies"][0]["id"] == stock["bodyID"]
            assert math.isclose(edited["bodies"][0]["volumeMM3"], 9000 + height * math.pi * 20, abs_tol=1e-4)
            s.cancel(plan)


def check_guided_loft_and_shell(client, scratch):
    with Doc.new(client) as s:
        def check_loft(plan_steps, volume=None, max_x=None, max_y=None, status="ready"):
            proof = s.steps(plan_steps, status)
            if status != "ready":
                return proof
            (body,) = proof["bodies"]
            if volume is not None:
                assert math.isclose(body["volumeMM3"], volume, abs_tol=1e-4), body
            if max_x is not None:
                assert math.isclose(body["maximumMM"][0], max_x, abs_tol=1e-4), body
            if max_y is not None:
                assert math.isclose(body["maximumMM"][1], max_y, abs_tol=1e-4), body
            s.cancel(proof)
            return body

        steps = [
            step("create_sketch", "a", shape="circle", plane="XY", radius=6),
            step("create_sketch", "b", shape="circle", plane="XY", radius=6, offset=30),
            step("create_sketch_geometry", "rail", plane="XZ", entities=[
                {"id": "guide", "type": "spline", "start": [6, 0], "control1": [18, 10], "control2": [18, 20], "end": [6, 30]}]),
            step("loft", sections=["$a", "$b"], guideRail="$rail", wallThickness=1),
        ]
        check_loft(steps, math.pi * 11 * 30, max_x=15)
        mid = step("create_sketch", "mid", shape="circle", plane="XY", origin=[5, 0], radius=10, offset=15)
        guided = step("loft", sections=["$a", "$mid", "$b"], guideRail="$rail", wallThickness=1)
        check_loft(steps[:3] + [mid, guided], math.pi * 450)
        rails = steps[2]["arguments"]["entities"]
        opposite_up = dict(id="opposite", type="spline", start=[-6, 0], control1=[-6, 10], control2=[-6, 20], end=[-6, 30])
        rails.append(dict(id="opposite", type="spline", start=[-6, 30], control1=[-6, 20], control2=[-6, 10], end=[-6, 0]))
        bulge = check_loft(steps, math.pi * 17 * 30, max_y=10.5)
        # The existing middle section meets the first rail but misses the second by 1 mm.
        multi = steps[:3] + [mid, guided]
        check_loft(multi, status="failed")
        mid["arguments"].update(origin=[4.5, 0], radius=10.5)
        check_loft(multi, bulge["volumeMM3"])
        for section in steps[:2]:
            args = section["arguments"]
            args.pop("radius")
            args.update(shape="rectangle", width=12, height=8, origin=[-6, -4])
        check_loft(steps, 48 * 30)
        rails.pop()
        # Reverse the spline to verify the profile order and rail direction are independent.
        steps[2]["arguments"]["entities"][0].update(start=[6, 30], control1=[18, 20], control2=[18, 10], end=[6, 0])
        check_loft(steps, 36 * 30, max_x=15)

        # A solid rectangular loft has two bowed walls and four planar faces.
        with Doc.new(client) as sample:
            solid = dict(steps[-1], arguments=dict(sections=["$a", "$b"], guideRail="$rail"))
            _, stock = sample.run_steps(steps[:3] + [solid])
            body = stock["bodies"][0]["id"]
            faces = sample.call("get_topology", body=body, kind="face", filter={"surface": "freeform"}, expectedCount=2)["items"]
            for face in faces:
                args = dict(opening=face["selector"], thickness=2, preview=True)
                sample.edit("shell", method="offset", error=True, **args)
                layer = sample.edit("shell", method="thickenOutward", **args)
                assert layer["bodies"][0]["id"] == body and layer["bodies"][0]["solidCount"] == 1
            sample.save(scratch / "Freeform loft.maccad")
        mid["arguments"] = dict(shape="rectangle", plane="XY", origin=[-5, -6], width=20, height=12, offset=15)
        for y, expected in [(-4, "failed"), (-6, "ready")]:
            mid["arguments"]["origin"][1] = y
            check_loft(steps[:3] + [mid, guided], 1440, status=expected)
        for section in steps[:2]:
            section["command"] = "maccad_create_sketch_geometry"
            section["arguments"] = dict(plane="XY", offset=section["arguments"].get("offset", 0), entities=[], profiles=[
                dict(id="rim", shape="regularPolygon", x=0, y=0, diameter=12, sides=6, orientation="vertexRight")])
        check_loft(steps, 6 * math.tan(math.pi / 6) * (12 * math.cos(math.pi / 6) - 1) * 30, max_x=15)
        hex_mid = step("create_sketch_geometry", "mid", plane="XY", offset=15, entities=[], profiles=[
            dict(id="rim", shape="regularPolygon", x=5, y=0, diameter=20, sides=6, orientation="vertexRight")])
        check_loft(steps[:3] + [hex_mid, guided], 30 * 6 * math.tan(math.pi / 6) * (16 * math.cos(math.pi / 6) - 1))
        rails.append(opposite_up)
        check_loft(steps, 6 * math.tan(math.pi / 6) * (18 * math.cos(math.pi / 6) - 1) * 30, max_y=10.5 * math.cos(math.pi / 6))
        rails.pop()
        for section in steps[:2]:
            section["arguments"]["profiles"] = [
                dict(id="rim", shape="roundedRectangle", anchor="center", x=0, y=0, width=12, height=8, radius=2)]
        check_loft(steps, (36 - 3 * (4 - math.pi)) * 30, max_x=15)
        throat = step("create_sketch", "mid", shape="circle", plane="XY", origin=[9, 0], radius=6, offset=15)
        check_loft(steps[:3] + [throat, guided], 15 * (36 - 3 * (4 - math.pi) + 11 * math.pi))
        rails.append(opposite_up)
        check_loft(steps, (48 - 3 * (4 - math.pi)) * 30)
        rails.pop()
        steps[1].update(command="maccad_create_sketch", arguments=dict(plane="XY", shape="circle", radius=6, offset=30))
        # For a 1 mm wall, the annular area varies linearly between the two end areas.
        bell = check_loft(steps, 15 * (36 - 3 * (4 - math.pi) + 11 * math.pi), max_x=15)
        rails.append(opposite_up)
        check_loft(steps, bell["volumeMM3"] + 360)
        rails.pop()
        steps[2]["arguments"]["entities"][0]["start"] = [-6, 30]
        check_loft(steps, status="failed")
        steps[2]["arguments"]["entities"][0]["start"] = [6, 30]
        steps[0].update(command="maccad_create_sketch", arguments=dict(plane="XY", shape="rectangle", width=12, height=8, origin=[-6, -4]))
        k = math.sqrt(2) * (math.pi / 4 + 0.5)
        adapter = check_loft(steps, 30 * ((36 + 11 * math.pi) / 3 + k * (6 * 20 - 5 * 16) / 6))
        rails.append(opposite_up)
        check_loft(steps, adapter["volumeMM3"] + 30 * (0.9 * (4 + math.pi) + 0.6 * 4 * k))
        rails.pop()
        check_loft(steps[:3] + [throat, guided], adapter["volumeMM3"] / 2 + 15 * 11 * math.pi)
        sketch = s.edit("create_sketch", shape="rectangle", plane="XY", width=20, height=14)
        blank = s.edit("extrude", sketch=sketch["feature"]["id"], distance=8)
        (stock,) = blank["bodies"]
        args = dict(document=s.id, revision=blank["revision"], method="offset", thickness=1,
                    opening={"body": stock["id"], "cap": "end"})
        client.call("shell", error=True, floorThickness=2, **args)
        faces = [f["selector"] for f in s.call("get_topology", kind="face", body=stock["id"])["items"]]
        planes = [(f, s.call("get_planar_face", **f)["normal"]) for f in faces]
        ends = [f for f, normal in planes if abs(normal[0]) > 0.99]
        channel = client.call("shell", preview=True, additionalOpenings=ends, **args)
        assert len(ends) == 2 and math.isclose(channel["bodies"][0]["volumeMM3"], 20 * (14 * 8 - 12 * 7))
        others = [f for f, normal in planes if normal[2] < 0.99]
        client.call("shell", error=True, additionalOpenings=others, **args)
        shell = client.call("shell", **args)
        assert shell["bodies"][0]["id"] == stock["id"]
        assert math.isclose(shell["bodies"][0]["volumeMM3"], 20 * 14 * 8 - 18 * 12 * 7, abs_tol=1e-5), shell
        s.save(scratch / "offset.maccad")


def check_solid_operations(client, scratch):
    with Doc.new(client) as s:
        steps = [
            step("create_sketch", "a", plane="XY", shape="rectangle", width=20, height=10),
            step("extrude", "plate", sketch="$a", distance=8),
            step("create_sketch", "b", plane="XY", shape="rectangle", origin=[15, 0], width=10, height=10),
            step("extrude", sketch="$b", distance=8),
        ]
        ready, _ = s.run_steps(steps)
        plate, tool = [ready["results"][i]["bodyID"] for i in (1, 3)]
        baseline = s.manifest()
        stage = lambda command, expected="ready", **fields: s.preview(command, expected, target=plate, **fields)

        def cancel(proof):
            s.cancel(proof)
            assert s.manifest() == baseline

        def compare(feature, frames):
            reply = s.call_with_content("compare_feature", featureID=feature, includeImages=True)
            text, *images = reply["content"]
            result = reply["structuredContent"]
            assert text["type"] == "text" and json.loads(text["text"]) == result
            assert result["imageFrames"] == frames and len(images) == len(frames)
            for image in images:
                assert image["type"] == "image" and image["mimeType"] == "image/png"
                data = base64.b64decode(image["data"], validate=True)
                assert data[:8] == PNG_SIGNATURE and struct.unpack(">II", data[16:24]) == (192, 192)
            if len(images) == 2:
                assert images[0]["data"] != images[1]["data"]
            return result

        seed = compare(ready["results"][1]["id"], ["after"])
        assert seed["before"]["bodyCount"] == 0 and seed["addedBodyIDs"] == [plate] and math.isclose(seed["volumeChangeMM3"], 1600)
        s.call("compare_feature", featureID=plate, error=True)
        operations = [step("boolean", "merged", target=plate, operation="union", tools=[tool]),
                      step("compare_feature", featureID="$merged.featureID")]
        proof = s.steps(operations)
        report = proof["results"][1]
        assert not report["imageFrames"] and report["changedBodyIDs"] == [plate] and report["removedBodyIDs"] == [tool]
        assert report["before"]["bodyCount"] == 2 and report["after"]["solidCount"] == 1 and math.isclose(report["volumeChangeMM3"], -400)
        cancel(proof)
        operations[1]["arguments"]["includeImages"] = True
        s.steps(operations, "failed")
        stage("boolean", "failed", operation="cut", tools=[tool, tool])
        stage("boolean", "failed", operation="union", tools=[plate])
        stage("split_body", "failed", plane="XY", sketch=ready["results"][0]["id"], offset=3)
        stage("split_body", "failed", plane="XY", offset=3, featureID=ready["results"][3]["id"])
        for op, volume in [("union", 2000), ("intersect", 400), ("cut", 1200)]:
            proof = stage("boolean", operation=op, tools=[tool], keepTools=True)
            bodies = {body["id"]: body for body in proof["bodies"]}
            assert set(bodies) == {plate, tool} and math.isclose(bodies[plate]["volumeMM3"], volume)
            cancel(proof)
        face = {"body": plate, "featureID": ready["results"][1]["id"], "cap": "end"}
        proof = stage("split_body", face=face, offset=-3, result="keepPositive")
        result = proof["results"][0]
        assert "negativeBodyID" not in result and result["positiveBodyID"] != plate and math.isclose(result["bodies"][0]["volumeMM3"], 600)
        cancel(proof)
        proof = stage("split_body", sketch=ready["results"][0]["id"], offsetFormula="3 mm", result="keepNegative")
        result = proof["results"][0]
        assert "positiveBodyID" not in result and result["negativeBodyID"] == plate and math.isclose(result["bodies"][0]["volumeMM3"], 600)
        cancel(proof)
        circle = dict(type="circular", center=[0, 0], count=4, sweepDegrees=360)
        stage("body_pattern", "failed", plane="XY", face=face, pattern=circle)
        stage("body_pattern", "failed", plane="XY", pattern=circle, formulas={"rows": "2"})
        stage("body_pattern", "failed", face=face, pattern=circle, keepOrientation=True)
        stage("body_pattern", "failed", plane="XY", keepOrientation=True, pattern=dict(type="rectangular", columns=2, rows=1, columnSpacing=20))
        proof = stage("body_pattern", face=face, pattern=dict(circle, center=[30, 0]), keepOrientation=True)
        fixed_ids = set(proof["results"][0]["copyBodyIDs"])
        assert len(fixed_ids) == 3
        for body in proof["bodies"]:
            if body["id"] in fixed_ids:
                assert math.dist([hi - lo for hi, lo in zip(body["maximumMM"], body["minimumMM"])], [20, 10, 8]) < 1e-6
        cancel(proof)
        proof = stage("body_pattern", face=face, pattern=circle)
        copies = proof["results"][0]["copyBodyIDs"]
        assert len(set(copies)) == 3 and plate not in copies
        cancel(proof)
        proof = stage("body_pattern", plane="XY", result="joinSource", formulas={"columnSpacing": "12 mm"},
                      pattern=dict(type="rectangular", columns=2, rows=1, columnSpacing=10))
        result = proof["results"][0]
        assert result["bodyID"] == plate and not result["copyBodyIDs"] and math.isclose(result["bodies"][0]["volumeMM3"], 32 * 10 * 8)
        applied = s.apply(proof)
        comparison = compare(result["featureID"], ["before", "after"])
        assert comparison["changedBodyIDs"] == [plate] and comparison["revision"] == applied["revision"]
        assert math.isclose(comparison["volumeChangeMM3"], 12 * 10 * 8)
        assert s.call("compare_feature", featureID=result["featureID"]) == dict(comparison, imageFrames=[])
        assert s.reopen(scratch / "Joined pattern.maccad")["bodies"] == applied["bodies"]
        feature = result["featureID"]
        revise = lambda expected="ready", **changes: s.apply_edit("edit_body_pattern", expected, featureID=feature, **changes)
        revise("failed", keepOrientation=True)
        revise("failed", formulas={"instances": "3"})
        assert math.isclose(revise(formulas={"columnSpacing": "14 mm"})["bodies"][0]["volumeMM3"], 34 * 10 * 8)
        separate = revise(result="newBody")
        copy, = separate["copyBodyIDs"]
        assert math.isclose(body_by_id(separate, copy)["minimumMM"][0], 14)
        orbit = revise(pattern=circle, keepOrientation=True)
        assert orbit["keepOrientation"] and len(orbit["copyBodyIDs"]) == 3
        revise("failed", omittedPositions=[dict(instance=1)])
        revise("failed", omittedPositions=[dict(instance=2)] * 2)
        revise("failed", omittedPositions=[dict(instance=i) for i in (2, 3, 4)])
        gap = revise(omittedPositions=[dict(instance=3)])
        assert gap["omittedPositions"] == [dict(instance=3)] and gap["copyBodyIDs"] == orbit["copyBodyIDs"][::2]
        turning = revise(keepOrientation=False, omittedPositions=[])
        assert not turning["keepOrientation"] and turning["copyBodyIDs"] == orbit["copyBodyIDs"]
        assert revise(pattern=dict(type="rectangular", columns=2, rows=1, columnSpacing=11))["copyBodyIDs"] == [copy]
        joined = revise(result="joinSource")
        assert joined["bodyID"] == plate and math.isclose(joined["bodies"][0]["volumeMM3"], 31 * 10 * 8)
        s.save()


def check_solid_grid_angle(client, scratch):
    with Doc.new(client) as sess:
        rake = lambda degrees: [param("rake", degrees, "angle")]
        pair = dict(type="rectangular", columns=2, rows=1, columnSpacing=12)
        grid = dict(pair, rows=2, rowSpacing=-8)
        omissions = [dict(row=1, column=2), dict(row=2, column=1)]
        steps = [
            step("set_parameters", parameters=rake(20)),
            step("create_sketch", "base", plane="XY", shape="rectangle", origin=[-40, -40], width=80, height=80),
            step("extrude", "plate", sketch="$base", distance=10),
            step("hole", placement=dict(type="face", face=dict(body="$plate.bodyID", cap="end"), origin="faceCentroid", center=[0, 0]), depth=dict(type="throughAll"), diameter=4, pattern=pair, formulas=dict(gridAngle="rake")),
            step("create_sketch", "port", plane="XY", shape="circle", origin=[-24, -15], radius=1.5),
            step("extrude", sketch="$port", mode="cut", target="$plate.bodyID", distance=10, pattern=pair, formulas=dict(gridAngle="rake")),
            step("create_sketch", "groove", plane="XY", shape="rectangle", origin=[1, 16], width=1, height=3),
            step("revolve", sketch="$groove", axis=dict(type="sketchY"), angleDegrees=360, mode="cut", target="$plate.bodyID", pattern=dict(pair, angleDegrees=90)),
            step("create_sketch", "tab", plane="XY", shape="rectangle", origin=[50, 0], width=3, height=2),
            step("extrude", "source", sketch="$tab", distance=4),
            step("body_pattern", target="$source.bodyID", plane="XY", pattern=grid, omittedPositions=omissions, formulas=dict(gridAngle="rake"))]
        ready = sess.steps(steps)
        results = ready["results"]
        plate = results[2]["bodyID"]
        pattern = results[-1]
        copy, = pattern["copyBodyIDs"]
        assert all(math.isclose(results[i]["gridAngleDegrees"], 20) for i in (3, 5, 10))
        assert math.isclose(results[7]["gridAngleDegrees"], 90)
        applied = sess.apply(ready)

        def check(degrees, model):
            c, s = math.cos(math.radians(degrees)), math.sin(math.radians(degrees))
            dx, dy = 12*c + 8*s, 12*s - 8*c
            bodies = {body["id"]: body for body in model["bodies"]}
            assert_body_bounds(bodies[copy], [50+dx, dy, 0], [53+dx, dy+2, 4])
            # Four through bores and two half-annular grooves in the underside.
            assert math.isclose(bodies[plate]["volumeMM3"], 64000 - 134*math.pi, abs_tol=1e-5)
            sess.call("get_topology", body=plate, kind="edge", expectedCount=1,
                 filter=dict(curve="circle", radiusMM=1.5, nearPointMM=[-24+12*c, -15+12*s, 10], withinMM=0.001))

        check(20, applied)
        check(0, sess.edit("set_parameters", parameters=rake(0)))
        opened = sess.reopen(scratch / "Solid grid angle.maccad")
        changed = sess.edit("set_parameters", parameters=rake(-20))
        check(-20, changed)

        def edit(expected, **args):
            plan = sess.call("edit_body_pattern", revision=changed["revision"], featureID=pattern["featureID"], **args)
            return sess.wait_plan(plan, expected)

        sess.call("edit_body_pattern", revision=changed["revision"], featureID=pattern["featureID"],
             pattern=dict(grid, angleDegrees=361), schema_error=True)
        edit("failed", formulas=dict(gridAngle="1 mm"))
        edit("failed", pattern=dict(type="circular", count=3, center=[0, 0], sweepDegrees=360),
             formulas=dict(gridAngle="rake"))
        plan = edit("ready", formulas=dict(gridAngle="90 deg"))
        result, = plan["results"]
        assert result["copyBodyIDs"] == [copy] and result["omittedPositions"] == omissions
        assert math.isclose(result["gridAngleDegrees"], 90)
        assert_body_bounds(body_by_id(result, copy), [58, 12, 0], [61, 14, 4])
        sess.apply(plan)
        sess.save()


def check_helical_body_pattern(client, scratch):
    with Doc.new(client) as s:
        helix = dict(type="helical", center=[0, 0], count=6, angleStepDegrees=12, axialStep=3)
        circle = dict(type="circular", center=[0, 0], count=4, sweepDegrees=360)
        steps = [
            step("set_parameters", parameters=[
                param("index_angle", "90 deg", "angle"),
                param("spacing", "4 mm")]),
            step("create_sketch", "tab", plane="XY", shape="rectangle", origin=[8, -1], width=4, height=2),
            step("extrude", "source", sketch="$tab", distance=2),
            step("body_pattern", target="$source.bodyID", plane="XY", pattern=helix, omittedPositions=[dict(instance=3)], formulas=dict(angleStepDegrees="index_angle", axialStep="spacing"))]
        plan = s.steps(steps)
        source, pattern = plan["results"][-2:]
        assert pattern["count"] == 6 and pattern["center"] == [0, 0] and pattern["axialStep"] == 4
        assert math.isclose(pattern["angleStepDegrees"], 90) and not pattern["keepOrientation"]
        bodies = {b["id"]: b for b in pattern["bodies"]}
        second, fourth, fifth, sixth = pattern["copyBodyIDs"]
        # Omission leaves the original angular and axial indices intact, including past a full turn.
        assert_body_bounds(bodies[second], [-1, 8, 4], [1, 12, 6])
        assert_body_bounds(bodies[fourth], [-1, -12, 12], [1, -8, 14])
        assert_body_bounds(bodies[fifth], [8, -1, 16], [12, 1, 18])
        assert_body_bounds(bodies[sixth], [-1, 8, 20], [1, 12, 22])
        applied = s.apply(plan)
        saved = s.reopen(scratch / "Helical body pattern.maccad")
        assert saved["bodies"] == applied["bodies"]
        edit = lambda expected="ready", **changes: s.apply_edit("edit_body_pattern", expected, featureID=pattern["featureID"], **changes)
        edit("failed", pattern=dict(helix, axialStep=0))
        edit("failed", pattern=dict(helix, sweepDegrees=360))
        edit("failed", formulas=dict(sweep="20 deg"))
        edit("failed", pattern=dict(circle, axialStep=4))
        fixed = edit(keepOrientation=True, formulas=dict(axialStep="-spacing"))
        assert fixed["copyBodyIDs"] == pattern["copyBodyIDs"] and fixed["omittedPositions"] == [dict(instance=3)]
        assert fixed["axialStep"] == -4 and math.isclose(fixed["angleStepDegrees"], 90)
        assert_body_bounds(body_by_id(fixed, second), [-2, 9, -4], [2, 11, -2])
        reversed_turn = edit(formulas=dict(angleStepDegrees="-index_angle"))
        assert_body_bounds(body_by_id(reversed_turn, second), [-2, -11, -4], [2, -9, -2])
        orbit = edit(pattern=circle)
        assert "axialStep" not in orbit and "angleStepDegrees" not in orbit and orbit["omittedPositions"] == []
        assert_body_bounds(body_by_id(orbit, second), [-2, 9, 0], [2, 11, 2])
        edit("failed", formulas=dict(angleStepDegrees="45 deg"))
        # Two 4 x 2 x 2 tabs overlap by 2 x 2 x 1 when twisted about their own center.
        joined = edit(pattern=dict(helix, count=2, center=[10, 0], angleStepDegrees=90, axialStep=1),
                      keepOrientation=False, result="joinSource")
        assert not joined["copyBodyIDs"] and joined["bodyID"] == source["bodyID"]
        assert math.isclose(joined["bodies"][0]["volumeMM3"], 28)
        s.save()


def check_path_pattern(client, scratch):
    with Doc.new(client) as s:
        def stations(value):
            return dict(name="stations", kind="number", formula=dict(text=str(value), lengthUnit="mm"))

        body = lambda record, key: body_by_id(record, key)
        steps = [
            step("set_parameters", parameters=[stations(4)]),
            step("create_sketch", "tab", plane="XY", shape="rectangle", origin=[8, -1], width=4, height=2),
            step("extrude", "seed", sketch="$tab", distance=2),
            step("create_sketch_geometry", "routes", plane="XY", entities=[
                dict(id="run", type="line", start=[0, 20], end=[4, 20]),
                dict(id="curve", type="spline", start=[0, 30], control1=[1, 30], control2=[3, 30], end=[12, 30])]),
            step("create_sketch_geometry", "loop", plane="XY", entities=[
                dict(id="ring", type="circle", center=[0, 0], radius=10),
                dict(id="axis", type="line", start=[0, 0], end=[10, 0], construction=True)]),
            step("path_pattern", target="$seed.bodyID", sketch="$loop", count=3, formulas=dict(count="stations"), omittedInstances=[3])]
        plan = s.steps(steps)
        seed, paths, loop, pattern = plan["results"][-4:]
        assert pattern["sketch"] == loop["id"] and pattern["entity"] == loop["entityIDs"]["ring"]
        assert pattern["count"] == 4 and pattern["omittedInstances"] == [3] and not pattern["keepOrientation"]
        second, fourth = pattern["copyBodyIDs"]
        assert_body_bounds(body(pattern, second), [-1, 8, 0], [1, 12, 2])
        assert_body_bounds(body(pattern, fourth), [-1, -12, 0], [1, -8, 2])
        applied = s.apply(plan)
        saved = s.reopen(scratch / "Path pattern.maccad")
        assert saved["bodies"] == applied["bodies"]
        edit = lambda expected="ready", **changes: s.apply_edit("path_pattern", expected, replace=pattern["featureID"], **changes)
        edit("failed", target=second)
        edit("failed", entity=loop["entityIDs"]["axis"])
        edit("failed", sketch=paths["id"])
        edit("failed", omittedInstances=[2, 2])
        edit("failed", formulas=dict(count="3.5"))
        clockwise = edit(reverse=True, keepOrientation=True, omittedInstances=[])
        assert clockwise["reverse"] and clockwise["copyBodyIDs"][::2] == [second, fourth]
        assert_body_bounds(body(clockwise, second), [-2, -11, 0], [2, -9, 2])
        reduced = s.set_params(stations(2))
        assert len(reduced["bodies"]) == 2
        assert_body_bounds(body(reduced, second), [-12, -1, 0], [-8, 1, 2])
        assert_body_bounds(body(reduced, seed["bodyID"]), [8, -1, 0], [12, 1, 2])

        # Reversing an open segment advances from its end without snapping the seed to the sketch.
        joined = edit(sketch=paths["id"], entity=paths["entityIDs"]["run"], count=3, result="joinSource")
        assert not joined["copyBodyIDs"] and joined["bodyID"] == seed["bodyID"]
        assert_body_bounds(joined["bodies"][0], [4, -1, 0], [12, 1, 2])
        assert math.isclose(joined["bodies"][0]["volumeMM3"], 32)
        # Half the length of this straight cubic is 6 mm, while evaluating it at t=0.5 gives 3 mm.
        spaced = edit(entity=paths["entityIDs"]["curve"], reverse=False, result="newBody")
        assert spaced["count"] == 3 and spaced["copyBodyIDs"] == clockwise["copyBodyIDs"][:2]
        assert_body_bounds(body(spaced, second), [14, -1, 0], [18, 1, 2])
        assert_body_bounds(body(spaced, spaced["copyBodyIDs"][1]), [20, -1, 0], [24, 1, 2])
        s.save()


def check_point_pattern(client, scratch):
    with Doc.new(client) as s:
        spread = lambda value: param("spread", value)
        body = lambda model, key: body_by_id(model, key)
        layout = dict(plane="XY", offset=8, entities=[
            dict(id="datum", type="point", position=[5, 5]),
            dict(id="ring", type="circle", center=[26, 15], radius=2),
            dict(id="bend", type="arc", center=[2, 19], radius=1, startAngleDegrees=0, sweepDegrees=90),
            dict(id="near", type="point", position=[7, 5]),
            dict(id="rail", type="line", start=[0, 0], end=[10, 0])],
            constraints=[dict(id="spacing", type="fixPoint", references=[dict(entity="ring", role="center")],
                              value=[26, 15], xFormula="spread")])
        steps = [
            step("set_parameters", parameters=[spread(26)]),
            step("create_sketch", "tab", plane="XY", shape="rectangle", origin=[10, 7], width=4, height=2),
            step("extrude", "seed", sketch="$tab", distance=3),
            step("create_sketch_geometry", "layout", **layout),
            step("point_pattern", target="$seed.bodyID", sketch="$layout", centers=["$layout.entityIDs.datum", "$layout.entityIDs.ring", "$layout.entityIDs.bend"]),
            step("create_sketch_geometry", plane="XY", entities=layout["entities"][:2])]
        plan = s.steps(steps)
        seed, sketch, pattern, late = plan["results"][-4:]
        ids = sketch["entityIDs"]
        assert pattern["sketch"] == sketch["id"] and pattern["centers"] == [ids["datum"], ids["ring"], ids["bend"]]
        assert pattern["count"] == 3 and pattern["result"] == "newBody"
        assert pattern["inputVersions"] == [dict(bodyID=seed["bodyID"], featureID=seed["featureID"])]
        ring, bend = pattern["copyBodyIDs"]
        model = s.apply(plan)
        assert_body_bounds(body(model, seed["bodyID"]), [10, 7, 0], [14, 9, 3])
        assert_body_bounds(body(model, ring), [31, 17, 0], [35, 19, 3])
        assert_body_bounds(body(model, bend), [7, 21, 0], [11, 23, 3])
        edit = lambda expected="ready", **args: s.apply_edit("point_pattern", expected, replace=pattern["featureID"], **args)
        edit("failed", target=ring)
        edit("failed", featureID=late["featureID"])
        edit("failed", centers=[ids["datum"], ids["rail"]])
        edit("failed", sketch=late["id"], centers=[late["entityIDs"]["datum"], late["entityIDs"]["ring"]])
        order = [ids["datum"], ids["bend"], ids["ring"]]
        assert edit(centers=order)["copyBodyIDs"] == [bend, ring]
        opened = s.reopen(scratch / "Point pattern.maccad")
        moved = s.set_params(spread(32))
        assert_body_bounds(body(moved, ring), [37, 17, 0], [41, 19, 3])
        assert_body_bounds(body(moved, bend), [7, 21, 0], [11, 23, 3])
        joined = edit(result="joinSource", centers=[ids["datum"], ids["near"]])
        assert joined["bodyID"] == seed["bodyID"] and not joined["copyBodyIDs"]
        assert math.isclose(body(joined, seed["bodyID"])["volumeMM3"], 36)
        assert edit(result="newBody", centers=order)["copyBodyIDs"] == [bend, ring]
        s.save()


def check_connected_path_pattern(client, scratch):
    with Doc.new(client) as s:
        def copy_at(record, index):
            key = record["copyBodyIDs"][index]
            return body_by_id(record, key)

        track = [dict(id="lead", type="line", start=[0, 0], end=[8, 0]),
                 dict(id="bend", type="arc", center=[8, 8], radius=8, startAngleDegrees=-90, sweepDegrees=90),
                 dict(id="exit", type="line", start=[16, 8], end=[16, 16])]
        loop = [dict(id="top", type="arc", center=[0, 0], radius=10, startAngleDegrees=0, sweepDegrees=180),
                dict(id="bottom", type="arc", center=[0, 0], radius=10, startAngleDegrees=180, sweepDegrees=180)]
        steps = [
            step("create_sketch", "tab", plane="XY", shape="rectangle", origin=[-2, -1], width=4, height=2),
            step("extrude", "seed", sketch="$tab", distance=2),
            step("create_sketch_geometry", "loop", plane="XY", entities=loop),
            step("create_sketch_geometry", "track", plane="XY", entities=track),
            step("path_pattern", target="$seed.bodyID", sketch="$track", entity="$track.entityIDs.lead", connected=True, count=5, omittedInstances=[2])]
        plan = s.steps(steps)
        ring, route, pattern = plan["results"][-3:]
        chain = [route["entityIDs"][item["id"]] for item in track]
        assert pattern["connected"] and not pattern["closed"] and pattern["segments"] == chain
        assert math.isclose(pattern["pathLengthMM"], 16 + 4 * math.pi)
        # Position 3 sits halfway round the bend, even with position 2 omitted.
        dx, radius = 8 / math.sqrt(2), 3 / math.sqrt(2)
        assert_body_bounds(copy_at(pattern, 0), [8 + dx - radius, 8 - dx - radius, 0],
                           [8 + dx + radius, 8 - dx + radius, 2], tolerance=1e-6)
        assert_body_bounds(copy_at(pattern, -1), [15, 14, 0], [17, 18, 2])
        applied = s.apply(plan)

        # Extend the sketch. Existing patterns keep the saved segment IDs until explicitly retraced.
        extra = dict(type="addGeometry", geometry=[dict(id="tail", type="line", start=[16, 16], end=[16, 24])])
        ready = s.preview("edit_sketch_geometry", sketch=route["id"], edits=[extra])
        tail = ready["results"][0]["entityIDs"]["tail"]
        changed = s.apply(ready)
        saved = s.reopen(scratch / "Connected path pattern.maccad")
        assert saved["bodies"] == changed["bodies"]
        edit = lambda expected="ready", **changes: s.apply_edit("path_pattern", expected, replace=pattern["featureID"], **changes)
        reversed_path = edit(reverse=True, keepOrientation=True)
        assert reversed_path["segments"] == chain and reversed_path["copyBodyIDs"] == pattern["copyBodyIDs"]
        assert_body_bounds(copy_at(reversed_path, -1), [-18, -17, 0], [-14, -15, 2])
        extended = edit(connected=True)
        assert extended["segments"] == chain + [tail] and math.isclose(extended["pathLengthMM"], 24 + 4 * math.pi)
        assert_body_bounds(copy_at(extended, -1), [-18, -25, 0], [-14, -23, 2])
        edit("failed", entity=chain[1], connected=True)
        edit("failed", sketch=ring["id"], entity=ring["entityIDs"]["top"])
        closed = edit(sketch=ring["id"], entity=ring["entityIDs"]["top"], connected=True, count=4, omittedInstances=[])
        assert closed["closed"] and math.isclose(closed["pathLengthMM"], 20 * math.pi)
        assert len(closed["copyBodyIDs"]) == 3 and closed["reverse"]
        assert_body_bounds(copy_at(closed, 0), [-12, -11, 0], [-8, -9, 2])
        assert_body_bounds(copy_at(closed, -1), [-12, 9, 0], [-8, 11, 2])
        single = edit(connected=False)
        assert not single["closed"] and not single["connected"] and single["segments"] == [ring["entityIDs"]["top"]]
        assert math.isclose(single["pathLengthMM"], 10 * math.pi)
        s.save()


def check_fixed_pitch_path_pattern(client, scratch):
    with Doc.new(client) as s:
        last_copy = lambda record: body_by_id(record, record["copyBodyIDs"][-1])
        steps = [
            step("set_parameters", parameters=[param("stations", "4", "number"), param("spacing", "5 mm")]),
            step("create_sketch", "tab", plane="XY", shape="rectangle", width=2, height=1),
            step("extrude", "seed", sketch="$tab", distance=1),
            step("create_sketch", "loop", plane="XY", shape="circle", radius=10),
            step("create_sketch_geometry", "track", plane="XY", entities=[
                dict(id="lead", type="line", start=[0, 0], end=[7, 0]),
                dict(id="run", type="line", start=[7, 0], end=[20, 0])]),
            step("path_pattern", target="$seed.bodyID", sketch="$track", entity="$track.entityIDs.lead", connected=True, count=3, pitch=4, formulas=dict(count="stations", pitch="spacing"), omittedInstances=[3])]
        plan = s.steps(steps)
        loop, _, pattern = plan["results"][-3:]
        assert pattern["count"] == 4 and not pattern["fit"] and pattern["pitchMM"] == pattern["spacingMM"] == 5
        assert len(pattern["copyBodyIDs"]) == 2
        assert_body_bounds(last_copy(pattern), [15, 0, 0], [17, 1, 1])
        applied = s.apply(plan)
        saved = s.reopen(scratch / "Fixed pitch path pattern.maccad")
        assert saved["bodies"] == applied["bodies"]
        edit = lambda expected="ready", **changes: s.apply_edit("path_pattern", expected, replace=pattern["featureID"], **changes)
        edit("failed", fit=True, pitch=5)
        edit("failed", fit=True, formulas=dict(pitch="spacing"))
        edit("failed", pitch=7, omittedInstances=[4])  # An omitted last position must still fit.
        adjusted = edit(reverse=True, formulas=dict(pitch="spacing + 1 mm"))
        assert adjusted["pitchMM"] == 6 and adjusted["copyBodyIDs"] == pattern["copyBodyIDs"]
        assert len(s.features()[-1]["expressions"]) == 2
        assert_body_bounds(last_copy(adjusted), [-18, 0, 0], [-16, 1, 1])
        shorter = edit(count=3, omittedInstances=[])
        assert shorter["spacingMM"] == 6
        assert len(s.features()[-1]["expressions"]) == 1
        assert_body_bounds(last_copy(shorter), [-12, 0, 0], [-10, 1, 1])
        fitted = edit(fit=True)
        assert fitted["fit"] and "pitchMM" not in fitted and fitted["spacingMM"] == 10
        assert_body_bounds(last_copy(fitted), [-20, 0, 0], [-18, 1, 1])
        feature = s.features()[-1]
        assert not feature.get("expressions") and "pitch" not in feature["parameters"]
        edit("failed", fit=False)
        edit("failed", formulas=dict(pitch="spacing"))

        # Reserve 0.001 mm at the seam. Fixed spacing can cover a partial circle.
        circle = dict(sketch=loop["id"], connected=False, reverse=False, keepOrientation=True)
        edit("failed", **circle, pitch=(20 * math.pi - 0.0005) / 2)
        partial = edit(**circle, pitch=5 * math.pi)
        assert partial["closed"] and math.isclose(partial["spacingMM"], 5 * math.pi)
        assert_body_bounds(last_copy(partial), [-20, 0, 0], [-18, 1, 1])
        edit("failed", endPitch=15 * math.pi - 0.0005)
        varying = edit(endPitch=10 * math.pi)
        assert math.isclose(varying["travelMM"], 15 * math.pi)
        assert_body_bounds(last_copy(varying), [-10, -10, 0], [-8, -9, 1])
        around = edit(fit=True)
        assert math.isclose(around["spacingMM"], 20 * math.pi / 3)
        s.save()


def check_variable_pitch_path_pattern(client, scratch):
    with Doc.new(client) as s:
        exit_pitch = lambda value: param("exit_pitch", value)
        steps = [
            step("set_parameters", parameters=[exit_pitch(8)]),
            step("create_sketch", "tab", plane="XY", shape="rectangle", width=1, height=1),
            step("extrude", "seed", sketch="$tab", distance=1),
            step("create_sketch_geometry", "track", plane="XY", entities=[
                dict(id="run", type="line", start=[0, 0], end=[20, 0])]),
            step("path_pattern", target="$seed.bodyID", sketch="$track", count=5, pitch=2, endPitch=4, formulas=dict(pitch="2 mm", endPitch="exit_pitch"), omittedInstances=[3])]
        plan = s.steps(steps)
        pattern = plan["results"][-1]
        assert pattern["pitchMM"] == pattern["spacingMM"] == 2 and pattern["endPitchMM"] == 8
        assert pattern["travelMM"] == 20 and not pattern["fit"]

        def check_positions(record, positions):
            bodies = {body["id"]: body for body in record["bodies"]}
            ids = pattern["copyBodyIDs"]
            assert len(ids) == len(positions)
            for body_id, x in zip(ids, positions):
                assert_body_bounds(bodies[body_id], [x, 0, 0], [x + 1, 1, 1])

        check_positions(pattern, [2, 12, 20])  # Skip the third position at 6 mm.
        s.apply(plan)
        saved = s.reopen(scratch / "Variable pitch path pattern.maccad")
        changed = s.set_params(exit_pitch(5))
        check_positions(changed, [2, 9, 14])
        edit = lambda expected="ready", **changes: s.apply_edit("path_pattern", expected, replace=pattern["featureID"], **changes)
        edit("failed", count=2)
        edit("failed", endPitch=9, omittedInstances=[5])
        edit("failed", fit=True, endPitch=4)
        edit("failed", endPitch=None, formulas=dict(endPitch="exit_pitch"))
        reversed_path = edit(reverse=True)
        assert len(s.features()[-1]["expressions"]) == 2
        check_positions(reversed_path, [-2, -9, -14])
        decreasing = edit(reverse=False, pitch=5, formulas=dict(endPitch="exit_pitch - 3 mm"))
        assert decreasing["endPitchMM"] == 2 and decreasing["travelMM"] == 14
        check_positions(decreasing, [5, 12, 14])
        fixed = edit(endPitch=None)
        assert fixed["pitchMM"] == 5 and "endPitchMM" not in fixed and fixed["travelMM"] == 20
        assert not s.features()[-1].get("expressions")
        check_positions(fixed, [5, 15, 20])
        edit(endPitch=4, formulas=dict(pitch="2 mm", endPitch="exit_pitch"))
        fitted = edit(fit=True)
        assert fitted["fit"] and "endPitchMM" not in fitted and "travelMM" not in fitted
        assert not s.features()[-1].get("expressions")
        edit("failed", endPitch=4)
        s.save()


def check_edge_flanges(client, scratch):
    with Doc.new(client) as s:
        edges = ["front", "right", "back", "left"]
        sides = [dict(edge=edge, height=12, relief=2) for edge in edges]
        sides[0]["holes"] = [dict(along=10, rise=5, diameter=4)]
        made = s.edit("sheet_metal", width=40, thickness=1, insideRadius=2, kFactor=0.5, runs=[70], bendDegrees=[], flanges=sides)
        feature = made["feature"]["id"]
        plan = s.edit("edit_sheet_metal", featureID=feature, flat=True, thickness=2)
        proof = s.wait_plan(plan, "ready")
        s.apply(proof)
        table = s.call("get_sheet_metal", featureID=feature)
        assert [row["id"] for row in table["flangeLayout"]] == edges
        assert math.isclose(table["flangeLayout"][0]["flatCenters"][0][1], 7)
        assert math.isclose(table["flatLength"], 94 + 3 * math.pi)
        assert math.isclose(table["blankWidth"], 64 + 3 * math.pi)
        ref = dict(revision=table["revision"], featureID=feature)
        dxf = scratch / "tray.dxf"
        s.call("export_flat_dxf", **ref, path=str(dxf), includeBends=True)
        text = dxf.read_text()
        assert text.count("BEND_UP") == 4 and text.count("CUT") == 21
        report = scratch / "tray.csv"
        s.call("export_punch_csv", **ref, path=str(report))
        assert "front-1" in report.read_text()
        kept = [table["flanges"][0], table["flanges"][2]]
        plan = s.call("edit_sheet_metal", **ref, flanges=kept)
        s.call("apply_plan", planId=s.wait_plan(plan, "ready")["planId"])
        result = s.call("get_sheet_metal", featureID=feature)
        assert result["flatLength"] == 70 and result["flanges"] == kept
        kept[0].update(degrees=-60, insideRadius=3, kFactor=0.4, endRelief=6)
        s.run("edit_sheet_metal", featureID=feature, flanges=kept, flat=False)
        assert not s.reopen(scratch / "tray.maccad", compact=True)["rebuildIssues"]
        angled = s.call("get_sheet_metal", featureID=feature)
        assert angled["flanges"] == kept
        front, back = angled["flangeLayout"]
        assert front["direction"] == "down" and back["direction"] == "up"
        assert math.isclose(front["allowance"], 3.8 * math.pi / 3)
        assert math.isclose(front["end"][0] - front["start"][0], 62)
        s.call("export_flat_dxf", revision=s.revision, featureID=feature, path=str(dxf), includeBends=True, overwrite=True)
        text = dxf.read_text()
        assert text.count("BEND_DOWN") == text.count("BEND_UP") == 1
        s.set_params(param("fold", 50, "angle"), param("panel", 16))
        s.run("edit_sheet_metal", featureID=feature, flangeEdits=[
            dict(edge="front", degrees="-fold", endRelief="panel / 4"),
            dict(edge="back", degrees="fold", height="panel")])
        s.run("edit_sheet_metal", featureID=feature, flangeEdits=[dict(edge="front", useStartRelief=True)])
        s.set_params(param("fold", 70, "angle"), param("panel", 18))
        assert not s.reopen(compact=True)["rebuildIssues"]
        front, back = s.call("get_sheet_metal", featureID=feature)["flanges"]
        assert math.isclose(front["degrees"], -70) and "endRelief" not in front
        assert math.isclose(back["degrees"], 70) and back["height"] == 18
        window = dict(along=32, width=14, rise=6, baseDepth=5)
        s.run("edit_sheet_metal", featureID=feature, flangeEdits=[dict(edge="front", windows=[window])])
        opened = s.call("get_sheet_metal", featureID=feature)
        assert opened["punchCount"] == 2
        assert opened["flanges"][0]["windows"] == [window]
        single, = opened["flangeLayout"][0]["flatWindows"]
        assert single["size"][0] == 14 and math.isclose(single["size"][1], 11 + 3.8 * math.radians(70))
        s.edit("export_punch_csv", featureID=feature, path=str(report), overwrite=True)
        with report.open(newline="") as f:
            cut, hole = csv.DictReader(f)
        assert cut["Shape"] == "bendWindow" and float(cut["Across_mm"]) == -5 and hole["Shape"] == "round"
        s.save()


def check_sheet_nest(client, scratch):
    with Doc.open_copy(client, EXAMPLES / "221 Grus Instrument Tray.maccad", scratch, "Grus nesting.maccad", compact=False) as s:
        def entities(dxf):
            lines = iter(dxf.read_text().splitlines())
            records = []
            for code, value in zip(lines, lines):
                if code == "0" and value in ("CIRCLE", "LINE"):
                    records.append({"type": value})
                elif records and code in ("8", "10", "20", "11", "21", "40"):
                    records[-1][code] = value if code == "8" else float(value)
            return records

        baseline = s.manifest()
        ref = dict(featureID=baseline["features"][0]["id"])
        stock = dict(**ref, stockWidthMM=600, stockHeightMM=350, marginMM=10, gapMM=4)
        assert s.edit("nest_sheet", **stock)["quantity"] == 6
        stock["allowRotation"] = True
        layout = s.edit("nest_sheet", **stock)
        assert layout["quantity"] == 7 and len(layout["placements"]) == 7 and [p["rotationDegrees"] for p in layout["placements"]] == [0] * 3 + [90] * 4
        preview = s.preview("edit_sheet_metal", **ref, flat=True)
        assert math.isclose(layout["blankAreaMM2"], preview["bodies"][0]["volumeMM3"] / 1.6, rel_tol=1e-8)
        s.cancel(preview)
        dxf, flat = scratch / "seven.dxf", scratch / "single.dxf"
        s.edit("export_flat_dxf", **ref, path=str(flat), includeBends=True)
        assert layout["placements"] == s.edit("export_nested_dxf", **stock, path=str(dxf), includeBends=True)["placements"]
        single, nested = entities(flat), entities(dxf)
        assert len(single) == 81 and len(nested) == 7 * len(single)
        assert sum(e["8"] == "BEND_UP" for e in nested) == 28 and sum(e["type"] == "CIRCLE" and e["8"] == "CUT" for e in nested) == 399
        # Compute the stock coordinates independently from the tray dimensions.
        allowance = math.pi * (2 + 0.42 * 1.6)
        width, height = 170 + allowance, 120 + allowance
        for i in range(7):
            x, y = (10 + i * (width + 4), 10) if i < 3 else (10 + (i - 3) * (height + 4), 10 + height + 4)
            for j, a in enumerate(single):
                b = nested[i * len(single) + j]
                assert a["type"] == b["type"] and a["8"] == b["8"] and a.get("40") == b.get("40")
                for u, v in [("10", "20"), ("11", "21")]:
                    if u in a:
                        expected = (x + a[u], y + a[v]) if i < 3 else (x + height - a[v], y + a[u])
                        assert math.dist(expected, (b[u], b[v])) < 1e-7
        original = dxf.read_bytes()
        s.edit("export_nested_dxf", **stock, path=str(dxf), error=True)
        s.edit("export_nested_dxf", **stock, path=str(dxf), overwrite=True, quantity=8, error=True)
        s.call("export_nested_dxf", **stock, revision=s.revision + 1, path=str(dxf), overwrite=True, error=True)
        assert dxf.read_bytes() == original
        s.edit("export_nested_dxf", **stock, path=str(dxf), quantity=5, overwrite=True)
        assert [e["8"] for e in entities(dxf)] == ["CUT"] * (5 * 77) and s.manifest() == baseline


def check_sheet_metal(client, scratch):
    check_sheet_nest(client, scratch)
    check_edge_flanges(client, scratch)
    with Doc.new(client) as s:
        sheet = dict(width=30, thickness=2, insideRadius=2, kFactor=0.5, runs=[10, 40, 12], bendDegrees=[60, -120])
        proof = s.steps([step("sheet_metal", **sheet, flat=True)])
        s.cancel(proof)
        preview = s.edit("sheet_metal", preview=True, flat=True, **sheet)
        assert preview["revision"] == 0 and math.isclose(preview["flatLength"], 62 + 3 * math.pi)
        assert math.isclose(proof["bodies"][0]["maximumMM"][0], preview["flatLength"], abs_tol=1e-5)
        made = s.edit("sheet_metal", **sheet)
        assert math.isclose(made["bodies"][0]["volumeMM3"], 60 * preview["flatLength"])
        path = scratch / "strip.dxf"
        export = dict(featureID=made["feature"]["id"], path=str(path))
        s.call("export_flat_dxf", revision=0, error=True, **export)
        assert not path.exists()
        s.edit("export_flat_dxf", includeBends=True, **export)
        text = path.read_text()
        assert text.count("BEND_UP") == text.count("BEND_DOWN") == 1 and text.count("CUT") == 4
        s.edit("export_flat_dxf", error=True, **export)
        assert path.read_text() == text
        fid = made["feature"]["id"]
        s.run("edit_sheet_metal", featureID=fid, unfoldedBends=[1], flat=False)
        assert not s.reopen(scratch / "strip.maccad", compact=True)["rebuildIssues"]
        assert s.call("get_sheet_metal", featureID=fid)["unfoldedBends"] == [1]
        s.edit("export_flat_dxf", includeBends=True, overwrite=True, **export)
        assert path.read_text() == text
        s.run("edit_sheet_metal", featureID=fid, unfoldedBends=[])
        assert not s.call("get_sheet_metal", featureID=fid)["unfoldedBends"]
        s.save()
    drivers = lambda span, angle: [param("span", span), param("turn", angle, "angle"),
                                   param("neutral", "0.4", "number"), param("stock", "2 mm")]
    linked = dict(width="span * 2", thickness="stock", insideRadius="stock + 1 mm",
                  kFactor="neutral", runs=[10, "span", "span / 2"], bendDegrees=["turn", "-turn"])
    with Doc.new(client) as s:
        proof = s.steps([step("set_parameters", parameters=drivers(30, 60)), step("sheet_metal", **linked)])
        assert math.isclose(proof["results"][-1]["flatLength"], 55 + 3.8 * math.pi * 2 / 3)
        s.cancel(proof)
        s.set_params(*drivers(30, 60))
        s.edit("sheet_metal", error=True, **dict(linked, bendDegrees=["span", 60]))
        made = s.edit("sheet_metal", **linked)
        assert made["width"] == 60 and math.isclose(made["flatLength"], 55 + 3.8 * math.pi * 2 / 3)
        assert math.isclose(s.set_params(*drivers(40, 90))["bodies"][0]["volumeMM3"], 160 * (70 + 4 * math.pi))
        s.reopen(scratch / "driven-strip.maccad")
        fid = made["feature"]["id"]
        dxf = s.edit("export_flat_dxf", featureID=fid, path=str(scratch / "driven-strip.dxf"), includeBends=True)
        assert dxf["width"] == 80 and math.isclose(dxf["flatLength"], 70 + 3.8 * math.pi) and math.isclose(dxf["bendCenters"][1], 50 + 2.85 * math.pi)
        table = s.call("get_sheet_metal", featureID=fid)
        assert table["revision"] == s.revision and table["flatLength"] == dxf["flatLength"]
        assert table["runs"] == [10, 40, 20] and [b["direction"] for b in table["bends"]] == ["Up", "Down"] and [b["center"] for b in table["bends"]] == dxf["bendCenters"]
        empty = scratch / "no-punches.csv"
        s.edit("export_punch_csv", featureID=fid, path=str(empty), error=True)
        assert not empty.exists()
        dest = scratch / "bend-table.csv"
        s.call("export_bend_csv", featureID=fid, path=str(dest), revision=s.revision + 1, error=True)
        assert not dest.exists()
        assert s.edit("export_bend_csv", featureID=fid, path=str(dest))["bendCount"] == 2
        rows = list(csv.DictReader(dest.read_text().splitlines()))
        assert len(rows) == 2 and float(rows[1]["Angle_deg"]) == -90
        for row, bend in zip(rows, table["bends"]):
            assert int(row["Bend"]) == bend["number"]
            for key in ("start", "center", "end", "allowance"):
                assert abs(float(row[key.title() + "_mm"]) - bend[key]) < 1e-8
        dest.write_text("existing")
        s.edit("export_bend_csv", featureID=fid, path=str(dest), error=True)
        assert dest.read_text() == "existing"
        s.edit("export_bend_csv", featureID=fid, path=str(dest), overwrite=True)
        assert dest.read_text().startswith("Bend,Direction,") and s.call("get_sheet_metal", featureID=fid) == table
    with Doc.new(client) as s:
        s.set_params(*drivers(30, 60))
        punches = [dict(run=1, along=5, across="span", diameter="stock * 2"), dict(run=2, along="span / 2", across=15, diameter=5)]
        s.edit("sheet_metal", error=True, punches=[dict(punches[0], along=2)], **linked)
        s.edit("sheet_metal", error=True, punches=[dict(punches[0], kind="slotAlong", centerDistance=6)], **linked)
        made = s.edit("sheet_metal", punches=punches, **linked)
        fid = made["feature"]["id"]
        table = s.call("get_sheet_metal", featureID=fid)
        assert [p["diameter"] for p in table["punches"]] == [4, 5] and math.isclose(table["punches"][1]["flatCenter"][0], 25 + 3.8 * math.pi / 3)
        assert math.isclose(s.set_params(*drivers(40, 90))["bodies"][0]["volumeMM3"], 160 * (70 + 4 * math.pi) - 20.5 * math.pi)
        result = s.call("get_sheet_metal", featureID=fid)
        assert result["punches"][0]["across"] == 40 and result["punches"][1]["along"] == 20
        assert [p["id"] for p in result["punches"]] == [p["id"] for p in table["punches"]]
        path = scratch / "pierced.dxf"
        s.edit("export_flat_dxf", featureID=fid, path=str(path))
        assert path.read_text().count("CIRCLE") == 2 and path.read_text().count("CUT") == 6
        ns = "{http://www.w3.org/2000/svg}"
        for include_bends in (False, True):
            svg = scratch / ("with-bends.svg" if include_bends else "cuts.svg")
            s.edit("export_flat_svg", featureID=fid, path=str(svg), includeBends=include_bends)
            root = ElementTree.parse(svg).getroot()
            assert root.attrib["height"] == "80.0mm" and root.attrib["width"].endswith("mm") and math.isclose(float(root.attrib["width"][:-2]), result["flatLength"])
            groups = {g.attrib["id"]: g for g in root.findall(ns + "g")}
            assert set(groups) == ({"CUT", "BEND_UP", "BEND_DOWN"} if include_bends else {"CUT"}) and len(groups["CUT"].findall(ns + "rect")) == 1
            circles = groups["CUT"].findall(ns + "circle")
            assert len(circles) == 2
            for p, node in zip(result["punches"], circles):
                x, y = p["flatCenter"]
                assert (float(node.attrib["cx"]), float(node.attrib["cy"])) == (x, 80 - y) and float(node.attrib["r"]) * 2 == p["diameter"]
            if include_bends:
                for bend in result["bends"]:
                    line = groups["BEND_" + bend["direction"].upper()].find(ns + "line")
                    assert float(line.attrib["x1"]) == float(line.attrib["x2"]) == bend["center"] and float(line.attrib["y2"]) == 80
            s.edit("export_flat_svg", featureID=fid, path=str(svg), error=True)
        feature = s.features()[0]
        feature["parameters"]["flat"] = True
        flat = s.edit("edit_feature", featureID=fid, action="replace", feature=feature)
        assert flat["bodies"][0]["id"] == made["bodies"][0]["id"] and math.isclose(flat["bodies"][0]["volumeMM3"], 160 * result["flatLength"] - 20.5 * math.pi)
        original = s.call("get_sheet_metal", featureID=fid)
        first, second = [p["id"] for p in original["punches"]]
        for bad in [dict(runEdits=[dict(run=1, length=8), dict(run=1, length=10)]), dict(bendEdits=[dict(bend=3, degrees=40)]),
                    dict(thickness="turn"), dict(punchEdits=[dict(action="remove", id=first, run=2)]),
                    dict(punchEdits=[dict(action="update", id=second, diameter=100)])]:
            s.preview("edit_sheet_metal", "failed", featureID=fid, **bad)
        assert s.call("get_sheet_metal", featureID=fid) == original
        changes = dict(flat=False, runEdits=[dict(run=3, length="span / 2 + 2 mm")], bendEdits=[dict(bend=2, degrees="-turn / 2")], kFactor=0.5,
                       punchEdits=[dict(action="remove", id=first), dict(action="update", id=second, across=25, kind="slotAlong", centerDistance="span / 2"),
                                   dict(action="add", run=3, along=8, across=30, diameter="stock + 1 mm", kind="slotAcross", centerDistance=12)])
        plan = s.preview("edit_sheet_metal", featureID=fid, **changes)
        preview = plan["results"][0]
        assert preview["runs"] == [10, 40, 22] and not preview["flat"] and preview["bends"][1]["degrees"] == -45
        assert preview["punches"][0]["id"] == second and preview["punches"][0]["across"] == 25 and s.call("get_sheet_metal", featureID=fid) == original
        assert s.apply(plan)["bodies"][0]["id"] == made["bodies"][0]["id"] and s.call("get_sheet_metal", featureID=fid)["punches"] == preview["punches"]
        s.undo()
        assert s.call("get_sheet_metal", featureID=fid)["punches"] == original["punches"]
        s.redo()
        plan, _ = s.run_steps([step("set_parameters", parameters=drivers(36, 70)),
                               step("edit_sheet_metal", featureID=fid, flat=True), step("get_sheet_metal", featureID=fid)])
        staged = plan["results"][-1]
        assert staged["flat"] and staged["runs"] == [10, 36, 20] and staged["width"] == 72
        assert math.isclose(staged["bends"][1]["degrees"], -35) and staged["punches"][0]["along"] == 18
        assert [(p["kind"], p["centerDistance"]) for p in staged["punches"]] == [("slotAlong", 18), ("slotAcross", 12)]
        s.reopen(scratch / "pierced.maccad")
        again = s.call("get_sheet_metal", featureID=fid)
        assert again["punches"] == staged["punches"] and again["runs"] == staged["runs"] and again["flat"]
        s.run("edit_sheet_metal", featureID=fid, punchEdits=[dict(action="update", id=second, kind="round")])
        restored = s.call("get_sheet_metal", featureID=fid)["punches"][0]
        assert restored["id"] == second and restored["kind"] == "round" and "centerDistance" not in restored
        assert "punchSpan" not in json.dumps(s.manifest())
        s.save()


def check_worm_motor(client, scratch):
    with Doc.new(client) as s:
        steps = [
            dict(command="maccad_lead_screw", **{"as": "worm"}, arguments=dict(
                family="trapezoidal", nominalDiameter=8, pitch=1, length=6, starts=2, hand="right")),
            step("move_body", body="$worm.bodyID", rotationDegrees=[0, 90, 0], translationMM=[-3, -20, 0]),
            step("spur_gear", teeth=24, module=1, faceWidth=4, boreDiameter=5)]
        ready = s.steps(steps)
        s.apply(ready)
        worm, wheel = (ready["results"][i]["bodyID"] for i in [0, 2])
        stages = [dict(kind="motor", body=worm, axis="x"), dict(kind="worm", body=wheel, axis="z", driver=worm)]

        def resolve(error=False):
            return s.call("motor", action="resolve", drive=dict(turns=1, rpm=100, stages=stages), error=error)

        assert math.isclose(resolve()["stages"][1]["ratio"], -1/12)
        stages[1]["reverse"] = True
        assert math.isclose(resolve()["stages"][1]["ratio"], 1/12)
        stages[1]["axis"] = "x"
        resolve(error=True)
        stages[1]["axis"] = "y"
        resolve(error=True)
        s.save(scratch / "Worm.maccad")


def check_motor(client, scratch):
    with Doc.open_copy(client, EXAMPLES / "91 Pyxis Corner Gauge.maccad", scratch, "Continuous.maccad") as s:
        whole = s.edit("motor", action="sweep")["sweep"]
        assert whole["scope"] == "assembly" and whole["witness"]["fraction"] == 0
        body_id = "d532fb79-59e2-42a2-bcda-0054a95ffd22"
        s.edit("motor", action="sweep", bodyID=body_id, samples=2, error=True)
        limited = s.edit("motor", action="sweep", bodyID=body_id, minimumMM=0.13, probeBudget=1)["sweep"]
        assert limited["status"] == "unresolved" and limited["diagnostic"]
        clear = s.edit("motor", action="sweep", bodyID=body_id, minimumMM=0.1)["sweep"]
        assert clear["scope"] == "body" and clear["status"] == "clear"
        result = s.edit("motor", action="sweep", bodyID=body_id, minimumMM=0.13)
        assert result["revision"] == s.opened["revision"] and not result["shown"]
        sweep = result["sweep"]
        assert sweep["status"] == "blocked" and sweep["witness"]["first"] == body_id
        assert sweep["witness"]["second"] == "b09ec313-e81b-4b6a-a772-fd604308804b"
        assert 1.6 < sweep["interval"]["startSeconds"] <= sweep["witness"]["seconds"] < 1.64
        assert sweep["interval"]["endFraction"] - sweep["interval"]["startFraction"] <= 1e-6
    with Doc.open_copy(client, EXAMPLES / "205 Monarch Change Gear Train.maccad", scratch, "Motor.maccad", compact=False) as s:
        motor = lambda action, **kw: s.call("motor", action=action, **kw)
        initial = motor("status")
        revision = initial["revision"]
        assert initial["durationSeconds"] == 6
        for stage, ratio in zip(initial["stages"], [1, -2 / 3, 0.5], strict=True):
            assert stage["unit"] == "turn/turn" and math.isclose(stage["ratio"], ratio)
        assert motor("show", fraction=0.125)["fraction"] == 0.125
        assert math.isclose(motor("step", frames=-6, fps=24)["fraction"], 1 / 12)
        assert math.isclose(motor("step", frames=6, fps=24)["fraction"], 0.125)
        assert math.isclose(motor("turn", angleDegrees=90)["fraction"], 0.25) and motor("turn", angleDegrees=-360)["fraction"] == 0
        motor("turn", error=True)
        motor("show", angleDegrees=30, error=True)
        s.call("set_view", blueprintSplit=0.5, error=True)
        s.call("set_view", section=dict(axis="z", offset=0), error=True)
        motor("remove", revision=revision, error=True)
        assert motor("play")["playing"] and not motor("pause")["playing"] and not motor("close")["shown"]
        drive = dict(initial["drive"], rpm=40)
        assert motor("resolve", drive=drive)["durationSeconds"] == 3
        motor("save", drive=drive, revision=revision + 1, error=True)
        assert motor("status")["drive"] == initial["drive"]
        assert motor("save", drive=drive, revision=revision)["revision"] == revision + 1
        s.reopen()
        assert motor("status")["drive"] == drive
        report = motor("check", samples=3)
        assert report["sampledOnly"] and len(report["checks"]) == 3 and all(item["complete"] and not item["overlaps"] for item in report["checks"])
        movie_path = scratch / "motor.mp4"
        assert s.edit("export_animation", path=str(movie_path), mode="motor", seconds=0.25, fps=12)["frames"] == 3 and movie_path.read_bytes()[4:8] == b"ftyp"
        # The last wheel oscillates independently while the first two stay linked.
        keys = [{"fraction": 0, "value": 0}, {"fraction": 0.5, "value": 60}, {"fraction": 1, "value": 0}]
        output = drive["stages"][-1]
        study = dict(drive, stages=drive["stages"][:-1] + [
            dict(body=output["body"], axis=output["axis"], kind="rotateTrack", track=dict(keys=keys, cycles=2, curve="smooth"))])
        motor("save", drive=study, revision=s.revision)
        track = motor("show", fraction=0.25)["stages"][-1]
        assert track["unit"] == "degrees" and math.isclose(track["value"], 60) and motor("show", fraction=0.5)["stages"][-1]["value"] == 0
        motor("close")
        s.save()


def check_motion_requirements(client, scratch):
    with Doc.open_copy(client, EXAMPLES / "83 Sextans Limit Gauge.maccad", scratch, "Sextans checks.maccad") as s:
        requirement, = json.loads((EXAMPLES / "requirements/83-sextans.json").read_text())["requirements"]
        sweep = requirement["travel"]
        tight = dict(name="Tighter clearance", travel=dict(sweep, minimumClearanceMM=.13))
        s.edit("check_travel", **dict(sweep, unit="mm"), error=True)
        # The proposed pose is past the critical angle. A check starting at
        # that pose would miss the violation earlier in the specified stroke.
        plan = s.preview("set_motion", motionID=sweep["motionID"], target=math.pi)["planId"]
        report = s.edit("verify_design", planId=plan, requirements=[requirement, tight])
        assert report["failed"] == [tight["name"]]
        trace = report["results"][1]["travel"]
        detail = trace["smallestSampledShortfall"]
        assert trace["travelStatus"] == "belowMinimum" and trace["firstSampledViolation"] < detail["position"]
        assert math.isclose(math.degrees(detail["position"]), 123.37, abs_tol=.001) and math.isclose(detail["distanceMM"], .125)
        output = scratch / "Reverse travel.html"
        title = "Sextans </template><script>throw 42</script> Ø6"
        reverse = s.edit("export_travel", planId=plan, **dict(sweep, start=math.tau, target=0),
                         path=str(output), bodyIDs=detail["bodyIDs"], title=title)
        assert reverse["travelStatus"] == "clear" and math.isclose(reverse["minimumSampledGapMM"], .125)
        html = output.read_text()
        assert title not in html and "Content-Security-Policy" in html and str(scratch) not in html
        data = json.loads(base64.b64decode(html.split('<template id="data">')[1].split('</template>')[0], validate=True))
        assert "planId" not in data and data["preview"] == "Plan preview" and data["title"] == title
        assert data["start"] == math.tau and data["target"] == 0 and math.isclose(data["panels"][data["closestIndex"]]["gapMM"], .125)
        assert len(data["panels"]) == len(data["intervals"]) + 1 == reverse["sampleCount"]
        assert all(base64.b64decode(p["jpeg"], validate=True).startswith(b"\xff\xd8") for p in data["panels"])
        sheet = s.edit("inspect_clearance", planId=plan, pose=detail["pose"], bodyIDs=detail["bodyIDs"], minimumClearanceMM=.13)
        assert sheet["status"] == "belowMinimum" and math.isclose(sheet["distanceMM"], .125) and sheet["pose"] == detail["pose"] and "imageUnavailable" not in sheet
        failure = s.call("apply_plan", planId=plan, requirements=[tight], error=True)
        assert tight["name"] in failure and "belowMinimum" in failure
        limits = json.loads((EXAMPLES / "requirements/83-sextans-limits.json").read_text())["requirements"]
        response = s.call_with_content("verify_design", revision=s.revision, planId=plan, requirements=limits, includeFailureImage=True, includeSamples=False)
        limited = response["structuredContent"]
        assert limited["failureImage"]["cornerIndex"] == 1 and response["content"][1]["mimeType"] == "image/png"
        full = limited["results"][0]
        assert not limited["passed"] and full["nominalPassed"]
        low, high = full["corners"]
        assert low["passed"] and not high["passed"] and high["values"] == [6.02] and math.isclose(high["travel"]["smallestSampledShortfall"]["distanceMM"], .115)
        assert "samples" not in high["travel"] and "intervals" not in full["travel"] and high["travel"]["sampleCount"] == high["travel"]["intervalCount"] + 1
        replay = high["inspection"]
        assert limited["failureImage"]["inspection"] == replay and replay["variation"] == [{"name": "pin_diameter", "value": 6.02}]
        bad_fit = s.edit("inspect_clearance", planId=plan, **replay)
        assert bad_fit["status"] == "belowMinimum" and math.isclose(bad_fit["distanceMM"], .115) and "imageUnavailable" not in bad_fit
        s.edit("inspect_clearance", planId=plan, **dict(replay, variation=replay["variation"] * 2), error=True)
        failure = s.call("apply_plan", planId=plan, requirements=limits, error=True)
        assert "corner 1" in failure and "pin_diameter" in failure and "belowMinimum" in failure
        s.apply(plan, requirements=[requirement])
        s.undo()
        pin, = [body for body in detail["bodyIDs"] if body != sweep["clearanceBodyID"]]
        envelope = s.call_with_content("motion_envelope", revision=s.revision, motionID=sweep["motionID"], unit="rad",
                                       start=0, target=math.tau, clearanceMM=2, bodyIDs=[pin])
        assert envelope["content"][1]["mimeType"] == "image/png"
        measured = envelope["structuredContent"]
        assert not measured["interferenceChecked"] and measured["projection"] == "xy"
        assert measured["sweptBounds"]["sizeMM"][0] > measured["endpoints"]["sizeMM"][0] + 1
        for box, space in zip(measured["sweptBounds"]["sizeMM"], measured["guardInterior"]["sizeMM"]):
            assert math.isclose(space - box, 4)
        guard = s.edit("design_motion_enclosure", motionID=sweep["motionID"], target=math.tau, start=0, unit="rad", clearanceMM=3, wallMM=2, preview=True)
        assert all(math.isclose(a - b, d) for a, b, d in zip(guard["exteriorMM"], guard["interiorMM"], [4, 4, 2], strict=True))
        s.cancel(s.wait_plan(guard, "ready"))
        study = s.edit("design_study", axes=[dict(name="pin_diameter", values=[5.95, 6])],
                       objective="volumeMM3", direction="maximize", bodyIDs=[pin], requirements=[tight])
        ranked = wait_for_study(s.call, study)
        assert ranked["rankedIndices"] == [0] and ranked["rows"][1]["status"] == "rejected"
        assert ranked["rows"][1]["requirements"][0]["travelStatus"] == "belowMinimum"
        s.edit("preview_study", studyID=study["studyID"], index=1, error=True)
        ready = s.preview("preview_study", studyID=study["studyID"], index=0)
        assert ready["results"][0]["requirements"][0]["travelStatus"] == "clear"
        s.cancel(ready)
        s.save()


def check_assembly_travel(client, scratch):
    with Doc.open_copy(client, EXAMPLES / "18 Meridian Screw Lift.maccad", scratch, "Meridian travel.maccad", compact=False) as s:
        path = s.path
        before = s.model()
        drive = before["manifest"]["screwDrives"][0]
        request = dict(motionID=drive["id"], target=drive["angle"] + 0.25)
        s.call("check_travel", revision=s.revision + 1, error=True, **request)
        travel = s.edit("check_travel", **request)
        assert not travel["sampledOnly"] and travel["adaptive"] and travel["unit"] == "rad"
        samples = travel["samples"]
        assert len(samples) > 5 and samples[0]["position"] == drive["angle"] and samples[-1]["position"] == request["target"]
        assert travel["samplesComplete"] and all(not sample["issues"] for sample in samples)
        first = next((sample["position"] for sample in samples if sample["overlaps"]), None)
        intervals = travel["intervals"]
        assert travel["firstSampledOverlap"] == first and len(intervals) == len(samples) - 1
        for interval, start, end in zip(intervals, samples, samples[1:]):
            assert (interval["from"], interval["to"]) == (start["position"], end["position"])
            assert interval["status"] == "observedOverlap" if (start["overlaps"] or end["overlaps"]) else interval["status"] in ("clear", "unresolved")
        expected = "observedOverlap" if first is not None else ("unresolved" if any(i["status"] == "unresolved" for i in intervals) else "clear")
        assert travel["travelStatus"] == expected and s.manifest() == before["manifest"]
        read_drive = lambda: next(m for m in s.call("list_motions")["motions"] if m["motionID"] == drive["id"])
        original = read_drive()
        assert original["kind"] == "screwDrive" and original["unit"] == "rad" and "diagnostic" not in original
        assert original["position"] == drive["angle"] and original["minimum"] <= request["target"] <= original["maximum"]
        s.call("set_motion", revision=s.revision + 1, error=True, **request)
        failed = s.preview("set_motion", "failed", **{**request, "target": original["maximum"] + 0.1})
        s.call("apply_plan", planId=failed["planId"], error=True)
        s.cancel(s.preview("set_motion", **request))
        assert s.manifest() == before["manifest"]
        ready = s.preview("set_motion", **request)
        assert read_drive() == original
        step_res = ready["results"][0]
        assert step_res["previousPosition"] == drive["angle"] and step_res["position"] == request["target"]
        sign = -1 if original["hand"] == "right" else 1
        expected_mm = original["nutPositionMM"] + sign * 0.25 * original["leadMM"] / math.tau
        assert math.isclose(step_res["nutPositionMM"], expected_mm, abs_tol=1e-8)
        assert {original["shaftBodyID"], original["nutBodyID"]} <= {b["id"] for b in step_res["bodies"]}
        prev_rev = s.revision
        applied = s.apply(ready)
        assert applied["revision"] == prev_rev + 1 and applied["bodies"] == ready["bodies"]
        moved = read_drive()
        assert moved["position"] == request["target"] and math.isclose(moved["nutPositionMM"], expected_mm, abs_tol=1e-8)
        s.undo()
        assert read_drive() == original
        s.redo()
        assert read_drive() == moved
        s.reopen()
        assert read_drive() == moved and s.features() == before["manifest"]["features"]

    # A failed drive still has solids at their authored positions. Exporting
    # those positions must be an explicit decision for this model revision.
    manifest_file = path / "manifest.json"
    damaged = json.loads(manifest_file.read_text())
    damaged["screwDrives"][0]["angle"] = original["maximum"] + 0.1
    manifest_file.write_text(json.dumps(damaged))
    base = damaged["bodies"][0]["id"]
    with Doc.open(client, path) as broken:
        for tool, suffix, options in [("export_model", "step", dict(format="step")), ("export_print", "stl", dict(action="write"))]:
            destination = scratch / f"base.{suffix}"
            destination.write_bytes(b"keep")
            req = dict(path=str(destination), overwrite=True, bodies=[base], **options)
            error = broken.edit(tool, error=True, **req)
            assert "allowPartial" in error and destination.read_bytes() == b"keep", error
            receipt = broken.edit(tool, allowPartial=True, **req)
            assert any(drive["name"] in issue for issue in receipt["problems"]) and destination.read_bytes() != b"keep"


def benchmark(client, scratch):
    initialize(client)

    def timed(tool, **args):
        start = time.perf_counter_ns()
        result = client.call(tool, **args)
        return result, (time.perf_counter_ns() - start) / 1_000_000

    for name in ("19 Aster Indexer Housing", "17 Cyclone Reducer", "18 Meridian Screw Lift", "09 100-Body STEP Assembly"):
        path = shutil.copytree(EXAMPLES / (name + ".maccad"), scratch / (name + ".maccad"))
        model, opened = timed("open_document", path=str(path))
        with Doc(client, model) as s:
            bodies = model["bodies"]
            assert bodies, name
            select_times, view_times = [], []
            for index, orientation in enumerate(("Front", "Top", "Right", "Back", "Isometric")):
                body = bodies[index % len(bodies)]["id"]
                selected, elapsed = timed("select", document=s.id, body=body)
                assert selected["selectedBody"] == body
                select_times.append(elapsed)
                s.call("select")
                _, elapsed = timed("set_view", document=s.id, orientation=orientation, fit="all")
                view_times.append(elapsed)
            image = scratch / (name + ".png")
            result, exported = timed("export_image", document=s.id, subject="viewport", resolution="hd", path=str(image))
            assert result["revision"] == model["revision"]
            with image.open("rb") as png:
                header = png.read(24)
                assert header.startswith(PNG_SIGNATURE) and struct.unpack(">II", header[16:24]) == (1920, 1080)
        print(json.dumps({"example": name, "bodies": len(bodies), "openMS": round(opened, 2),
                          "selectMedianMS": round(statistics.median(select_times), 2),
                          "viewMedianMS": round(statistics.median(view_times), 2), "pngHDMS": round(exported, 2)}), flush=True)


def check_design_command(executable):
    command = [sys.executable, EXAMPLES.parent / "Scripts" / "verify-design.py", "--app", executable]
    proof = Path(os.environ["TMPDIR"]) / f"Spica failure {uuid4()}.png"
    specs = [
        ("Achernar", True, [EXAMPLES / "225 Achernar Spindle.maccad", EXAMPLES / "requirements/225-achernar.json"]),
        ("Janus", True, [EXAMPLES / "230 Janus Captive Slide.maccad"]),
        ("Chertan", True, [EXAMPLES / "233 Chertan Fixture Plate.maccad"]),
        ("Spica", False, ["--json", "--failure-image", proof, EXAMPLES / "210 Spica Bearing Showcase.maccad",
                          EXAMPLES / "requirements/210-spica.json"]),
        ("Shaula", False, ["--all-configurations", EXAMPLES / "232 Shaula Mandrel Family.maccad",
                           EXAMPLES / "requirements/232-shaula-fixture.json"]),
    ]

    def run(check_exit, args):
        return subprocess.run([*command, *args], check=check_exit, timeout=90, text=True, stdout=subprocess.PIPE)

    with ThreadPoolExecutor(max_workers=len(specs)) as pool:
        futures = [(name, pool.submit(run, check_exit, args)) for name, check_exit, args in specs]
        results = {name: future.result() for name, future in futures}
    passed, service, fixture, failed, family = (results[name] for name, _, _ in specs)
    assert "PASS Achernar radial clearance" in passed.stdout and "0.02 to 0.04" in passed.stdout
    # A fresh client can discover the model's checks without a sidecar.
    assert "PASS Withdraw slide" in service.stdout and "Keeper pin +Z 28.7 mm" in service.stdout
    assert "12 pins  0 failed  minimum gap 0.25 mm" in fixture.stdout
    assert "PASS Four underside lands" in fixture.stdout
    assert failed.returncode == 1 and json.loads(failed.stdout)["failed"] == ["Roller running clearance"]
    assert proof.read_bytes().startswith(PNG_SIGNATURE)
    assert family.returncode == 1 and "FAIL Configuration Extended" in family.stdout
    assert "PASS Configuration Heavy" in family.stdout and "widthMM 114 above 110" in family.stdout


# Serial mode keeps the long-lived session, including the disconnect
# with a motor preview open. Parallel mode checks for leaks at every boundary.
groups = (check_transport, check_thread_and_plan, check_measure_and_sweep,
          check_sketch_tools, check_sheet_and_finishes, check_mechanical_parts,
          check_coils, check_features_and_drawings, check_assemblies, check_drive_configurations,
          check_recovery, check_family_recovery, check_plate_recovery, check_links_and_lens,
          check_motion_and_repairs)


def check(client, scratch):
    for group in groups:
        group(client, scratch)


def check_presentation(client, scratch, mode):
    def state():
        return client.call("list_documents", compact=True, includePresentation=True)

    assert state() == {"mode": mode, "documents": [], "previews": 0}
    model = client.call("new_document", template="Parametric Box")
    assert state()["previews"] == int(mode == "preview")
    assert "interactive" in client.call("focus_document", document=model["id"], error=True)
    assert "interactive" in client.call("help", action="show", error=True)
    path = scratch / "viewport.png"
    client.call("export_image", document=model["id"], subject="viewport", resolution="hd", path=str(path))
    assert path.read_bytes().startswith(PNG_SIGNATURE)
    # Disconnect with the unsaved template open. The host must exit without a sheet.


def check_headless(client, scratch):
    check_presentation(client, scratch, "headless")


def check_preview(client, scratch):
    check_presentation(client, scratch, "preview")


def run_group(executable, root, group):
    scratch = root / group.__name__
    scratch.mkdir()
    env = dict(os.environ, HOME=str(scratch), CFFIXED_USER_HOME=str(scratch), TMPDIR=str(scratch))
    log_path = scratch / "mcp-app.log"
    options = ["--mcp-tools", "studies"] if group is check_study_catalog else []
    if group is check_headless:
        env.pop("MACCAD_BACKGROUND_TESTS", None)
        options = ["--mcp-mode", "headless"]
    elif group is check_preview:
        env["MACCAD_BACKGROUND_TESTS"] = "1"
        options = ["--mcp-mode", "preview"]
    start = time.monotonic()
    try:
        with log_path.open("wb") as log, Client(executable, log, *options, env=env) as client:
            if group not in (check, check_transport, check_study_catalog, benchmark):
                initialize(client)
            group(client, scratch)
            if group in groups and group is not check_motion_and_repairs:
                assert client.call("list_documents") == {"documents": []}, group.__name__
    except BaseException:
        print(group.__name__, log_path.read_text(errors="replace")[-4000:], file=sys.stderr)
        raise
    print(f"{group.__name__} passed in {time.monotonic() - start:.1f}s", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    parser.add_argument("--benchmark", action="store_true")
    background = os.environ.get("MACCAD_BACKGROUND_TESTS") == "1"
    workers = min(4, max(1, (os.cpu_count() or 1) // 3)) if background else 1
    parser.add_argument("--workers", type=int, choices=range(1, 5), default=workers)
    args = parser.parse_args()
    executable = args.executable.resolve()
    scratch = Path(os.environ["TMPDIR"])
    if args.benchmark:
        run_group(executable, scratch, benchmark)
    else:
        if args.workers == 1:
            check_groups = (check, check_study_catalog)
        else:
            if not background:
                parser.error("For multiple workers set MACCAD_BACKGROUND_TESTS=1 to keep test windows hidden.")
            # Start the longer solid operations first. Every group runs once.
            heavy = (check_assemblies, check_family_recovery, check_plate_recovery, check_recovery,
                     check_coils, check_mechanical_parts, check_links_and_lens)
            check_groups = (*heavy, *(group for group in groups if group not in heavy), check_study_catalog)
        check_groups += (check_headless, check_preview)
        with ThreadPoolExecutor(max_workers=args.workers) as pool:
            futures = [pool.submit(run_group, executable, scratch, group) for group in check_groups]
            for future in futures:
                future.result()
        check_design_command(executable)
        print("MacCad MCP verified: sketch, isolated body, viewport and Studio PNG, saved views, sketch regions, staged geometry discovery, face sketch, sketch DXF, typed sketch creation and editing, linked face boundaries, Revolve, Hole, Fillet and Chamfer, pocket, scoped and associative modeling, component insertion, placement and alignment, joint definitions, lead screws, matching nuts, drive edits and detachment, product configurations and archives, exploded layouts and PDFs, exact measurements, manufacturing checks and corrections, parts-list CSV, linked and independent instances, historical insertion, thread discovery and machining, catalog hardware, Draft Faces, Sweep, Thin Wall Extrude, body alignment, dependency tracing, native before/after images, parameter edits, group placement, linked sketch patterns, sketch mirrors, outline offsets, sketch transforms, face-aligned sections, section areas, sketch corners, Trim and Extend, closing edge, adding sketch geometry, single-edge projection, solved sketch inspection, precision sketch profiles, rectangle resizing, sheet metal, bend tables and blank SVG, same-document sketch copy, group clearance checks, punch grids, sheet windows, bend radii, multiple shell openings, Mirror Body, body placement and scale, fitted parts, associative repeats, three-vertex planes, historical stock capture, Hole entry and To Face reference repair, workflow replay, native save, STEP, PDF, SVG and drawing DXF")
