import AppKit
import Combine
import MacCadCore
import MacCadPersistence
import MacCadSketch
import simd

private struct SingleScalarDecoder: Decoder, SingleValueDecodingContainer {
    enum Value { case string(String), number(NSNumber) }
    let value: Value
    var codingPath: [CodingKey] { [] }
    var userInfo: [CodingUserInfoKey: Any] { [:] }
    private func mismatch<U>(_ type: U.Type) -> DecodingError {
        .typeMismatch(type, .init(codingPath: [], debugDescription: "Expected \(type)."))
    }
    func container<K: CodingKey>(keyedBy type: K.Type) throws -> KeyedDecodingContainer<K> { throw mismatch(K.self) }
    func unkeyedContainer() throws -> UnkeyedDecodingContainer { throw mismatch([Any].self) }
    func singleValueContainer() throws -> SingleValueDecodingContainer { self }
    func decodeNil() -> Bool { false }
    func decode(_ type: Bool.Type) throws -> Bool { throw mismatch(type) }
    func decode(_ type: String.Type) throws -> String { if case .string(let s) = value { return s }; throw mismatch(type) }
    func decode(_ type: Double.Type) throws -> Double {
        if case .number(let n) = value, n.doubleValue.isFinite { return n.doubleValue }
        throw mismatch(type)
    }
    func decode(_ type: Float.Type) throws -> Float { Float(try decode(Double.self)) }
    private func exact<I: FixedWidthInteger>(_ type: I.Type, _ convert: (NSNumber) -> I?) throws -> I {
        if case .number(let n) = value, let v = convert(n) { return v }
        throw mismatch(type)
    }
    func decode(_ type: Int.Type) throws -> Int { try exact(type, Int.init(exactly:)) }
    func decode(_ type: Int8.Type) throws -> Int8 { try exact(type, Int8.init(exactly:)) }
    func decode(_ type: Int16.Type) throws -> Int16 { try exact(type, Int16.init(exactly:)) }
    func decode(_ type: Int32.Type) throws -> Int32 { try exact(type, Int32.init(exactly:)) }
    func decode(_ type: Int64.Type) throws -> Int64 { try exact(type, Int64.init(exactly:)) }
    func decode(_ type: UInt.Type) throws -> UInt { try exact(type, UInt.init(exactly:)) }
    func decode(_ type: UInt8.Type) throws -> UInt8 { try exact(type, UInt8.init(exactly:)) }
    func decode(_ type: UInt16.Type) throws -> UInt16 { try exact(type, UInt16.init(exactly:)) }
    func decode(_ type: UInt32.Type) throws -> UInt32 { try exact(type, UInt32.init(exactly:)) }
    func decode(_ type: UInt64.Type) throws -> UInt64 { try exact(type, UInt64.init(exactly:)) }
    func decode<U: Decodable>(_ type: U.Type) throws -> U { try U(from: self) }
}

@MainActor
struct MacCadMCP {
    typealias Object = MCPServer.Object
    typealias Tool = MCPServer.Tool
    let application: Application

    // Keep one shell review per live document. Neither a review nor its token
    // retains the window, the underlying solids, or a previous model revision.
    private final class PrintReview {
        let id = UUID()
        let evaluationID: UUID
        let revision: UInt64
        let bodyIDs: [CADID]
        let needsAcknowledgment: Bool

        init(evaluationID: UUID, revision: UInt64, bodyIDs: [CADID], needsAcknowledgment: Bool) {
            self.evaluationID = evaluationID
            self.revision = revision
            self.bodyIDs = bodyIDs
            self.needsAcknowledgment = needsAcknowledgment
        }
    }

