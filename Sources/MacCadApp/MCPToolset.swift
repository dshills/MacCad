import Foundation

extension MacCadMCP {
    /// Optional catalogs reduce the definitions a client loads. They are workflow presets, not a sandbox for an untrusted MCP client.
    enum Toolset: String, CaseIterable {
        case studies, inspect, studio, drawings, motion, turning, plate, spatial, printing, scripting

        static func parse(_ args: [String]) throws -> Set<Self> {
            let positions = args.indices.filter { args[$0] == "--mcp-tools" }
            guard let index = positions.first else { return [] }
            let usage = "Pass --mcp-tools once with one or more comma-separated names: " + allCases.map(\.rawValue).joined(separator: ", ")
            guard positions.count == 1, index + 1 < args.count else { throw MCPFailure(usage) }
            return Set(try args[index + 1].split(separator: ",", omittingEmptySubsequences: false).map {
                guard let group = Self(rawValue: $0.trimmingCharacters(in: .whitespaces)) else { throw MCPFailure(usage) }
                return group
            })
        }

        private static let common: Set<String> = ["engineering_dashboard", "engineering_toolbox", "changes", "check_buildability", "build_book", "drive_engineering", "precision", "stack_analysis", "production_run", "engineering_review", "cutter_access", "gear_drive", "help", "examples", "tour", "assembly_lens", "engineering", "mechanical_catalog", "list_documents", "open_document", "close_document", "design_brief", "get_model", "get_requirements", "list_parameters", "list_dimension_links", "list_assembly_links", "list_components", "list_configurations"]
        private static let editable = common.union(["preserve_intent", "save_revision", "compare_revisions", "tolerance_studies", "set_interference", "save_document", "history", "set_view", "saved_view", "export_image"])
        private static let plans = editable.union([
            "experience", "experience_trials", "experience_bench", "experience_control", "machine_loads", "workshop", "set_design_brief", "explore_variants", "test_design", "generate_build_book",
            "export_build_book", "prepare_manufacturing", "standard_parts", "insert_standard_part", "place_fasteners", "procurement", "set_procurement", "export_procurement_csv", "set_body", "get_topology", "project", "open_project", "list_snapshots", "merge_snapshot", "capture_snapshot", "compare_snapshot", "restore_snapshot_copy", "design_motion_enclosure", "insert_mechanical_part", "design_coupling", "edit_dimension_links", "edit_assembly_link", "export_assembly_project", "preview_plan", "plan_status", "review_changes", "verify_design", "apply_plan", "cancel_plan", "export_travel", "export_drive_pdf"])

