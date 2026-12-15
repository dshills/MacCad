import CoreFoundation
import Foundation

struct MacCadModelingPlan {
    typealias Object = MCPServer.Object

    enum Command: String, CaseIterable {
        case listComponents = "maccad_list_components"
        case createComponent = "maccad_create_component"
        case renameComponent = "maccad_rename_component"
        case placeComponent = "maccad_place_component"
        case alignComponent = "maccad_align_component"
        case leadScrew = "maccad_lead_screw"
        case matchingNut = "maccad_matching_nut"
        case listScrewDrives = "maccad_list_screw_drives"
        case createScrewDrive = "maccad_create_screw_drive"
        case editScrewDrive = "maccad_edit_screw_drive"
        case removeScrewDrive = "maccad_remove_screw_drive"
        case suggestJoints = "maccad_suggest_joints"
        case getJointEdges = "maccad_get_joint_edges"
        case listJoints = "maccad_list_joints"
        case createJoint = "maccad_create_joint"
        case editJoint = "maccad_edit_joint"
        case removeJoint = "maccad_remove_joint"
        case listMotions = "maccad_list_motions"
        case setMotion = "maccad_set_motion"
        case motor = "maccad_motor"
        case checkDesign = "maccad_check_design"
        case checkClearances = "maccad_check_clearances"
        case measureSection = "maccad_measure_section"
        case measureGeometry = "maccad_measure_geometry"
        case compareFeature = "maccad_compare_feature"
        case traceDependencies = "maccad_trace_dependencies"
        case getTopology = "maccad_get_topology"
        case hardwareCatalog = "maccad_hardware_catalog"
        case fastener = "maccad_socket_head_fastener"
        case spurGear = "maccad_spur_gear"
        case gearRack = "maccad_gear_rack"
        case helicalCoil = "maccad_helical_coil"
        case getDraftWalls = "maccad_get_draft_walls"
        case sweep = "maccad_sweep"
        case draftFaces = "maccad_draft_faces"
        case getThreadRims = "maccad_get_thread_rims"
        case thread = "maccad_thread"
        case getPlanarFace = "maccad_get_planar_face"
        case getSketch = "maccad_get_sketch"
        case getSketchRegions = "maccad_get_sketch_regions"
        case createSketch = "maccad_create_sketch"
        case createFaceSketch = "maccad_create_face_sketch"
        case createSketchGeometry = "maccad_create_sketch_geometry"
        case replaceVertexPlane = "maccad_replace_vertex_plane"
        case editSketchGeometry = "maccad_edit_sketch_geometry"
        case importSketchDXF = "maccad_import_sketch_dxf"
        case extrude = "maccad_extrude"
        case captureTargets = "maccad_capture_targets"
        case sheetMetal = "maccad_sheet_metal"
        case editSheetMetal = "maccad_edit_sheet_metal"
        case getSheetMetal = "maccad_get_sheet_metal"
        case loft = "maccad_loft"
        case editLoft = "maccad_edit_loft"
        case shell = "maccad_shell"
        case editShell = "maccad_edit_shell"
        case boolean = "maccad_boolean"
        case splitBody = "maccad_split_body"
        case moveBodies = "maccad_move_bodies"
        case moveBody = "maccad_move_body"
        case scaleBody = "maccad_scale_body"
        case linkedInstance = "maccad_linked_instance"
        case makeIndependent = "maccad_make_independent"
        case fittedPart = "maccad_fitted_part"
        case repeatFeature = "maccad_repeat_feature"
        case alignBody = "maccad_align_body"
        case bodyMirror = "maccad_body_mirror"
        case bodyPattern = "maccad_body_pattern"
        case editBodyPattern = "maccad_edit_body_pattern"
        case pathPattern = "maccad_path_pattern"
        case pointPattern = "maccad_point_pattern"
        case revolve = "maccad_revolve"
        case hole = "maccad_hole"
        case fillet = "maccad_fillet"
        case chamfer = "maccad_chamfer"
        case pocket = "maccad_pocket"
        case setExtrusionDepth = "maccad_set_extrusion_depth"
        case editFeature = "maccad_edit_feature"
        case insertLibraryPart = "maccad_insert_library_part"
        case listConfigurations = "maccad_list_configurations"
        case compareConfigurations = "maccad_compare_configurations"
        case setConfigurationRules = "maccad_set_configuration_rules"
        case captureConfiguration = "maccad_capture_configuration"
        case editConfiguration = "maccad_edit_configuration"
        case removeConfiguration = "maccad_remove_configuration"
        case previewConfiguration = "maccad_preview_configuration"
        case listParameters = "maccad_list_parameters"
        case editParameter = "maccad_edit_parameter"
        case setParameters = "maccad_set_parameters"
        case setBody = "maccad_set_body"
        case setSketchVisibility = "maccad_set_sketch_visibility"
        case mergeSnapshot = "maccad_merge_snapshot"
        case setUnits = "maccad_set_units"