    let optionReviews = NSMapTable<SceneDocument, DesignOptionReview>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)

    let visualFrames = NSMapTable<SceneDocument, MCPVisualFrame>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)

    let printStudioReviews = NSMapTable<SceneDocument, PrintReviewSnapshot>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)
    private let printReviews = NSMapTable<SceneDocument, PrintReview>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)

    static let jsonEncoder = JSONEncoder()
    nonisolated static let jsonDecoder = JSONDecoder()
    static let posixLocale = Locale(identifier: "en_US_POSIX")
    static let string: Object = ["type": "string"]
    static let number: Object = ["type": "number"]
    static let densitySchema: Object = ["type": "number", "exclusiveMinimum": 0]
    static let integer: Object = ["type": "integer", "minimum": 0]
    static let boolean: Object = ["type": "boolean"]
    static let object: Object = ["type": "object"]
    static let strings: Object = ["type": "array", "items": string]
    static let uniqueStrings: Object = array(string, min: 1, unique: true)
    static let modelDimension: Object = ["type": ["number", "string"]]
    static let xy: Object = array(number, min: 2, max: 2)
    static let xyz: Object = array(number, min: 3, max: 3)
    static let topologySelector = modelingObject(
        ["body": string, "featureID": string, "reference": string], requiring: ["body", "featureID", "reference"])
    static let fitDiameter = modelingObject(["diameterMM": number, "lowerMM": number, "upperMM": number], requiring: ["diameterMM"])
    static let thinWallPlacements = choice(ThinWallPlacement.self)
    static let thinWallDescription = "Use thinWallThickness in mm on a whole path or circle. thinWallPlacement defaults to centered. Use inside or outside for closed paths, left or right for open paths. For left or right, optional thinWallAnchor is a path curve ID whose authored direction defines the side."
    private static let shellRim = modelingObject([
        "kind": choice(ShellParameters.Rim.Kind.self), "width": number, "height": number,
        "clearance": number, "endClearance": number
    ], requiring: ["kind", "width", "height"])
    private static let shellMounts = modelingObject([
        "columns": integer, "rows": integer, "pitchX": number, "pitchY": number,
        "diameter": number, "height": number, "ribLength": number, "pilotDiameter": number, "pilotDepth": number
    ], requiring: ["columns", "diameter", "height", "pilotDepth", "pilotDiameter", "pitchX", "pitchY", "ribLength", "rows"])
    private static let independentWalls = array(modelingObject(["face": faceSelector, "thickness": modelDimension],
        requiring: ["face", "thickness"]), max: ShellParameters.maxWalls)
    private static let shellMethods = choice(["enclosure"] + ShellParameters.Method.allCases.map(\.rawValue))
    static let cameraAngles = modelingObject(["azimuth": range(-180...180), "elevation": range(-90...90)], requiring: ["azimuth", "elevation"])
    static let punchAlongFrom = choice(SheetMetalParameters.Punch.AlongReference.self)
    static let punchAcrossFrom = choice(SheetMetalParameters.Punch.AcrossReference.self)
    static let punchKind = choice(["round", "slotAlong", "slotAcross", "keyhole", "window", "hexagon", "notch", "vNotch", "endNotch", "endVNotch", "cornerClip"])
    static let punchSkip: Object = ["type": "array", "items": integer]
    static let punchRing = modelingObject(["count": integer, "centerAlong": modelDimension, "centerAcross": modelDimension,
                                          "sweepDegrees": modelDimension, "rotateCopies": boolean],
                                          requiring: ["count", "centerAlong", "centerAcross"])
    static let punchGrid = modelingObject(["columns": integer, "rows": integer, "alongPitch": modelDimension,
                                           "acrossPitch": modelDimension, "rowOffset": modelDimension, "angleDegrees": modelDimension], requiring: ["columns", "rows"])
    static let sheetPunch = modelingObject(["run": integer, "along": modelDimension, "across": modelDimension,
                                            "diameter": modelDimension, "kind": punchKind, "centerDistance": modelDimension, "rotationDegrees": modelDimension,
                                            "neckWidth": modelDimension, "windowLength": modelDimension, "windowWidth": modelDimension,
                                            "grid": punchGrid, "ring": punchRing, "skip": punchSkip,
                                            "alongFrom": punchAlongFrom, "acrossFrom": punchAcrossFrom],
                                           requiring: ["run", "along", "across", "diameter"])
    static let customFinish = modelingObject([
        "hex": string, "metallic": range(0...1), "roughness": range(0.01...1),
        "texture": choice(BodyFinish.Texture.self), "grainScale": range(0.25...8), "grainAngleDegrees": range(-180...180),
        "opacity": range(0.01...1), "reflectivity": range(0...1)
    ], requiring: ["hex", "metallic", "roughness"])
    static let printPlate = modelingObject([
        "width": range(1...10000), "depth": range(1...10000), "height": range(1...10000),
        "gap": range(0.1...10000), "margin": numMin(0), "allowRotation": boolean
    ], requiring: ["width", "depth", "height"])
    static let coordinates: Object = ["type": "array", "items": number]

    static func range(_ limits: ClosedRange<Double>) -> Object { ["type": "number", "minimum": limits.lowerBound, "maximum": limits.upperBound] }
    static func range(_ limits: ClosedRange<Double>, description: String) -> Object {
        ["type": "number", "minimum": limits.lowerBound, "maximum": limits.upperBound, "description": description]
    }
    static func degRange(_ radians: ClosedRange<Double>, description: String? = nil) -> Object {
        var s = range((radians.lowerBound * 180 / .pi)...(radians.upperBound * 180 / .pi))
        if let description { s["description"] = description }
        return s
    }
    static func numMin(_ minimum: Double, description: String? = nil) -> Object {
        var s: Object = ["type": "number", "minimum": minimum]
        if let description { s["description"] = description }
        return s
    }
    static func intRange(_ limits: ClosedRange<Int>, description: String? = nil) -> Object {
        var s: Object = ["type": "integer", "minimum": limits.lowerBound, "maximum": limits.upperBound]
        if let description { s["description"] = description }
        return s
    }
    static func intMin(_ minimum: Int) -> Object { ["type": "integer", "minimum": minimum] }
    static func choice(_ values: [String]) -> Object { ["type": "string", "enum": values] }
    static func choice<E: CaseIterable & RawRepresentable>(_ type: E.Type) -> Object where E.RawValue == String {
        choice(E.allCases.map(\.rawValue))
    }
    static func array(_ items: Object, min: Int? = nil, max: Int? = nil, unique: Bool = false) -> Object {
        var s: Object = ["type": "array", "items": items]
        if let min { s["minItems"] = min }
        if let max { s["maxItems"] = max }
        if unique { s["uniqueItems"] = true }
        return s
    }
    static func modelingObject(_ properties: Object, requiring: [String]) -> Object {
        ["type": "object", "properties": properties, "required": requiring, "additionalProperties": false]
    }
    static func uniformObject(_ keys: [String], type: Object = number, requiring required: [String]? = nil) -> Object {
        modelingObject(Dictionary(uniqueKeysWithValues: keys.map { ($0, type) }), requiring: required ?? keys)
    }
    static func formulaObject(_ fields: [String: ModelInputError.Field]) -> Object {
        modelingObject(fields.mapValues { _ in string }, requiring: [])
    }
    static func formulaObject(_ keys: [String]) -> Object { uniformObject(keys, type: string, requiring: []) }

    static func deg(_ radians: Double) -> Double { radians * (180 / .pi) }
    static func rad(_ degrees: Double) -> Double { degrees * (.pi / 180) }
    static func planStep(_ command: String, _ arguments: Object, as alias: String? = nil) -> Object {
        var step: Object = ["command": command.hasPrefix("maccad_") ? command : "maccad_" + command, "arguments": arguments]
        step["as"] = alias
        return step
    }
    static func runDetached<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        let task = Task.detached(priority: .userInitiated, operation: work)
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
    nonisolated static func bodyRecords(in part: PartEvaluation) -> [CADID: BodyRecord] {
        Dictionary(uniqueKeysWithValues: part.package.manifest.bodies.map { ($0.id, $0) })
    }
    static func validatedTitle(_ args: Arguments, default fallback: String,
                               message: String = "Use a nonempty title up to 240 UTF-8 bytes.") throws -> String {
        let title: String = try args.optional("title") ?? fallback
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.utf8.count <= 240 else {
            throw MCPFailure(message)
        }
        return title
    }
    func writeExport(to url: URL, overwrite: Bool, in window: DocumentWindow,
                     beforeWrite: (@MainActor () throws -> Void)? = nil,
                     produce: @escaping @MainActor () async throws -> Data) async throws {
        try await withModelExportTicket(in: window) { ticket in
            let data = try await produce()
            try beforeWrite?()
            try await STEPDestination.write(to: url, replacingExisting: overwrite, beforeReplacement: { try ticket.validate() }) { staged in
                try data.write(to: staged)
            }
        }
    }
    func parseFormulas(_ args: Arguments, fields: [String: ModelInputError.Field],
                       active: Set<ModelInputError.Field>? = nil,
                       invalid: (String) -> String) throws -> [FeatureExpression] {
        let formulas: [String: String] = try args.optional("formulas") ?? [:]
        return try formulas.sorted { $0.key < $1.key }.map { name, source in
            guard let field = fields[name], active?.contains(field) ?? true else { throw MCPFailure(invalid(name)) }
            return .init(field: field, formula: try sketchFormula(source))
        }
    }
    func openWindow(for handle: String, message: String = "The document window is closed or the handle is unknown. List documents again.") throws -> DocumentWindow {
        guard let window = application.mcpWindows.first(where: { $0.automationID == handle }) else { throw MCPFailure(message) }
        return window
    }

    static let patternOmissions: Object = array(
        modelingObject(["row": integer, "column": integer, "instance": integer], requiring: []), max: CutPattern.maximumInstances)
    static let cutPatternSelector = patternSelector(forBodies: false)
    static let bodyPatternSelector = patternSelector(forBodies: true)
    static let gridAngleDegrees = range(-360...360,
        description: "Rectangular grids and linear repeats only. Turn the step directions counterclockwise in the support plane without rotating the copies. Defaults to zero. Bind with formulas.gridAngle.")

    private static func patternSelector(forBodies: Bool) -> Object {
        var properties: Object = [
            "type": choice(forBodies ? ["rectangular", "circular", "helical"] : ["rectangular", "circular"]),
            "columns": integer, "rows": integer, "columnSpacing": number, "rowSpacing": number,
            "angleDegrees": gridAngleDegrees, "count": integer, "center": coordinates, "sweepDegrees": number
        ]
        if forBodies { properties["angleStepDegrees"] = number; properties["axialStep"] = number }
        return modelingObject(properties, requiring: ["type"])
    }

    private static let faceArguments: Object = ["body": string, "featureID": string, "reference": string, "cap": choice(["start", "end"])]
    static let faceSelector = modelingObject(faceArguments, requiring: ["body"])
    private static let sketchPointSelector = modelingObject(["sketch": string, "point": string], requiring: ["sketch", "point"])
    private static let sketchArguments: Object = ["revision": integer, "shape": choice(["rectangle", "circle"]),
        "origin": coordinates, "width": number, "height": number, "radius": number, "name": string, "preview": boolean]
    private static let sketchDXFUnits = SketchDXF.Unit.allCases.map(\.rawValue)

    static func tool(_ name: String, _ description: String, _ properties: Object = [:],
                             requiring: [String] = [], readOnly: Bool = false) -> Tool {
        Tool("maccad_\(name)", description, properties.merging(["document": string], uniquingKeysWith: { current, _ in current }),
             requiring: ["document"] + requiring, readOnly: readOnly)
    }

    private static let studioTool: Tool = {
        let settings: Object = [
            "lightRig": choice(StudioSettings.LightRig.self),
            "filmStrength": range(0...100), "environment": choice(StudioSettings.Environment.self),
            "matchEnvironment": boolean, "environmentIntensity": range(0...300), "environmentRotation": range(-180...180),
            "focalLengthMM": range(SavedCameraView.Studio.lensRange), "aperture": range(SavedCameraView.Studio.apertureRange),
            "focusOffsetMM": range(SavedCameraView.Studio.focusRange), "depthOfField": boolean, "explodedPercent": range(0...100),
            "finish": choice(StudioSettings.Finish.self), "backdrop": choice(StudioSettings.Backdrop.self),
            "gradientStart": string, "gradientEnd": string, "gradientAngle": range(StudioSettings.gradientAngleRange),
            "lightRotation": range(StudioSettings.lightRotationRange),
            "keyIntensity": range(StudioSettings.intensityRange), "fillIntensity": range(StudioSettings.intensityRange),
            "rimIntensity": range(StudioSettings.intensityRange),
            "keyFilter": string, "fillFilter": string, "rimFilter": string,
            "exposure": range(StudioSettings.exposureRange), "reflections": range(StudioSettings.reflectionsRange),
            "softboxShape": choice(StudioSettings.SoftboxShape.self),
            "softboxSize": range(StudioSettings.softboxSizeRange), "softboxLift": range(StudioSettings.softboxLiftRange),
            "zebraStripes": boolean, "zebraAngle": range(StudioSettings.zebraAngleRange),
            "zebraCount": intRange(StudioSettings.zebraCountRange),
            "draftAnalysis": boolean, "draftAngle": range(StudioSettings.draftAngleRange),
            "draftDirection": choice(StudioSettings.PullDirection.self),
            "transparentPNG": boolean, "framesForHD": boolean, "showsModelEdges": boolean,
            "showsGroundShadow": boolean, "showsAmbientOcclusion": boolean, "rayTracing": boolean, "reflectionShadows": boolean,
            "occlusionRadiusMM": range(StudioSettings.occlusionRadiusRange), "colorBounce": range(StudioSettings.colorBounceRange),
            "shadowSoftness": range(StudioSettings.shadowSoftnessRange),
            "reflectionQuality": choice(StudioSettings.ReflectionQuality.self), "shadowQuality": choice(StudioSettings.ShadowQuality.self),
            "pathSamples": intRange(0...64), "reflectionDepth": intRange(1...2)
        ]
        return tool("studio", "Read Photo Studio status, show it, or return to the model. Use materials to browse preset identifiers, optical properties and families. Filter by materialQuery and request a labeled Studio swatch image with includeImage. Use maccad_set_body to apply the result. In a visible session present opens current plus saved Studio views full screen. Use nextSlide, previousSlide and endPresentation to control the show. Show accepts a preset, partial settings overrides, projection and an orientation or cameraAngles to fit. Place a decal using a PNG path, body, planar face reference and widthMM, or adjust an existing decal with offsets in mm, angle in degrees, finish and opacity in percent. Choose cinema for a contrasty Atelier dome or set filmStrength from 0 to 100 percent. Import a local 2:1 Radiance .hdr with environmentPath or choose a built-in environment. Lens length applies in Perspective. Positive focusOffsetMM shifts focus toward the camera. Use explodedPercent with a saved assembly layout. Give azimuth in degrees from +X toward +Y and elevation above XY. Front is −90 and 0. Use backdrop customGradient with gradientStart and gradientEnd in #RRGGBB and gradientAngle in degrees (0 down, 90 right). Set frameFill (0.50 to 0.96) to center visible solids in the HD frame and enable framesForHD. Rotation is in degrees, exposure in EV and reflections in percent. Scale keyIntensity, fillIntensity and rimIntensity independently from 0 to 300 percent of the rig. Use keyFilter, fillFilter and rimFilter in #RRGGBB to tint the lights. White clears a filter. Choose tall, strip, square or wide for softboxShape to adjust the key and fill highlights. Set softboxSize to 25–200 percent and softboxLift to −45 through 105 degrees relative to the default, leaving direct light unchanged. Enable zebraStripes to inspect reflected bands across all finishes. Set zebraAngle from −180 to 180 degrees (0 horizontal) and zebraCount to 4–64. Enable draftAnalysis to inspect surface draft relative to a world-axis draftDirection (default +Z). Set draftAngle from 0.1 to 30 degrees (default 3). Teal and coral meet the positive and negative thresholds. Amber is below the required magnitude. Enabling either inspection disables the other. Set both false for normal lighting. Choose pathTrace for progressive multi-bounce lighting in a stationary viewport and still exports. With rayTracing enabled, pathSamples selects 1–64 passes or 0 for preview lighting. For ray tracing set reflectionDepth to 1 or 2, reflectionQuality to mirror, standard or fine, shadowSoftness to 0–200 percent and shadowQuality to fast, standard or fine. Set reflectionShadows to true to trace direct shadows at both reflection depths. With showsAmbientOcclusion and rayTracing enabled, occlusionRadiusMM selects screen space at 0 or traced ambient shading up to 100 mm. With a positive radius, colorBounce (0–100 percent) adds one diffuse light bounce.",
                    ["action": choice(["status", "show", "model", "present", "nextSlide", "previousSlide", "endPresentation", "materials"]),
                     "materialQuery": string, "includeImage": boolean,
                     "preset": choice(StudioSettings.Preset.self), "settings": modelingObject(settings, requiring: []),
                     "frameFill": range(0.50...0.96), "environmentPath": string, "removeDecal": boolean,
                     "decal": modelingObject(["body": string, "reference": string, "path": string,
                         "finish": choice(StudioDecal.Finish.self), "opacity": range(0...100),
                         "widthMM": range(0.01...100000), "offsetX": number, "offsetY": number, "angle": range(-360...360)], requiring: []),
                     "orientation": choice(Camera.Orientation.self), "cameraAngles": cameraAngles,
                     "projection": choice(Camera.Projection.self)], requiring: ["action"])
    }()

    static func previewPlanTool(allowed: Set<String>? = nil) -> Tool {
        let commands = MacCadModelingPlan.Command.allCases.map(\.rawValue).filter { allowed?.contains($0) ?? true }
        return tool("preview_plan", "Start a cancellable native preview of 1–100 modeling or discovery steps. Steps use command, arguments and optional as. On new modeling features or topology, face and region queries set step-level beforeFeatureID to work earlier in history. Inserts continue body history by default.",
             ["revision": integer, "label": string, "steps": array(modelingObject([
                "command": choice(commands), "arguments": object, "as": string, "beforeFeatureID": string, "continueBodyHistory": boolean
             ], requiring: ["command", "arguments"]), min: 1, max: MacCadModelingPlan.maximumSteps)],
             requiring: ["revision", "steps"])
    }

    private static let primaryTools: [Tool] = [
        driveEngineeringTool, precisionTool, manufacturingDefinitionTool, cutterAccessTool, compoundMotionTool, factoryTool, robotCellTool, toolroomTool, fiveAxisTool, stackAnalysisTool, toleranceStudiesTool, productionTool,
        gearDriveTool, helpTool, examplesTool, tourTool,
        sketch3DTool, spatialLoftTool, mechanismTool, flexibleTool, frameTool, frameStockTool, rolledSheetTool, gussetTool, tubePatternTool, linkageTool, motionDesignerTool, camDesignerTool, motionSequenceTool, drivePlaygroundTool, constructionPlannerTool, roseEngineTool, dynamicDriveTool, acousticsTool, flexibleMotionTool, mechanicalScoreTool, ornamentalGeometryTool, connectedDriveTool, writingMachineTool, synthesisTool, suspensionTool, structuralTool, optimizeLoadsTool, simulateStockTool,
        .init("maccad_list_documents", "List live MacCad windows and handles. Use compact:true to omit per-body geometry. includePresentation:true reports the launch mode and preview visibility.", ["compact": boolean, "includePresentation": boolean], readOnly: true),
        .init("maccad_new_document", "Create an untitled document. Omit template for an empty part or choose an editable File → New from Template design.",
              ["template": choice(PartTemplate.self)]),
        .init("maccad_open_document", "Open a native .maccad package. Use compact:true for a short receipt and design_brief to find bodies.", ["path": string, "compact": boolean], requiring: ["path"]),
        tool("focus_document", "Bring a specific document window to the front."),
        tool("close_document", "Close a saved or unchanged document. Save edits first."),
        tool("save_document", "Save to the current location or an absolute .maccad path. Overwrite at a new location requires explicit permission.",
             ["path": string, "overwrite": boolean]),
        tool("list_snapshots", "List named local design snapshots, newest first. Copies with the same document ID share this history. Set regression and revision to rerun current saved requirements on the current model and each snapshot. Optional snapshotIDs selects branches.",
             ["regression": boolean, "revision": integer, "snapshotIDs": strings], readOnly: true),
        tool("merge_snapshot", "Preview a three-way native geometry merge from a child snapshot and its recorded parent, retaining current design requirements and locks. Conflicting records or failed checks block the merge. Check plan_status, review_changes and apply_plan.",
             ["revision": integer, "snapshotID": string], requiring: ["snapshotID", "revision"]),
        tool("capture_snapshot", "Save the current editable package, including unsaved edits, as a named local snapshot. Optional planId captures a ready preview as a branch without applying it. Optional parentID and rationale record lineage and intent. Set saveReplay with a ready MCP plan and a parent matching the live model to retain the plan steps locally.",
             ["name": string, "revision": integer, "planId": string, "parentID": string, "rationale": string, "saveReplay": boolean], requiring: ["name", "revision"]),
        tool("compare_snapshot", "Compare a local snapshot to the current assembly by stable body ID. Reports totals including hidden bodies, changes, design sections and rebuild diagnostics. Optional matching PNGs show visible bodies. Select parameterChanges[].step entries for preview_plan to recover individual formulas. Set includeReplay to read recorded steps and the parent ID for reproduction in an independent copy.",
             ["snapshotID": string, "revision": integer, "includeImages": boolean, "includeReplay": boolean], requiring: ["snapshotID", "revision"], readOnly: true),
        tool("restore_snapshot_copy", "Open the snapshot as an independent unsaved document with a new ID. Returns its document handle. Save it to a new path.",
             ["snapshotID": string, "revision": integer], requiring: ["snapshotID", "revision"]),
        tool("delete_snapshot", "Permanently delete one local snapshot by ID. Requires confirm=true. Does not edit the design.",
             ["snapshotID": string, "revision": integer, "confirm": boolean], requiring: ["snapshotID", "revision", "confirm"]),
        tool("compare_feature", "Compare authored geometry immediately before and after one valid feature. Returns counts, body IDs and volume in cubic mm. Direct calls can request includeImages for matching native PNG thumbnails. Use numeric comparisons in plans.",
             ["featureID": string, "includeImages": boolean], requiring: ["featureID"], readOnly: true),
        traceDependenciesTool,
        briefTool, visualPickTool, probeStackTool,
        tool("get_model", "Read the exact native manifest, feature states, active body IDs and versions, and model revision.", readOnly: true),
        recognitionTool, topologyTool, measureGeometryTool, exportWallMapTool, measureSectionTool, checkClearancesTool, inspectClearanceTool, materialDifferenceTool, recognizePlateTool, exportMillTool, recoverPlateTool, matchPlateTool, designAdapterTool, fitBoltCircleTool, exportBoltCircleTool, captureFixtureTool, inspectFixtureTool, recognizeTurningTool, recoverTurningTool, exportTurningTool, manufacturingChecksTool, printStudioTool, fingerprintTool, printReliabilityTool, makerToolsTool,
        sweepTool, draftWallsTool, draftFacesTool, threadRimsTool, threadTool, hardwareCatalogTool, fastenerTool, fastenerPlacementTool,
        spurGearTool, gearRackTool, helicalCoilTool,
        tool("get_planar_face", "Read the exact native sketch frame and trimmed-face centroid using a persistent face reference or an extrusion cap. Pass hinges: {} for straight hinge selectors and directed endpoints, paginated by offset and limit.",
             faceArguments.merging(["hinges": modelingObject(["offset": integer, "limit": integer], requiring: [])]) { _, value in value }, requiring: ["body"], readOnly: true),
        inspectSketchTool,
        tool("get_sketch_regions", "List bounded regions of a solved sketch with persistent references, areas, and local bounds. Available as a read-only modeling plan step.",
             ["sketch": string, "offset": integer, "limit": integer, "expectedCount": integer],
             requiring: ["sketch"], readOnly: true),
        tool("edit_feature", "Preview or apply a native feature edit. Append, replace, suppress, restore, move, or delete. Feature objects use the native manifest format.",
             ["revision": integer, "action": choice(["append", "replace", "suppress", "restore", "move", "delete"]),
              "featureID": string, "feature": object, "index": integer, "preview": boolean,
              "allowDownstreamProblems": boolean], requiring: ["revision", "action"]),
        tool("reference_repair", "Open, inspect, select, preview, apply, or cancel a native reference repair. Open with revision and featureID. Use referenceRole endFace for the stop of a To Face extrusion or Hole. Holes default to entryFace. Select with repairId and choiceId for a sketch support, Hole entry face or treatment edge. Historical face choices can identify the extrusionCap. For midplanes use ordered choiceIds [first face, second face]. For angled sketches use [face] to discover hinges, then [face, hinge]. Preview or cancel with repairId. Apply with repairId and the current proofId. Or audit all enabled topology inputs with revision, then targets with revision, featureID and input for earlier bodies. Add bodyID for planar face, edge or vertex ordinals. Use batch with revision and changes using bodyID, producerID and ordinal from targets. Set shared to include identical references across features. Review with plan_status and apply_plan or cancel_plan.",
             ["action": choice(ReferenceRepairAction.self), "revision": integer, "featureID": string,
              "referenceRole": choice(["entryFace", "endFace"]), "edgeSlot": integer, "repairId": string, "choiceId": integer, "proofId": string,
              "choiceIds": array(integer, min: 1, max: 2, unique: true),
              "input": integer, "bodyID": string,
              "changes": array(modelingObject(["featureID": string, "input": integer, "bodyID": string, "producerID": string,
                                              "ordinal": integer, "shared": boolean],
                                             requiring: ["featureID", "input", "bodyID", "producerID", "ordinal"]), min: 1, max: 256),
              "offset": ["type": "integer", "minimum": 0, "default": 0],
              "limit": ["type": "integer", "minimum": 1, "maximum": 100, "default": 50]], requiring: ["action"]),
        tool("create_sketch", "Create a dimensioned datum-plane rectangle or circle. Use create_sketch_geometry for general sketches and constraints.",
             sketchArguments.merging(["plane": choice(["XY", "XZ", "YZ"]), "offset": number, "componentID": string], uniquingKeysWith: { existing, _ in existing }),
             requiring: ["revision", "plane", "shape"]),
        tool("create_face_sketch", "Create a dimensioned rectangle or circle attached to a persistent planar face. Defaults to the face centroid; explicit origins use local millimeters.",
             sketchArguments.merging(["support": faceSelector], uniquingKeysWith: { existing, _ in existing }),
             requiring: ["revision", "support", "shape"]),
        sketchGeometryTool, vertexPlaneTool, sketchEditsTool,
        tool("import_sketch_dxf", "Preview a local sketch DXF as an editable sketch in the specified or active component. Omit units or use file to use declared units. Apply or cancel the returned modeling plan.",
             ["revision": integer, "path": string, "componentID": string, "plane": choice(DatumPlane.self),
              "units": choice(["file"] + sketchDXFUnits), "name": string], requiring: ["revision", "path", "plane"]),
        tool("loft", "Loft two to eight ordered, parallel sketch sections. Mix circles at any station with aligned regular polygons of a common side count from 3 to 32. Centers can shift between planes. Omit guideRail or use one guide through corresponding rim points, such as a flat midpoint and its matching arc midpoint. For paired guides between polygons and circles use an even side count from 6 to 32. Connect opposite flat midpoints to matching ends of a diameter at every section. Squares follow rectangle rules. For polygon-only lofts without guideRail, rotate matching regularPolygon sections (3–16 sides including squares) using angleDegrees on each sketch. Each span joins the nearest vertices. Avoid the ambiguous half step of 180° divided by sides and add sections for larger turns. Set guideRail to one sketch with one or two guides through matching rim points on all sections. Each guide is a cubic spline or a chain of cubics joined at section rims. Each segment must progress strictly through the planes. Either drawing direction and any sketch order work. Match control heights across both guides. For circles alone or aligned regular polygons alone use opposite rays through their centers. Match corresponding vertices or edge fractions on aligned polygons and rectangles, or corner angles on rounded rectangles. Convex polygons with unequal sides accept 3–16 parallel matching edges and one guide. For two guides on unequal polygons use 4–16 sides. Join matching vertices or edge fractions on opposite ends. Two flats parallel to the guide chord must cross its perpendicular bisector. Circles can mix with sharp or rounded rectangles. Match the side midpoint to the corresponding circle quarter midpoint. For paired guides on rectangles use opposite straight-side midpoints and the matching diameter ends on any circles. Supply wallThickness in mm or as a length formula for an open duct.",
             ["revision": integer, "sections": array(string, min: 2, max: 8, unique: true),
              "guideRail": string, "wallThickness": modelDimension, "mode": choice(["newBody", "join", "cut"]),
              "target": string, "name": string, "preview": boolean], requiring: ["revision", "sections"]),
        tool("edit_loft", "Preview edits to an existing loft by featureID. Omitted fields retain their values. Replace the ordered sections, choose guideRail or removeGuide, or set wallThickness in mm or by formula. For a regular polygon and circle transition use one guide through matching rim points. With 6–32 even sides, two guides in one sketch may connect opposite flat midpoints to matching diameter ends. Match the control heights. Squares follow rectangle rules. Set removeGuide true to straighten a guided transition. For a twisted regular polygon omit guides and edit angleDegrees on each sketch through its angle constraint or parameter. Set solid true to remove the hollow wall. Preserves the target, mode and output IDs.",
             ["revision": integer, "featureID": string, "sections": array(string, min: 2, max: 8, unique: true),
              "guideRail": string, "removeGuide": boolean, "wallThickness": modelDimension, "solid": boolean],
             requiring: ["revision", "featureID"]),
        tool("edit_shell", "Preview changes to an enabled Shell by featureID. For offset, outward, sealedInward or sealedOutward, replace walls with up to 16 retained planes, cylinders, cones or tori and thicknesses in mm or by length formula. Omit walls to preserve them or pass [] to remove them. Omit rim to keep it, replace the full rim or use removeRim. Edit rimWidth, rimHeight, rimClearance or rimEndClearance independently with numbers or expressions. Omit mounts to preserve a centered boss array, replace the full mounts object, or use removeMounts. Change pitchX or pitchY separately with a number or formula. Replacing mounts clears pitch bindings. Set thickness, enclosure floorThickness or two-sided outwardThickness in mm or by length formula. linkFloor restores a shared thickness. Supply openings as a complete replacement using get_topology beforeFeatureID. To thicken a spherical face, supply its sphere selector alone in openings. thickenSymmetric uses a total thickness. For thickenTwoSided, thickness measures inward and outwardThickness measures outward. Supply outwardThickness when switching to this method. Omitted active dimensions retain their formulas. Sealed methods clear openings and General Offset clears an independent floor.",
             ["revision": integer, "featureID": string, "thickness": modelDimension, "floorThickness": modelDimension,
              "walls": independentWalls, "outwardThickness": modelDimension, "linkFloor": boolean, "method": shellMethods,
              "rim": shellRim, "removeRim": boolean, "rimWidth": modelDimension, "rimHeight": modelDimension,
              "rimClearance": modelDimension, "rimEndClearance": modelDimension,
              "mounts": shellMounts, "removeMounts": boolean, "pitchX": modelDimension, "pitchY": modelDimension,
              "openings": array(faceSelector, min: 1, max: ShellParameters.maxOpenings)],
             requiring: ["revision", "featureID"]),
        tool("shell", "Hollow a solid or thicken one face into a replacement solid. For a straight extrusion cap, enclosure accepts rim with kind lip or groove, nominal lip width and height in mm. On grooves add clearance per side and endClearance at the tip, both default zero. Bind them via rimWidth, rimHeight, rimClearance and rimEndClearance in formulas. Enclosure accepts mounts for 1–16 centered bosses. Supply columns, rows, pitchX, pitchY, diameter, height, ribLength, pilotDiameter and pilotDepth in mm. Set ribLength to zero for no ribs or both pilot values to zero for solid bosses. Pilot depth starts at the boss top and must leave at least 0.01 mm above the exterior floor. For thickenInward, thickenOutward, thickenSymmetric or thickenTwoSided, supply one plane, cylinder, cone, torus, sphere or freeform face as opening. thickenSymmetric places half the total thickness on each side. Only thickenTwoSided uses two positive distances, thickness inward and outwardThickness outward. Find B-spline and Bézier faces with the freeform surface filter in get_topology. roundedOutward blends convex corners with the wall radius. Supply body without openings for sealedInward (keep outside size) or sealedOutward (keep inside fit). Use a planar, cylindrical or conical opening for offset and outward. A hollow circular elbow under 180 degrees also accepts one torus opening without additionalOpenings. Choose enclosure for a planar opening in analytic stock, including straight or uniformly drafted convex polygons with 3 to 16 sides, with optional floorThickness or use offset (inward) or outward (preserve the cavity) with up to 15 additionalOpenings on the same body. For offset, outward, sealedInward and sealedOutward, walls overrides thickness on up to 16 distinct retained planes, cylinders, cones or tori. Give each a face selector and a thickness in mm or by length formula. Lengths in mm. Bind enabled dimensions through formulas.",
             ["revision": integer, "body": string, "opening": faceSelector, "thickness": number, "floorThickness": number,
              "walls": independentWalls, "outwardThickness": number, "mounts": shellMounts, "rim": shellRim,
              "formulas": formulaObject(["thickness", "floorThickness", "outwardThickness", "pitchX", "pitchY", "rimWidth", "rimHeight", "rimClearance", "rimEndClearance"]),
              "additionalOpenings": array(faceSelector, max: ShellParameters.maxOpenings - 1),
              "method": shellMethods, "name": string, "preview": boolean],
             requiring: ["revision", "thickness"]),
        tool("sheet_metal", "Create a strip or tray. Set unfoldedBends to one-based strip bend numbers or unfoldedEdges to tray side names to open only those bends. Flat overrides the selection. For a tray use runs [base length], width, bendDegrees [], tangent basis, round base punches and 1–4 flanges. Each edge (front, right, back, left) accepts signed degrees (1–179 up, negative down, default 90), optional insideRadius and kFactor overrides. Wall dimensions accept numbers or formulas. For a cross-bend opening add windows with numeric along (center), width along edge, baseDepth into base and rise into wall in mm from tangencies. Enter tangent leg height, relief at the start, optional endRelief (defaults to relief) and holes (along from the base corner counterclockwise, rise along the leg from the tangent, diameter) in mm. Pass numbers or parameter expressions in mm, degrees and unitless K. One signed bend between runs, positive toward +Z. Use runBasis tangent (default) or outside for leg lengths to virtual outside corners. Use bendRadii and bendKFactors rows to override insideRadius and kFactor by one-based bend number. Use one of K, bendAllowances with bend and allowance (developed length), or bendDeductions with bend and deduction (twice the outside setback minus allowance) per bend. Punches use one-based run, along, across and diameter. Use alongFrom start (default), end, outsideStart or outsideEnd and acrossFrom near (Y=0, default) or far (Y=width). Ring centers use the same references. Pitch and angle signs stay in sheet coordinates. For slotAlong or slotAcross set kind and centerDistance between the semicircular ends. For keyhole use along and across at the head center, diameter for the head, neckWidth and centerDistance to the round end. Zero rotation points along the run. For window pass overall windowLength along the run, windowWidth across it and diameter for the corner arcs. Set diameter to zero for square corners. For notch set across to zero, windowLength along the edge, windowWidth for depth and diameter for corner arcs (zero for square, equal to length for a U-slot). For vNotch use the same length and depth with diameter and across both zero. Select acrossFrom near or far. Use ±180 degrees for an open hem with openHemGap twice the inside radius. Turn farther up to ±359 degrees for a curl. Keep the legs apart. Outside lengths for hems and curls reach the nose. Read curlOpeningDegrees for the remaining arc. For cornerClip use zero along, across and diameter, no pattern, and the first start or last end with near or far. windowLength sets the across setback and windowWidth the along setback. For endNotch or endVNotch set along to zero and alongFrom to start on the first run or end on the last. Place across the edge with across. Window length spans the mouth and width sets depth. Use one column with no row offset. Repeat near and far notches in one unrotated row only. For hexagon use diameter across flats. A corner points along the run. Use rotationDegrees for the signed rotation of a hexagon, slot, keyhole or window about its center before patterning. Repeat with grid columns along the run and rows across it, including the first punch. Use nonzero alongPitch and acrossPitch only on repeated axes. Negative values step toward the run start or Y=0. Use rowOffset for staggered rows and grid.angleDegrees to turn the grid about its seed without rotating the punches. Alternatively set ring with count, centerAlong and centerAcross and optional signed sweepDegrees. Full turns default to 360, partial arcs include both ends. Set rotateCopies true in ring to turn punches with the pattern. Default is parallel. On a punch, skip lists omitted one-based positions from 2 onward, counting along rows first or around the sweep. Limit 64 positions per pattern and 64 active openings. Returns flat length, width and bend stations in mm.",
             ["revision": integer, "name": string, "preview": boolean, "width": modelDimension, "thickness": modelDimension,
              "insideRadius": modelDimension, "kFactor": modelDimension, "flat": boolean,
              "unfoldedBends": array(intMin(1), max: SheetMetalParameters.maxBends, unique: true),
              "unfoldedEdges": array(choice(SheetMetalParameters.Edge.self), max: 4, unique: true),
              "flanges": flangeArray, "runBasis": choice(["tangent", "outside"]),
              "bendKFactors": array(modelingObject(["bend": integer, "kFactor": modelDimension], requiring: ["bend", "kFactor"]), max: SheetMetalParameters.maxBends),
              "bendDeductions": array(modelingObject(["bend": integer, "deduction": modelDimension], requiring: ["bend", "deduction"]), max: SheetMetalParameters.maxBends),
              "bendAllowances": array(modelingObject(["bend": integer, "allowance": modelDimension], requiring: ["bend", "allowance"]), max: SheetMetalParameters.maxBends),
              "bendRadii": array(modelingObject(["bend": integer, "insideRadius": modelDimension], requiring: ["bend", "insideRadius"]), max: SheetMetalParameters.maxBends),
              "punches": array(sheetPunch, max: SheetMetalParameters.maxPunches),
              "runs": array(modelDimension, min: 1, max: SheetMetalParameters.maxBends + 1),
              "bendDegrees": array(modelDimension, max: SheetMetalParameters.maxBends)],
             requiring: ["revision", "width", "thickness", "insideRadius", "kFactor", "runs", "bendDegrees"]),
        editSheetMetalTool,
        tool("get_sheet_metal", "Inspect the saved sheet before downstream machining. Returns dimensions in mm, signed angles in degrees, effective K-factors and tangent start, center and end stations from the leading edge of the blank. Punch positions are tangent coordinates. For keyholes flatCenter locates the head and neckWidth is the narrow end diameter. For alternate references use the nested input values to edit the seed or ring center.",
             ["featureID": string], requiring: ["featureID"], readOnly: true),
        tool("export_punch_csv", "Write one row per sheet opening including grid and ring copies to an absolute .csv path. Coordinates start at the lower left of the blank. Dimensions use mm and angles use degrees.",
             ["featureID": string, "revision": integer, "path": string, "overwrite": boolean], requiring: ["revision", "featureID", "path"]),
        tool("export_bend_csv", "Write a sheet’s bend table in mm and degrees to an absolute .csv path, in order from the start of the blank.",
             ["featureID": string, "revision": integer, "path": string, "overwrite": boolean], requiring: ["revision", "featureID", "path"]),
        tool("export_flat_svg", "Write the developed sheet with millimeter dimensions. CUT includes the outline and punches. Optionally include BEND_UP and BEND_DOWN centerlines.",
             ["revision": integer, "featureID": string, "path": string, "includeBends": boolean, "overwrite": boolean],
             requiring: ["revision", "featureID", "path"]),
        sheetNestTool(export: false), sheetNestTool(export: true),
        tool("export_flat_dxf", "Write the original sheet feature blank in mm before downstream cuts. Optionally add BEND_UP and BEND_DOWN centerlines separate from CUT.",
             ["revision": integer, "featureID": string, "path": string, "includeBends": boolean, "overwrite": boolean],
             requiring: ["revision", "featureID", "path"]),
        tool("capture_targets", "Preview recapturing stock at a saved Extrude or Revolve Join or Cut, or a sketch-plane Hole. Includes hidden earlier bodies with measurable overlap. A Join keeps its primary if possible. Review targetVersions before applying.",
             ["revision": integer, "featureID": string, "primaryTarget": string], requiring: ["revision", "featureID"]),
        tool("extrude", "Create a Fixed Depth or To Face Extrude, Join, or Cut, or a Through All Cut. Lengths are millimeters and draftAngle is degrees. Taper one circle, rounded rectangle or convex polygon with 3 to 16 sides. \(thinWallDescription) Join and Cut accept rectangular or circular pattern. Rotate rectangular grids with pattern.angleDegrees or formulas.gridAngle. Use distanceFormula for depth and formulas for other active dimensions. Set captureTargets instead of explicit targets for a fixed-depth Join or a fixed-depth or Through All Cut. Capture returns a modeling plan for review, omit preview.",
             ["revision": integer, "sketch": string, "distance": number, "direction": choice(["normal", "reverse", "symmetric", "twoSides"]),
              "mode": choice(["newBody", "join", "cut"]), "target": string, "targets": strings, "reverseDepth": number, "startOffset": number,
              "captureTargets": boolean, "primaryTarget": string, "thinWallThickness": number, "thinWallPlacement": thinWallPlacements, "thinWallAnchor": string,
              "pattern": cutPatternSelector, "formulas": formulaObject(extrusionFields),
              "draftAngle": number, "distanceFormula": string, "name": string, "preview": boolean, "profileCurves": strings, "profileRegion": object,
              "termination": modelingObject(["type": choice(["throughAll", "toFace"]), "face": faceSelector, "endOffset": number, "requiresEndFaceCoverage": boolean], requiring: ["type"])],
             requiring: ["revision", "sketch"]),
        revolveTool, holeTool, booleanTool, splitBodyTool, bodyMirrorTool, bodyPatternTool, editBodyPatternTool, pathPatternTool, pointPatternTool, repeatFeatureTool, fittedPartTool,
        moveBodiesTool, alignBodyTool, bodyPlacementTool(.linked), bodyPlacementTool(.move), bodyPlacementTool(.scale),
        tool("make_independent", "Preview converting a Linked Instance feature to a separate editable history. Keeps the placed body ID. Inspect copied feature IDs and parameter names, then apply or cancel.",
             ["revision": integer, "featureID": string], requiring: ["revision", "featureID"]),
        filletTool, chamferTool,
        tool("pocket", "Cut inward from a finished face sketch and verify that the target remains one solid with less volume.",
             ["revision": integer, "sketch": string, "target": string, "distance": number, "throughAll": boolean,
              "distanceFormula": string, "profileCurves": strings, "profileRegion": object, "name": string, "preview": boolean],
             requiring: ["revision", "sketch", "target"]),
        tool("set_extrusion_depth", "Set an existing extrusion or pocket to a fixed depth while preserving its feature and body IDs.",
             ["revision": integer, "featureID": string, "distance": number, "distanceFormula": string, "preview": boolean],
             requiring: ["revision", "featureID", "distance"]),
        tool("set_parameters", "Replace the document's named parameter definitions using native {name, kind, formula} records. Read the manifest before changing a subset. \(formulaFunctionHelp)",
             ["revision": integer, "parameters": array(object)], requiring: ["revision", "parameters"]),
        tool("set_body", "Set a body's name, appearance, visibility, density or procurement as one undoable edit. procurement replaces the source record on one body. Use a unique group per multi-body purchase with identical fields, lengthAxis for cut stock only, optional unitPrice in USD. Use clearProcurement to remove. To coat one face, give faceReference from the current mesh plus one opaque appearance or customFinish. Use clearFaceFinish:true with the reference to remove it. For custom finishes, reflectivity controls reflected light, opacity controls whole-body transparency, and wood supports grainAngleDegrees. Supply positive densityKgM3 or clearDensity:true independently of the finish. Choose a preset in appearance, customFinish with hex (#RRGGBB), metallic (0–1) and roughness (0.01–1), optionally texture and grainScale (0.25–8), with grainAngleDegrees (−180 to 180) for twill, milled, wood, satin, hairline and lacquer, or copyAppearanceFrom a body ID. additionalBodies receives only the finish. Use appearance default to clear it. Plan steps report appearance and densityKgM3. Read them in get_model under manifest.bodies.",
             ["revision": integer, "body": string, "name": string, "visible": boolean, "densityKgM3": densitySchema, "clearDensity": boolean,
              "procurement": procurementSchema, "clearProcurement": boolean,
              "appearance": choice(BodyAppearancePreset.allCases.map(\.rawValue)), "customFinish": customFinish,
              "copyAppearanceFrom": string, "additionalBodies": array(string, max: 255), "faceReference": string, "clearFaceFinish": boolean],
             requiring: ["revision", "body"]),
        tool("set_sketch_visibility", "Show or hide a finished sketch in Solid.",
             ["revision": integer, "sketch": string, "visible": boolean], requiring: ["revision", "sketch", "visible"]),
        tool("set_units", "Set the document display length unit.", ["revision": integer, "unit": choice(["mm", "cm", "m", "in"])],
             requiring: ["revision", "unit"]),
        previewPlanTool(),
        tool("plan_status", "Read the current modeling plan status, verified bodies and step results. Use compact to omit bodies and results when polling.", ["compact": boolean], readOnly: true),
        tool("review_changes", "Compare all assembled bodies, including hidden ones, against a ready planId or a completed studyID plus index. Optional cornerIndex selects a measured tolerance case within that row. Repairs compare the saved size automatically. For another plan pass configurationID for a matching size. Reports body and design changes. Optional allowedBodyIDs identifies unexpected body changes. materialLimits checks 1–8 existing bodies individually. Limit removed or added mm³ or give 1–8 XYZ boxes per body. Each changed solid must fit one zone in assembled coordinates. Other bodies remain unrestricted unless allowedBodyIDs is supplied. includeImages adds matched Studio PNGs. No changes.",
             ["revision": integer, "planId": string, "studyID": string, "index": integer, "cornerIndex": integer, "configurationID": string, "includeImages": boolean,
              "allowedBodyIDs": strings, "materialLimits": materialLimitsSchema], requiring: ["revision"], readOnly: true),
        verifyDesignTool, getRequirementsTool, setRequirementsTool, toleranceBudgetTool,
        tool("apply_plan", "Apply the matching ready plan as one Undo action. Optional allowedBodyIDs blocks the edit if review_changes detects other body changes. Repeat materialLimits from review_changes to enforce stock limits and permitted zones per body. Supply requirements from verify_design or the string saved to block the edit if any named check fails. With requirements, add configurations as all or a list of IDs to guard saved sizes too. Scope and material limits cover the active geometry, a repaired size and all requested sizes.",
             ["planId": string, "allowedBodyIDs": strings, "materialLimits": materialLimitsSchema, "requirements": requirementSource, "configurations": configurationSelection], requiring: ["planId"]),
        tool("cancel_plan", "Cancel the matching model plan and discard its preview.", ["planId": string], requiring: ["planId"]),
        tool("start_workflow_recording", "Record supported committed modeling edits in the chosen document."),
        tool("stop_workflow_recording", "Stop recording and return the editable workflow draft."),
        tool("discard_workflow_recording", "Discard the current recording or its unsaved draft."),
        tool("save_workflow_recording", "Save a finished recording as a new local workflow.", ["name": string], requiring: ["name"]),
        tool("preview_workflow", "Prepare a saved workflow in the chosen document for native review and explicit Apply.",
             ["workflowId": string, "revision": integer, "values": object], requiring: ["workflowId", "revision"]),
        .init("maccad_list_workflows", "List saved MacCad modeling workflows and any local storage issue.", readOnly: true),
        .init("maccad_save_workflow", "Save a versioned workflow JSON object to the local library.",
              ["workflow": object, "overwrite": boolean], requiring: ["workflow"]),
        .init("maccad_configure_workflow_input", "Bind a typed adjustable input to a primitive argument in a saved workflow.",
              ["workflowId": string, "step": integer, "path": strings, "name": string], requiring: ["workflowId", "step", "path", "name"]),
        .init("maccad_delete_workflow", "Delete an explicitly named workflow from the local library.",
              ["workflowId": string], requiring: ["workflowId"]),
        .init("maccad_import_workflow", "Import a workflow from a local JSON file and assign it a new library ID.",
              ["path": string], requiring: ["path"]),
        .init("maccad_export_workflow", "Export a saved workflow to an absolute local JSON path.",
              ["workflowId": string, "path": string, "overwrite": boolean], requiring: ["workflowId", "path"]),
        tool("history", "Undo or redo one committed edit.", ["revision": integer, "action": choice(["undo", "redo"])],
             requiring: ["revision", "action"]),
        tool("import_step", "Import STEP or IGES (.igs, .iges) solids as native editable body references. IGES can sew loose faces into one closed solid. A partial import leaves the document unchanged.",
             ["revision": integer, "path": string], requiring: ["revision", "path"]),
        tool("insert_reusable_part", "Preview or insert editable history from a local MacCad model. Use sourceComponent for one complete component, bodies for an active solid group, or body for one solid. Omit selection to copy the full model.",
             ["revision": integer, "path": string, "sourceComponent": string, "body": string, "bodies": strings, "preview": boolean],
             requiring: ["revision", "path"]),
        tool("plan_step_export", "Preview component-aware STEP file membership and rebuild issues for the current selection. Omit bodies for all visible. No file is written. Use export_model with format stepZip and the returned revision for a verified ZIP.",
             ["bodies": strings], readOnly: true),
        tool("export_model", "Export visible or specified active bodies to STEP, STEP ZIP, verified IGES (.igs, .iges, up to 256 flat solids, no names or colors), STL, GLB, USDZ or standalone interactive HTML. HTML embeds the review mesh with its finishes, decal and saved exploded offsets for offline WebGL 2 orbit, isolation and section cuts. For 3MF use maccad_export_print. For a single STEP, preserveAssembly:true keeps native components and imported branches. Requires grouped bodies. Use stepZip with revision and a .zip path for multiple verified STEP files with a body manifest. Ordinary step supports at most 2048 bodies. GLB and USDZ use assembled meshes in meters with body finishes and the active Studio decal. For USDZ set tabletop:true to center the footprint and place the lowest vertex on the floor for AR at model scale. Supply revision to require a particular model revision. If features or assembly relationships failed, review the problems before opting into allowPartial with the current revision. For STL only, choose stlQuality standard (default) or fine for smoother curves and larger files. Set overwrite explicitly to replace a file.",
             ["format": choice(["step", "stepZip", "iges", "stl", "glb", "usdz", "html"]), "tabletop": boolean, "preserveAssembly": boolean, "path": string, "bodies": strings, "overwrite": boolean,
              "revision": integer, "allowPartial": boolean, "stlQuality": choice(STLQuality.self)], requiring: ["format", "path"]),
        tool("export_print", "Verify and export STL or 3MF at the current revision. Mode 3mf writes one .3mf package with millimeter units, named objects, display colors and assembly positions. Choose bodies or omit for all visible. Use action write with an absolute path. Review unresolved model problems before setting allowPartial:true on write. perBody writes one .stl or a .zip for multiple bodies. nativeUnion writes a fused .stl. For a separated 3mf layout, preview with action layout and plate (width, depth, height, optional margin 5 and gap 3 in mm, allowRotation defaults true). Repeat plate with mode 3mf on write, without a shell review. For assembled 3mf or separateShells with multiple bodies, first call action inspect with the same selection and revision, then pass its reviewID and, if needed, acknowledgeWarnings:true to write. A new inspection replaces this document’s previous review.",
             ["revision": integer, "action": choice(["inspect", "layout", "write"]), "bodies": strings, "mode": choice(PrintingSTLExport.Mode.self), "plate": printPlate,
              "path": string, "overwrite": boolean, "allowPartial": boolean, "stlQuality": choice(STLQuality.self),
              "reviewID": string, "acknowledgeWarnings": boolean], requiring: ["revision", "action"]),
        tool("export_sketch_dxf", "Export complete contours or one bounded region of a solved sketch as full-scale analytic DXF. Choose at most one of profileCurves and profileRegion. Set overwrite explicitly to replace a file.",
             ["revision": integer, "path": string, "sketch": string, "units": choice(sketchDXFUnits),
              "profileCurves": array(string, min: 1, max: SketchDXF.maximumCurveCount), "profileRegion": object, "overwrite": boolean],
             requiring: ["revision", "path", "sketch", "units"]),
        measureTool,
        tool("measure_sketch_points", "Measure two visible solved sketch points in world coordinates, including sketches on different planes. Results use millimeters.",
             ["first": sketchPointSelector, "second": sketchPointSelector], requiring: ["first", "second"], readOnly: true),
        tool("select", "Select a feature, body, or persistent subshape in the visible MacCad window.",
             ["feature": string, "body": string, "kind": choice(["face", "edge", "vertex"]), "reference": string, "additive": boolean]),
        tool("navigator", "Search bodies by name, component, finish, exploded group or saved visibility. Use byAssembly to include STEP branches. Isolate visible matches with the current revision and a query or activeComponentOnly. Restore exits isolation and restores the camera.",
             ["action": choice(["search", "isolate", "restore"]), "query": string, "activeComponentOnly": boolean,
              "byAssembly": boolean, "revision": integer], requiring: ["action"]),
        tool("set_view", "Set view, projection, Blueprint divider, fit or section. modelLighting and modelEdges style the editable solid and its viewport PNG. Classic always shows edges. Studio, Blueprint, Section and increased contrast take precedence. adaptiveDetail controls temporary model tessellation during camera moves and close-ups for this window. Use orientation or cameraAngles with azimuth from +X toward +Y and elevation above XY in degrees. Front is −90 and 0. Supply section.offset in mm and exactly one axis or planar face. A face offset runs inward in the assembled pose. Set lookAtSection to view the cut head-on instead of specifying orientation. Enable markSectionCentroid for a target and markSectionAxes for principal directions on the cut and viewport PNG. Equal moments omit axes. Optional sectionBody focuses one visible cut body, null resets it. Use null to clear divider or section.",
             ["orientation": choice(Camera.Orientation.self), "cameraAngles": cameraAngles,
              "projection": choice(Camera.Projection.self), "fit": choice(["all", "selection"]),
              "blueprintSplit": ["type": ["number", "null"], "minimum": 0.05, "maximum": 0.95],
              "modelLighting": choice(ModelLighting.self), "modelEdges": boolean,
              "adaptiveDetail": boolean, "lookAtSection": boolean, "markSectionCentroid": boolean, "markSectionAxes": boolean, "sectionBody": ["type": ["string", "null"]],
              "section": sectionSelector.merging(["type": ["object", "null"]]) { _, nullable in nullable }]),
        studioTool, shotTool, shotJobTool, surfaceTool, shapeStudyTool, sculptTool, photoReferenceTool, photoTraceTool, scanStudioTool, scanTool, engravingTool, wrapTool, localFaceTool, meshTool,
        tool("saved_view", "List, save, update, rename, recall or delete native camera views. Changes require revision. Save takes a name. Update, rename, recall and delete take viewID. Rename also takes a name.",
             ["action": choice(["list", "save", "update", "rename", "recall", "delete"]), "viewID": string, "name": string, "revision": integer], requiring: ["action"]),
        tool("export_image", "Export a native PNG. For selectedPart or sketch, optionally pass sourceID (active body ID or solved sketch feature ID) and revision to export without changing selection. Sketch uses native dimensions. Show Studio first for studio.",
             ["subject": choice(["viewport", "studio", "selectedPart", "sketch"]), "sourceID": string, "revision": integer,
              "resolution": choice(ViewportPNG.Resolution.self), "path": string, "overwrite": boolean], requiring: ["subject", "path"]),
        tool("list_components", "List hierarchy, modes, direct body IDs and world and parent-relative XYZ placements. Top-level components have depth 0 and parentID root. Use an id or root as componentID. Refresh IDs after creating the first saved component.", readOnly: true),
        tool("create_component", "Preview a named component. Use its result id as componentID on a datum sketch in the same plan. Apply or cancel the returned plan.",
             ["revision": integer, "name": string], requiring: ["revision", "name"]),
        tool("rename_component", "Preview renaming a component while retaining its bodies and placement. Apply or cancel the returned plan.",
             ["revision": integer, "componentID": string, "name": string], requiring: ["revision", "componentID", "name"]),
        nestComponentTool, placeComponentTool, alignComponentTool, leadScrewTool, matchingNutTool,
        tool("list_screw_drives", "List saved screw drives, diagnostics and available shaft/nut pairs. Supply driveID to include its hardware when choosing a replacement pair.",
             ["driveID": string], readOnly: true),
        createScrewDriveTool, editScrewDriveTool,
        tool("remove_screw_drive", "Preview removing a drive. Use keepPose true to detach both members with editable moves or false to restore their authored placements. Apply or cancel the plan.",
             ["revision": integer, "driveID": string, "keepPose": boolean], requiring: ["revision", "driveID", "keepPose"]),
        tool("list_joints", "List saved assembly joints and constraints with anchors, independent axes, limits and diagnostics.", readOnly: true),
        suggestJointsTool, jointEdgesTool, createJointTool, editJointTool,
        tool("remove_joint", "Preview removing a joint. Set keepPose to true to detach with an editable Move, or false to restore the authored pose. Apply or cancel the plan.",
             ["revision": integer, "jointID": string, "keepPose": boolean], requiring: ["revision", "jointID", "keepPose"]),
        tool("joint_playback", "Open Move Joint with motionID, revision and optional stopAtContact. Use sessionID and revision for show (absolute target in selected axis units, optional axis on open), cycle (speed 0.25, 0.5, 1 or 2), pause or close. Poll status until checking is false. Contact stops at the verified path boundary, reporting stoppedBy, limitingBodyIDs and gapAtStopMM when available. Close restores the model. Persist a pose with set_motion and apply_plan.",
             ["action": choice(["open", "show", "cycle", "pause", "close", "status"]), "revision": integer,
              "motionID": string, "axis": choice(AssemblyJoint.Axis.self), "sessionID": string, "target": number, "speed": number, "stopAtContact": boolean], requiring: ["action"]),
        tool("list_motions", "List saved moving joints and screw drives with primary travel, independent axes, units, limits and diagnostics.", readOnly: true),
        tool("set_motion", "Preview an absolute target in the units from list_motions. Omit axis for primary travel or choose spin, v, pitch or roll. Use stopAtContact to reject a blocked or unresolved path to the target. Apply or cancel the returned plan.",
             ["motionID": string, "axis": choice(AssemblyJoint.Axis.self), "target": number, "revision": integer, "stopAtContact": boolean], requiring: ["motionID", "target", "revision"]),
        checkTravelTool, checkDriveTool, exportDrivePDFTool, checkAssemblyTool, engineeringReviewTool, interferenceDecisionTool, assemblyLensTool, removalTool, inspectPullTool, exportTravelTool, motionEnvelopeTool, driveEnvelopeTool, motionGuardTool, gearTrainTool, planetaryTool, couplingTool, mechanicalCatalogTool, mechanicalPartTool, engineeringTool,
        .init("maccad_iso_fit", "Compare selected ISO 286-2 H7 fits for a common nominal diameter through 120 mm. Signed clearance in mm.",
              ["diameterMM": number, "pair": choice(ShopShaftFit.Pair.self)], requiring: ["diameterMM", "pair"], readOnly: true),
        .init("maccad_tolerance_stack", "Calculate the nominal and worst-case min/max of a signed linear stack. Use 2–32 add or subtract terms. Deviations from nominal are signed in mm and default to zero.",
              ["terms": array(modelingObject(["direction": choice(["add", "subtract"]), "nominalMM": number, "lowerMM": number, "upperMM": number], requiring: ["direction", "nominalMM"]), min: 2, max: 32)],
              requiring: ["terms"], readOnly: true),
        .init("maccad_shaft_fit", "Compare a shaft and bore using diameterMM and signed lowerMM and upperMM deviations (default zero). Return signed diametral clearance limits in mm and fit type. Negative clearance means interference. No document needed.",
              ["shaft": fitDiameter, "bore": fitDiameter], requiring: ["shaft", "bore"], readOnly: true),
        tool("shop_drawing", "Show, save, or export a body-specific shop drawing. Set useCurrentSection to copy the assembled viewport section. Choose PDF, SVG, DXF, or hole CSV with the export path extension. Set settings.holeTable with view (top/front/right), datum (lowerLeft/lowerRight/upperLeft/upperRight/center/hole), reference (row center for hole datum only), order (tag/xThenY/yThenX/diameter) and optional ordinates (x/y/both) for shared-datum PDF dimensions. Use holeTable to read rows in mm, ordinateSheets with coordinate values and tags, reserved tags, and settings for saveLayout. Preserve anchors to retain tags. Use inspectionTemplate for a CSV template and inspectHoles with readingsCSV (text, mm) to compare measured centers and visible entry sizes. Both require revision. For inspectHoles, optionally set fixtureOrigin and fixtureDirection to two measured tags for rigid XY alignment without scaling. Reference positions stay pending. Optionally set path for template CSV or report PDF. PDF includes the tagged map. Set settings.turningAxis to x, y or z for extra PDF sheets of complete coaxial rim diameters. SVG and DXF export only sheet 1. Use turningSchedule to read stations in mm and persistent rim references. Set settings.turningTolerances by rim reference with upper and lower deviation magnitudes in mm. Use shaftDimensions for all station profiles, or rimCallouts keyed by rim reference for annotated ones. Callouts take datum A-Z, control circularity or circularRunout, toleranceMM, relativeTo (runout datum letter), raMicrometers.",
             ["body": string, "action": choice(["show", "saveLayout", "export", "turningSchedule", "holeTable", "inspectionTemplate", "inspectHoles"]), "settings": object, "readingsCSV": string, "fixtureOrigin": string, "fixtureDirection": string,
              "useCurrentSection": boolean, "revision": integer, "path": string, "overwrite": boolean], requiring: ["body", "action"])
    ]

    static let tools: [Tool] = [
        primaryTools, machineLoadTools, experienceTools, workshopTools, revisionTools, engineeringToolboxTools, buildBookTools,
        [physicsPlaygroundTool, testDesignTool, alternativesTool(explore: true), exportConfigurationDrawingsTool, macPolyTool, engineeringDashboardTool, scriptStudioTool, conceptStudioTool, drawingVerificationTool], designStudyTools, parameterTools,
        dimensionLinkTools, assemblyLinkTools, projectTools, configurationTools, libraryTools,
        explodedTools, partsListTools, procurementTools, standardPartsTools, motorTools
    ].flatMap { $0 }

    private static let toolsByName = Dictionary(uniqueKeysWithValues: tools.map { ($0.name, $0) })

    func call(_ name: String, _ values: Object) async throws -> MCPServer.ToolResult {
        try await RevisionJournal.$mcpTool.withValue(name) {
            try await trackedCall(name, values)
        }
    }

    private func trackedCall(_ name: String, _ values: Object) async throws -> MCPServer.ToolResult {
        let source = (values["document"] as? String).flatMap { try? openWindow(for: $0) }
        let watched = source?.sceneDocument.collaboration
        if name == "maccad_live_preview" {
            guard let source else { throw MCPFailure("Open a document before directing Live Preview.") }
            application.legacyEditInProgress = true
            defer { application.legacyEditInProgress = false }
            return try await livePreview(Arguments(values: values), window: source)
        }
        let participating = Application.reviewOnly || watched?.following == false ||
            (source == nil && application.mcpWindows.contains { $0.sceneDocument.collaboration?.following == false })
        let isLegacyWrite = !participating && Self.toolsByName[name]?.readOnly != true
        if isLegacyWrite { application.legacyEditInProgress = true }
        defer { if isLegacyWrite { application.legacyEditInProgress = false } }
        if let source, let watched, participating || name == "maccad_get_pointer" || name == "maccad_list_requests" {
            if let receipt = try await collaborationCall(name, values, window: source, session: watched) {
                return withQueue(receipt, in: watched)
            }
        }
        if participating {
            try authorizeInspection(name, values, readOnly: Self.toolsByName[name]?.readOnly == true, session: watched)
        } else if Self.requestNames.contains(name) {
            throw MCPFailure("Ask the designer to choose Point in Live Preview, or Model → Live Preview in Interactive.")
        }
        let receipt = try await ordinaryCall(name, values)
        guard participating || watched != nil else { return receipt }
        return withQueue(receipt, in: watched)
    }

    private func ordinaryCall(_ name: String, _ values: Object) async throws -> MCPServer.ToolResult {
        var pngs: [Data] = []
        guard Application.mcpMode == .preview, Self.toolsByName[name]?.readOnly == false,
              let handle = values["document"] as? String, let panel = try? openWindow(for: handle).agentPreview,
              panel.isVisible else {
            return .init(value: try await dispatch(name, values, pngs: &pngs), pngs: pngs)
        }
        let label = name.dropFirst("maccad_".count).replacingOccurrences(of: "_", with: " ").capitalized
        let before = panel.draft.document.part
        panel.draft.operation = label + "…"
        let value: Object
        do { value = try await dispatch(name, values, pngs: &pngs) }
        catch {
            panel.draft.operation = label + " · Unavailable"
            throw error
        }
        panel.draft.operation = label
        panel.draft.document.showBuiltChanges(since: before)
        return .init(value: value, pngs: pngs)
    }

    private func withPNGs(_ pair: (Object, [Data]), into pngs: inout [Data]) -> Object { pngs = pair.1; return pair.0 }
    private func withResult(_ result: MCPServer.ToolResult, into pngs: inout [Data]) -> Object { pngs = result.pngs; return result.value }

    private func dispatch(_ name: String, _ values: Object, pngs: inout [Data]) async throws -> Object {
        let args = Arguments(values: values)
        switch name {
        case "maccad_drive_engineering": return try driveEngineering(args, pngs: &pngs)
        case "maccad_gear_drive": return try gearDrive(args)
        case "maccad_help": return try helpCall(args, pngs: &pngs)
        case "maccad_examples": return try await examplesCall(args, pngs: &pngs)
        case "maccad_tour": return try await tourCall(args)
        case "maccad_list_library_parts", "maccad_rename_library_part", "maccad_remove_library_part",
             "maccad_remove_damaged_library_part", "maccad_reset_library",
             "maccad_export_library_part", "maccad_export_library_pack", "maccad_preview_library_import",
             "maccad_apply_library_import", "maccad_cancel_library_import":
            return try await libraryCall(name, args: args)
        case "maccad_design_planetary": return try await Self.designPlanetary(args)
        case "maccad_design_indexer": return try await designIndexer(args)
        case "maccad_design_gear_train": return try await Self.designGearTrain(args)
        case "maccad_iso_fit":
            let name: String = try args.required("pair")
            guard let pair = ShopShaftFit.Pair(rawValue: name) else { throw MCPFailure("Unknown shaft fit pair.") }
            let diameter: Double = try args.required("diameterMM")
            var result = fitReport(try pair.calculate(diameter))
            result["pair"] = name; result["diameterMM"] = diameter
            return result
        case "maccad_tolerance_stack":
            let terms = try args.array("terms").map { raw -> ShopToleranceStack.Term in
                guard let object = raw as? Object else { throw MCPFailure("Supply one object per stack term.") }
                let item = Arguments(values: object)
                guard let direction = ShopToleranceStack.Direction(rawValue: try item.required("direction")) else {
                    throw MCPFailure("Choose add or subtract for each dimension.")
                }
                return try .init(nominal: item.required("nominalMM"), lower: item.optional("lowerMM") ?? 0,
                                 upper: item.optional("upperMM") ?? 0, direction: direction)
            }
            let stack = try ShopToleranceStack(terms)
            return ["nominalMM": stack.nominal, "minimumMM": stack.minimum, "maximumMM": stack.maximum]
        case "maccad_shaft_fit":
            func limits(_ name: String) throws -> ShopShaftFit.Limits {
                let input = try args.sub(name)
                do { return try .init(diameter: input.required("diameterMM"), lower: input.optional("lowerMM") ?? 0, upper: input.optional("upperMM") ?? 0) }
                catch { throw MCPFailure("\(name.capitalized). \(error.localizedDescription)") }
            }
            return fitReport(try ShopShaftFit(shaft: limits("shaft"), bore: limits("bore")))
        case "maccad_engineering": return try engineering(args, pngs: &pngs)
        case "maccad_standard_parts": return try standardParts(args)
        case "maccad_mechanical_catalog": return try mechanicalCatalog(args)
        case "maccad_hardware_catalog": return try hardwareCatalog(args)
        case "maccad_list_documents":
            let compact: Bool = try args.optional("compact") ?? false
            var result: Object = ["documents": application.mcpWindows.map { compact ? compactSummary($0) : summary($0) }]
            if try args.optional("includePresentation") == true {
                result["mode"] = Application.mcpMode.rawValue
                result["previews"] = application.mcpWindows.filter { $0.agentPreview?.isVisible == true }.count
            }
            return result
        case "maccad_new_document":
            let template: PartTemplate? = try args.optional("template")
            let window = try application.mcpNewWindow(template: template)
            if let template {
                await window.sceneDocument.openTemplate(template).value
                if let error = window.sceneDocument.error { window.window?.close(); throw MCPFailure(error) }
            }
            return summary(window)
        case "maccad_open_project": return try await openProject(args)
        case "maccad_open_document":
            let compact: Bool = try args.optional("compact") ?? false
            let opened = try await application.mcpOpen(args.path(extensions: ["maccad"]))
            return compact ? compactSummary(opened) : summary(opened)
        case "maccad_list_workflows":
            return ["workflows": application.modelingWorkflows.workflows.map(\.object),
                    "storageIssue": application.modelingWorkflows.storageIssue.map { $0 as Any } ?? NSNull()]
        case "maccad_save_workflow":
            let workflow = try ModelingWorkflow(object: args.object("workflow"))
            try application.modelingWorkflows.save(workflow, overwrite: args.overwrite())
            return workflow.object
        case "maccad_configure_workflow_input":
            var workflow = try application.modelingWorkflows.workflow(args.required("workflowId"))
            try workflow.parameterize(step: args.required("step"), path: args.required("path"), name: args.required("name"))
            try application.modelingWorkflows.save(workflow, overwrite: true)
            return workflow.object
        case "maccad_delete_workflow":
            let id: UUID = try args.required("workflowId")
            try application.modelingWorkflows.remove(id)
            return ["deleted": id.uuidString.lowercased()]
        case "maccad_import_workflow": return try application.modelingWorkflows.importWorkflow(from: args.path(extensions: ["json"])).object
        case "maccad_export_workflow":
            let url = try args.path(extensions: ["json"])
            let data = try application.modelingWorkflows.workflow(args.required("workflowId")).encoded()
            try await STEPDestination.write(to: url, replacingExisting: args.overwrite()) { try data.write(to: $0) }
            return ["path": url.path]
        default: break
        }
        let handle: String = try args.required("document")
        let window = try openWindow(for: handle)
        let doc = window.sceneDocument
        switch name {
        case "maccad_manufacturing_definition": return try await manufacturingDefinition(args, in: doc, pngs: &pngs)
        case "maccad_precision", "maccad_cutter_access": return try await precisionCall(name, args: args, in: doc, pngs: &pngs)
        case "maccad_tolerance_studies": return try await toleranceStudies(args, in: doc, pngs: &pngs)
        case "maccad_production_run": return try await productionRun(args, in: doc, pngs: &pngs)
        case "maccad_stack_analysis": return try await stackAnalysis(args, in: doc, pngs: &pngs)
        case "maccad_factory": return try await factory(args, in: window)
        case "maccad_robot_cell": return try await robotCell(args, in: doc)
        case "maccad_toolroom": return try await toolroom(args, in: doc)
        case "maccad_five_axis": return try await fiveAxis(args, in: doc, pngs: &pngs)
        case "maccad_compound_motion": return try await compoundMotion(args, in: doc)
        case "maccad_focus_document":
            guard !Application.workspaceHidden else { throw MCPFailure("Window focus needs interactive mode.") }
            window.focusDocument(); NSApp.activate(ignoringOtherApps: true)
        case "maccad_close_document":
            guard window.canRequestClose, !window.needsCloseCheck, !doc.hasPendingSaveRecovery else {
                throw MCPFailure("Save the document and finish any active operation before closing.")
            }
            window.window?.close()
            return ["closed": handle]
        case "maccad_save_document":
            guard let url = try (values["path"] == nil ? doc.url : args.path(extensions: ["maccad"])) else {
                throw MCPFailure("An untitled document needs an absolute .maccad path.")
            }
            try await application.mcpSave(doc, to: url, overwrite: args.overwrite())
        case "maccad_merge_snapshot": return try previewSingleStep(.mergeSnapshot, args, in: doc)
        case "maccad_changes", "maccad_preserve_intent", "maccad_compare_revisions", "maccad_save_revision":
            return try await revisionCall(name, args, in: window, pngs: &pngs)
        case "maccad_engineering_dashboard": return try await engineeringDashboard(args, in: doc)
        case "maccad_engineering_toolbox": return try engineeringToolbox(args, in: doc)
        case "maccad_script_studio": return withPNGs(try await scriptStudio(args, in: doc), into: &pngs)
        case "maccad_concept_studio": return withPNGs(try await conceptStudio(args, in: doc), into: &pngs)
        case "maccad_verify_drawing": return try await verifyDrawing(args, in: doc)
        case "maccad_list_snapshots", "maccad_capture_snapshot", "maccad_compare_snapshot",
             "maccad_restore_snapshot_copy", "maccad_delete_snapshot":
            return withResult(try await designHistory(name, args, in: window), into: &pngs)
        case "maccad_repair_design", "maccad_design_study", "maccad_goal_seek", "maccad_tolerance_study", "maccad_probe_drivers", "maccad_solve_pair",
             "maccad_study_status", "maccad_cancel_study", "maccad_preview_study":
            return try studyCall(name, args, in: doc)
        case "maccad_check_buildability", "maccad_workshop", "maccad_set_design_brief":
            return try await workshopRequest(name, args, in: doc)
        case "maccad_build_book", "maccad_export_build_book", "maccad_generate_build_book", "maccad_prepare_manufacturing":
            return try await buildBook(name, args, in: window)
        case "maccad_machine_loads": return try await machineLoads(args,in:doc)
        case "maccad_experience", "maccad_experience_trials", "maccad_experience_bench", "maccad_experience_control":
            return try await experienceRequest(name,args,in:doc)
        case "maccad_physics_playground": return try await physicsPlayground(args, in: doc)
        case "maccad_test_design": return try await testDesign(args, in: doc)
        case "maccad_explore_variants": return withPNGs(try await designOptions(args, in: doc, explore: true), into: &pngs)
        case "maccad_design_options": return withPNGs(try await designOptions(args, in: doc), into: &pngs)
        case "maccad_render_study", "maccad_export_study":
            try requireRevision(args, in: doc)
            let id: UUID = try args.required("studyID")
            let presetName: String = try args.optional("preset") ?? "gallery"
            guard let study = doc.designStudy, study.id == id, let preset = StudioSettings.Preset(rawValue: presetName) else {
                throw MCPFailure("Choose the current study and a valid Studio preset.")
            }
            if name == "maccad_export_study" {
                let url = try args.path(extensions: ["html"]), overwrite = try args.overwrite()
                let title = try Self.validatedTitle(args, default: "Design study", message: "Use a nonempty study title up to 240 UTF-8 bytes.")
                let indices: [Int] = try args.required("indices")
                try await writeExport(to: url, overwrite: overwrite, in: window) {
                    try await study.explorer(indices: indices, title: title, preset: preset, in: doc)
                }
                return ["path": url.path, "revision": study.revision, "indices": indices, "preset": presetName,
                        "studyID": id.uuidString, "imageCount": indices.count + 1]
            }
            let (info, png) = try await study.render(indices: args.required("indices"),
                                                    includeBaseline: args.optional("includeBaseline") ?? true, preset: preset, in: doc)
            pngs = [png]
            return info
        case "maccad_insert_standard_part": return try insertStandardPart(args, in: doc)
        case "maccad_place_fasteners": return try await placeFasteners(args, in: doc)
        case "maccad_insert_mechanical_part": return try insertMechanicalPart(args, in: doc)
        case "maccad_design_motion_enclosure": return try await designMotionEnclosure(args, in: doc)
        case "maccad_design_coupling": return try designCoupling(args, in: doc)
        case "maccad_design_adapter": return try await designAdapter(args, in: doc)
        case "maccad_match_plate": return try await matchPlate(args, in: doc)
        case "maccad_capture_fixture": return try await captureFixture(args, in: doc)
        case "maccad_fit_bolt_circle": return try await fitBoltCircle(args, in: doc)
        case "maccad_recognize_plate", "maccad_recover_plate": return try await inspectPlate(args, in: doc, recover: name == "maccad_recover_plate")
        case "maccad_recover_turning": return try await recoverTurning(args, in: doc)
        case "maccad_export_bolt_circle": return try await exportBoltCircle(args, in: window)
        case "maccad_export_mill": return try await exportMill(args, in: window)
        case "maccad_export_turning": return try await exportTurning(args, in: window)
        case "maccad_simulate_stock": return try await simulateStock(args, in: window)
        case "maccad_recognize_turning": return try await recognizeTurning(args, in: doc)
        case "maccad_probe_stack": return withPNGs(try await probeStack(args, in: doc), into: &pngs)
        case "maccad_visual_pick": return withResult(try await visualPick(args, in: doc), into: &pngs)
        case "maccad_design_brief": return try await designOverview(args, in: doc)
        case "maccad_get_model":
            // Keep the window state live, including selection and dirty flags.
            // Only the immutable evaluation's large arrays are safe to reuse.
            let arrays = try doc.modelInspectionArrays()
            let document = MCPServer.ToolResult(value: summary(window, bodies: arrays.bodies), pngs: [])
            return try ["document": MCPServer.EncodedMember(bytes: document.serialized()),
                        "manifest": MCPServer.EncodedMember(bytes: doc.part.encodedManifestJSON()),
                        "featureStates": arrays.features, "groupMoveRestrictedIDs": doc.part.bodyGroupMoveRestrictedIDs.sorted().map(\.description)]
        case "maccad_compare_feature": return withResult(try await compareFeature(args, in: doc.part), into: &pngs)
        case "maccad_trace_dependencies": return try await traceDependencies(args, in: doc.part)
        case "maccad_recognize_features": return try await recognizeFeatures(args, in: doc.part, geometry: doc.geometry)
        case "maccad_get_topology": return try await topology(args, in: doc.part, geometry: doc.geometry)
        case "maccad_get_draft_walls": return try await draftWalls(args, in: doc.part, geometry: doc.geometry)
        case "maccad_get_thread_rims": return try await threadRims(args, in: doc.part, geometry: doc.geometry)
        case "maccad_get_planar_face": return try await planarFaceSummary(args, in: doc.part, geometry: doc.geometry)
        case "maccad_get_sketch": return try await inspectSketch(args, in: doc.part)
        case "maccad_get_sketch_regions": return try await sketchRegions(args, in: doc.part)
        case "maccad_edit_feature": return try await evaluate(nativeFeatureEdit(args, in: doc.part), args: args, in: doc)
        case "maccad_reference_repair": return try referenceRepair(args, in: doc)
        case "maccad_set_procurement": return try updateProcurement(args, in: doc)
        case "maccad_procurement": return try procurementSummary(in: doc)
        case "maccad_export_procurement_csv":
            try requireRevision(args, in: doc)
            return try await exportProcurementCSV(args, in: window)
        case "maccad_parts_list": return try doc.inventoryReport(using: self)
        case "maccad_export_parts_list_csv": try requireRevision(args, in: doc); return try await exportPartsListCSV(args, in: window)
        case "maccad_motor": return try await motor(args, in: doc)
        case "maccad_export_animation": return try await exportAnimation(args, in: window)
        case "maccad_exploded_view": return try explodedView(args, in: doc)
        case "maccad_assembly_drawing": return try await assemblyDrawing(args, in: window)
        case "maccad_export_exploded_pdf": return try await exportExplodedPDF(args, in: window)
        case "maccad_save_library_part": try requireRevision(args, in: doc); return try await saveLibraryPart(args, from: doc)
        case "maccad_insert_reusable_part": return try await insertReusablePart(args, into: doc)
        case "maccad_create_sketch": return try await append(sketch(args, in: doc.part), args: args, in: doc)
        case "maccad_create_face_sketch":
            try requireRevision(args, in: doc)
            return try await append(faceSketch(args, in: doc.part, geometry: doc.geometry), args: args, in: doc)
        case "maccad_loft": return try await append(loft(args, in: doc.part), args: args, in: doc)
        case "maccad_shell": return try await append(shell(args, in: doc.part), args: args, in: doc)
        case "maccad_sheet_metal":
            let (row, sheet) = try sheetMetal(args, in: doc.part)
            return try await append(row, args: args, in: doc).merging(sheetDimensions(sheet)) { _, value in value }
        case "maccad_get_sheet_metal":
            return sheetTable(try savedSheet(args, in: doc.part), revision: doc.part.package.manifest.revision)
        case "maccad_nest_sheet", "maccad_export_nested_dxf":
            try requireRevision(args, in: doc)
            return try await sheetNest(args, in: window, export: name == "maccad_export_nested_dxf")
        case "maccad_export_flat_dxf", "maccad_export_flat_svg", "maccad_export_bend_csv", "maccad_export_punch_csv":
            try requireRevision(args, in: doc)
            let sheet = try savedSheet(args, in: doc.part), bends: Bool = try args.optional("includeBends") ?? false
            let (url, data): (URL, Data) = try {
                switch name {
                case "maccad_export_punch_csv":
                    guard sheet.punchCount > 0 else { throw MCPFailure("Add at least one punch before exporting its coordinates.") }
                    return (try args.path(extensions: ["csv"]), sheet.punchCSV())
                case "maccad_export_bend_csv":
                    guard sheet.bendCount > 0 else { throw MCPFailure("Add a bend before exporting a bend table.") }
                    return (try args.path(extensions: ["csv"]), sheet.bendCSV())
                case "maccad_export_flat_svg": return (try args.path(extensions: ["svg"]), sheet.flatSVG(includeBends: bends))
                default: return (try args.path(extensions: ["dxf"]), try sheet.flatDXF(includeBends: bends))
                }
            }()
            let revision = doc.part.package.manifest.revision
            try await writeExport(to: url, overwrite: args.overwrite(), in: window) { data }
            return ["path": url.path, "revision": revision, "flatLength": sheet.flatLength, "width": sheet.blankWidth,
                    "bendCenters": sheet.bendCenters, "bendCount": sheet.bendCount, "punchCount": sheet.punchCount]
        case "maccad_extrude":
            if try args.optional("captureTargets") == true {
                guard !args.has("preview") else { throw MCPFailure("Capture opens a native plan. Omit preview.") }
                return try previewSingleStep(.extrude, args, in: doc)
            }
            return try await append(extrusion(args, in: doc.part), args: args, in: doc)
        case "maccad_pocket":
            try requireRevision(args, in: doc)
            return try await evaluate(pocket(args, in: doc.part, geometry: doc.geometry), args: args, in: doc)
        case "maccad_set_extrusion_depth": return try await evaluate(extrusionDepth(args, in: doc.part), args: args, in: doc)
        case "maccad_list_configurations": return configurationList(in: doc.part.package.manifest)
        case "maccad_compare_configurations":
            try requireRevision(args, in: doc)
            return comparisonSummary(try await doc.inspectProductConfigurations(args.required("configurationIDs")),
                                     revision: doc.part.package.manifest.revision)
        case "maccad_export_configuration_drawings": return try await exportConfigurationDrawings(args, in: window)
        case "maccad_export_configuration_stl_archive", "maccad_export_configuration_fabrication_package":
            try requireRevision(args, in: doc)
            return try await exportConfigurations(args, in: window, fabrication: name == "maccad_export_configuration_fabrication_package")
        case "maccad_list_assembly_links": return assemblyLinkList(doc.part.package.manifest)
        case "maccad_edit_assembly_link": return try editAssemblyLink(args, in: doc)
        case "maccad_project": return try await project(args, in: doc, pngs: &pngs)
        case "maccad_export_assembly_project": return try await exportAssemblyProject(args, in: doc)
        case "maccad_list_dimension_links": return try listDimensionLinks(doc.part.package.manifest)
        case "maccad_edit_dimension_links": return try editDimensionLinks(args, in: doc)
        case "maccad_list_parameters": return try listParameters(in: doc.part.package.manifest)
        case "maccad_set_parameters", "maccad_set_body", "maccad_set_sketch_visibility", "maccad_set_units":
            try await editMetadata(name, args: args, in: doc)
        case "maccad_preview_plan":
            let plan = try MacCadModelingPlan(label: args.optional("label") ?? "Modeling Plan", objects: args.array("steps"))
            try beginPlan(plan, in: doc, revision: args.required("revision"))
            return planStatus(in: doc)
        case "maccad_plan_status": return try planStatus(in: doc, compact: args.optional("compact") ?? false)
        case "maccad_review_changes": return withResult(try await reviewChanges(args, in: doc), into: &pngs)
        case "maccad_tolerance_budget":
            return try await ToleranceBudget(args).run(try await inspectionSource(args, in: doc), geometry: doc.geometry)
        case "maccad_get_requirements":
            let manifest = doc.part.package.manifest
            return ["revision": manifest.revision, "requirements": try Self.storedChecks(manifest)]
        case "maccad_set_requirements": return try await setRequirements(args, in: doc)
        case "maccad_verify_design": return withPNGs(try await verifyDesign(args, in: doc), into: &pngs)
        case "maccad_apply_plan":
            let id: UUID = try args.required("planId")
            let scope = args.hasAny(["allowedBodyIDs", "materialLimits"])
            if scope || args.hasAny(["requirements", "configurations"]) {
                let source = try inspectedPlan(id, in: doc)
                _ = try await Self.verifySizes(args, source: source, geometry: doc.geometry, requirePass: true,
                                               scopeBase: scope ? doc.part : nil, repair: doc.modelingPlan?.repairConfigurationID)
                try source.validate()
            }
            try doc.applyModelingPlan(id: id)
        case "maccad_cancel_plan":
            try doc.cancelModelingPlan(id: args.required("planId"))
            return planStatus(in: doc)
        case "maccad_start_workflow_recording": try doc.startWorkflowRecording(); return ["recording": true]
        case "maccad_stop_workflow_recording":
            return ["steps": try doc.stopWorkflowRecording(), "message": doc.workflowRecordingIssue.map { $0 as Any } ?? NSNull()]
        case "maccad_discard_workflow_recording": doc.discardWorkflowRecording(); return ["recording": false]
        case "maccad_save_workflow_recording":
            let workflow = try ModelingWorkflow(name: args.required("name"), steps: doc.workflowDraft)
            try application.modelingWorkflows.save(workflow)
            doc.discardWorkflowRecording()
            return workflow.object
        case "maccad_preview_workflow":
            let workflow = try application.modelingWorkflows.workflow(args.required("workflowId"))
            let plan = try workflow.plan(values: values["values"] == nil ? [:] : args.object("values"))
            try beginPlan(plan, in: doc, revision: args.required("revision"))
            return planStatus(in: doc)
        case "maccad_history":
            try requireRevision(args, in: doc)
            switch try args.required("action") as String {
            case "undo" where doc.canUndo: doc.undo()
            case "redo" where doc.canRedo: doc.redo()
            default: throw MCPFailure("The requested history step is unavailable.")
            }
        case "maccad_import_step":
            try requireRevision(args, in: doc)
            let before = doc.part.package.manifest.features.count
            await doc.openSTEP(try args.path(extensions: ["step", "stp", "igs", "iges"])).value
            if !doc.importIssues.isEmpty {
                let reasons = doc.importIssues; doc.resolveImport(accept: false)
                throw MCPFailure("STEP import was incomplete. " + reasons.joined(separator: " "))
            }
            guard doc.part.package.manifest.features.count > before else {
                throw MCPFailure(doc.error ?? "STEP import did not create a feature.")
            }
        case "maccad_plan_step_export":
            let scope = doc.exportScope(), bodies = try exchangeSelection(args, scope: scope)
            return stepFilePlan(STEPSet(bodies)).merging([
                "revision": doc.part.package.manifest.revision, "bodies": bodies.count, "problems": scope.problems
            ]) { _, new in new }
        case "maccad_export_model": return try await export(args, from: window)
        case "maccad_printer_fingerprint": return try fingerprint(args,in:doc)
        case "maccad_print_reliability": return try await printReliability(args,in:doc,images:&pngs)
        case "maccad_print_studio": return try await printStudio(args,in:doc,images:&pngs)
        case "maccad_maker_tools": return try await makerTools(args,in:doc)
        case "maccad_export_print": return try await exportPrint(args, from: doc)
        case "maccad_export_sketch_dxf": return try await exportSketchDXF(args, from: doc)
        case "maccad_manufacturing_checks": return try await manufacturingChecks(args, in: doc)
        case "maccad_material_difference": return withPNGs(try await materialDifference(args, in: doc), into: &pngs)
        case "maccad_inspect_fixture": return withPNGs(try await inspectFixture(args, in: doc), into: &pngs)
        case "maccad_inspect_clearance": return withPNGs(try await inspectClearance(args, in: doc), into: &pngs)
        case "maccad_check_design":
            try requireRevision(args, in: doc)
            let part = doc.part, checks = try DesignChecks(args, in: part)
            let report = try await checks.report(in: part, geometry: doc.geometry, requirePass: args.optional("requirePass") ?? false) { m in
                guard doc.part.evaluationID == part.evaluationID else { throw MCPFailure("The document changed.") }
                return try await doc.prepareParameterCandidate(m).result
            }
            guard doc.part.evaluationID == part.evaluationID else { throw MCPFailure("Read the current model and check again.") }
            return report
        case "maccad_check_clearances":
            try requireRevision(args, in: doc)
            let part = doc.part, report = try await checkClearances(args, in: part, geometry: doc.geometry)
            guard doc.part.evaluationID == part.evaluationID else { throw MCPFailure("Read the current model and check again.") }
            return report
        case "maccad_measure_section":
            try requireRevision(args, in: doc)
            let part = doc.part, current = !args.has("section")
            let plane = current ? doc.viewportSection : nil
            let visible = current && !args.has("bodyIDs") ? doc.visibleGeometry.map(\.id) : nil
            let reading = try await measureSection(args, in: part, geometry: doc.geometry, current: plane, visible: visible)
            guard doc.part.evaluationID == part.evaluationID, !current || plane == doc.viewportSection,
                  visible == nil || visible == doc.visibleGeometry.map(\.id) else {
                throw MCPFailure("The model or section changed. Measure the current cut again.")
            }
            return reading
        case "maccad_export_wall_map":
            try requireRevision(args, in: doc)
            return try await exportWallMap(args, in: window)
        case "maccad_measure_geometry":
            try requireRevision(args, in: doc)
            let part = doc.part, reading = try await measureGeometry(args, in: part, geometry: doc.geometry)
            guard doc.part.evaluationID == part.evaluationID else { throw MCPFailure("Read the current model and measure again.") }
            return reading
        case "maccad_measure": return try await measure(args, in: doc)
        case "maccad_measure_sketch_points": return try measureSketchPoints(args, in: doc)
        case "maccad_select": try select(args, in: doc)
        case "maccad_navigator": return try navigateBodies(args, in: doc)
        case "maccad_set_view":
            try await setView(args, in: doc)
            var result = summary(window).merging([
                "cameraAngles": orbitSummary(doc.camera), "adaptiveDetail": doc.adaptiveDetail,
                "modelLighting": doc.modelLighting.rawValue, "modelEdges": doc.modelEdges,
                "markSectionCentroid": doc.marksSectionCentroid, "markSectionAxes": doc.marksSectionAxes,
                "section": doc.viewportSection.map(sectionSummary) ?? NSNull()
            ]) { _, new in new }
            result["sectionBody"] = doc.sectionFocus?.description
            return result
        case "maccad_inspect_stl": return try await inspectSTL(args)
        case "maccad_spatial_loft": return try await spatialLoft(args, in: doc)
        case "maccad_frame": return try await frame(args, in: doc)
        case "maccad_rolled_sheet": return try await rolledSheet(args,in:window)
        case "maccad_gusset": return try await gusset(args, in:window)
        case "maccad_frame_stock": return try await frameStock(args, in: window)
        case "maccad_export_tube_pattern": return try await exportTubePattern(args, in: window)
        case "maccad_flexible_components": return try await flexibleComponents(args, in: doc)
        case "maccad_linkage": return try await linkage(args, in: doc)
        case "maccad_motion_designer": return try await motionDesigner(args, in: doc)
        case "maccad_design_cam": return try await designCam(args, in: doc)
        case "maccad_motion_sequence": return try await motionSequence(args, in: doc)
        case "maccad_drive_playground": return try await drivePlayground(args, in: doc)
        case "maccad_construction_planner": return try await constructionPlanner(args, in: doc)
        case "maccad_writing_machine": return try await writingMachine(args, in: doc)
        case "maccad_rose_engine": return withPNGs(try await roseEngine(args, in: doc), into: &pngs)
        case "maccad_ornamental_geometry": return try await ornamentalGeometry(args, in: doc)
        case "maccad_dynamic_drive": return try await dynamicDrive(args, in: doc)
        case "maccad_acoustics": return try await acoustics(args, in: window)
        case "maccad_flexible_motion": return try await flexibleMotion(args, in: doc)
        case "maccad_mechanical_score": return try await mechanicalScore(args, in: window)
        case "maccad_connected_drive": return try await connectedDrive(args, in: doc)
        case "maccad_synthesize_linkage": return try await synthesizeLinkage(args, in: doc)
        case "maccad_assembly_mechanism": return try await mechanism(args, in: doc)
        case "maccad_structural": return try await structural(args, in: doc, pngs: &pngs)
        case "maccad_optimize_loads": return try await optimizeLoads(args, in: doc, pngs: &pngs)
        case "maccad_suspension": return try await suspension(args, in: doc)
        case "maccad_sketch_3d": return try await sketch3D(args, in: doc)
        case "maccad_shape_study": return try await shapeStudy(args, in: doc)
        case "maccad_sculpt": return try await sculpt(args, in: doc)
        case "maccad_photo_reference": return try await photoReference(args, in: doc, pngs: &pngs)
        case "maccad_photo_trace": return try await photoTrace(args, in: window, pngs: &pngs)
        case "maccad_scan_studio": return try await scanStudio(args, in:doc, pngs:&pngs)
        case "maccad_reverse_engineer": return try await reverseEngineer(args, in: doc)
        case "maccad_surface": return try await surface(args, in: doc)
        case "maccad_edit_face": return try await editFace(args, in: doc)
        case "maccad_wrap": return try await wrap(args, in: doc)
        case "maccad_engrave": return try await engrave(args, in: doc)
        case "maccad_studio_batch_job": return try studioBatchJob(args, in: doc)
        case "maccad_studio_batch": return try await studioBatch(args, in: window)
        case "maccad_studio":
            if try args.required("action") as String == "materials" {
                return withPNGs(try await materialLibrary(args), into: &pngs)
            }
            guard !args.hasAny(["materialQuery", "includeImage"]) else { throw MCPFailure("Use materials to browse finishes.") }
            return try await studio(args, in: doc)
        case "maccad_saved_view": return try savedView(args, in: doc)
        case "maccad_export_image":
            if Application.workspaceHidden, args.values["subject"] as? String != "sketch" {
                try await prepareBackgroundViewport(in: window)
            }
            return try await exportImage(args, from: doc)
        case "maccad_list_components": return componentList(in: doc.part)
        case "maccad_list_screw_drives": return try screwDriveList(args, in: doc.part)
        case "maccad_suggest_joints": return try await suggestJoints(args, in: doc.part, geometry: doc.geometry)
        case "maccad_get_joint_edges": return try await jointEdges(args, in: doc.part, geometry: doc.geometry)
        case "maccad_list_joints": return jointList(in: doc.part)
        case "maccad_joint_playback": return try jointPlayback(args, in: doc)
        case "maccad_list_motions": return motionList(in: doc.part)
        case "maccad_assembly_lens": return withPNGs(try await assemblyLens(args, in: doc), into: &pngs)
        case "maccad_drive_envelope", "maccad_motion_envelope":
            return withPNGs(try await motionEnvelope(args, in: doc, motor: name == "maccad_drive_envelope"), into: &pngs)
        case "maccad_export_travel": return try await exportTravel(args, in: window)
        case "maccad_inspect_pull": return withPNGs(try await inspectPull(args, in: doc), into: &pngs)
        case "maccad_plan_removal": return withPNGs(try await planRemoval(args, in: doc), into: &pngs)
        case "maccad_macpoly": return try await macPoly(args, in: doc)
        case "maccad_engineering_review": return try await engineeringReview(args, in: doc)
        case "maccad_set_interference": return try await setInterference(args, in: doc)
        case "maccad_check_assembly":
            let source = try await variedInspection(args, in: doc)
            return source.details.merging(try await Self.assemblyReport(args, source: source, geometry: doc.geometry, limit: args.optional("limit") ?? 12)) { _, value in value }
        case "maccad_export_drive_pdf": return try await exportDrivePDF(args, in: window)
        case "maccad_check_drive":
            let source = try await variedInspection(args, in: doc)
            return source.details.merging(try await Self.driveReport(args, source: source, geometry: doc.geometry, includeSamples: true)) { _, value in value }
        case "maccad_check_travel":
            return try await Self.travelReport(args, source: try await variedInspection(args, in: doc), geometry: doc.geometry)
        case "maccad_shop_drawing": return try await drawing(args, in: window)
        default:
            guard let command = MacCadModelingPlan.Command(rawValue: name) else { throw MCPFailure("Unknown MacCad tool.") }
            return try previewSingleStep(command, args, in: doc)
        }
        return summary(window)
    }

    func summary(_ window: DocumentWindow, bodies: Any? = nil) -> Object {
        let doc = window.sceneDocument, manifest = doc.part.package.manifest
        return ["id": window.automationID, "documentID": manifest.documentId.description, "revision": manifest.revision,
                "path": doc.url.map { $0.path as Any } ?? NSNull(), "dirty": doc.dirty, "canUndo": doc.canUndo, "canRedo": doc.canRedo,
                "bodies": bodies ?? doc.part.assembledBodies.map(Self.bodySummary), "selectedFeature": doc.selectedFeature.map { $0.description as Any } ?? NSNull(),
                "selectedBody": doc.selectedBody.map { $0.description as Any } ?? NSNull()]
    }

    static func bodySummary(_ body: EvaluatedBody) -> Object {
        let p = body.scene.properties
        return ["id": body.id.description, "featureID": body.version.featureId.description, "volumeMM3": p.volume,
                "solidCount": p.solidCount, "minimumMM": [p.minimum.x, p.minimum.y, p.minimum.z],
                "maximumMM": [p.maximum.x, p.maximum.y, p.maximum.z]]
    }

    private func activeBody(_ args: Arguments, _ key: String = "body", in doc: SceneDocument, authored: Bool = false) throws -> EvaluatedBody {
        try activeBody(args, key, in: doc.part, authored: authored)
    }

    private func activeBody(_ args: Arguments, _ key: String = "body", in part: PartEvaluation, authored: Bool = false) throws -> EvaluatedBody {
        try activeBody(try args.required(key) as CADID, in: part, authored: authored)
    }

    func activeBody(_ id: CADID, in part: PartEvaluation, authored: Bool) throws -> EvaluatedBody {
        guard let version = part.active[id], let body = authored ? part.versions[version] : part.assembledBody(version) else {
            throw MCPFailure("There is no active body with ID \(id). Read the current model.")
        }
        return body
    }

    struct ResolvedFace {
        let body: EvaluatedBody; let key: String
        var input: FeatureInput { .face(body.version, key) }
    }

    func planarFace(_ args: Arguments, in part: PartEvaluation, authored: Bool = true) throws -> ResolvedFace {
        try supportFace(args, in: part, authored: authored, shellMethod: nil)
    }

    func supportFace(_ args: Arguments, in part: PartEvaluation, authored: Bool = true, shellMethod: ShellParameters.Method?,
                     stock: EvaluatedBody? = nil) throws -> ResolvedFace {
        let body: EvaluatedBody
        if let stock {
            guard stock.id == (try args.required("body") as CADID) else { throw MCPFailure("Choose opening faces on the original shell stock.") }
            body = stock
        } else { body = try activeBody(args, in: part, authored: authored) }
        let featureID: CADID? = try args.optional("featureID")
        guard featureID == nil || featureID == body.version.featureId else {
            throw MCPFailure(stock == nil ? "The body has a newer feature version. Read its current face."
                                          : "Read the opening on the original stock using beforeFeatureID.")
        }
        let reference: String? = try args.optional("reference"), cap: String? = try args.optional("cap")
        let key: String?
        switch (reference, cap) {
        case (let reference?, nil): key = reference
        case (nil, let cap?): let caps = part.shellOpenings(for: body.version); key = cap == "start" ? caps.start : caps.end
        default: throw MCPFailure("Choose one persistent face reference or one extrusion cap.")
        }
        let mesh = body.scene.mesh
        if let shellMethod, let key {
            let canonical = mesh.preferredFaceReference(key)
            if let ordinal = mesh.faceOrdinal(for: canonical),
               mesh.isRoundWall(ordinal) || (shellMethod.isThickening && mesh.requiresThickenFace(ordinal)) {
                return ResolvedFace(body: body, key: canonical)
            }
        }
        guard let key, let canonical = persistentPlanarReference(key, on: mesh) else {
            if shellMethod?.isThickening == true { throw MCPFailure("Choose a current plane, cylinder, cone, torus, sphere or freeform face to thicken.") }
            if shellMethod != nil { throw MCPFailure("Choose a current planar, cylindrical, conical or toroidal face.") }
            throw MCPFailure("The face is unavailable on the current body or is not planar.")
        }
        return ResolvedFace(body: body, key: canonical)
    }

    private func persistentPlanarReference(_ reference: String, on mesh: DisplayMesh) -> String? {
        let key = mesh.preferredFaceReference(reference)
        return mesh.hasPersistentPlanarFace(for: key) ? key : nil
    }

    private func planarFaceSummary(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService) async throws -> Object {
        let selected = try planarFace(args, in: part), solid = selected.body.scene.solid
        let frame = try await geometry.frame(of: selected.key, on: solid)
        let centroid = try await geometry.planarFaceCentroid(of: selected.key, on: solid).centroid
        let local = faceCoordinates(centroid, in: frame)
        let bodyID = selected.body.id.description, featureID = selected.body.version.featureId.description
        var result: Object = ["body": bodyID, "featureID": featureID, "reference": selected.key, "revision": part.package.manifest.revision,
                "selector": ["body": bodyID, "featureID": featureID, "reference": selected.key],
                "originMM": vector(frame.origin), "xDirection": vector(frame.xDirection), "yDirection": vector(frame.yDirection),
                "normal": vector(frame.normal), "centroidMM": vector(centroid), "centroidLocalMM": [local.x, local.y]]
        if args.has("hinges") {
            let page = try args.sub("hinges")
            let offset: Int = try page.optional("offset") ?? 0, limit: Int = try page.optional("limit") ?? 50
            guard offset >= 0, (1...100).contains(limit) else { throw MCPFailure("Use a nonnegative offset and a limit from 1 to 100.") }
            let keys = try await geometry.hingeEdgeOrdinals(on: selected.key, of: solid).compactMap { selected.body.scene.mesh.edgeReferences[$0] }
            var items: [Object] = []
            for key in keys.dropFirst(offset).prefix(limit) {
                try Task.checkCancellation()
                let hinge = try await geometry.faceHinge(face: selected.key, edge: key, on: solid)
                items.append(["selector": ["body": bodyID, "featureID": featureID, "reference": key],
                              "startMM": vector(hinge.start), "endMM": vector(hinge.end)])
            }
            result["hinges"] = ["items": items, "offset": offset, "total": keys.count] as Object
        }
        return result
    }

    private func faceCoordinates(_ point: SIMD3<Double>, in frame: SketchFrame) -> Point2 {
        let offset = point - frame.origin
        return Point2(simd_dot(offset, frame.xDirection), simd_dot(offset, frame.yDirection))
    }

    private func sketchRegions(_ args: Arguments, in part: PartEvaluation) async throws -> Object {
        let id: CADID = try args.required("sketch"), offset: Int = try args.optional("offset") ?? 0, limit: Int = try args.optional("limit") ?? 25
        guard let solved = part.sketches[id], (1...100).contains(limit), offset >= 0 else {
            throw MCPFailure("Choose a solved sketch and a page size from 1 to 100.")
        }
        let draft = solved.solution.sketch
        let regions = try await Self.runDetached { try SketchRegions.find(in: draft) }
        if let expected: Int = try args.optional("expectedCount"), regions.count != expected {
            throw MCPFailure("Expected \(expected) sketch regions, but found \(regions.count).")
        }
        let items: [Object] = try regions.enumerated().dropFirst(min(offset, regions.count)).prefix(limit).map { index, region in
            let boundary = region.boundaries[0]
            let low = boundary.reduce(Point2(repeating: .infinity), simd_min), high = boundary.reduce(Point2(repeating: -.infinity), simd_max)
            return ["index": index, "areaMM2": region.area, "minimumLocalMM": [low.x, low.y],
                    "maximumLocalMM": [high.x, high.y], "reference": try json(region.reference)]
        }
        return ["sketch": id.description, "revision": part.package.manifest.revision, "offset": offset, "total": regions.count, "items": items]
    }

    func refs(_ kind: String, of mesh: DisplayMesh) throws -> [UInt32: String] {
        switch kind {
        case "face": mesh.faceReferences
        case "edge": mesh.edgeReferences
        case "vertex": mesh.vertexReferences
        default: throw MCPFailure("Choose face, edge, or vertex.")
        }
    }

    private struct NativeEdit {
        var featureID, bodyID, selection: CADID?
        var appended: Feature?
        var verifyAppend: ((PartEvaluation) throws -> Void)?
        var movingBodyIDs: Set<CADID> = []
        let prepare: (PartHistory) async throws -> PartHistory.Candidate

        static func replacing(_ id: CADID, in package: PartPackage) -> NativeEdit {
            NativeEdit(featureID: id, selection: id) { try await $0.prepare(package, editing: id) }
        }
    }

    private func nativeFeatureEdit(_ args: Arguments, in part: PartEvaluation) throws -> NativeEdit {
        let action: String = try args.required("action")
        if action == "append" { return nativeAppend(try feature(args), in: part) }
        var package = part.package
        let id: CADID = try args.required("featureID")
        guard let index = package.manifest.features.firstIndex(where: { $0.id == id }) else { throw MCPFailure("Unknown feature ID.") }
        let prior = package.manifest.features[index]
        if action == "move" {
            let destination: Int = try args.required("index")
            return NativeEdit(featureID: id, selection: id) { try await $0.prepareMove(id, to: destination) }
        }
        switch action {
        case "replace":
            if case .importSTEP = prior.parameters { throw MCPFailure("Use import_step to create imported geometry.") }
            package.manifest.features[index] = try feature(args, replacing: prior)
        case "suppress", "restore": package.manifest.features[index].enabled = action == "restore"
        case "delete": SceneDocument.remove(prior, from: &package)
        default: throw MCPFailure("Unknown feature edit.")
        }
        let removesResult = action == "suppress" || action == "delete"
        return NativeEdit(featureID: id, selection: action == "delete" ? nil : id) {
            try await $0.prepare(package, editing: removesResult ? nil : id, deletingOrSuppressing: removesResult ? id : nil)
        }
    }

    private enum ReferenceRepairAction: String, CaseIterable, Decodable {
        case open, status, select, preview, apply, cancel, audit, targets, batch
        var arguments: Set<String> {
            switch self {
            case .audit: ["revision", "featureID", "offset", "limit"]
            case .targets: ["revision", "featureID", "input", "bodyID", "offset", "limit"]
            case .batch: ["revision", "changes"]
            case .open: ["revision", "featureID", "edgeSlot", "referenceRole", "offset", "limit"]
            case .status: ["repairId", "offset", "limit"]
            case .select: ["repairId", "choiceId", "choiceIds"]
            case .preview, .cancel: ["repairId"]
            case .apply: ["repairId", "proofId"]
            }
        }
    }

    private func referenceRepair(_ args: Arguments, in doc: SceneDocument) throws -> Object {
        let action: ReferenceRepairAction = try args.required("action")
        let allowed = action.arguments.union(["action", "document"])
        if let unsupported = args.values.keys.filter({ !allowed.contains($0) }).min() {
            throw MCPFailure("Argument \(unsupported) is unavailable for reference repair \(action.rawValue).")
        }
        let offset: Int = try args.optional("offset") ?? 0, limit: Int = try args.optional("limit") ?? 50
        guard offset >= 0, (1...100).contains(limit) else { throw MCPFailure("Use a nonnegative offset and a limit from 1 to 100.") }
        switch action {
        case .audit, .targets, .batch:
            return try batchReferences(args, action: action.rawValue, in: doc, offset: offset, limit: limit)
        case .open:
            let edgeSlot: Int? = try args.optional("edgeSlot")
            if let edgeSlot, edgeSlot < 0 { throw MCPFailure("Use a nonnegative edgeSlot.") }
            try doc.openMCPReferenceRepair(featureID: args.required("featureID"), at: args.required("revision"),
                                           edgeSlot: edgeSlot, referenceRole: args.optional("referenceRole"))
            return try doc.mcpReferenceRepairStatus(offset: offset, limit: limit)
        case .status: return try doc.mcpReferenceRepairStatus(id: args.optional("repairId"), offset: offset, limit: limit)
        case .select:
            let id: UUID = try args.required("repairId")
            if let choices: [Int] = try args.optional("choiceIds") {
                guard !args.has("choiceId") else { throw MCPFailure("Choose either choiceId or choiceIds.") }
                guard (1...2).contains(choices.count), choices.allSatisfy({ $0 >= 0 }), Set(choices).count == choices.count else {
                    throw MCPFailure("Use one or two distinct nonnegative choiceIds from reference repair status.")
                }
                try doc.selectMCPReferenceRepair(id: id, choices: choices)
            } else {
                let choice: Int = try args.required("choiceId")
                guard choice >= 0 else { throw MCPFailure("Use a nonnegative choiceId from reference repair status.") }
                try doc.selectMCPReferenceRepair(id: id, choice: choice)
            }
            return try doc.mcpReferenceRepairStatus(id: id)
        case .preview: let id: UUID = try args.required("repairId"); try doc.previewMCPReferenceRepair(id: id); return try doc.mcpReferenceRepairStatus(id: id)
        case .apply: try doc.applyMCPReferenceRepair(id: args.required("repairId"), proof: args.required("proofId")); return try doc.mcpReferenceRepairStatus()
        case .cancel: try doc.cancelMCPReferenceRepair(id: args.required("repairId")); return try doc.mcpReferenceRepairStatus()
        }
    }

    private func evaluate(_ edit: NativeEdit, args: Arguments, in doc: SceneDocument) async throws -> Object {
        let preview = try args.optional("preview") ?? false, allow = try args.optional("allowDownstreamProblems") ?? false
        let result = try await doc.evaluateMCPModel(at: args.required("revision"), selection: edit.selection, preview: preview,
                                                    allowDownstreamProblems: allow, prepare: edit.prepare)
        let feature: Any
        if let appended = edit.appended {
            feature = try json(result.package.manifest.features.first { $0.id == appended.id } ?? appended)
        } else { feature = edit.featureID.map { $0.description as Any } ?? NSNull() }
        return ["feature": feature, "revision": doc.part.package.manifest.revision, "preview": preview, "bodies": result.assembledBodies.map(Self.bodySummary)]
    }

    private func feature(_ args: Arguments, replacing prior: Feature? = nil) throws -> Feature {
        var payload = try args.object("feature")
        if let prior {
            let claimed = payload["id"] as? String
            guard claimed == nil || claimed == prior.id.description else { throw MCPFailure("A replacement must keep the original feature ID.") }
            payload["id"] = prior.id.description; payload["outputs"] = try json(prior.outputs)
        }
        payload["id"] = payload["id"] ?? CADID().description; payload["name"] = payload["name"] ?? "Feature"
        payload["enabled"] = payload["enabled"] ?? prior?.enabled ?? true; payload["outputs"] = payload["outputs"] ?? []
        let feature: Feature = try Arguments.decode(payload)
        if case .importSTEP = feature.parameters { throw MCPFailure("Use import_step to load geometry payloads from a STEP file.") }
        return feature
    }

    private func nativeAppend(_ feature: Feature, in part: PartEvaluation,
                              verifying: ((PartEvaluation) throws -> Void)? = nil) -> NativeEdit {
        var package = part.package; package.manifest.features.append(feature)
        return NativeEdit(featureID: feature.id, selection: feature.id, appended: feature, verifyAppend: verifying) { history in
            let candidate = try await history.prepare(package, editing: feature.id)
            try verifying?(candidate.result); return candidate
        }
    }

    private func nativeSketchReplacement(_ sketch: Feature, preserving baseline: SketchDraft?, in part: PartEvaluation) throws -> NativeEdit {
        var package = part.package
        guard let index = package.manifest.features.firstIndex(where: { $0.id == sketch.id }) else {
            throw MCPFailure("The sketch is no longer in the active modeling history.")
        }
        package.manifest.features[index] = sketch
        return NativeEdit(featureID: sketch.id, selection: sketch.id) { history in
            let candidate = try await history.prepare(package, editing: sketch.id)
            guard let solved = candidate.result.sketches[sketch.id]?.solution, solved.status.accepted else {
                throw MCPFailure("The edited sketch did not solve.")
            }
            if let baseline {
                let after = solved.sketch
                try await Self.runDetached { try SceneDocument.validateSketchProfiles(before: baseline, after: after, action: "relation edit") }
            }
            return candidate
        }
    }

    private func append(_ feature: Feature, args: Arguments, in doc: SceneDocument) async throws -> Object {
        try await evaluate(nativeAppend(feature, in: doc.part), args: args, in: doc)
    }

    private func sketch(_ args: Arguments, in part: PartEvaluation) throws -> Feature {
        let plane: DatumPlane = try args.required("plane"), draft = try sketchDraft(args, origin: sketchOrigin(args) ?? .zero)
        return try Feature(.sketch(.init(frame: SketchFrame(plane), draft: draft, planeOffset: args.optional("offset") ?? 0)),
                           inputs: [.datum(plane)], name: args.optional("name"), componentID: componentOwner(args, in: part))
    }

    private func previewSingleStep(_ command: MacCadModelingPlan.Command, _ args: Arguments, in document: SceneDocument) throws -> Object {
        func literalArgument(_ value: Any) -> Any {
            if let string = value as? String, string.hasPrefix("$") { return ["$literal": string] }
            if let object = value as? Object { return object.mapValues(literalArgument) }
            if let array = value as? [Any] { return array.map(literalArgument) }
            return value
        }
        let arguments = args.values.filter { !MacCadModelingPlan.planOwnedArguments.contains($0.key) }.mapValues(literalArgument)
        let plan = try MacCadModelingPlan(label: command.title, objects: [["command": command.rawValue, "arguments": arguments] as Object])
        try beginPlan(plan, in: document, revision: args.required("revision"))
        return planStatus(in: document)
    }

    private func sketchDXFImport(_ args: Arguments, in part: PartEvaluation, componentID: CADID?) async throws -> NativeEdit {
        let url = try args.path(extensions: ["dxf"]), plane: DatumPlane = try args.required("plane")
        let unitName: String = try args.optional("units") ?? "file", unit = SketchDXF.Unit(rawValue: unitName)
        guard unitName == "file" || unit != nil else { throw MCPFailure("Choose file or a supported DXF unit.") }
        let draft = try await SceneDocument.readSketchDXF(from: url, unit: unit)
        try Task.checkCancellation()
        let name: String
        if let supplied: String = try args.optional("name") { name = supplied }
        else {
            let base = SceneDocument.sketchDXFImportBaseName(for: url), used = Set(part.package.manifest.features.map(\.name))
            var candidate = base, number = 2
            while used.contains(candidate) { candidate = "\(base) \(number)"; number += 1 }
            name = candidate
        }
        return nativeAppend(Feature(.sketch(.init(frame: SketchFrame(plane), draft: draft)), inputs: [.datum(plane)], name: name, componentID: componentID), in: part)
    }

    private func faceSketch(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService) async throws -> Feature {
        let face = try planarFace(args.sub("support"), in: part), solid = face.body.scene.solid
        let frame = try await geometry.frame(of: face.key, on: solid), suppliedOrigin = try sketchOrigin(args)
        let origin: Point2
        if let suppliedOrigin { origin = suppliedOrigin }
        else { origin = faceCoordinates(try await geometry.planarFaceCentroid(of: face.key, on: solid).centroid, in: frame) }
        let draft = try sketchDraft(args, origin: origin, centered: suppliedOrigin == nil, coordinateSpace: .planarFace)
        return try Feature(.sketch(.init(frame: frame, draft: draft)), inputs: [face.input], name: args.optional("name"))
    }

    private func sketchOrigin(_ args: Arguments) throws -> Point2? {
        guard let position: [Double] = try args.optional("origin") else { return nil }
        guard position.count == 2 else { throw MCPFailure("Enter two local coordinates in origin.") }
        return Point2(position[0], position[1])
    }

    private func sketchDraft(_ args: Arguments, origin: Point2, centered: Bool = false,
                             coordinateSpace: SketchCoordinateSpace = .datum) throws -> SketchDraft {
        var draft = SketchDraft()
        draft.coordinateSpace = coordinateSpace
        switch try args.required("shape") as String {
        case "rectangle":
            try draft.positionedRectangle(anchor: origin, placement: centered ? .center : .lowerLeft,
                                          width: args.required("width"), height: args.required("height"))
        case "circle":
            try draft.positionedCircle(center: origin, radius: args.required("radius"))
        default: throw MCPFailure("Choose rectangle or circle.")
        }
        return draft
    }

    func modelDimensionValue(_ raw: Any?, _ field: ModelInputError.Field, _ kind: ParameterKind,
                                     values: [String: ParameterValue], names: [CADID: String],
                                     expressions: inout [FeatureExpression]) throws -> Double {
        guard let raw else { throw MCPFailure("Missing dimension.") }
        guard let source = raw as? String else { return try Arguments.decode(raw) }
        let formula = try sketchFormula(source)
        let value = try formula.evaluate(as: kind, parameters: values, namesByID: names)
        expressions.append(.init(field: field, formula: formula))
        return kind == .angle ? value * (180 / .pi) : value
    }

    private func loftParameters(mode: ExtrudeParameters.Mode, wall: Double?) throws -> Feature.Parameters {
        if mode != .newBody { return .loftOnBody(try .init(mode: mode, wallThickness: wall)) }
        if let wall { return .hollowLoft(wallThickness: wall) }
        return .loft
    }

    private func loftWall(_ value: Any, in part: PartEvaluation, expressions: inout [FeatureExpression]) throws -> Double {
        let manifest = part.package.manifest
        return try modelDimensionValue(value, .amount, .length, values: manifest.parameterResolution().values,
                                       names: manifest.parameterNamesByID, expressions: &expressions)
    }

    private func loft(_ args: Arguments, in part: PartEvaluation) throws -> Feature {
        let sections: [CADID] = try args.required("sections")
        guard let first = sections.first else { throw MCPFailure("Choose at least two sketch sections.") }
        let mode: ExtrudeParameters.Mode = try args.optional("mode") ?? .newBody
        var expressions: [FeatureExpression] = []
        let wall = try args.values["wallThickness"].map { try loftWall($0, in: part, expressions: &expressions) }
        var inputs = try extrusionTargets(args, mode: mode, in: part).map(FeatureInput.target)
        inputs += sections.map(FeatureInput.profile)
        if let rail: CADID = try args.optional("guideRail") { inputs.append(.featureSource(rail)) }
        var feature = try Feature(loftParameters(mode: mode, wall: wall), inputs: inputs, name: args.optional("name"),
                                  componentID: part.package.manifest.componentOwner(ofFeature: first))
        feature.expressions = expressions
        _ = try feature.validatedLoftInputs()
        return feature
    }

    private func editLoft(_ args: Arguments, in part: PartEvaluation) throws -> NativeEdit {
        var package = part.package; let id: CADID = try args.required("featureID")
        guard let index = package.manifest.features.firstIndex(where: { $0.id == id && $0.enabled }),
              let mode = package.manifest.features[index].parameters.loftMode else { throw MCPFailure("Choose an enabled Loft feature.") }
        var feature = package.manifest.features[index]; let prior = try feature.validatedLoftInputs()
        let sections: [CADID] = try args.optional("sections") ?? prior.profiles, guide: CADID? = try args.optional("guideRail")
        let remove: Bool = try args.optional("removeGuide") ?? false, solid: Bool = try args.optional("solid") ?? false
        let thickness = args.values["wallThickness"]
        guard !remove || guide == nil, !solid || thickness == nil else { throw MCPFailure("Choose guideRail or removeGuide, and wallThickness or solid.") }
        feature.inputs = (prior.target.map { [.target($0)] } ?? []) + sections.map(FeatureInput.profile)
        if !remove, let rail = guide ?? prior.rail { feature.inputs.append(.featureSource(rail)) }
        if solid || thickness != nil {
            feature.expressions.removeAll { $0.field == .amount }
            feature.parameters = try loftParameters(mode: mode, wall: thickness.map { try loftWall($0, in: part, expressions: &feature.expressions) })
        }
        _ = try feature.validatedLoftInputs()
        guard feature != package.manifest.features[index] else { throw MCPFailure("Choose a change to this loft.") }
        package.manifest.features[index] = feature
        return .replacing(id, in: package)
    }

    private func shellWalls(_ args: Arguments, on version: BodyVersion, in part: PartEvaluation,
                            expressions: inout [FeatureExpression]) throws -> (faces: [FeatureInput], thicknesses: [Double]?) {
        guard args.has("walls") else { return ([], nil) }
        let rows = try args.array("walls")
        guard rows.count <= ShellParameters.maxWalls, let stock = part.versions[version] else {
            throw MCPFailure("Choose up to 16 retained planes, cylinders, cones or tori on the shell stock.")
        }
        expressions.removeAll { if case .shellWall = $0.field { true } else { false } }
        let manifest = part.package.manifest, values = try manifest.parameterResolution().values
        var faces = [FeatureInput](), thicknesses = [Double]()
        for (i, row) in rows.enumerated() {
            guard let data = row as? Object else { throw MCPFailure("Supply a face selector and wall thickness.") }
            let item = Arguments(values: data)
            let pick = try supportFace(item.sub("face"), in: part, shellMethod: .offset, stock: stock)
            faces.append(pick.input)
            thicknesses.append(try modelDimensionValue(data["thickness"], .shellWall(i), .length, values: values,
                names: manifest.parameterNamesByID, expressions: &expressions))
        }
        return (faces, thicknesses.isEmpty ? nil : thicknesses)
    }

    private func editShell(_ args: Arguments, in part: PartEvaluation) throws -> NativeEdit {
        var package = part.package; let id: CADID = try args.required("featureID")
        guard let index = package.manifest.features.firstIndex(where: { $0.id == id && $0.enabled }),
              case .shell(let previous) = package.manifest.features[index].parameters else { throw MCPFailure("Choose an enabled Shell feature.") }
        var feature = package.manifest.features[index]; let prior = try feature.validatedShellInputs()
        let method: String = try args.optional("method") ?? previous.method?.rawValue ?? "enclosure", direction = ShellParameters.Method(rawValue: method)
        guard direction != nil || method == "enclosure" else { throw MCPFailure("Choose a shell method.") }
        let link: Bool = try args.optional("linkFloor") ?? false
        guard direction == nil || (!link && !args.has("floorThickness")) else { throw MCPFailure("Only Enclosure has an independent floor.") }
        guard !link || !args.has("floorThickness") else { throw MCPFailure("Choose linkFloor or set a floor thickness.") }
        let manifest = part.package.manifest
        func length(_ raw: Any, field: ModelInputError.Field) throws -> Double {
            feature.expressions.removeAll { $0.field == field }
            return try modelDimensionValue(raw, field, .length, values: manifest.parameterResolution().values,
                                           names: manifest.parameterNamesByID, expressions: &feature.expressions)
        }
        let wall = try args.values["thickness"].map { try length($0, field: .amount) } ?? previous.thickness
        var floor = previous.floorThickness
        if direction != nil || link { floor = nil; feature.expressions.removeAll { $0.field == .floorThickness } }
        else if let value = args.values["floorThickness"] { floor = try length(value, field: .floorThickness) }
        let outward: Double?
        if direction == .thickenTwoSided {
            outward = try args.values["outwardThickness"].map { try length($0, field: .outwardThickness) } ?? previous.outwardThickness
        } else {
            guard !args.has("outwardThickness") else { throw MCPFailure("Only thickenTwoSided accepts outwardThickness.") }
            feature.expressions.removeAll { $0.field == .outwardThickness }; outward = nil
        }
        let remove = try args.optional("removeMounts") ?? false, replacement: ShellParameters.Mounts? = try args.optional("mounts")
        guard !remove || replacement == nil else { throw MCPFailure("Choose mounts or removeMounts.") }
        var mounts = remove ? nil : replacement ?? previous.mounts
        if remove || replacement != nil { feature.expressions.removeAll { $0.field == .columnSpacing || $0.field == .rowSpacing } }
        if let raw = args.values["pitchX"] {
            guard (mounts?.columns ?? 0) > 1 else { throw MCPFailure("X pitch needs at least two boss columns.") }
            mounts?.pitchX = try length(raw, field: .columnSpacing)
        }
        if let raw = args.values["pitchY"] {
            guard (mounts?.rows ?? 0) > 1 else { throw MCPFailure("Y pitch needs at least two boss rows.") }
            mounts?.pitchY = try length(raw, field: .rowSpacing)
        }
        let removeRim = try args.optional("removeRim") ?? false, newRim: ShellParameters.Rim? = try args.optional("rim")
        guard !removeRim || newRim == nil else { throw MCPFailure("Choose rim or removeRim.") }
        var rim = removeRim ? nil : newRim ?? previous.rim
        if removeRim || newRim != nil {
            feature.expressions.removeAll { [.rimWidth, .rimHeight, .rimClearance, .rimEndClearance].contains($0.field) }
        }
        if args.hasAny(["rimWidth", "rimHeight", "rimClearance", "rimEndClearance"]) {
            guard var r = rim else { throw MCPFailure("Choose a lip or groove before editing rim dimensions.") }
            if let raw = args.values["rimWidth"] { r.width = try length(raw, field: .rimWidth) }
            if let raw = args.values["rimHeight"] { r.height = try length(raw, field: .rimHeight) }
            if args.hasAny(["rimClearance", "rimEndClearance"]), r.kind != .groove {
                throw MCPFailure("Only a groove accepts clearance dimensions.")
            }
            if let raw = args.values["rimClearance"] { r.clearance = try length(raw, field: .rimClearance) }
            if let raw = args.values["rimEndClearance"] { r.endClearance = try length(raw, field: .rimEndClearance) }
            rim = r
        }
        let walls = try args.has("walls")
            ? shellWalls(args, on: prior.target, in: part, expressions: &feature.expressions)
            : (faces: Array(feature.inputs.suffix(prior.walls.count)), thicknesses: previous.wallThicknesses)
        feature.inputs.removeLast(prior.walls.count)
        feature.parameters = .shell(try ShellParameters(thickness: wall, floorThickness: floor, method: direction,
                                                       outwardThickness: outward, mounts: mounts, rim: rim, wallThicknesses: walls.thicknesses))
        if direction?.isSealed == true {
            guard !args.has("openings") else { throw MCPFailure("A sealed shell has no openings.") }
            feature.inputs = [.target(prior.target)]
        } else if args.has("openings") {
            guard let stock = part.versions[prior.target] else { throw MCPFailure("Shell stock is unavailable.") }
            feature.inputs = try [.target(prior.target)] + args.array("openings").map { raw in
                guard let values = raw as? Object else { throw MCPFailure("Supply a face selector for each opening.") }
                return try supportFace(Arguments(values: values), in: part, shellMethod: direction, stock: stock).input
            }
        }
        feature.inputs += walls.faces
        _ = try feature.validatedShellInputs()
        guard feature != package.manifest.features[index] else { throw MCPFailure("Choose a change to this shell.") }
        package.manifest.features[index] = feature
        return .replacing(id, in: package)
    }

    private func shell(_ args: Arguments, in part: PartEvaluation) throws -> Feature {
        let method: String = try args.optional("method") ?? "enclosure", direction = ShellParameters.Method(rawValue: method)
        guard direction != nil || method == "enclosure" else { throw MCPFailure("Choose a supported shell or face thickening method.") }
        let version: BodyVersion
        var inputs: [FeatureInput]
        if direction?.isSealed == true {
            guard !args.hasAny(["opening", "additionalOpenings"]) else { throw MCPFailure("A sealed shell takes a body and no opening faces.") }
            version = try activeBody(args, in: part, authored: true).version; inputs = [.target(version)]
        } else {
            guard !args.has("body") else { throw MCPFailure("Select the body in opening for an open shell.") }
            let opening = try supportFace(args.sub("opening"), in: part, shellMethod: direction)
            version = opening.body.version; inputs = [.target(version), opening.input]
            if args.has("additionalOpenings") {
                let extra = try args.array("additionalOpenings")
                guard direction != nil, direction?.isThickening == false, extra.count < ShellParameters.maxOpenings else {
                    throw MCPFailure("Use offset or outward for up to 15 additional openings.")
                }
                var seen: Set<String> = [opening.key]
                for raw in extra {
                    guard let object = raw as? Object else { throw MCPFailure("Supply a planar, cylindrical, conical or toroidal face selector for each opening.") }
                    let face = try supportFace(Arguments(values: object), in: part, shellMethod: direction)
                    guard face.body.version == version, seen.insert(face.key).inserted else { throw MCPFailure("Choose distinct opening faces on the same body.") }
                    inputs.append(face.input)
                }
            }
        }
        var wallExpressions = [FeatureExpression]()
        let walls = try shellWalls(args, on: version, in: part, expressions: &wallExpressions)
        inputs += walls.faces
        let parameters = try ShellParameters(thickness: args.required("thickness"), floorThickness: args.optional("floorThickness"),
                                             method: direction, outwardThickness: args.optional("outwardThickness"), mounts: args.optional("mounts"),
                                             rim: args.optional("rim"), wallThicknesses: walls.thicknesses)
        var fields: [String: ModelInputError.Field] = ["thickness": .amount]
        if let rim = parameters.rim {
            fields["rimWidth"] = .rimWidth; fields["rimHeight"] = .rimHeight
            if rim.kind == .groove { fields["rimClearance"] = .rimClearance; fields["rimEndClearance"] = .rimEndClearance }
        }
        if (parameters.mounts?.columns ?? 0) > 1 { fields["pitchX"] = .columnSpacing }
        if (parameters.mounts?.rows ?? 0) > 1 { fields["pitchY"] = .rowSpacing }
        if parameters.floorThickness != nil { fields["floorThickness"] = .floorThickness }
        if parameters.outwardThickness != nil { fields["outwardThickness"] = .outwardThickness }
        let expressions = try parseFormulas(args, fields: fields) { _ in "Choose an enabled shell dimension for each formula." }
        let result = try Feature(.shell(parameters), inputs: inputs, name: args.optional("name"), expressions: expressions + wallExpressions,
                                 componentID: part.package.manifest.componentOwner(ofFeature: version.featureId))
        _ = try result.validatedShellInputs()
        return result
    }

    func thinWall(_ args: Arguments, sketch: CADID, in part: PartEvaluation) throws
        -> (thickness: Double?, placement: ThinWallPlacement, anchor: CADID?) {
        let thickness: Double? = try args.optional("thinWallThickness")
        let placement: ThinWallPlacement? = try args.optional("thinWallPlacement"), anchor: CADID? = try args.optional("thinWallAnchor")
        guard thickness != nil || (placement == nil && anchor == nil) else {
            throw MCPFailure("Supply thinWallThickness before choosing a wall placement or anchor.")
        }
        let side = placement ?? .centered
        guard anchor == nil || side == .left || side == .right else { throw MCPFailure("Supply thinWallAnchor only for left or right wall placement.") }
        guard side != .centered else { return (thickness, side, nil) }
        guard let draft = part.sketches[sketch]?.solution.sketch else { throw MCPFailure("Choose a solved sketch for Thin Wall.") }
        let path = try draft.thinWallPath()
        if side == .inside || side == .outside {
            guard path.closed else { throw MCPFailure("Use inside or outside on a closed path or circle.") }
            return (thickness, side, nil)
        }
        guard !path.closed, let source = anchor ?? path.anchor,
              draft.entities.contains(where: { $0.id == source && $0.contributesToProfile }) else {
            throw MCPFailure("Use left or right on an open path and choose an anchor curve on that path.")
        }
        return (thickness, side, source)
    }

    private func extrusion(_ args: Arguments, in part: PartEvaluation) throws -> Feature {
        let sketch: CADID = try args.required("sketch"), mode: ExtrudeParameters.Mode = try args.optional("mode") ?? .newBody
        let capture: Bool = try args.optional("captureTargets") ?? false
        guard capture || !args.has("primaryTarget") else { throw MCPFailure("Use primaryTarget with a captured Join.") }
        guard !capture || !args.hasAny(["targets", "target"]) else { throw MCPFailure("Choose captureTargets or explicit stock.") }
        let targets = capture ? [] : try extrusionTargets(args, mode: mode, in: part)
        var inputs: [FeatureInput] = [.profile(sketch)] + targets.map(FeatureInput.target)
        let extent: ExtrudeParameters.Extent, distance: Double, endOffset: Double?, requiresEndFaceCoverage: Bool
        if !args.has("termination") {
            extent = .distance; distance = try args.required("distance"); endOffset = nil; requiresEndFaceCoverage = false
        } else {
            guard !args.hasAny(["distance", "distanceFormula"]) else { throw MCPFailure("Choose either a fixed depth or a termination.") }
            let termination = try args.sub("termination")
            extent = try termination.required("type"); distance = 1  // Native feature records retain a positive fallback depth for non-distance extents.
            endOffset = try termination.optional("endOffset"); requiresEndFaceCoverage = try termination.optional("requiresEndFaceCoverage") ?? false
            if extent == .toFace { try inputs.append(planarFace(termination.sub("face"), in: part).input) }
            else if termination.hasAny(["face", "requiresEndFaceCoverage"]) || endOffset != nil {
                throw MCPFailure("An end face, end offset, and face coverage require To Face.")
            }
        }
        let wall = try thinWall(args, sketch: sketch, in: part)
        let parameters = try ExtrudeParameters(distance: distance, direction: args.optional("direction") ?? .normal,
                                               mode: mode, extent: extent, pattern: cutPattern(args),
                                               thinWallThickness: wall.thickness, startOffset: args.optional("startOffset"),
                                               reverseDistance: args.optional("reverseDepth"), profileCurveIDs: args.optional("profileCurves"),
                                               draftAngle: args.optionalRadians("draftAngle"), endOffset: endOffset, multipleTargets: targets.count > 1,
                                               profileRegion: args.optional("profileRegion"), requiresEndFaceCoverage: requiresEndFaceCoverage,
                                               thinWallPlacement: wall.placement, thinWallAnchor: wall.anchor)
        let expressions = try distanceExpression(args, in: part) + dimensionExpressions(args, parameters: .extrude(parameters), fields: Self.extrusionFields)
        return try Feature(.extrude(parameters), inputs: inputs, name: args.optional("name"),
                           expressions: expressions, componentID: part.package.manifest.componentOwner(ofFeature: sketch))
    }

    func extrusionTargets(_ args: Arguments, mode: ExtrudeParameters.Mode, in part: PartEvaluation) throws -> [BodyVersion] {
        let single: CADID? = try args.optional("target")
        let scoped: [CADID]? = try args.optional("targets")
        if mode == .newBody {
            guard single == nil, scoped == nil else { throw MCPFailure("New Body does not take target bodies.") }
            return []
        }
        if let scoped {
            guard single == nil, ExtrudeParameters.multipleTargetCount.contains(scoped.count),
                  Set(scoped).count == scoped.count else {
                throw MCPFailure("Choose one target or an ordered list of 2 to 64 distinct targets.")
            }
            return try scoped.map { try activeBody($0, in: part, authored: true).version }
        }
        return [try activeBody(args, "target", in: part, authored: true).version]
    }

    func point2(_ args: Arguments, _ name: String) throws -> Point2 {
        let values: [Double] = try args.required(name)
        guard values.count == 2, values.allSatisfy(\.isFinite) else {
            throw MCPFailure("Enter two finite coordinates for \(name).")
        }
        return Point2(values[0], values[1])
    }

    func cutPattern(_ args: Arguments) throws -> CutPattern? {
        try patternLayout(args, forBodies: false)?.pattern
    }

    func patternLayout(_ args: Arguments, forBodies: Bool) throws -> (pattern: CutPattern, axialStep: Double?)? {
        guard args.has("pattern") else { return nil }
        let pattern = try args.sub("pattern")
        switch try pattern.required("type") as String {
        case "rectangular":
            try pattern.requireKeys(["type", "columns", "rows", "columnSpacing", "rowSpacing", "angleDegrees"],
                                    "A rectangular pattern uses rows, columns, their spacings and an optional angleDegrees.")
            let grid = try RectangularCutPattern(columns: pattern.required("columns"), rows: pattern.required("rows"),
                                                 columnSpacing: pattern.optional("columnSpacing") ?? 0,
                                                 rowSpacing: pattern.optional("rowSpacing") ?? 0,
                                                 angle: pattern.optionalRadians("angleDegrees") ?? 0)
            return (.rectangular(grid), nil)
        case "circular":
            try pattern.requireKeys(["type", "count", "center", "sweepDegrees"],
                                    "A circular pattern uses a count, center, and sweep angle.")
            return (.circular(try .init(count: pattern.required("count"), center: point2(pattern, "center"),
                                        sweep: pattern.radians("sweepDegrees"))), nil)
        case "helical" where forBodies:
            try pattern.requireKeys(["type", "count", "center", "angleStepDegrees", "axialStep"],
                                    "A helical body pattern uses a count, center, angleStepDegrees and axialStep.")
            return (.circular(try .init(count: pattern.required("count"), center: point2(pattern, "center"),
                                        sweep: pattern.radians("angleStepDegrees"))), try pattern.required("axialStep"))
        default:
            throw MCPFailure(forBodies ? "Choose a rectangular, circular or helical body pattern." : "Choose a rectangular or circular pattern.")
        }
    }

    private func distanceExpression(_ args: Arguments, in part: PartEvaluation) throws -> [FeatureExpression] {
        try (args.optional("distanceFormula") as String?).map {
            [.init(field: .amount, formula: try ParameterFormula($0, unit: part.package.manifest.displayLengthUnit, locale: Self.posixLocale))]
        } ?? []
    }

    private func pocket(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService) async throws -> NativeEdit {
        let sketchID: CADID = try args.required("sketch"), target = try activeBody(args, "target", in: part, authored: true)
        guard let sketch = part.package.manifest.features.first(where: { $0.id == sketchID }),
              case .sketch(let parameters) = sketch.parameters, parameters.planeOffset == 0,
              sketch.sketchPlaneInputs.count == 1, case .face(let support, let key)? = sketch.sketchPlaneInputs.first, support.bodyId == target.id,
              let evaluated = part.sketches[sketchID], let reference = persistentPlanarReference(key, on: target.scene.mesh) else {
            throw MCPFailure("Choose a finished sketch attached to a current planar face of the target body.")
        }
        let throughAll: Bool = try args.optional("throughAll") ?? false, distance: Double
        if throughAll {
            guard !args.hasAny(["distance", "distanceFormula"]) else { throw MCPFailure("Choose either a fixed depth or Through All.") }
            distance = 1
        } else { distance = try args.required("distance") }
        let plane = try await geometry.plane(ofFace: reference, on: target.scene.solid)
        let alignment = simd_dot(plane.normal, evaluated.frame.normal), separation = abs(simd_dot(plane.normal, evaluated.frame.origin - plane.origin))
        guard abs(alignment) > 1 - 1e-8, separation <= SketchSolver.linearTolerance else {
            throw MCPFailure("The target face has moved away from the sketch plane. Edit or repair the sketch support.")
        }
        let cut = try ExtrudeParameters(distance: distance, direction: alignment > 0 ? .reverse : .normal, mode: .cut,
                                        extent: throughAll ? .throughAll : .distance, profileCurveIDs: args.optional("profileCurves"), profileRegion: args.optional("profileRegion"))
        let feature = try Feature(.extrude(cut), inputs: [.profile(sketchID), .target(target.version)],
                                  name: args.optional("name") ?? "Pocket", expressions: distanceExpression(args, in: part))
        return nativeAppend(feature, in: part) { result in
            let version = BodyVersion(target.id, feature.id)
            guard result.active[target.id] == version, let proof = result.versions[version]?.scene.properties,
                  proof.solidCount == 1, proof.volume.isFinite, proof.volume > 0, proof.volume < target.scene.properties.volume else {
                throw MCPFailure("The pocket must remove material and leave one valid target solid.")
            }
        }
    }

    private func extrusionDepth(_ args: Arguments, in part: PartEvaluation) throws -> NativeEdit {
        var package = part.package; let id: CADID = try args.required("featureID")
        guard let index = package.manifest.features.firstIndex(where: { $0.id == id }),
              case .extrude(var parameters) = package.manifest.features[index].parameters else { throw MCPFailure("Choose an existing extrusion or pocket.") }
        var feature = package.manifest.features[index]
        if parameters.extent == .toFace { feature.inputs.removeLast() }
        parameters.extent = .distance; parameters.distance = try args.required("distance")
        parameters.endOffset = nil; parameters.requiresEndFaceCoverage = false
        feature.parameters = .extrude(parameters)
        feature.expressions.removeAll { $0.field == .amount || $0.field == .endOffset }
        try feature.expressions.append(contentsOf: distanceExpression(args, in: part))
        package.manifest.features[index] = feature
        return .replacing(id, in: package)
    }

    private func nativeMetadataEdit(_ name: String, args: Arguments, in part: PartEvaluation) throws -> NativeEdit {
        var package = part.package, featureID: CADID?, bodyID: CADID?
        switch name {
        case "maccad_set_parameters": package.manifest.setParameters(try args.required("parameters"))
        case "maccad_set_body":
            let body = try activeBody(args, in: part); bodyID = body.id
            guard let index = package.manifest.bodies.firstIndex(where: { $0.id == body.id }) else { throw MCPFailure("Unknown body.") }
            var record = package.manifest.bodies[index]
            let clearProcurement: Bool = try args.optional("clearProcurement") ?? false
            if let info: PartProcurement = try args.optional("procurement") {
                guard !clearProcurement else { throw MCPFailure("Choose procurement or clearProcurement.") }
                record.procurement = info
            } else if clearProcurement { record.procurement = nil }
            let clearDensity: Bool = try args.optional("clearDensity") ?? false
            if let density: Double = try args.optional("densityKgM3") {
                guard !clearDensity else { throw MCPFailure("Choose exactly one of densityKgM3 or clearDensity.") }
                try BodyRecord.validateDensity(density); record.densityKgM3 = density
            } else if clearDensity { record.densityKgM3 = nil }
            let additional: [CADID] = try args.optional("additionalBodies") ?? [], ids = Set(additional)
            guard additional.count <= 255, ids.count == additional.count, !ids.contains(body.id),
                  ids.allSatisfy({ part.active[$0] != nil }) else {
                throw MCPFailure("Use up to 255 distinct additional active bodies, excluding the first body.")
            }
            let choices = ["appearance", "customFinish", "copyAppearanceFrom"].filter(args.has)
            guard choices.count == 1 || (choices.isEmpty && additional.isEmpty) else {
                throw MCPFailure("Choose one finish using appearance, customFinish or copyAppearanceFrom.")
            }
            let appearance: BodyAppearancePreset
            if let source: CADID = try args.optional("copyAppearanceFrom") {
                guard part.active[source] != nil, let origin = package.manifest.bodies.first(where: { $0.id == source }) else {
                    throw MCPFailure("Choose an active body to copy its finish.")
                }
                appearance = origin.appearance
            } else if let finish: BodyFinish = try args.optional("customFinish") { appearance = .custom(finish) }
            else { appearance = try args.optional("appearance") ?? record.appearance }
            if !ids.isEmpty { for i in package.manifest.bodies.indices where ids.contains(package.manifest.bodies[i].id) { package.manifest.bodies[i].appearance = appearance } }
            if let name: String = try args.optional("name") {
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard (1...128).contains(trimmed.unicodeScalars.count) else { throw MCPFailure("Enter a body name of 1 to 128 characters.") }
                record.name = trimmed
            }
            record.visible = try args.optional("visible") ?? record.visible
            if let reference: String = try args.optional("faceReference") {
                let clear: Bool = try args.optional("clearFaceFinish") ?? false
                guard additional.isEmpty, clear == choices.isEmpty else {
                    throw MCPFailure("Choose a single face and either a finish or clearFaceFinish.")
                }
                let mesh = body.scene.mesh
                let key = mesh.preferredFaceReference(reference)
                guard !reference.isEmpty, mesh.faceOrdinal(for: key) != nil || (clear && record.faceFinishes[reference] != nil) else {
                    throw MCPFailure("Choose an existing face reference on this body.")
                }
                record.faceFinishes[clear && record.faceFinishes[reference] != nil ? reference : key] = clear ? nil : appearance
                try record.validateFaceFinishes()
            } else {
                guard !args.has("clearFaceFinish") else { throw MCPFailure("Supply the face reference to clear.") }
                record.appearance = appearance
            }
            package.manifest.bodies[index] = record
        case "maccad_set_sketch_visibility":
            let sketch: CADID = try args.required("sketch")
            guard package.manifest.features.contains(where: {
                guard $0.id == sketch, case .sketch = $0.parameters else { return false }; return true
            }) else { throw MCPFailure("Unknown sketch.") }
            featureID = sketch; package.manifest.sketchVisibility[sketch.description] = try args.required("visible")
        case "maccad_set_units": package.manifest.displayLengthUnit = try args.required("unit")
        default: throw MCPFailure("Unknown metadata edit.")
        }
        return NativeEdit(featureID: featureID, bodyID: bodyID) {
            name == "maccad_set_parameters" ? try await $0.prepareParameterEdit(package) : try await $0.prepare(package)
        }
    }

    private func editMetadata(_ name: String, args: Arguments, in doc: SceneDocument) async throws {
        let edit = try nativeMetadataEdit(name, args: args, in: doc.part)
        try await doc.evaluateMCPModel(at: args.required("revision"), prepare: edit.prepare)
    }

    typealias RecipeCheck = @MainActor (PartHistory, GeometryService) async throws -> Void

    func beginPlan(_ plan: MacCadModelingPlan, in document: SceneDocument, revision: UInt64, check: RecipeCheck? = nil) throws {
        let geometry = document.geometry
        let componentID = document.activeComponentID ?? document.part.package.manifest.components.first?.id
        try document.beginModelingPlan(plan, revision: revision, originalSteps: check == nil ? plan.originalSteps : nil) { history, progress in
            let results = try await execute(plan, in: history, geometry: geometry, componentID: componentID, progress: progress)
            try await check?(history, geometry)
            return results
        }
    }

    /// Rebuild the exact commands that would be offered to a client, without opening a document.
    func evaluateRecipe(_ plan: MacCadModelingPlan, geometry: GeometryService) async throws -> PartEvaluation {
        let blank = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let (candidate, _) = try await blank.prepareModelingPlan { history in
            try await execute(plan, in: history, geometry: geometry, componentID: nil, progress: { _ in })
        }
        return candidate.result
    }

    func execute(_ plan: MacCadModelingPlan, in history: PartHistory, geometry: GeometryService, componentID: CADID?,
                         progress: (Int) -> Void) async throws -> [Object] {
        var results: [Object] = []
        var aliases: [String: Int] = [:]
        var modeledEdits = 0, toleranceCorners = 0
        // A compact JSON array costs two brackets and one comma per additional
        // element. Count each completed step once, even for long query plans.
        var resultBytes = 2
        for (index, step) in plan.steps.enumerated() {
            try Task.checkCancellation()
            do {
                let arguments = try plan.resolvedArguments(for: step, results: results, aliases: aliases)
                guard let tool = Self.toolsByName[step.command.rawValue],
                      tool.accepts(arguments, excluding: MacCadModelingPlan.planOwnedArguments) else {
                    throw MCPFailure("The arguments do not match the command's schema.")
                }
                let part: PartEvaluation, anchor: CADID?
                var values = arguments
                if let raw = try plan.resolvedAnchor(for: step, results: results, aliases: aliases) {
                    let id: CADID = try Arguments(values: ["beforeFeatureID": raw]).required("beforeFeatureID")
                    guard let prefix = history.current.historyPrefix(before: id) else {
                        throw MCPFailure("The insertion point is unavailable in the current history.")
                    }
                    if step.command == .getTopology {
                        guard values["space"] == nil || values["space"] as? String == "authored" else {
                            throw MCPFailure("Use authored coordinates when inspecting earlier stock.")
                        }
                        values["space"] = "authored"
                    }
                    part = prefix
                    anchor = id
                } else {
                    part = history.current
                    anchor = nil
                }
                let args = Arguments(values: values)
                if !tool.readOnly, !history.current.active.isEmpty {
                    modeledEdits += 1
                    guard modeledEdits <= MacCadModelingPlan.maximumModeledEdits else {
                        throw MCPFailure("A plan can make at most 16 edits while solids are present.")
                    }
                }
                var sketchValidation: SketchValidation?
                var edit: NativeEdit? = nil
                var result: Object = [:]
                func define(_ feature: Feature) throws -> NativeEdit {
                    guard args.values["replace"] != nil else { return nativeAppend(feature, in: part) }
                    var package = part.package
                    guard let index = package.manifest.features.firstIndex(where: { $0.id == feature.id }),
                          package.manifest.features[index] != feature else {
                        throw MCPFailure("Choose a saved feature and change its definition.")
                    }
                    package.manifest.features[index] = feature
                    return .replacing(feature.id, in: package)
                }
                switch step.command {
                case .mergeSnapshot:
                    guard plan.steps.count == 1 else { throw MCPFailure("Preview a branch merge as a separate plan.") }
                    result = try await mergeBranch(args, history: history, geometry: geometry)
                case .listComponents: result = componentList(in: part)
                case .createComponent, .renameComponent, .nestComponent, .placeComponent, .alignComponent:
                    result = try await componentStep(step.command, args: args, history: history)
                case .leadScrew:
                    let owner = try componentOwner(args, in: part, fallback: componentID)
                    edit = nativeAppend(try leadScrew(args, componentID: owner), in: part)
                case .matchingNut: edit = nativeAppend(try matchingNut(args, in: part), in: part)
                case .listScrewDrives: result = try screwDriveList(args, in: part)
                case .createScrewDrive, .editScrewDrive, .removeScrewDrive:
                    result = try await screwDriveStep(step.command, args: args, history: history)
                case .suggestJoints: result = try await suggestJoints(args, in: part, geometry: geometry)
                case .getJointEdges: result = try await jointEdges(args, in: part, geometry: geometry)
                case .listJoints: result = jointList(in: part)
                case .createJoint, .editJoint, .removeJoint:
                    result = try await jointStep(step.command, args: args, history: history, geometry: geometry)
                case .listMotions: result = motionList(in: part)
                case .motor:
                    guard args.values["action"] as? String == "save", Set(args.values.keys) == ["action", "drive"] else {
                        throw MCPFailure("A modeling plan supports motor action save with a drive definition only.")
                    }
                    let drive: MotorDrive = try args.required("drive")
                    let motion = try drive.resolve(in: part)
                    guard try history.saveMotorDrive(drive) else { throw MCPFailure("This motor drive is already saved.") }
                    result = ["durationSeconds": motion.duration, "ratios": motion.steps.map(\.ratio),
                              "replacedDrive": part.package.manifest.motorDrive != nil]
                case .setMotion:
                    let move = try Self.motionChange(args, in: part)
                    if try args.optional("stopAtContact") == true {
                        let motion = try InteractiveMotion(id: move.id, in: part, coordinate: move.coordinate)
                        let target: Double = try args.required("target")
                        let limit = try await motion.contactLimit(toward: target, in: part, using: geometry)
                        guard limit.status == .clear else {
                            throw MCPFailure("Travel \(limit.status.rawValue). Last verified boundary: \(limit.position) \(move.unit).")
                        }
                    }
                    result = move.receipt
                    edit = NativeEdit(movingBodyIDs: move.movingBodyIDs) { history in
                        try await history.prepareAssemblyConfiguration(move.configuration)
                    }
                case .checkDesign:
                    let checks = try DesignChecks(args, in: part)
                    toleranceCorners += checks.cornerCount
                    guard toleranceCorners <= 32 else { throw MCPFailure("Check at most 32 tolerance corners per plan.") }
                    result = try await checks.report(in: part, geometry: geometry, requirePass: args.optional("requirePass") ?? true) { m in
                        var package = part.package
                        package.manifest = m
                        return try await history.prepareParameterEdit(package).result
                    }
                case .checkClearances: result = try await checkClearances(args, in: part, geometry: geometry)
                case .measureSection: result = try await measureSection(args, in: part, geometry: geometry)
                case .measureGeometry: result = try await measureGeometry(args, in: part, geometry: geometry)
                case .compareFeature:
                    guard try args.optional("includeImages") != true else { throw MCPFailure("Request comparison images outside the plan.") }
                    result = try await compareFeature(args, in: part).value
                case .traceDependencies: result = try await traceDependencies(args, in: part)
                case .getTopology: result = try await topology(args, in: part, geometry: geometry)
                case .hardwareCatalog: result = try hardwareCatalog(args)
                case .getDraftWalls: result = try await draftWalls(args, in: part, geometry: geometry)
                case .getThreadRims: result = try await threadRims(args, in: part, geometry: geometry)
                case .getPlanarFace: result = try await planarFaceSummary(args, in: part, geometry: geometry)
                case .getSketch: result = try await inspectSketch(args, in: part)
                case .getSketchRegions: result = try await sketchRegions(args, in: part)
                case .createSketch: edit = nativeAppend(try sketch(args, in: part), in: part)
                case .createFaceSketch: edit = try await nativeAppend(faceSketch(args, in: part, geometry: geometry), in: part)
                case .createSketchGeometry:
                    let sketch = try await sketchGeometry(args, in: part, geometry: geometry, componentID: componentID)
                    edit = nativeAppend(sketch.feature, in: part)
                    if !sketch.profiles.isEmpty { result["profiles"] = sketch.profiles }
                    result["entityIDs"] = sketch.entityIDs.mapValues(\.description)
                    result["constraintIDs"] = sketch.constraintIDs.mapValues(\.description)
                    result["projectedEntityIDs"] = sketch.feature.inputs.projectedEntityIDs.map(\.description)
                case .replaceVertexPlane:
                    let sketch = try await replacingVertexPlane(args, in: part, geometry: geometry)
                    edit = try nativeSketchReplacement(sketch, preserving: nil, in: part)
                case .editSketchGeometry:
                    let sketch = try await sketchEdits(args, in: part, geometry: geometry)
                    edit = try nativeSketchReplacement(sketch.feature, preserving: sketch.relationProfileBaseline, in: part)
                    result = sketch.receipt
                    sketchValidation = sketch.validation
                case .importSketchDXF: edit = try await sketchDXFImport(args, in: part, componentID: componentOwner(args, in: part, fallback: componentID))
                case .getSheetMetal:
                    result = sheetTable(try savedSheet(args, in: part), revision: part.package.manifest.revision)
                case .editSheetMetal:
                    var package = part.package
                    let id = try editSheetMetal(args, package: &package, in: part)
                    edit = .replacing(id, in: package)
                case .sheetMetal:
                    let (row, sheet) = try sheetMetal(args, in: part)
                    edit = nativeAppend(row, in: part)
                    result = sheetDimensions(sheet)
                case .editLoft: edit = try editLoft(args, in: part)
                case .loft: edit = nativeAppend(try loft(args, in: part), in: part)
                case .editShell: edit = try editShell(args, in: part)
                case .shell: edit = nativeAppend(try shell(args, in: part), in: part)
                case .extrude:
                    var feature = try extrusion(args, in: part)
                    if try args.optional("captureTargets") == true {
                        feature = try await capturingTargets(for: feature, primary: args.optional("primaryTarget"), in: part, geometry: geometry)
                    }
                    edit = nativeAppend(feature, in: part)
                case .captureTargets:
                    let id: CADID = try args.required("featureID")
                    var package = part.package
                    guard let index = package.manifest.features.firstIndex(where: { $0.id == id }) else {
                        throw MCPFailure("Choose a saved feature from this document.")
                    }
                    let original = package.manifest.features[index]
                    let updated = try await capturingTargets(for: original, primary: args.optional("primaryTarget"), in: part, geometry: geometry)
                    guard updated.inputs != original.inputs else { throw MCPFailure("The saved targets already match the intersecting stock.") }
                    package.manifest.features[index] = updated
                    edit = .replacing(id, in: package)
                case .revolve: edit = try await nativeAppend(revolve(args, in: part, geometry: geometry), in: part)
                case .hole: edit = try await nativeAppend(hole(args, in: part, geometry: geometry), in: part)
                case .boolean: edit = nativeAppend(try booleanFeature(args, in: part), in: part)
                case .splitBody: edit = nativeAppend(try splitBody(args, in: part), in: part)
                case .moveBodies: result = try await moveBodies(args, history: history)
                case .makeIndependent:
                    let id: CADID = try args.required("featureID")
                    let candidate = try await history.prepareIndependentInstance(id)
                    let before = part.package.manifest, after = candidate.result.package.manifest
                    let oldIDs = Set(before.features.map(\.id)), oldNames = Set((before.parameters ?? []).map(\.name))
                    result["copiedFeatureIDs"] = after.features.filter { !oldIDs.contains($0.id) }.map { $0.id.description }
                    result["copiedParameters"] = (after.parameters ?? []).map(\.name).filter { !oldNames.contains($0) }
                    edit = NativeEdit(featureID: id, selection: id) { _ in candidate }
                case .sweep: edit = try define(sweepFeature(args, in: part))
                case .draftFaces: edit = try await define(draftFaces(args, in: part, geometry: geometry))
                case .alignBody: edit = try define(alignBody(args, in: part))
                case .bodyMirror: edit = try define(bodyMirror(args, in: part))
                case .pathPattern: edit = try define(pathPattern(args, in: part))
                case .pointPattern: edit = try define(pointPattern(args, in: part))
                case .linkedInstance: edit = try define(bodyPlacement(.linked, args, in: part))
                case .moveBody: edit = try define(bodyPlacement(.move, args, in: part))
                case .scaleBody: edit = try define(bodyPlacement(.scale, args, in: part))
                case .fastener: edit = try define(fastener(args, in: part, componentID: componentID))
                case .spurGear: edit = try define(spurGear(args, in: part, componentID: componentID))
                case .gearRack: edit = try define(gearRack(args, in: part, componentID: componentID))
                case .helicalCoil: edit = try define(helicalCoil(args, in: part, componentID: componentID))
                case .thread: edit = try define(threadFeature(args, in: part))
                case .fittedPart: edit = try define(fittedPart(args, in: part))
                case .repeatFeature: edit = try define(featureRepeat(args, in: part))
                case .bodyPattern: edit = try await nativeAppend(bodyPattern(args, in: part, geometry: geometry), in: part)
                case .editBodyPattern:
                    let (package, id) = try replacingBodyPattern(args, in: part)
                    edit = .replacing(id, in: package)
                case .fillet: edit = try await nativeAppend(fillet(args, in: part, geometry: geometry), in: part)
                case .chamfer: edit = nativeAppend(try chamfer(args, in: part), in: part)
                case .pocket: edit = try await pocket(args, in: part, geometry: geometry)
                case .setExtrusionDepth: edit = try extrusionDepth(args, in: part)
                case .editFeature: edit = try nativeFeatureEdit(args, in: part)
                case .insertLibraryPart:
                    result = try await insertLibraryPart(args, history: history, componentID: componentID)
                case .listConfigurations: result = configurationList(in: part.package.manifest)
                case .compareConfigurations:
                    let comparison = try await history.compareConfigurations(args.required("configurationIDs"))
                    result = comparisonSummary(comparison, revision: part.package.manifest.revision)
                case .setConfigurationRules, .captureConfiguration, .editConfiguration, .removeConfiguration, .previewConfiguration:
                    result = try await configurationStep(step.command, args: args, history: history)
                case .listParameters: result = try listParameters(in: part.package.manifest)
                case .editParameter: result = try await editParameter(args, history: history)
                case .setParameters, .setBody, .setSketchVisibility, .setUnits:
                    edit = try nativeMetadataEdit(step.command.rawValue, args: args, in: part)
                }
                if let edit {
                    let candidate: PartHistory.Candidate
                    if let anchor {
                        guard let feature = edit.appended else { throw MCPFailure("Choose a new feature to insert.") }
                        candidate = try await history.prepareInsertion(feature, before: anchor, continuingBody: step.continueBodyHistory)
                        if let verify = edit.verifyAppend {
                            guard let inserted = candidate.result.historyPrefix(before: anchor) else {
                                throw MCPFailure("The inserted body is unavailable for verification.")
                            }
                            try verify(inserted)
                        }
                        result["continuedFeatureID"] = candidate.insertionContinuation?.description
                        result["continueBodyHistory"] = step.continueBodyHistory
                    } else {
                        candidate = try await edit.prepare(history)
                    }
                    try Task.checkCancellation()
                    if let sketchValidation, let sketchID = edit.featureID {
                        switch sketchValidation {
                        case .pasted(let created):
                            guard let solved = candidate.result.sketches[sketchID]?.solution.sketch else {
                                throw MCPFailure("The sketch with copied geometry could not be solved.")
                            }
                            try await Self.runDetached { try solved.validatePastedCurves(created) }
                        case .closingEdge(let edge):
                            result["closingEdge"] = try await verifiedClosingEdge(edge, sketchID: sketchID,
                                before: part, after: candidate.result, geometry: geometry)
                        case .resize(let resize):
                            guard let before = part.sketches[sketchID]?.solution.sketch,
                                  let after = candidate.result.sketches[sketchID]?.solution.sketch else {
                                throw MCPFailure("The resized sketch could not be solved.")
                            }
                            try await Self.runDetached { try resize.validate(before: before, after: after) }
                            try SceneDocument.validateSketchBodies(before: part, after: candidate.result,
                                rebuilt: candidate.result.assembledBodies, action: "rectangle resize")
                        }
                    }
                    try history.acceptModelingPlanStep(candidate)
                    result.merge(editReceipt(edit, command: step.command, in: history.current)) { _, native in native }
                    if step.command == .editSketchGeometry {
                        let before = Set(part.active.keys), after = Set(history.current.active.keys)
                        result["newBodyIDs"] = after.subtracting(before).sorted().map(\.description)
                        result["inactiveBodyIDs"] = before.subtracting(after).sorted().map(\.description)
                    }
                } else {
                    // The outer plan reports the accepted revision. This query sees its private prefix.
                    result.removeValue(forKey: "revision")
                }
                try Task.checkCancellation()
                result["beforeFeatureID"] = anchor?.description
                result["command"] = step.command.rawValue
                if let alias = step.alias { aliases[alias] = index; result["as"] = alias }
                resultBytes += try JSONSerialization.data(withJSONObject: result).count + (index == 0 ? 0 : 1)
                guard resultBytes <= MacCadModelingPlan.maximumBytes else {
                    throw MCPFailure("The plan results exceed 256 KiB. Split the plan into smaller sequences.")
                }
                results.append(result)
                progress(index + 1)
            } catch is CancellationError { throw CancellationError() }
            catch { throw MacCadModelingPlan.describe(step, at: index, error: error) }
        }
        return results
    }

    private func editReceipt(_ edit: NativeEdit, command: MacCadModelingPlan.Command, in part: PartEvaluation) -> Object {
        let editedFeature = edit.featureID.flatMap { id in part.package.manifest.features.first { $0.id == id } }
        let declaredOutputs = editedFeature?.outputs ?? []
        var ids = edit.movingBodyIDs.union(declaredOutputs.map(\.bodyId))
        if let id = edit.bodyID { ids.insert(id) }
        let outputs = ids.isEmpty ? [] : part.assembledBodies.filter { ids.contains($0.id) }
        var receipt: Object = ["bodies": outputs.map(Self.bodySummary)]
        if let editedFeature {
            let pattern: CutPattern? = switch editedFeature.parameters {
            case .extrude(let p): p.pattern
            case .revolve(let p): p.pattern
            case .hole(let p): p.pattern
            case .bodyPattern(let p): p.pattern
            case .repeatFeature(let p): p.cutPattern
            default: nil
            }
            if case .rectangular(let grid) = pattern { receipt["gridAngleDegrees"] = Self.deg(grid.angle) }
        }
        if command == .setBody, let id = edit.bodyID,
           let record = part.package.manifest.bodies.first(where: { $0.id == id }) {
            receipt["appearance"] = try? json(record.appearance)
            receipt["densityKgM3"] = record.densityKgM3.map { $0 as Any } ?? NSNull()
        }
        if [.splitBody, .bodyMirror, .bodyPattern, .editBodyPattern, .pathPattern, .pointPattern, .boolean].contains(command), let editedFeature {
            let published = Set(outputs.map(\.id))
            let live = declaredOutputs.filter { published.contains($0.bodyId) }
            if command == .splitBody {
                for output in live {
                    receipt[output.disposition == .update ? "negativeBodyID" : "positiveBodyID"] = output.bodyId.description
                }
            } else if [.bodyMirror, .bodyPattern, .editBodyPattern, .pathPattern, .pointPattern].contains(command) {
                var copies = live.filter { $0.disposition == .create }
                if case .bodyPattern(let p) = editedFeature.parameters {
                    receipt.merge(["keepOrientation": p.keepOrientation, "result": p.result.rawValue]) { _, v in v }
                    receipt["omittedPositions"] = try? json(p.orderedOmissions)
                    if let step = p.axialStep, case .circular(let c) = p.pattern {
                        receipt.merge(["angleStepDegrees": Self.deg(c.sweep), "axialStep": step, "count": c.count, "center": [c.center.x, c.center.y]]) { _, v in v }
                    }
                } else if case .pointPattern(let p) = editedFeature.parameters,
                          case .target(let seed)? = editedFeature.inputs.first, case .profile(let sketch)? = editedFeature.inputs.last {
                    receipt.merge(["sketch": sketch.description, "centers": p.centers.map(\.description),
                                   "count": p.centers.count, "result": p.result.rawValue]) { _, v in v }
                    let keyed = Dictionary(uniqueKeysWithValues: copies.map { ($0.provenanceKey, $0) })
                    copies = p.centers.dropFirst().compactMap { keyed[BodyPointPatternParameters.outputKey(source: seed.bodyId, center: $0)] }
                } else if case .pathPattern(let p) = editedFeature.parameters, case .profile(let sketch)? = editedFeature.inputs.last {
                    receipt.merge(["sketch": sketch.description, "entity": p.entity.description, "connected": !p.continuation.isEmpty,
                                   "segments": ([p.entity] + p.continuation).map(\.description), "fit": p.pitch == nil, "count": p.count,
                                   "reverse": p.reverse, "keepOrientation": p.keepOrientation, "omittedInstances": p.omittedInstances.sorted(),
                                   "result": p.result.rawValue]) { _, v in v }
                    receipt["pitchMM"] = p.pitch; receipt["endPitchMM"] = p.endPitch; receipt["travelMM"] = p.travel
                    if let draft = part.sketches[sketch]?.solution.sketch {
                        receipt["pathLengthMM"] = try? p.pathLength(in: draft)
                        receipt["closed"] = try? p.isClosed(in: draft)
                        receipt["spacingMM"] = try? p.spacing(in: draft)
                    }
                    copies.sort { $0.provenanceKey.compare($1.provenanceKey, options: .numeric) == .orderedAscending }
                }
                receipt["copyBodyIDs"] = copies.map { $0.bodyId.description }
            }
            receipt["inputVersions"] = editedFeature.inputs.compactMap { input -> Object? in
                switch input {
                case .target(let v), .tool(let v): ["bodyID": v.bodyId.description, "featureID": v.featureId.description]
                default: nil
                }
            }
        }
        if command == .shell || command == .editShell, let editedFeature,
           case .shell(let shell) = editedFeature.parameters, let inputs = try? editedFeature.validatedShellInputs() {
            receipt.merge(["method": shell.method?.rawValue ?? "enclosure", "thickness": shell.thickness,
                           "openings": inputs.openings.map { ["body": inputs.target.bodyId.description, "featureID": inputs.target.featureId.description, "reference": $0] }]) { _, v in v }
            receipt["walls"] = zip(inputs.walls, shell.wallThicknesses ?? []).map { key, thickness -> Object in
                ["face": ["body": inputs.target.bodyId.description, "featureID": inputs.target.featureId.description, "reference": key],
                 "thickness": thickness]
            }
            receipt["floorThickness"] = shell.floorThickness; receipt["outwardThickness"] = shell.outwardThickness
            if let rim = shell.rim {
                receipt["rim"] = try? json(rim)
                receipt["rimSpanMM"] = rim.span; receipt["rimExtentMM"] = rim.extent
                receipt["rimShoulderMM"] = (shell.thickness - rim.span) / 2
            }
            if let mounts = shell.mounts {
                receipt["mounts"] = try? json(mounts); receipt["bossCount"] = mounts.columns * mounts.rows
                if mounts.pilotDepth > 0 { receipt["pilotFloorRemainingMM"] = mounts.height + shell.effectiveFloorThickness - mounts.pilotDepth }
                if mounts.ribLength > 0 { receipt["ribThicknessMM"] = mounts.ribThickness(wall: shell.thickness) }
            }
        }
        if command == .loft || command == .editLoft, let editedFeature, let inputs = try? editedFeature.validatedLoftInputs() {
            receipt.merge(["sections": inputs.profiles.map(\.description), "solid": editedFeature.parameters.loftWallThickness == nil]) { _, v in v }
            receipt["guideRail"] = inputs.rail?.description; receipt["mode"] = editedFeature.parameters.loftMode?.rawValue
            receipt["wallThickness"] = editedFeature.parameters.loftWallThickness
        }
        if command == .editSheetMetal, let editedFeature, case .sheetMetal(let sheet) = editedFeature.parameters {
            var table = sheetTable(sheet, revision: part.package.manifest.revision)
            table.removeValue(forKey: "revision")
            receipt.merge(table) { current, _ in current }
        }
        if command == .repeatFeature, let feature = editedFeature, case .repeatFeature(let layout) = feature.parameters {
            receipt.merge(["count": layout.count, "mode": layout.mode.rawValue, "arrangement": layout.arrangement.rawValue]) { _, v in v }
            if layout.arrangement != .circular { receipt["spacingMM"] = layout.spacing }
            receipt["source"] = feature.repeatSourceID?.description
            receipt["changes"] = part.repeatResults[feature.id]?.map {
                ["bodyID": $0.target.bodyId.description, "copyIndices": $0.positions.sorted(), "volumeChangeMM3": $0.volumeChange] as Object
            }
        }
        if command == .fastener, let editedFeature, case .socketHeadFastener(let blank) = editedFeature.parameters {
            receipt["size"] = blank.size.rawValue; receipt["lengthMM"] = blank.length
            if let alignment = blank.seatAlignment, case .edge(let stock, let key)? = editedFeature.inputs.first {
                receipt.merge(["seat": ["body": stock.bodyId.description, "featureID": stock.featureId.description, "reference": key],
                               "gapMM": alignment.gap, "twistDegrees": Self.deg(alignment.twist), "flip": alignment.normalRelation == .same]) { _, v in v }
            }
        }
        if command == .spurGear, let editedFeature, case .spurGear(let gear) = editedFeature.parameters {
            let maxHelix = gear.wormStarts != nil ? 0 : Self.deg(SpurGearParameters.maximumHelixAngle(
                pitchDiameter: gear.pitchDiameter, faceWidth: gear.faceWidth, herringbone: gear.herringbone, apexDistance: gear.apexDistance))
            receipt.merge([
                "style": gear.isInternal ? "internal" : "external", "teeth": gear.teeth, "moduleMM": gear.module, "faceWidthMM": gear.faceWidth,
                "helixAngleDegrees": Self.deg(gear.helixAngle), "herringbone": gear.herringbone,
                "centerTwistDegrees": Self.deg(gear.centerTwist), "faceTwistDegrees": Self.deg(gear.faceTwist),
                "maximumHelixAngleDegrees": maxHelix, "pitchDiameterMM": gear.pitchDiameter, "basePitchMM": gear.basePitch,
                "pitchToothThicknessMM": gear.pitchToothThickness, "toothThinningMM": gear.toothThinning, "phaseDegrees": Self.deg(gear.phase),
                "tipDiameterMM": gear.tipDiameter, "rootDiameterMM": gear.rootDiameter, "outsideDiameterMM": gear.outsideDiameter,
                "pressureAngleDegrees": Self.deg(gear.pressureAngleRadians)
            ]) { _, v in v }
            if let mate = gear.bevelMateTeeth, let angle = gear.pitchConeAngle {
                receipt.merge(["style": "bevel", "bevelMateTeeth": mate, "pitchConeDegrees": Self.deg(angle),
                               "endScale": gear.endScale, "smallPitchDiameterMM": gear.pitchDiameter * gear.endScale]) { _, v in v }
                receipt["apexDistanceMM"] = gear.apexDistance
            }
            if let starts = gear.wormStarts {
                receipt.merge(["style": "worm", "wormStarts": starts, "leadMM": Double(starts) * .pi * gear.module]) { _, v in v }
            }
            if let rim = gear.rimThickness {
                receipt["rimThicknessMM"] = rim
            } else {
                receipt.merge(["boreDiameterMM": gear.boreDiameter, "maximumBoreDiameterMM": gear.maximumBoreDiameter,
                               "profileShift": gear.profileShift, "profileShiftMM": gear.profileShiftDistance]) { _, v in v }
                if let s = gear.spokes {
                    receipt.merge(["spokeCount": s.count, "spokeWidthMM": s.width, "windowInnerDiameterMM": s.innerDiameter,
                                   "windowOuterDiameterMM": s.outerDiameter, "windowCornerRadiusMM": s.cornerRadius,
                                   "spokeAngleDegrees": Self.deg(s.angle)]) { _, v in v }
                }
                if let hub = gear.hub {
                    receipt.merge(["hubDiameterMM": hub.diameter, "hubStartMM": hub.start, "hubEndMM": hub.end, "overallWidthMM": gear.overallWidth]) { _, v in v }
                }
                if let key = gear.keyway {
                    receipt.merge(["keywayWidthMM": key.width, "keywayDepthMM": key.depth, "keywayAngleDegrees": Self.deg(key.angle)]) { _, v in v }
                }
            }
        }
        if command == .gearRack, let editedFeature, case .gearRack(let rack) = editedFeature.parameters {
            receipt.merge([
                "teeth": rack.teeth, "moduleMM": rack.module, "faceWidthMM": rack.faceWidth, "baseThicknessMM": rack.baseThickness,
                "toothThinningMM": rack.toothThinning, "travelMM": rack.travel, "helixAngleDegrees": Self.deg(rack.helixAngle),
                "herringbone": rack.herringbone, "spanShiftMM": rack.spanShift, "circularPitchMM": rack.circularPitch,
                "basePitchMM": rack.basePitch, "pitchToothThicknessMM": rack.pitchToothThickness, "leftExtensionMM": rack.leftExtension,
                "rightExtensionMM": rack.rightExtension, "toothedLengthMM": rack.toothedLength, "lengthMM": rack.length,
                "leftEndMM": rack.leftEnd, "rightEndMM": rack.rightEnd, "overallHeightMM": rack.overallHeight,
                "pressureAngleDegrees": Self.deg(rack.pressureAngleRadians)
            ]) { _, v in v }
        }
        if command == .helicalCoil, let editedFeature, case .helicalCoil(let coil) = editedFeature.parameters {
            receipt.merge([
                "meanDiameterMM": coil.meanDiameter, "wireDiameterMM": coil.wireDiameter, "pitchMM": coil.pitch,
                "averagePitchMM": coil.averagePitch, "turns": coil.turns, "hand": coil.hand.rawValue,
                "phaseDegrees": Self.deg(coil.phase), "riseMM": coil.rise, "wireLengthMM": coil.wireLength,
                "innerDiameterMM": coil.innerDiameter, "outerDiameterMM": coil.outerDiameter, "overallHeightMM": coil.overallHeight,
                "section": coil.stripThickness != nil ? "rectangularStrip" : (coil.wallThickness == nil ? "solidWire" : "hollowTube")
            ]) { _, v in v }
            receipt["endMeanDiameterMM"] = coil.endMeanDiameter; receipt["wallThicknessMM"] = coil.wallThickness
            receipt["tubeInnerDiameterMM"] = coil.tubeInnerDiameter; receipt["endPitchMM"] = coil.endPitch
            if let thickness = coil.stripThickness { receipt["stripWidthMM"] = coil.wireDiameter; receipt["stripThicknessMM"] = thickness }
        }
        if command == .sweep, let editedFeature, case .sweep(let route) = editedFeature.parameters {
            receipt.merge(["segments": route.pathEntityIds.map(\.description), "closesAtStation": route.closesAtStation,
                           "wallPlacement": route.wallPlacement.rawValue]) { _, v in v }
            receipt["wallThickness"] = route.wallThickness; receipt["inwardThickness"] = route.inwardThickness; receipt["outwardThickness"] = route.outwardThickness
        }
        if command == .fittedPart, let editedFeature, case .fittedPart(let fit) = editedFeature.parameters {
            receipt["fit"] = ["kind": fit.kind.rawValue, "clearanceMM": fit.clearance, "thicknessMM": fit.thickness, "followsSource": fit.followsSource] as Object
        }
        if let id = editedFeature?.id {
            if command == .alignBody, let pose = part.resolvedFaceMoves[id] {
                let q = pose.rotation.vector
                receipt["translationMM"] = vector(pose.translation); receipt["rotationXYZW"] = [q.x, q.y, q.z, q.w]
            }
            if let scale = part.resolvedBodyScalePivots[id], case .bodyScale(let values) = editedFeature?.parameters {
                receipt["pivotMM"] = vector(scale); receipt["factor"] = values.factor
            } else if let move = part.resolvedAxisMoves[id] {
                receipt["pivotMM"] = vector(move.pivot)
            }
        }
        if [.extrude, .revolve, .hole, .captureTargets, .repeatFeature, .linkedInstance, .fittedPart, .thread,
            .moveBody, .scaleBody, .draftFaces, .sweep, .alignBody, .loft, .editLoft, .shell, .editShell].contains(command), let editedFeature {
            receipt["targetVersions"] = editedFeature.inputs.compactMap { input -> Object? in
                guard case .target(let v) = input else { return nil }
                return ["bodyID": v.bodyId.description, "featureID": v.featureId.description]
            }
        }
        if !declaredOutputs.isEmpty { receipt["outputIDs"] = Dictionary(uniqueKeysWithValues: declaredOutputs.map { ($0.provenanceKey, $0.bodyId.description) }) }
        if let id = edit.featureID { receipt["featureID"] = id.description }
        if let id = edit.bodyID ?? (outputs.count == 1 ? outputs.first?.id : nil) { receipt["bodyID"] = id.description }
        if let id = edit.featureID ?? edit.bodyID { receipt["id"] = id.description }
        return receipt
    }

    func planStatus(in document: SceneDocument, compact: Bool = false) -> Object {
        guard let plan = document.modelingPlan else { return ["status": "idle"] }
        var report: Object = ["planId": plan.id.uuidString.lowercased(), "status": plan.phase.rawValue, "label": plan.label,
                              "revision": plan.revision, "stepCount": plan.stepCount, "completedSteps": plan.completedSteps,
                              "message": plan.issue.map { $0 as Any } ?? NSNull()]
        if !compact {
            let candidate = plan.phase == .ready ? document.confirmation : nil
            report["results"] = plan.results
            report["bodies"] = candidate?.result.assembledBodies.map(Self.bodySummary) ?? []
        }
        return report
    }

    func requireRevision(_ args: Arguments, in doc: SceneDocument) throws {
        let revision: UInt64 = try args.required("revision")
        guard revision == doc.part.package.manifest.revision, !doc.editing, !doc.saving else {
            throw MCPFailure("Read the current revision and finish any active operation before editing.")
        }
    }

    func checkExportProblems(_ problems: [String], _ args: Arguments) throws {
        guard !problems.isEmpty else { return }
        guard args.values["revision"] != nil, try args.optional("allowPartial") == true else {
            let detail = problems.prefix(5).joined(separator: "\n")
            throw MCPFailure("The model has unresolved problems. Repair it or review the available bodies and retry with the current revision and allowPartial:true.\n\(detail)")
        }
    }

    private func exchangeSelection(_ args: Arguments, scope: SceneDocument.ExportScope) throws -> [SceneDocument.ExportScope.Body] {
        let ids: [CADID]? = try args.optional("bodies")
        let selected = ids.map { scope.selectedBodies(Set($0)) } ?? scope.visibleBodies
        guard !selected.isEmpty, ids == nil || ids?.count == selected.count else {
            throw MCPFailure("Choose one or more distinct active bodies to export.")
        }
        return selected
    }

    private func stepFilePlan(_ plan: STEPSet) -> Object {
        let files: [Object] = plan.files.map { ["file": $0.name, "bodyIDs": $0.bodies.map { $0.id.description }] }
        return ["files": files, "limitPerFile": STEPSet.maximumBodiesPerFile]
    }

    func export(_ args: Arguments, from window: DocumentWindow) async throws -> Object {
        let doc = window.sceneDocument, revision = doc.part.package.manifest.revision
        if args.has("revision") { try requireRevision(args, in: doc) }
        guard !doc.editing, !doc.saving else { throw MCPFailure("Finish the current operation before exporting.") }
        let format: String = try args.required("format")
        let suffixes: [String]
        switch format {
        case "step": suffixes = ["step", "stp"]
        case "iges": suffixes = ["igs", "iges"]
        case "stepZip": try requireRevision(args, in: doc); suffixes = ["zip"]
        case "stl", "glb", "usdz", "html": suffixes = [format]
        default: throw MCPFailure("Choose step, stepZip, iges, stl, glb, usdz or html.")
        }
        let quality: STLQuality?
        if format == "stl" { quality = try args.choice("stlQuality", as: STLQuality.self) ?? .standard }
        else { guard !args.has("stlQuality") else { throw MCPFailure("Only STL exports accept stlQuality.") }; quality = nil }
        let url = try args.path(extensions: suffixes), overwrite = try args.overwrite()
        let scope = doc.exportScope(), selected = try exchangeSelection(args, scope: scope)
        let tabletop: Bool = try args.optional("tabletop") ?? false
        guard !tabletop || format == "usdz" else { throw MCPFailure("Tabletop placement requires USDZ.") }
        let preserve: Bool = try args.optional("preserveAssembly") ?? false
        guard !args.has("preserveAssembly") || format == "step" else { throw MCPFailure("Only a single STEP accepts preserveAssembly.") }
        guard !preserve || selected.contains(where:{ !$0.stepGroups.isEmpty }) else { throw MCPFailure("Select bodies with assembly groups.") }
        let bodies = selected.map { preserve ? $0.assemblyItem : $0.item }
        try checkExportProblems(scope.problems, args)
        if format == "step", bodies.count > GeometryService.maximumVerifiedSTEPExchangeBodies {
            throw MCPFailure("A single STEP supports 2048 bodies. Use stepZip with the current revision and a .zip path.")
        }
        let plan = format == "stepZip" ? STEPSet(selected) : nil, documentID = doc.part.package.manifest.documentId
        let review = try ["glb", "usdz", "html"].contains(format) ? ReviewExport(doc, bodies: selected) : nil, geometry = doc.geometry
        try await withModelExportTicket(in: window) { ticket in
            try await STEPDestination.write(to: url, replacingExisting: overwrite, beforeReplacement: { try ticket.validate() }) { staged in
                if let plan {
                    let prepared = try await plan.prepare(using: geometry, documentID: documentID, revision: revision, problems: scope.problems)
                    try ticket.validate(); try prepared.write(to: staged)
                } else if let review { try review.write(to: staged, format: format, title: url.deletingPathExtension().lastPathComponent, tabletop:tabletop) }
                else if let quality { try await geometry.writeSTL(bodies, to: staged, quality: quality) }
                else if format == "iges" { try await geometry.verifiedIGES(bodies).bytes.write(to: staged) }
                else { try await geometry.writeVerifiedSTEPExchange(bodies, to: staged) }
            }
        }
        var receipt: Object = ["path": url.path, "bodies": bodies.count, "revision": revision]
        if tabletop { receipt["tabletop"] = true; receipt["metersPerUnit"] = 1 }
        if preserve { receipt["assemblyPaths"] = selected.map { $0.stepGroups.map(\.name) } }
        if let plan { receipt.merge(stepFilePlan(plan)) { _, value in value } }
        if !scope.problems.isEmpty { receipt["problems"] = scope.problems }
        if let quality {
            receipt.merge(["stlQuality": quality.rawValue, "linearDeflectionMM": quality.linearDeflectionMM,
                           "angularDeflectionRadians": quality.angularDeflectionRadians]) { _, v in v }
        }
        return receipt
    }

    private func exportPrint(_ args: Arguments, from doc: SceneDocument) async throws -> Object {
        try requireRevision(args, in: doc)
        guard !doc.isExporting, doc.displayPart.evaluationID == doc.part.evaluationID else {
            throw MCPFailure("Finish the current export or preview before preparing a print.")
        }
        let revision = doc.part.package.manifest.revision, evaluationID = doc.part.evaluationID, scope = doc.exportScope()
        let ids: [CADID]? = try args.optional("bodies"), selected = ids.map { scope.selectedBodies(Set($0)) } ?? scope.visibleBodies
        guard !selected.isEmpty, ids == nil || ids?.count == selected.count else {
            throw MCPFailure("Choose distinct active bodies, or omit bodies to print the visible solids.")
        }
        let bodyIDs = selected.map(\.id)
        var result: Object = ["revision": revision, "bodyIDs": bodyIDs.map(\.description)]
        if !scope.problems.isEmpty { result["problems"] = scope.problems }
        let action: String = try args.required("action")
        if action == "inspect" {
            try args.requireKeys(["document", "revision", "bodies", "action"], "Use only document, revision and optional bodies with action inspect.")
            let report = try await PrintingSTLExport.inspectShells(selected.map(\.printingBody), geometry: doc.geometry)
            try requireRevision(args, in: doc)
            guard doc.part.evaluationID == evaluationID else { throw MCPFailure("The model changed. Inspect again.") }
            let review = PrintReview(evaluationID: evaluationID, revision: revision, bodyIDs: bodyIDs, needsAcknowledgment: report.needsAcknowledgment)
            printReviews.setObject(review, forKey: doc)
            return result.merging([
                "reviewID": review.id.uuidString.lowercased(), "needsAcknowledgment": report.needsAcknowledgment,
                "findingCount": report.findingCount, "omittedChecks": report.omittedChecks,
                "sample": report.sample.map { ["first": $0.first, "second": $0.second, "finding": $0.finding.rawValue] }
            ]) { _, v in v }
        }
        let plate: PrintPlate?
        if action == "layout" || args.has("plate") {
            if action == "layout" {
                try args.requireKeys(["document", "revision", "action", "bodies", "plate"],
                                     "Use only document, revision, plate and optional bodies to preview a layout.")
            } else if try args.choice("mode", as: PrintingSTLExport.Mode.self) != .threeMF {
                throw MCPFailure("A build plate requires 3mf mode.")
            }
            let p = try args.sub("plate")
            let settings = try PrintPlate.Settings(width: p.required("width"), depth: p.required("depth"),
                height: p.required("height"), margin: p.optional("margin") ?? 5, gap: p.optional("gap") ?? 3,
                allowRotation: p.optional("allowRotation") ?? true)
            let layout = try PrintPlate(selected.map(\.printingBody), settings: settings)
            result["placements"] = layout.placements.map { part -> Object in
                ["bodyID": part.body.description, "minimumMM": [part.x, part.y, 0.0],
                 "sizeMM": [part.width, part.depth, part.height], "rotationDegrees": part.quarterTurn ? 90 : 0]
            }
            if action == "layout" { return result }
            plate = layout
        } else { plate = nil }
        guard action == "write" else { throw MCPFailure("Choose inspect, layout or write.") }
        try checkExportProblems(scope.problems, args)
        let mode = try args.choice("mode", as: PrintingSTLExport.Mode.self) ?? .perBody
        let quality = try args.choice("stlQuality", as: STLQuality.self) ?? .standard
        let url = try args.path(extensions: [mode.fileExtension(bodyCount: selected.count)])
        if plate == nil && mode.checksShells && selected.count > 1 {
            let reviewID: UUID = try args.required("reviewID")
            guard let review = printReviews.object(forKey: doc), review.id == reviewID,
                  review.revision == revision, review.evaluationID == evaluationID, review.bodyIDs == bodyIDs else {
                throw MCPFailure("Inspect this revision and body selection again before writing separate shells.")
            }
            let acknowledged: Bool = try args.optional("acknowledgeWarnings") ?? false
            guard !review.needsAcknowledgment || acknowledged else {
                throw MCPFailure("Review the shell warnings and set acknowledgeWarnings to true to continue.")
            }
        } else if args.hasAny(["reviewID", "acknowledgeWarnings"]) {
            throw MCPFailure("Shell reviews apply only to multiple bodies in assembled 3mf or separateShells mode.")
        }
        let receipt = try await doc.writePrintingSTL(selected, evaluationID: evaluationID, revision: revision,
                                                     mode: mode, quality: quality, to: url, replacingExisting: args.overwrite(), plate: plate)
        return result.merging(["path": url.path, "mode": mode.rawValue, "stlQuality": quality.rawValue,
                               "fileCount": receipt.fileCount, "triangleCount": receipt.triangleCount, "volumeMM3": receipt.volumeMM3]) { _, v in v }
    }

    private func exportSketchDXF(_ args: Arguments, from document: SceneDocument) async throws -> Object {
        let url = try args.path(extensions: ["dxf"]), revision: UInt64 = try args.required("revision")
        guard let unit = SketchDXF.Unit(rawValue: try args.required("units")) else { throw MCPFailure("Choose a supported DXF output unit.") }
        let curves = try await document.exportSketchDXF(to: url, unit: unit, sketchID: args.required("sketch"), revision: revision,
                                                        curveIDs: args.optional("profileCurves"), region: args.optional("profileRegion"), overwrite: args.overwrite())
        return ["path": url.path, "curves": curves, "revision": revision]
    }

    private func insertReusablePart(_ args: Arguments, into doc: SceneDocument) async throws -> Object {
        try requireRevision(args, in: doc)
        let revision: UInt64 = try args.required("revision"), body: CADID? = try args.optional("body")
        let bodies: [CADID]? = try args.optional("bodies"), component: CADID? = try args.optional("sourceComponent")
        let selection: NativePartInsertion.Selection
        if let component {
            guard body == nil, bodies == nil else { throw MCPFailure("Specify only one of sourceComponent, body, or bodies.") }
            selection = .component(component)
        } else if let bodies {
            let ids = Set(bodies)
            guard body == nil, !ids.isEmpty, ids.count == bodies.count else {
                throw MCPFailure("Use a nonempty list of distinct source bodies, or specify one source body separately.")
            }
            selection = .bodies(ids)
        } else { selection = body.map(NativePartInsertion.Selection.body) ?? .all }
        let preview: Bool = try args.optional("preview") ?? false
        let package = try await NativePackage.open(args.path(extensions: ["maccad"]))
        try Task.checkCancellation()
        let before = doc.part
        let result = try await doc.evaluateMCPModel(at: revision, preview: preview) {
            try await $0.prepareNativeInsertion(try await $0.prepareOpen(package), selection: selection)
        }
        return insertionSummary(before: before, result: result, includeComponents: component != nil)
            .merging(["revision": result.package.manifest.revision, "preview": preview]) { _, v in v }
    }

    func insertionSummary(before: PartEvaluation, result: PartEvaluation, includeComponents: Bool) -> Object {
        let previous = before.package.manifest, manifest = result.package.manifest
        let bodies = result.assembledBodies.filter { before.active[$0.id] == nil }
        var response: Object = ["insertedBodies": bodies.map(Self.bodySummary)]
        if includeComponents {
            let existingOwners = Set(previous.components.map(\.id))
            response["insertedComponents"] = manifest.components.filter {
                !existingOwners.contains($0.id) && $0.id != manifest.components.first?.id
            }.map { component in ["id": component.id.description, "name": component.name] }
            response["insertedSketches"] = manifest.features.dropFirst(previous.features.count).compactMap { feature -> Object? in
                guard case .sketch = feature.parameters else { return nil }
                return ["id": feature.id.description, "name": feature.name,
                        "componentId": feature.componentID.map { $0.description as Any } ?? NSNull()]
            }
        }
        return response
    }

    private func measure(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        let kind: String = try args.required("kind")
        if args.has("revision") { try requireRevision(args, in: doc) }
        if kind == "mass" { return try await measureMass(args, in: doc) }
        guard !args.hasAny(["bodyIDs", "visible", "densityKgM3", "useBodyDensities"]) else {
            throw MCPFailure("Only mass measurements accept bodyIDs, visible, densityKgM3 or useBodyDensities.")
        }
        let body = try activeBody(args, in: doc), solid = body.scene.solid, geometry = doc.geometry
        switch kind {
        case "clearance":
            let second = try activeBody(args, "otherBody", in: doc)
            guard second.id != body.id else { throw MCPFailure("Choose two different bodies.") }
            let c = try await geometry.clearance(between: solid, and: second.scene.solid, includeOverlapMesh: false)
            return ["distanceMM": c.distance, "overlapMM3": c.overlapVolume, "firstPointMM": vector(c.firstPoint), "secondPointMM": vector(c.secondPoint)]
        case "length", "area", "vertex":
            let reference: String = try args.required("reference")
            let type = kind == "length" ? "edge" : kind == "area" ? "face" : "vertex"
            guard try refs(type, of: body.scene.mesh).values.contains(reference) else { throw MCPFailure("Read the current topology for the requested subshape.") }
            let mode: GeometryService.Measurement = kind == "length" ? .length : kind == "area" ? .area : .vertex
            let (value, point) = try await geometry.measure(solid, key: reference, kind: mode)
            return kind == "vertex" ? ["positionMM": vector(point)] : [kind == "area" ? "areaMM2" : "lengthMM": value, "pointMM": vector(point)]
        default: throw MCPFailure("Unknown measurement.")
        }
    }

    private func measureSketchPoints(_ args: Arguments, in doc: SceneDocument) throws -> Object {
        guard !doc.editing, !doc.isWorking else { throw MCPFailure("Finish the current edit before measuring sketch points.") }
        func reference(_ name: String) throws -> ViewportSketchPath.Reference {
            let point = try args.sub(name)
            return try .init(profile: point.required("sketch"), entity: point.required("point"), isAxis: false)
        }
        guard let reading = try doc.sketchPointDistance(reference("first"), reference("second")), let span = reading.span else {
            throw MCPFailure("Choose two different points on visible, solved sketches.")
        }
        return ["distanceMM": reading.magnitude, "firstPointMM": vector(span.first), "secondPointMM": vector(span.second), "deltaMM": vector(span.delta)]
    }

    private func select(_ args: Arguments, in doc: SceneDocument) throws {
        guard !doc.editing else { throw MCPFailure("Finish the current command before changing selection.") }
        if let id: CADID = try args.optional("feature") {
            guard doc.part.states[id] != nil else { throw MCPFailure("Unknown feature.") }
            doc.selectFeature(id)
        } else if args.has("body") {
            let body = try activeBody(args, in: doc)
            guard let reference: String = try args.optional("reference") else { doc.selectBody(body.id); return }
            let kind: String = try args.required("kind")
            guard let pick = SceneDocument.Pick.Kind.subshapes.first(where: { $0.rawValue.lowercased() == kind }),
                  try refs(kind, of: body.scene.mesh).values.contains(reference) else {
                throw MCPFailure("Read the current topology for the requested subshape.")
            }
            doc.select(.init(kind: pick, version: body.version, key: reference), additive: try args.optional("additive") ?? false, generation: doc.viewportGeneration)
        } else { doc.select(nil, additive: false, generation: doc.viewportGeneration) }
    }

    private func orbitSummary(_ camera: Camera) -> Object { let a = camera.orbitDegrees; return ["azimuth": a.x, "elevation": a.y] }

    func orbitAngles(_ args: Arguments) throws -> SIMD2<Float>? {
        guard args.has("cameraAngles") else { return nil }
        guard !args.has("orientation") else { throw MCPFailure("Choose orientation or cameraAngles.") }
        let pair = try args.sub("cameraAngles")
        guard let angles = try Camera.orbitAngles(azimuth: pair.required("azimuth"), elevation: pair.required("elevation")) else {
            throw MCPFailure("Use azimuth from −180° to 180° and elevation from −90° to 90°.")
        }
        return angles
    }

    private func navigateBodies(_ args: Arguments, in doc: SceneDocument) throws -> Object {
        let action: String = try args.required("action"), filter = NavigatorFilter(try args.optional("query") ?? "")
        let activeOnly: Bool = try args.optional("activeComponentOnly") ?? false, byAssembly: Bool = try args.optional("byAssembly") ?? false
        guard !doc.isShowingExplodedView else { throw MCPFailure("Leave Exploded View before navigating bodies.") }
        guard !doc.editing, !doc.commandSearch else { throw MCPFailure("Finish the active operation before navigating bodies.") }
        if action == "isolate" || args.has("revision") { try requireRevision(args, in: doc) }
        let result = doc.navigatorBodies(filter: filter, activeComponentOnly: activeOnly, byAssembly: byAssembly)
        let eligible = doc.isolationCandidates(in: result.matches).ids
        switch action {
        case "search": break
        case "isolate":
            guard filter.isActive || activeOnly else { throw MCPFailure("Specify a query or limit the search to the active component.") }
            guard !eligible.isEmpty else { throw MCPFailure("No visible bodies match this search.") }
            doc.isolateBodies(eligible)
        case "restore":
            guard !filter.isActive, !activeOnly, !byAssembly else { throw MCPFailure("Restore does not take search options.") }
            doc.exitBodyIsolation()
        default: throw MCPFailure("Choose search, isolate or restore.")
        }
        return ["revision": doc.part.package.manifest.revision, "bodyIDs": result.bodies.map { $0.id.description },
                "isolatableBodyIDs": result.bodies.compactMap { eligible.contains($0.id) ? $0.id.description : nil },
                "isolated": doc.showsBodyIsolation, "visibleBodyIDs": doc.visibleGeometry.map { $0.id.description }]
    }

    private func setView(_ args: Arguments, in doc: SceneDocument) async throws {
        let orientation: String? = try args.optional("orientation"), projection: String? = try args.optional("projection"), fit: String? = try args.optional("fit")
        let split: Double? = try args.nullable("blueprintSplit")
        if let split, !(0.05...0.95).contains(split) { throw MCPFailure("The Blueprint divider must be between 0.05 and 0.95.") }
        let lighting = try args.choice("modelLighting", as: ModelLighting.self)
        let edges: Bool? = try args.optional("modelEdges")
        let detail: Bool? = try args.optional("adaptiveDetail"), lookAtSection = try args.optional("lookAtSection") ?? false, angles = try orbitAngles(args)
        guard !lookAtSection || (orientation == nil && angles == nil) else { throw MCPFailure("Choose lookAtSection, orientation or cameraAngles.") }
        var section = !args.has("section") ? doc.viewportSection : nil
        if args.has("section"), !(args.values["section"] is NSNull) {
            let part = doc.part; section = try await resolvedSection(args, in: part, geometry: doc.geometry)
            guard doc.part.evaluationID == part.evaluationID else { throw MCPFailure("The model changed. Refresh the section.") }
        }
        guard !lookAtSection || section != nil else { throw MCPFailure("Choose a section before looking at its cut.") }
        let mark: Bool? = try args.optional("markSectionCentroid"), axes: Bool? = try args.optional("markSectionAxes"), body: CADID? = try args.nullable("sectionBody")
        guard section != nil || (mark != true && axes != true && body == nil) else { throw MCPFailure("Choose a section to inspect its centroid or axes.") }
        if let body, let section {
            let evaluation = doc.part.evaluationID
            guard let target = doc.visibleGeometry.first(where: { $0.id == body }), section.intersects(target.scene.properties),
                  try await doc.geometry.section(of: target.scene.solid, origin: section.sampleOrigin(in: target.scene.properties), normal: section.normal) != nil else {
                throw MCPFailure("Choose a visible body cut by this plane.")
            }
            guard doc.part.evaluationID == evaluation, doc.visibleGeometry.contains(where: { $0.version == target.version }) else {
                throw MCPFailure("The visible model changed. Refresh the section.")
            }
        }
        let usesSection = section != nil && (args.has("section") || lookAtSection || mark == true || axes == true || body != nil)
        if (split != nil || usesSection) && !doc.canInspectViewport { throw MCPFailure("Return to the solid workspace before using Blueprint or Section.") }
        if let detail { doc.adaptiveDetail = detail }
        if let lighting { doc.modelLighting = lighting }
        if let edges { doc.modelEdges = edges }
        if let orientation = orientation.flatMap(Camera.Orientation.init(rawValue:)) { doc.orient(orientation, animated: false) }
        if let angles { doc.orient(to: angles, animated: false) }
        if let projection = projection.flatMap(Camera.Projection.init(rawValue:)) { doc.setProjection(projection, animated: false) }
        if args.has("blueprintSplit") { doc.blueprintSplit = split }
        if args.has("section") { doc.viewportSection = section }
        if args.has("sectionBody") { doc.sectionFocus = body }
        if let mark, doc.marksSectionCentroid != mark { doc.marksSectionCentroid = mark }
        if let axes, doc.marksSectionAxes != axes { doc.marksSectionAxes = axes }
        if lookAtSection, let section { doc.lookAtSection(section, animated: false) }
        if fit == "all" { doc.fit() }; if fit == "selection" { doc.fitSelection() }
    }

    private func materialLibrary(_ args: Arguments) async throws -> (Object, [Data]) {
        try args.requireKeys(["document", "action", "materialQuery", "includeImage"], "Material browsing is read-only.")
        let search: String = try args.optional("materialQuery") ?? ""
        var items = [Object](), samples = [BodyAppearancePreset]()
        for family in BodyFinishPalette.families {
            for preset in family.presets {
                guard search.isEmpty || family.id.localizedCaseInsensitiveContains(search)
                        || preset.displayName.localizedCaseInsensitiveContains(search)
                        || preset.rawValue.localizedCaseInsensitiveContains(search),
                      let material = preset.studioMaterial else { continue }
                items.append(["appearance": preset.rawValue, "family": family.id, "label": preset.displayName,
                              "metallic": material.metallic, "roughness": material.roughness,
                              "opacity": preset.studioOpacity, "canCoatFace": !preset.translucent])
                samples.append(preset)
            }
        }
        let result: Object = ["materials": items, "count": items.count]
        guard !samples.isEmpty, try args.optional("includeImage") ?? false else { return (result, []) }
        let photos = try await ViewportRenderer().materialSwatches(samples)
        let columns = min(6, samples.count), height = 162 * ((samples.count + columns - 1) / columns)
        let context = try StudySheet.makeBitmapContext(width: columns * 166, height: height)
        context.setFillColor(CGColor(gray: 0.10, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: columns * 166, height: height))
        for (i, material) in samples.enumerated() {
            guard let photo = photos[material] else { throw MCPFailure("Cannot render a material sample.") }
            let x = i % columns * 166, y = height - 162 * (1 + i / columns)
            context.draw(photo, in: CGRect(x: x + 19, y: y + 28, width: 128, height: 128))
            StudySheet.withNSGraphics(context) {
                StudySheet.drawLabel(material.displayName, in: CGRect(x: x, y: y + 4, width: 166, height: 20),
                                     size: 12, color: .white, alignment: .center)
            }
        }
        return (result, [try StudySheet.encodePNG(context)])
    }

    private func studio(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        let action: String = try args.required("action")
        if action != "show" { try args.requireKeys(["document", "action"], "Use show to set Photo Studio options.") }
        switch action {
        case "status": break
        case "present", "nextSlide", "previousSlide", "endPresentation": try await StudioPresentation.perform(action, in: doc)
        case "model": if doc.showsStudio { doc.toggleStudio() }
        case "show":
            guard doc.canSwitchStudio else { throw MCPFailure("Finish the current operation and show a solid to open Photo Studio.") }
            let preset = try args.choice("preset", as: StudioSettings.Preset.self)
            let projection = try args.choice("projection", as: Camera.Projection.self)
            let orientation = try args.choice("orientation", as: Camera.Orientation.self), angles = try orbitAngles(args)
            var settings = preset.map { doc.studioSettings.applying($0) } ?? doc.studioSettings
            if try args.optional("removeDecal") ?? false {
                guard !args.has("decal") else { throw MCPFailure("Choose either decal or removeDecal.") }
                settings.decal = nil
            }
            if args.has("decal") {
                let input = try args.sub("decal")
                if input.has("path") {
                    settings.decal = try StudioDecal.load(input.path(extensions: ["png"]), body: input.required("body"),
                        reference: input.required("reference"), widthMM: input.required("widthMM"))
                } else if input.hasAny(["body", "reference"]) {
                    throw MCPFailure("Supply a PNG path and widthMM to place the decal on a different face.")
                }
                guard var mark = settings.decal, let body = doc.visibleGeometry.first(where: { $0.id == mark.body }) else {
                    throw MCPFailure("Supply a PNG path, visible body, planar reference and widthMM.")
                }
                mark.widthMM = try input.optional("widthMM") ?? mark.widthMM; mark.angle = try input.optional("angle") ?? mark.angle
                mark.finish = try input.choice("finish", as: StudioDecal.Finish.self) ?? mark.finish
                mark.opacity = try input.optional("opacity") ?? mark.opacity
                mark.offsetX = try input.optional("offsetX") ?? mark.offsetX; mark.offsetY = try input.optional("offsetY") ?? mark.offsetY
                try mark.validate()
                guard StudioDecalPlacement(mark, mesh: body.scene.mesh) != nil else { throw MCPFailure("Select a persistent planar face on the visible body.") }
                settings.decal = mark
            }
            if let path: String = try args.optional("environmentPath") {
                try settings.importEnvironment(try Arguments(values: ["path": path]).path(extensions: ["hdr"]))
            }
            if args.has("settings") {
                let current = try json(settings.snapshot()) as? Object ?? [:]
                var overrides = try args.object("settings")
                guard overrides["decal"] == nil else { throw MCPFailure("Specify decal outside settings.") }
                guard overrides["environmentMap"] == nil else { throw MCPFailure("Choose an HDR panorama with environmentPath.") }
                let draft = overrides["draftAnalysis"] as? Bool == true, zebra = overrides["zebraStripes"] as? Bool == true
                guard !(draft && zebra) else { throw MCPFailure("Enable only one inspection at a time. Choose Draft Analysis or Zebra Stripes.") }
                if draft { overrides["zebraStripes"] = false }; if zebra { overrides["draftAnalysis"] = false }
                settings = try StudioSettings(saved: Arguments.decode(current.merging(overrides) { _, override in override }))
            }
            if settings.explodedPercent > 0 && doc.part.package.manifest.explodedView == nil {
                throw MCPFailure("Save an exploded layout before separating Studio bodies.")
            }
            if (preset == .pathTrace || settings.rayTracing) && !StudioSettings.rayTracingSupported {
                throw MCPFailure("Ray tracing requires a Metal device that supports tracing rays from render shaders.")
            }
            var framed: Camera?
            if let fill: Double = try args.optional("frameFill") {
                guard (args.values["settings"] as? Object)?["framesForHD"] as? Bool != false else {
                    throw MCPFailure("Omit framesForHD or set it to true when using frameFill.")
                }
                guard let pose = doc.studioFrame(orientation: orientation, angles: angles, projection: projection, fill: fill, settings: settings) else {
                    throw MCPFailure("Show a solid inside the section and use a frameFill from 0.50 to 0.96.")
                }
                framed = pose; settings.framesForHD = true
            }
            if !doc.showsStudio { doc.toggleStudio() }
            if settings != doc.studioSettings { doc.studioSettings = settings }
            if let framed { doc.applyStudioFrame(framed) }
            else {
                if let projection { doc.setProjection(projection, animated: false) }
                if let orientation { doc.composeStudio(orientation) }
                if let angles { doc.orient(to: angles, animated: false); doc.fit() }
            }
        default: throw MCPFailure("Choose status, show, model or a presentation action.")
        }
        let settings = doc.studioSettings, preset = StudioSettings.Preset.allCases.first { settings.applying($0) == settings }?.rawValue ?? "custom"
        var values = try json(settings.snapshot()) as? Object ?? [:]
        values.removeValue(forKey: "environmentMap")
        var mark = values.removeValue(forKey: "decal") as? Object; mark?.removeValue(forKey: "pixels")
        return ["active": doc.effectiveStudioSettings != nil, "preset": preset, "settings": values,
                "viewportSamples": doc.solidViewport?.completedSamples ?? 0,
                "hasImportedEnvironment": settings.environmentMap != nil, "decal": mark ?? [:],
                "environmentGain": settings.matchEnvironment && settings.environment == .imported ? settings.exposureGain : 1,
                "rayTracingSupported": StudioSettings.rayTracingSupported, "presentation": StudioPresentation.status(doc),
                "cameraAngles": orbitSummary(doc.camera), "orientation": doc.camera.standardOrientation?.rawValue ?? "Custom",
                "projection": doc.camera.projection.rawValue, "revision": doc.part.package.manifest.revision]
    }

    private func savedView(_ args: Arguments, in doc: SceneDocument) throws -> Object {
        let action: String = try args.required("action"), id: CADID? = try args.optional("viewID"), name: String? = try args.optional("name")
        guard (id != nil) == ["update", "rename", "recall", "delete"].contains(action),
              (name != nil) == ["save", "rename"].contains(action) else { throw MCPFailure("Check the name and viewID required for this saved view action.") }
        if action != "list" && action != "recall" { try requireRevision(args, in: doc) }
        if let id {
            guard doc.canManageSavedCameraViews, doc.part.package.manifest.savedCameraViews.contains(where: { $0.id == id }) else {
                throw MCPFailure("Finish the active operation and choose a current saved view ID.")
            }
            switch action {
            case "update": try doc.updateCameraView(id)
            case "rename": if let name { try doc.renameCameraView(id, name: name) }
            case "recall": doc.recallCameraView(id)
            case "delete": try doc.removeCameraView(id)
            default: throw MCPFailure("Unknown saved view action.")
            }
        } else if let name { try doc.saveCameraView(named: name) }
        let manifest = doc.part.package.manifest
        return try ["views": json(manifest.savedCameraViews), "revision": manifest.revision]
    }

    static func sectionPreview(_ section: ViewportSection, in doc: SceneDocument) async throws -> ViewportSectionGeometry {
        let generation = doc.viewportGeneration
        var slices: [ViewportSectionGeometry.Slice] = []
        for body in doc.visibleGeometry where section.intersects(body.scene.properties) {
            try Task.checkCancellation()
            if let cut = try await doc.geometry.section(of: body.scene.solid, origin: section.sampleOrigin(in: body.scene.properties), normal: section.normal) {
                slices.append(.init(body: body.version, surface: cut))
            }
        }
        guard generation == doc.viewportGeneration, section == doc.viewportSection else { throw MCPFailure("The model or section changed. Request a new PNG.") }
        return ViewportSectionGeometry(surfaces: slices)
    }

    // Headless sessions skip SwiftUI in both Debug and Release.
    // Attach the Metal viewport on demand for the normal PNG exporter.
    func prepareBackgroundViewport(in controller: DocumentWindow) async throws {
        guard let window = controller.window else { throw MCPFailure("The document window is closed.") }
        let doc = controller.sceneDocument, viewport = try doc.solidViewport ?? DrawableViewport(document: doc)
        if window.contentView !== viewport, viewport.window == nil {
            window.contentView = viewport
            viewport.drawableSize = viewport.bounds.size
        }
        let generation = doc.viewportGeneration
        let section = doc.isShowingExplodedView || doc.showsStudioExplosion || doc.visibleGeometry.isEmpty ? nil : doc.viewportSection
        let geometry: ViewportSectionGeometry?
        if let section { geometry = try await Self.sectionPreview(section, in: doc) }
        else { geometry = nil }
        guard generation == doc.viewportGeneration else { throw MCPFailure("The model changed. Request a new PNG.") }
        viewport.update(increasedContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast, light: WorkspaceTheme.systemIsLight,
                        blueprintSplit: doc.effectiveStudioSettings == nil ? doc.blueprintSplit : nil,
                        section: section, sectionGeometry: geometry,
                        focusedSectionBody: geometry?.surfaces.first { $0.body.bodyId == doc.sectionFocus }?.body)
    }

    private func exportImage(_ args: Arguments, from doc: SceneDocument) async throws -> Object {
        let url = try args.path(extensions: ["png"]), overwrite = try args.overwrite()
        let resolution = try args.choice("resolution", as: ViewportPNG.Resolution.self) ?? .viewport, subjectName: String = try args.required("subject")
        let subject: SceneDocument.ImageExportSubject
        switch subjectName {
        case "studio": subject = .studio
        case "viewport": subject = .viewport
        case "selectedPart": subject = .selectedPart
        case "sketch": guard !args.has("resolution") else { throw MCPFailure("Omit resolution for a native sketch PNG.") }; subject = .sketch
        default: throw MCPFailure("Choose a supported PNG subject.")
        }
        let sourceID: CADID? = try args.optional("sourceID")
        if sourceID != nil, subject != .selectedPart, subject != .sketch { throw MCPFailure("Use sourceID only with selectedPart or sketch.") }
        if sourceID != nil || args.has("revision") { try requireRevision(args, in: doc) }
        let evaluation = doc.part.evaluationID, revision = doc.part.package.manifest.revision
        let section = doc.viewportSection, split = doc.blueprintSplit, studio = doc.effectiveStudioSettings
        let marker = doc.marksSectionCentroid, axes = doc.marksSectionAxes, focus = doc.sectionFocus, camera = doc.camera, selected = doc.selectedBody
        // A preceding set_view can return before SwiftUI has published the section mesh to Metal.
        let deadline = ContinuousClock.now.advanced(by: .seconds(3)), request: SceneDocument.ImageExportRequest
        while true {
            try Task.checkCancellation()
            guard evaluation == doc.part.evaluationID, revision == doc.part.package.manifest.revision,
                  section == doc.viewportSection, split == doc.blueprintSplit, studio == doc.effectiveStudioSettings,
                  marker == doc.marksSectionCentroid, axes == doc.marksSectionAxes, focus == doc.sectionFocus,
                  camera == doc.camera, selected == doc.selectedBody else { throw MCPFailure("The model or view changed. Request a new PNG.") }
            do { request = try doc.imageExportRequest(for: subject, sourceID: sourceID); break }
            catch {
                guard subject != .sketch, doc.canExportImage(subject, sourceID: sourceID), ContinuousClock.now < deadline else { throw error }
                try await Task.sleep(for: .milliseconds(25))
            }
        }
        guard let operation = doc.exportImage(request, resolution: resolution, to: url, replacingExisting: overwrite) else {
            throw MCPFailure(doc.error ?? "Finish the current operation before exporting an image.")
        }
        await withTaskCancellationHandler { await operation.value } onCancel: { operation.cancel() }
        guard doc.exportedName == url.path else { throw MCPFailure(doc.error ?? "PNG export was canceled.") }
        var result: Object = ["path": url.path, "subject": subjectName, "revision": revision]
        result["sourceID"] = sourceID?.description
        return result
    }

    private func fitReport(_ fit: ShopShaftFit) -> Object {
        ["fit": fit.kind.rawValue, "minimumClearanceMM": fit.minimumClearance, "maximumClearanceMM": fit.maximumClearance,
         "shaft": ["minimumMM": fit.shaft.minimum, "maximumMM": fit.shaft.maximum], "bore": ["minimumMM": fit.bore.minimum, "maximumMM": fit.bore.maximum]]
    }

    private func drawing(_ args: Arguments, in window: DocumentWindow) async throws -> Object {
        let doc = window.sceneDocument, part = doc.part, bodyID: CADID = try args.required("body")
        if args.has("revision") { try requireRevision(args, in: doc) }
        guard let body = ShopDrawingSheet.drawingBody(bodyID, in: part) else { throw MCPFailure("There is no active body with ID \(bodyID). Read the current model.") }
        let action: String = try args.required("action"), specified: ShopDrawingSettings? = try args.optional("settings")
        let base = try specified ?? part.package.manifest.shopDrawings.first { $0.bodyID == bodyID } ?? ShopDrawingSettings(bodyID: bodyID)
        guard base.bodyID == bodyID else { throw MCPFailure("The layout body must match the selected body.") }
        let section = try (args.optional("useCurrentSection") ?? false) ? doc.currentDrawingSection(for: body.scene.properties) : nil
        let settings: ShopDrawingSettings = try section.map { var d = ShopDrawingLayoutDraft(layout: base); d.useSection($0); return try d.settings(for: bodyID) } ?? base
        let inspection = action == "inspectionTemplate" || action == "inspectHoles"
        guard (action == "inspectHoles") == args.has("readingsCSV") else {
            throw MCPFailure("Supply readingsCSV only for inspectHoles, as UTF-8 CSV text.")
        }
        var fixture: ShopHoleInspection.Fixture?
        if args.has("fixtureOrigin") || args.has("fixtureDirection") {
            guard action == "inspectHoles" else { throw MCPFailure("Use fixture alignment only with inspectHoles.") }
            fixture = try .init(origin: args.required("fixtureOrigin"), direction: args.required("fixtureDirection"))
        }
        if inspection { try requireRevision(args, in: doc) }
        if inspection || action == "holeTable" || (action == "saveLayout" && settings.holeTable != nil) {
            guard let layout = settings.holeTable else { throw MCPFailure("Set holeTable.view in the drawing settings.") }
            if action == "saveLayout" { try requireRevision(args, in: doc) }
            guard !doc.editing, let host = window.window else { throw MCPFailure("Finish editing before resolving hole centers.") }
            let sheet = try await ShopDrawingSheet.prepare(forBodyID: bodyID, sectionPosition: settings.sectionPosition,
                                                           sectionAxis: settings.sectionAxis, sectionReversed: settings.sectionReversed,
                                                           in: part, geometry: doc.geometry)
            guard window.window === host, !doc.editing, doc.part.package.manifest == part.package.manifest else {
                throw MCPFailure("The drawing changed. Read the current model and try again.")
            }
            let table = try ShopHoleTable(layout, sheet: sheet)
            var draft = ShopDrawingLayoutDraft(layout: settings)
            draft.holeTable = table.layout
            let pinned = try draft.settings(for: bodyID)
            if inspection {
                guard sheet.sourceIssues.isEmpty else { throw MCPFailure("Resolve the drawing’s source issues before inspection.") }
                let check = ShopHoleInspection(sheet: sheet, table: table)
                var result: Object = try ["revision": sheet.revision, "body": bodyID.description,
                                          "datum": table.datumTitle, "reservedTags": table.missing, "settings": json(pinned)]
                let inspectionReport: ShopHoleInspection.Report?
                if action == "inspectHoles" {
                    let report = try check.inspect(args.required("readingsCSV"), fixture: fixture)
                    if let alignment = report.alignment { result["alignment"] = try json(alignment) }
                    let items = report.rows
                    result["rows"] = try json(items)
                    result["within"] = items.filter { $0.outcome == .within }.count
                    result["outside"] = items.filter { $0.outcome == .outside }.count
                    result["pending"] = items.filter { $0.outcome == .pending }.count
                    inspectionReport = report
                } else {
                    inspectionReport = nil
                    result["templateCSV"] = check.template
                }
                if args.has("path") {
                    let url = try args.path(extensions: [inspectionReport == nil ? "csv" : "pdf"])
                    try await writeExport(to: url, overwrite: args.overwrite(), in: window) {
                        if let inspectionReport { return try check.pdf(inspectionReport) }
                        return Data(check.template.utf8)
                    }
                    result["path"] = url.path
                }
                return result
            }
            if action == "saveLayout" {
                try requireRevision(args, in: doc)
                guard doc.saveShopDrawing(pinned) else { throw MCPFailure(doc.error ?? "The drawing layout could not be saved.") }
                return try ["settings": json(pinned), "revision": doc.part.package.manifest.revision]
            }
            return try ["revision": part.package.manifest.revision, "body": bodyID.description,
                        "settings": json(pinned), "datum": table.datumTitle, "reservedTags": table.missing, "rows": json(table.rows),
                        "ordinateSheets": json(table.ordinateSheets(on: settings.paperSize))]
        }
        switch action {
        case "show":
            guard !Application.workspaceHidden else { throw MCPFailure("Drawing windows need interactive mode. Use export instead.") }
            guard doc.canShowShopDrawing else { throw MCPFailure("Finish the current operation before opening the drawing.") }
            doc.selectBody(bodyID); window.showShopDrawing(body: bodyID, section: section)
            return ["body": bodyID.description, "shown": true]
        case "turningSchedule":
            guard let axis = settings.turningAxis else { throw MCPFailure("Set turningAxis in the shop drawing settings.") }
            let p = body.scene.properties, schedule = try ShopTurningSchedule(axis: axis, mesh: body.scene.mesh, origin: p.minimum + (p.maximum - p.minimum) / 2)
            try schedule.validate(settings.turningTolerances, callouts: settings.rimCallouts)
            let stations: [Object] = try schedule.stations.enumerated().map { index, station in
                let rims: [Object] = try station.rims.map { rim in
                    var info: Object = ["diameterMM": rim.diameter]
                    if let ref = rim.reference {
                        info["reference"] = ref
                        if let note = settings.rimCallouts[ref] { info["callout"] = try json(note) }
                        if let t = settings.turningTolerances[ref] {
                            info.merge(["upperMM": t.upper, "lowerMM": t.lower, "minimumMM": rim.diameter - t.lower, "maximumMM": rim.diameter + t.upper]) { _, v in v }
                        }
                    }
                    return info
                }
                return ["station": index + 1, "coordinateMM": station.coordinate, "fromDatumMM": station.coordinate - schedule.datum, "diametersMM": station.diameters, "rims": rims]
            }
            return ["revision": part.package.manifest.revision, "body": bodyID.description, "turningAxis": axis.rawValue, "datumMM": schedule.datum, "stations": stations]
        case "saveLayout":
            try requireRevision(args, in: doc)
            guard doc.saveShopDrawing(settings) else { throw MCPFailure(doc.error ?? "The drawing layout could not be saved.") }
            return try ["settings": json(settings), "revision": doc.part.package.manifest.revision]
        case "export":
            guard !doc.editing else { throw MCPFailure("Finish the current operation before exporting a drawing.") }
            guard let modelWindow = window.window else { throw MCPFailure("The document window is closed.") }
            let url = try args.path(extensions: ShopDrawingExportFormat.allCases.map(\.rawValue) + ["csv"])
            let format = ShopDrawingExportFormat(rawValue: url.pathExtension.lowercased())
            let ticket = ShopDrawingExportTicket()
            let partChange = doc.$part.dropFirst().sink { _ in ticket.stop(.drawingChanged) }
            let windowClose = NotificationCenter.default.publisher(for: NSWindow.willCloseNotification, object: modelWindow).sink { _ in ticket.stop(.closed) }
            defer { partChange.cancel(); windowClose.cancel() }
            let validate: @Sendable () throws -> Void = {
                try Task.checkCancellation()
                switch ticket.reason {
                case .drawingChanged: throw MCPFailure("The part changed. Export the refreshed drawing.")
                case .closed: throw MCPFailure("The document closed before the drawing could be exported.")
                case .canceled: throw CancellationError()
                case nil: break
                }
            }
            let geometry = doc.geometry
            try await STEPDestination.write(to: url, replacingExisting: args.overwrite(), beforeReplacement: validate) { staged in
                try validate()
                let sheet = try await ShopDrawingSheet.prepare(forBodyID: bodyID, sectionPosition: settings.sectionPosition,
                                                               sectionAxis: settings.sectionAxis, sectionReversed: settings.sectionReversed,
                                                               includesHiddenEdges: settings.hiddenEdges, includesIsometricView: settings.isometricView,
                                                               in: part, geometry: geometry)
                guard let format else {
                    guard url.pathExtension.lowercased() == "csv", let layout = settings.holeTable else {
                        throw MCPFailure("Configure a hole table to export CSV.")
                    }
                    let table = try ShopHoleTable(layout, sheet: sheet)
                    guard !(await doc.editing) else { throw MCPFailure("The document changed while resolving the table.") }
                    try validate()
                    try Data(table.csv.utf8).write(to: staged)
                    return
                }
                let drawing = try await ShopDrawingPDF.renderPreview {
                    try validate()
                    return try ShopDrawingPDF.render(sheet, dimensions: settings.dimensions, centerMarks: settings.centerMarks,
                                                     boltCircles: settings.boltCircles, holeDimensionGuides: settings.holeDimensionGuides,
                                                     hiddenEdges: settings.hiddenEdges, isometricView: settings.isometricView,
                                                     turningAxis: format == .pdf ? settings.turningAxis : nil, holeTable: format == .pdf ? settings.holeTable : nil,
                                                     turningTolerances: settings.turningTolerances,
                                                     shaftDimensions: settings.shaftDimensions, rimCallouts: settings.rimCallouts,
                                                     paperSize: settings.paperSize, printScale: settings.printScale, titleBlock: settings.titleBlock,
                                                     overallTolerances: settings.overallTolerances, detailView: settings.detailView,
                                                     pocketDimensions: settings.pocketDimensions, captureVectors: format != .pdf)
                }
                try validate()
                let data = try format.encode(drawing)
                guard !(await doc.editing) else { throw MCPFailure("The document changed while the drawing was being prepared.") }
                try validate(); try data.write(to: staged)
            }
            return ["path": url.path, "revision": part.package.manifest.revision]
        default: throw MCPFailure("Unknown shop drawing action.")
        }
    }

    func json<T: Encodable>(_ value: T) throws -> Any { try Self.jsonObject(value) }
    static func jsonObject<T: Encodable>(_ value: T) throws -> Any {
        try JSONSerialization.jsonObject(with: jsonEncoder.encode(value), options: .fragmentsAllowed)
    }

    func vector(_ point: SIMD3<Double>) -> [Double] { [point.x, point.y, point.z] }

    struct Arguments {
        let values: Object

        func required<T: Decodable>(_ name: String) throws -> T {
            guard let value = values[name] else { throw MCPFailure("Missing argument \(name).") }
            do { return try Self.decode(value) }
            catch { throw MCPFailure("Invalid \(name). \(error.localizedDescription)") }
        }

        func optional<T: Decodable>(_ name: String) throws -> T? {
            values[name] == nil ? nil : try required(name)
        }

        /// Apply only the numeric overrides present in the request, in declaration order.
        func update<Settings>(_ settings: inout Settings, _ fields: (String, WritableKeyPath<Settings, Double>)...) throws {
            for (name, field) in fields where has(name) {
                settings[keyPath: field] = try required(name)
            }
        }

        func choice<T: RawRepresentable>(_ name: String, as type: T.Type) throws -> T? where T.RawValue == String {
            guard let value: String = try optional(name) else { return nil }
            guard let option = T(rawValue: value) else { throw MCPFailure("Invalid \(name).") }
            return option
        }

        func nullable<T: Decodable>(_ name: String) throws -> T? {
            values[name] is NSNull ? nil : try optional(name)
        }

        func object(_ name: String) throws -> Object {
            guard let value = values[name] as? Object else { throw MCPFailure("Expected an object for \(name).") }
            return value
        }

        func sub(_ name: String) throws -> Arguments { Arguments(values: try object(name)) }
        func has(_ name: String) -> Bool { values[name] != nil }
        func hasAny(_ names: [String]) -> Bool { names.contains { values[$0] != nil } }
        func overwrite() throws -> Bool { try optional("overwrite") ?? false }
        func requireKeys(_ allowed: Set<String>, _ message: String) throws {
            guard Set(values.keys).isSubset(of: allowed) else { throw MCPFailure(message) }
        }
        func radians(_ name: String) throws -> Double { (try required(name) as Double) * (.pi / 180) }
        func optionalRadians(_ name: String) throws -> Double? { try (optional(name) as Double?).map { $0 * (.pi / 180) } }

        func array(_ name: String) throws -> [Any] {
            guard let value = values[name] as? [Any] else { throw MCPFailure("Expected an array for \(name).") }
            return value
        }

        func path(extensions: [String]) throws -> URL {
            let path: String = try required("path")
            guard path.hasPrefix("/"), !path.contains("\0") else { throw MCPFailure("Enter an absolute local file path.") }
            let url = URL(fileURLWithPath: path).standardizedFileURL
            guard extensions.contains(url.pathExtension.lowercased()) else { throw MCPFailure("Use a file extension from \(extensions.joined(separator: ", ")).") }
            return url
        }

        @inline(__always) private static func isBool(_ n: NSNumber) -> Bool { CFGetTypeID(n) == CFBooleanGetTypeID() }
        private static func badType<T>(_ type: T.Type) -> DecodingError {
            .typeMismatch(type, .init(codingPath: [], debugDescription: "Expected \(type)."))
        }
        @inline(__always) private static func doubleValue(_ v: Any) throws -> Double {
            guard let n = v as? NSNumber, !isBool(n), n.doubleValue.isFinite else { throw badType(Double.self) }
            return n.doubleValue
        }
        @inline(__always) private static func intValue(_ v: Any) throws -> Int {
            guard let n = v as? NSNumber, !isBool(n), let i = Int(exactly: n) else { throw badType(Int.self) }
            return i
        }

        static func decode<T: Decodable>(_ value: Any) throws -> T {
            if T.self == String.self {
                guard let s = value as? T else { throw badType(T.self) }
                return s
            }
            if T.self == Double.self { return try doubleValue(value) as! T }
            if T.self == Bool.self {
                guard let n = value as? NSNumber, isBool(n) else { throw badType(T.self) }
                return n.boolValue as! T
            }
            if T.self == Int.self { return try intValue(value) as! T }
            if T.self == UInt64.self {
                guard let n = value as? NSNumber, !isBool(n), let u = UInt64(exactly: n) else { throw badType(T.self) }
                return u as! T
            }
            if T.self == Float.self { return Float(try doubleValue(value)) as! T }
            if T.self == UUID.self {
                guard let s = value as? String, let u = UUID(uuidString: s) else { throw badType(T.self) }
                return u as! T
            }
            if T.self == CADID.self {
                guard let s = value as? String else { throw badType(T.self) }
                return try CADID(validating: s) as! T
            }
            if T.self == [String].self {
                guard let list = value as? [String] else { throw badType(T.self) }
                return list as! T
            }
            if T.self == [Double].self {
                guard let list = value as? [Any] else { throw badType(T.self) }
                return try list.map(doubleValue) as! T
            }
            if T.self == [Int].self {
                guard let list = value as? [Any] else { throw badType(T.self) }
                return try list.map(intValue) as! T
            }
            if T.self == [CADID].self {
                guard let list = value as? [String] else { throw badType(T.self) }
                return try list.map(CADID.init(validating:)) as! T
            }
            if T.self == [UUID].self {
                guard let list = value as? [String] else { throw badType(T.self) }
                return try list.map { guard let u = UUID(uuidString: $0) else { throw badType(UUID.self) }; return u } as! T
            }
            if T.self == [String: String].self {
                guard let map = value as? [String: String] else { throw badType(T.self) }
                return map as! T
            }
            if T.self == [String: Double].self {
                guard let map = value as? [String: Any] else { throw badType(T.self) }
                return try map.mapValues(doubleValue) as! T
            }
            if T.self == SIMD3<Double>.self {
                guard let list = value as? [Any], list.count == 3 else { throw badType(T.self) }
                return try SIMD3(doubleValue(list[0]), doubleValue(list[1]), doubleValue(list[2])) as! T
            }
            if T.self == SIMD2<Double>.self {
                guard let list = value as? [Any], list.count == 2 else { throw badType(T.self) }
                return try SIMD2(doubleValue(list[0]), doubleValue(list[1])) as! T
            }
            if let text = value as? String { return try T(from: SingleScalarDecoder(value: .string(text))) }
            if let n = value as? NSNumber, !isBool(n) { return try T(from: SingleScalarDecoder(value: .number(n))) }
            return try MacCadMCP.jsonDecoder.decode(T.self, from: JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed))
        }
    }
}