        var names: Set<String> {
            switch self {
            case .scripting: Self.editable.union(["script_studio","new_document","export_model","check_assembly","compound_motion","set_body","measure"])
            case .printing: Self.plans.union(["construction_planner","new_document","import_step","print_studio","printer_fingerprint","print_reliability","script_studio","export_print","maker_tools","manufacturing_checks","get_topology","measure","check_clearances","set_parameters","edit_parameter","set_body","create_sketch_geometry","extrude","hole","thread","history","concept_studio","design_options","save_document"])
            case .spatial: Self.editable.union(["macpoly", "ornamental_geometry", "preview_plan", "plan_status", "apply_plan", "cancel_plan", "new_document", "import_step", "create_sketch_geometry", "get_sketch", "edit_parameter", "set_parameters", "sketch_3d", "frame", "frame_stock", "rolled_sheet", "gusset", "export_tube_pattern", "flexible_components", "spatial_loft", "surface", "shape_study", "sculpt", "photo_reference", "photo_trace", "scan_studio", "reverse_engineer", "inspect_stl", "wrap", "edit_face", "engrave", "extrude", "recognize_features", "get_topology", "measure", "set_body", "check_design", "export_model", "exploded_view", "studio"])
            case .studies: Self.plans.union(["verify_drawing", "factory", "concept_studio","design_options", "shape_study", "surface", "structural", "optimize_loads", "set_requirements", "probe_drivers", "repair_design", "design_study", "tolerance_study", "tolerance_budget", "goal_seek", "solve_pair", "study_status", "cancel_study", "preview_study", "render_study", "export_study", "check_design", "edit_parameter", "set_body", "visual_pick", "probe_stack", "recognize_turning", "measure", "check_clearances", "inspect_clearance", "inspect_fixture", "material_difference", "list_motions", "check_travel", "check_drive", "check_assembly", "plan_removal", "inspect_pull", "motion_envelope", "drive_envelope", "shaft_fit", "iso_fit", "tolerance_stack", "trace_dependencies"])
            case .inspect: Self.common.union(["procurement", "structural", "visual_pick", "probe_stack", "recognize_turning", "recognize_plate", "capture_fixture", "inspect_fixture", "fit_bolt_circle", "recognize_features", "get_topology", "get_planar_face", "measure_geometry", "measure_section", "measure", "check_design", "verify_design", "tolerance_budget", "check_clearances", "inspect_clearance", "trace_dependencies", "compare_feature", "compare_configurations", "parts_list", "shaft_fit", "iso_fit", "tolerance_stack", "get_sheet_metal", "list_joints", "list_motions", "check_travel", "check_drive", "check_assembly", "plan_removal", "inspect_pull", "motion_envelope", "drive_envelope"])
            case .studio: Self.editable.union(["macpoly", "explore_variants", "mechanical_score", "acoustics", "export_model", "concept_studio","design_options", "plan_status", "review_changes", "apply_plan", "cancel_plan", "five_axis", "compound_motion", "linkage", "flexible_components", "studio", "studio_batch", "studio_batch_job", "set_body", "visual_pick", "probe_stack", "exploded_view", "motor", "export_animation", "plan_removal", "list_motions", "list_joints", "joint_playback"])
            case .drawings: Self.editable.union(["verify_drawing", "generate_build_book", "export_build_book", "prepare_manufacturing", "procurement", "set_procurement", "export_procurement_csv", "export_configuration_drawings", "compare_configurations", "rolled_sheet", "shop_drawing", "assembly_drawing", "exploded_view", "export_exploded_pdf", "export_drive_pdf", "parts_list", "export_parts_list_csv", "export_wall_map", "measure", "measure_geometry", "get_topology", "get_sheet_metal", "export_flat_dxf", "export_flat_svg", "export_bend_csv", "export_punch_csv"])
            case .plate: Self.plans.union(["new_document", "import_step", "edit_face", "recognize_plate", "export_mill", "measure_geometry", "export_wall_map", "simulate_stock", "capture_fixture", "inspect_fixture", "fit_bolt_circle", "export_bolt_circle", "recover_plate", "match_plate", "design_adapter", "set_parameters", "edit_parameter", "create_sketch_geometry", "extrude", "hole", "set_body", "get_sketch", "recognize_features", "get_topology", "measure", "shop_drawing", "check_design", "material_difference", "export_model", "set_requirements", "probe_stack"])
            case .turning: Self.plans.union(["factory", "toolroom", "compound_motion", "new_document", "import_step", "edit_face", "recognize_turning", "recover_turning", "export_turning", "simulate_stock", "set_parameters", "edit_parameter", "create_sketch_geometry", "revolve", "set_body", "get_sketch", "recognize_features", "get_topology", "measure", "shop_drawing", "shaft_fit", "iso_fit", "check_design", "material_difference", "export_model", "capture_configuration", "edit_configuration", "compare_configurations", "preview_configuration", "set_requirements", "probe_stack", "repair_design", "study_status", "cancel_study", "preview_study", "render_study", "export_study"])
            case .motion: Self.plans.union(["macpoly", "physics_playground", "factory", "robot_cell", "toolroom", "preview_configuration", "create_component", "nest_component", "place_component", "rename_component", "align_component", "five_axis", "compound_motion", "design_indexer", "design_gear_train", "design_planetary", "new_document", "create_sketch_geometry", "extrude", "spur_gear", "set_body", "move_body", "motor", "export_animation", "list_motions", "set_motion", "list_joints", "suggest_joints", "assembly_mechanism", "linkage", "motion_designer", "design_cam", "motion_sequence", "drive_playground", "construction_planner", "writing_machine", "rose_engine", "dynamic_drive", "acoustics", "flexible_motion", "mechanical_score", "ornamental_geometry", "connected_drive", "synthesize_linkage", "edit_parameter", "set_parameters", "sketch_3d", "frame", "frame_stock", "rolled_sheet", "gusset", "export_tube_pattern", "flexible_components", "suspension", "structural", "optimize_loads", "get_joint_edges", "create_joint", "edit_joint", "remove_joint", "joint_playback", "list_screw_drives", "create_screw_drive", "edit_screw_drive", "remove_screw_drive", "check_travel", "check_drive", "check_assembly", "plan_removal", "inspect_pull", "motion_envelope", "drive_envelope", "get_topology", "measure", "check_clearances", "inspect_clearance"])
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
