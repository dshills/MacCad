import Foundation

extension MacCadMCP {
    /// Optional catalogs reduce the definitions a client loads. They are
    /// workflow presets, not a sandbox for an untrusted MCP client.
    enum Toolset: String, CaseIterable {
        case studies, inspect, studio, drawings, motion, turning, plate, spatial

        static func parse(_ args: [String]) throws -> Set<Self> {
            let positions = args.indices.filter { args[$0] == "--mcp-tools" }
            guard let index = positions.first else { return [] }
            let usage = "Pass --mcp-tools once with one or more comma-separated names: " + allCases.map(\.rawValue).joined(separator: ", ")
            guard positions.count == 1, index + 1 < args.count else { throw MCPFailure(usage) }
            var result = Set<Self>()
            for token in args[index + 1].split(separator: ",", omittingEmptySubsequences: false) {
                guard let group = Self(rawValue: token.trimmingCharacters(in: .whitespaces)) else {
                    throw MCPFailure(usage)
                }
                result.insert(group)
            }
            return result
        }

        var names: Set<String> {
            let common: Set<String> = ["drive_engineering", "precision", "cutter_access", "gear_drive", "help", "examples", "tour", "assembly_lens", "engineering", "mechanical_catalog", "list_documents", "open_document", "close_document", "design_brief",
                                       "get_model", "get_requirements", "list_parameters", "list_dimension_links", "list_assembly_links", "list_components", "list_configurations"]
            let editable = common.union(["save_document", "history", "set_view", "saved_view", "export_image"])
            let plans = editable.union(["list_snapshots", "merge_snapshot", "capture_snapshot", "compare_snapshot", "restore_snapshot_copy", "design_motion_enclosure", "insert_mechanical_part", "design_coupling", "edit_dimension_links", "edit_assembly_link", "export_assembly_project", "preview_plan", "plan_status", "review_changes", "verify_design", "apply_plan", "cancel_plan", "export_travel", "export_drive_pdf"])
            switch self {
            case .spatial:
                return editable.union(["preview_plan", "plan_status", "apply_plan", "cancel_plan",
                                       "new_document", "import_step", "create_sketch_geometry", "get_sketch",
                                       "edit_parameter", "set_parameters", "sketch_3d", "frame", "flexible_components", "spatial_loft", "surface", "shape_study", "sculpt", "reverse_engineer", "inspect_stl", "wrap", "edit_face", "engrave",
                                       "extrude", "get_topology", "measure", "set_body", "check_design", "export_model",
                                       "exploded_view", "studio"])
            case .studies:
                return plans.union(["shape_study", "surface", "structural", "optimize_loads", "set_requirements", "probe_drivers", "repair_design", "design_study", "tolerance_study", "tolerance_budget", "goal_seek", "solve_pair", "study_status",
                                    "cancel_study", "preview_study", "render_study", "export_study", "check_design",
                                    "edit_parameter", "set_body", "visual_pick", "probe_stack", "recognize_turning", "measure", "check_clearances",
                                    "inspect_clearance", "inspect_fixture", "material_difference", "list_motions", "check_travel", "check_drive", "check_assembly", "plan_removal", "inspect_pull", "motion_envelope", "drive_envelope", "shaft_fit", "iso_fit", "tolerance_stack", "trace_dependencies"])
            case .inspect:
                return common.union(["structural", "visual_pick", "probe_stack", "recognize_turning", "recognize_plate", "capture_fixture", "inspect_fixture", "fit_bolt_circle", "get_topology", "get_planar_face", "measure_geometry", "measure_section",
                                     "measure", "check_design", "verify_design", "tolerance_budget", "check_clearances", "inspect_clearance",
                                     "trace_dependencies", "compare_feature", "compare_configurations", "parts_list",
                                     "shaft_fit", "iso_fit", "tolerance_stack", "get_sheet_metal", "list_joints", "list_motions", "check_travel", "check_drive", "check_assembly", "plan_removal", "inspect_pull", "motion_envelope", "drive_envelope"])
            case .studio:
                return editable.union(["compound_motion", "linkage", "flexible_components", "studio", "studio_batch", "studio_batch_job", "set_body", "visual_pick", "probe_stack", "exploded_view",
                                       "motor", "export_animation", "plan_removal", "list_motions", "list_joints", "joint_playback"])
            case .drawings:
                return editable.union(["shop_drawing", "assembly_drawing", "exploded_view", "export_exploded_pdf", "export_drive_pdf",
                                       "parts_list", "export_parts_list_csv", "measure", "measure_geometry", "get_topology",
                                       "get_sheet_metal", "export_flat_dxf", "export_flat_svg", "export_bend_csv", "export_punch_csv"])
            case .plate:
                return plans.union(["new_document", "import_step", "recognize_plate", "export_mill", "simulate_stock", "capture_fixture", "inspect_fixture", "fit_bolt_circle", "export_bolt_circle", "recover_plate", "match_plate", "design_adapter", "set_parameters", "edit_parameter",
                                    "create_sketch_geometry", "extrude", "hole", "set_body", "get_sketch", "get_topology", "measure",
                                    "shop_drawing", "check_design", "material_difference", "export_model", "set_requirements", "probe_stack"])
            case .turning:
                return plans.union(["new_document", "import_step", "recognize_turning", "recover_turning", "export_turning", "simulate_stock", "set_parameters", "edit_parameter",
                                    "create_sketch_geometry", "revolve", "set_body", "get_sketch", "get_topology", "measure",
                                    "shop_drawing", "shaft_fit", "iso_fit", "check_design", "material_difference", "export_model",
                                    "capture_configuration", "edit_configuration", "compare_configurations", "preview_configuration", "set_requirements", "probe_stack",
                                    "repair_design", "study_status", "cancel_study", "preview_study", "render_study", "export_study"])
            case .motion:
                return plans.union(["compound_motion", "design_indexer", "design_gear_train", "design_planetary", "new_document", "create_sketch_geometry", "extrude", "spur_gear", "set_body", "move_body", "motor", "export_animation", "list_motions", "set_motion", "list_joints", "suggest_joints",
                                    "assembly_mechanism", "linkage", "synthesize_linkage", "edit_parameter", "set_parameters", "sketch_3d", "frame", "flexible_components", "suspension", "structural", "optimize_loads", "get_joint_edges", "create_joint", "edit_joint", "remove_joint", "joint_playback",
                                    "list_screw_drives", "create_screw_drive", "edit_screw_drive", "remove_screw_drive",
                                    "check_travel", "check_drive", "check_assembly", "plan_removal", "inspect_pull", "motion_envelope", "drive_envelope", "get_topology", "measure", "check_clearances", "inspect_clearance"])
            }
        }
    }

    static func catalog(_ groups: Set<Toolset>) -> [Tool] {
        guard !groups.isEmpty else { return tools }
        let active = Set(groups.flatMap(\.names).map { "maccad_" + $0 })
        return tools.filter { active.contains($0.name) }.map {
            if groups == [.inspect], let reader = inspectionLearningTool($0) { return reader }
            return $0.name == "maccad_preview_plan" ? previewPlanTool(allowed: active) : $0
        }
    }
}