        var title: String {
            switch self {
            case .listComponents: "List Components"
            case .createComponent: "New Component"
            case .renameComponent: "Rename Component"
            case .placeComponent: "Move Component"
            case .alignComponent: "Align to Component"
            case .leadScrew: "Lead Screw"
            case .matchingNut: "Matching Nut"
            case .listScrewDrives: "List Screw Drives"
            case .createScrewDrive: "Add Screw Drive"
            case .editScrewDrive: "Edit Screw Drive"
            case .removeScrewDrive: "Remove Screw Drive"
            case .suggestJoints: "Suggest Assembly Joints"
            case .getJointEdges: "List Joint Orientation Edges"
            case .listJoints: "List Assembly Joints"
            case .createJoint: "Add Assembly Joint"
            case .editJoint: "Edit Assembly Joint"
            case .removeJoint: "Remove Assembly Joint"
            case .listMotions: "List Assembly Motions"
            case .setMotion: "Set Assembly Position"
            case .motor: "Save Motor Drive"
            case .checkDesign: "Check Design"
            case .checkClearances: "Check Clearances"
            case .measureSection: "Measure Section"
            case .measureGeometry: "Measure Geometry"
            case .compareFeature: "Compare Before and After"
            case .traceDependencies: "Trace Dependencies"
            case .getTopology: "Find Solid References"
            case .hardwareCatalog: "Read Hardware Catalog"
            case .fastener: "Socket Head Fastener Blank"
            case .spurGear: "Spur Gear"
            case .gearRack: "Gear Rack"
            case .helicalCoil: "Helical Coil"
            case .getDraftWalls: "Find Draft Walls"
            case .sweep: "Sweep"
            case .draftFaces: "Draft Faces"
            case .getThreadRims: "Find Thread Rims"
            case .thread: "Thread"
            case .getPlanarFace: "Read Planar Face"
            case .getSketch: "Inspect Sketch"
            case .getSketchRegions: "Find Sketch Regions"
            case .createSketch: "Create Sketch"
            case .createFaceSketch: "Sketch on Face"
            case .createSketchGeometry: "Create Sketch Geometry"
            case .replaceVertexPlane: "Replace Sketch Plane Vertices"
            case .editSketchGeometry: "Edit Sketch Geometry"
            case .importSketchDXF: "Import Sketch DXF"
            case .extrude: "Extrude"
            case .captureTargets: "Capture Intersecting Targets"
            case .sheetMetal: "Sheet Metal"
            case .editSheetMetal: "Edit Sheet Metal"
            case .getSheetMetal: "Inspect Sheet Metal"
            case .loft: "Loft"
            case .editLoft: "Edit Loft"
            case .shell: "Shell"
            case .editShell: "Edit Shell"
            case .boolean: "Boolean"
            case .splitBody: "Split Body"
            case .moveBodies: "Move Bodies"
            case .moveBody: "Move / Rotate"
            case .scaleBody: "Scale Body"
            case .linkedInstance: "Linked Instance"
            case .makeIndependent: "Make Independent"
            case .fittedPart: "Build Fitted Part"
            case .repeatFeature: "Repeat Feature"
            case .alignBody: "Align Body"
            case .bodyMirror: "Mirror Body"
            case .bodyPattern: "Body Pattern"
            case .editBodyPattern: "Edit Body Pattern"
            case .pathPattern: "Path Pattern"
            case .pointPattern: "Sketch Point Pattern"
            case .revolve: "Revolve"
            case .hole: "Hole"
            case .fillet: "Fillet"
            case .chamfer: "Chamfer"
            case .pocket: "Pocket"
            case .setExtrusionDepth: "Edit Extrusion Depth"
            case .editFeature: "Edit Feature"
            case .insertLibraryPart: "Insert Library Part"
            case .listConfigurations: "List Configurations"
            case .compareConfigurations: "Compare Configurations"
            case .setConfigurationRules: "Set Compatibility Rules"
            case .captureConfiguration: "Capture Configuration"
            case .editConfiguration: "Edit Configuration"
            case .removeConfiguration: "Remove Configuration"
            case .previewConfiguration: "Preview Configuration"
            case .listParameters: "List Parameters"
            case .editParameter: "Edit Parameter"
            case .setParameters: "Set Parameters"
            case .setBody: "Edit Body"
            case .setSketchVisibility: "Set Sketch Visibility"
            case .mergeSnapshot: "Merge Design Branch"
            case .setUnits: "Set Units"
            }
        }
    }

    struct Step {
        let command: Command
        let arguments: Object
        let alias: String?
        let beforeFeatureID: String?
        let continueBodyHistory: Bool
    }

    static let maximumBytes = 256 * 1024
    static let maximumSteps = 100
    static let maximumModeledEdits = 16
    static let timeout: Duration = .seconds(90)
    static let planOwnedArguments: Set<String> = ["document", "revision", "preview", "allowDownstreamProblems"]

    let label: String
    let steps: [Step]
    let originalSteps: Data

    init(label: String, objects: [Any]) throws {
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, label.utf8.count <= 128, !label.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw MCPFailure("Enter a plan label of 1 to 128 UTF-8 bytes without control characters.")
        }
        guard (1...Self.maximumSteps).contains(objects.count),
              try JSONSerialization.data(withJSONObject: objects).count <= Self.maximumBytes else {
            throw MCPFailure("A modeling plan needs 1 to 100 steps and at most 256 KiB of JSON.")
        }
        var aliases: Set<String> = []
        originalSteps = try JSONSerialization.data(withJSONObject: objects)
        steps = try objects.enumerated().map { index, value in
            guard let object = value as? Object, Set(object.keys).isSubset(of: ["command", "arguments", "as", "beforeFeatureID", "continueBodyHistory"]),
                  let name = object["command"] as? String, let command = Command(rawValue: name),
                  let arguments = object["arguments"] as? Object else {
                throw MCPFailure("Step \(index + 1) needs a listed modeling command and an arguments object.")
            }
            guard Self.planOwnedArguments.isDisjoint(with: arguments.keys) else {
                throw MCPFailure("Step \(index + 1) includes an argument controlled by the plan.")
            }
            var alias: String?
            if let value = object["as"] {
                guard let text = value as? String,
                      text.wholeMatch(of: #/[A-Za-z_][A-Za-z0-9_]{0,47}/#) != nil, aliases.insert(text).inserted else {
                    throw MCPFailure("Step \(index + 1) needs a unique alias of up to 48 ASCII letters, digits, or underscores.")
                }
                alias = text
            }
            let anchor = object["beforeFeatureID"] as? String
            if object["beforeFeatureID"] != nil {
                guard let anchor, !anchor.isEmpty, arguments["beforeFeatureID"] == nil else {
                    throw MCPFailure("Step \(index + 1) needs a single insertion point.")
                }
                switch command {
                case .createSketch, .createFaceSketch, .createSketchGeometry, .importSketchDXF, .extrude,
                     .revolve, .hole, .pocket, .fillet, .chamfer, .loft, .shell, .splitBody, .boolean,
                     .alignBody, .bodyMirror, .bodyPattern, .pathPattern, .pointPattern, .repeatFeature, .linkedInstance, .moveBody, .scaleBody,
                     .fittedPart, .thread, .fastener, .spurGear, .gearRack, .helicalCoil, .draftFaces, .sweep, .sheetMetal,
                     .leadScrew, .matchingNut:
                    guard arguments["replace"] == nil else { throw MCPFailure("Insert a new feature, not a replacement.") }
                case .getTopology, .getPlanarFace, .getSketch, .getSketchRegions, .getThreadRims, .getDraftWalls:
                    guard object["continueBodyHistory"] == nil else { throw MCPFailure("Discovery cannot continue body history.") }
                default: throw MCPFailure("Step \(index + 1) does not support historical insertion.")
                }
            }
            if let value = object["continueBodyHistory"] {
                guard anchor != nil, CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID() else {
                    throw MCPFailure("Use continueBodyHistory only as a Boolean with beforeFeatureID.")
                }
            }
            return Step(command: command, arguments: arguments, alias: alias, beforeFeatureID: anchor,
                        continueBodyHistory: object["continueBodyHistory"] as? Bool ?? true)
        }
        self.label = label
    }

    static func describe(_ step: Step, at index: Int, error: Error) -> MCPFailure {
        MCPFailure("Step \(index + 1) (\(step.command.rawValue)) · \(error.localizedDescription)")
    }

    func resolvedAnchor(for step: Step, results: [Object], aliases: [String: Int]) throws -> String? {
        guard let anchor = step.beforeFeatureID else { return nil }
        var limit = Self.maximumBytes
        guard let id = try Self.resolve(anchor, results: results, aliases: aliases, depth: 0, remaining: &limit) as? String else {
            throw MCPFailure("Choose an earlier feature ID as the insertion point.")
        }
        return id
    }

    func resolvedArguments(for step: Step, results: [Object], aliases: [String: Int]) throws -> Object {
        var referenceBytesRemaining = Self.maximumBytes
        let arguments = try step.arguments.mapValues {
            try Self.resolve($0, results: results, aliases: aliases, depth: 0, remaining: &referenceBytesRemaining)
        }
        guard try JSONSerialization.data(withJSONObject: arguments).count <= Self.maximumBytes else {
            throw MCPFailure("Resolved step arguments exceed 256 KiB.")
        }
        return arguments
    }

    private static func resolve(_ value: Any, results: [Object], aliases: [String: Int],
                                depth: Int, remaining: inout Int) throws -> Any {
        guard depth <= 32 else { throw MCPFailure("Plan arguments exceed the nesting limit.") }
        if let string = value as? String, string.hasPrefix("$") {
            let path = string.dropFirst().split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard let name = path.first, let source = aliases[name], results.indices.contains(source) else {
                throw MCPFailure("Unknown or forward plan reference \(string).")
            }
            let keys = path.count == 1 ? ["id"] : Array(path.dropFirst())
            return try reference(in: results[source], path: keys, remaining: &remaining)
        }
        if let object = value as? Object {
            if let literal = object["$literal"] {
                guard object.count == 1, let text = literal as? String else {
                    throw MCPFailure("A literal plan string needs a single text value.")
                }
                return text
            }
            if let joined = object["$join"] {
                guard object.count == 1, let pieces = joined as? [Any], (1...32).contains(pieces.count) else {
                    throw MCPFailure("A joined plan string needs 1 to 32 text values.")
                }
                return try pieces.map { piece in
                    guard let text = try resolve(piece, results: results, aliases: aliases,
                                                 depth: depth + 1, remaining: &remaining) as? String else {
                        throw MCPFailure("A joined plan string can only contain text.")
                    }
                    return text
                }.joined()
            }
            if let target = object["$result"] {
                guard object.count == 1, let descriptor = target as? Object,
                      Set(descriptor.keys) == ["step", "path"], let index = integer(descriptor["step"]),
                      results.indices.contains(index), let path = descriptor["path"] as? [Any], path.count <= 16 else {
                    throw MCPFailure("A result reference needs an earlier zero-based step and a path.")
                }
                let resolved = try path.map { try resolve($0, results: results, aliases: aliases, depth: depth + 1, remaining: &remaining) }
                return try reference(in: results[index], path: resolved, remaining: &remaining)
            }
            return try object.mapValues { try resolve($0, results: results, aliases: aliases, depth: depth + 1, remaining: &remaining) }
        }
        if let array = value as? [Any] {
            return try array.map { try resolve($0, results: results, aliases: aliases, depth: depth + 1, remaining: &remaining) }
        }
        return value
    }

    private static func reference(in result: Object, path: [Any], remaining: inout Int) throws -> Any {
        guard path.count <= 16 else { throw MCPFailure("Result references can contain at most 16 path components.") }
        var value: Any = result
        for part in path {
            if let object = value as? Object, let key = part as? String, let child = object[key] {
                value = child
            } else if let array = value as? [Any], let index = integer(part) ?? (part as? String).flatMap(Int.init),
                      array.indices.contains(index) {
                value = array[index]
            } else {
                throw MCPFailure("A plan result reference points to an absent field or array item.")
            }
        }
        remaining -= try JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed).count
        guard remaining >= 0 else { throw MCPFailure("Resolved step arguments exceed 256 KiB.") }
        return value
    }

    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return Int(exactly: number.doubleValue)
    }
}
