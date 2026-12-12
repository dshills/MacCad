import AppKit
import Combine
import MacCadCore
import MacCadPersistence
import MacCadSketch

@MainActor
struct MacCadMCP {
    typealias Object = MCPServer.Object
    typealias Tool = MCPServer.Tool
    let application: Application

    private static let string: Object = ["type": "string"]
    private static let number: Object = ["type": "number"]
    private static let integer: Object = ["type": "integer", "minimum": 0]
    private static let boolean: Object = ["type": "boolean"]
    private static let object: Object = ["type": "object"]
    private static let strings: Object = ["type": "array", "items": string]
    private static let coordinates: Object = ["type": "array", "items": number]

    private static func choice(_ values: [String]) -> Object { ["type": "string", "enum": values] }

    private static func tool(_ name: String, _ description: String, _ properties: Object = [:],
                             requiring: [String] = [], readOnly: Bool = false) -> Tool {
        Tool("maccad_\(name)", description, properties.merging(["document": string], uniquingKeysWith: { current, _ in current }),
             requiring: ["document"] + requiring, readOnly: readOnly)
    }

    static let tools: [Tool] = [
        .init("maccad_list_documents", "List live MacCad windows and their document handles.", readOnly: true),
        .init("maccad_new_document", "Create a new untitled MacCad document in a visible window."),
        .init("maccad_open_document", "Open a native .maccad package in a visible MacCad window.", ["path": string], requiring: ["path"]),
        tool("focus_document", "Bring a specific document window to the front."),
        tool("close_document", "Close a saved or unchanged document. Save edits first."),
        tool("save_document", "Save to the current location or an absolute .maccad path. Overwrite at a new location requires explicit permission.",
             ["path": string, "overwrite": boolean]),
        tool("get_model", "Read the exact native manifest, feature states, active body IDs and versions, and model revision.", readOnly: true),
        tool("get_topology", "List persistent B-rep references by kind for one active body. Use offset and limit for large parts.",
             ["body": string, "kind": choice(["face", "edge", "vertex"]), "offset": integer, "limit": integer],
             requiring: ["body", "kind"], readOnly: true),
        tool("edit_feature", "Preview or apply a native feature edit. Append, replace, suppress, restore, move, or delete. Feature objects use the native manifest format.",
             ["revision": integer, "action": choice(["append", "replace", "suppress", "restore", "move", "delete"]),
              "featureID": string, "feature": object, "index": integer, "preview": boolean,
              "allowDownstreamProblems": boolean], requiring: ["revision", "action"]),
        tool("create_sketch", "Create a dimensioned datum-plane rectangle or circle. Use edit_feature for general sketches and constraints.",
             ["revision": integer, "plane": choice(["XY", "XZ", "YZ"]), "shape": choice(["rectangle", "circle"]),
              "origin": coordinates, "width": number, "height": number, "radius": number, "offset": number, "name": string, "preview": boolean],
             requiring: ["revision", "plane", "shape"]),
        tool("extrude", "Create a fixed-depth Extrude, Join, or Cut from a finished sketch. Lengths are millimeters and draftAngle is degrees.",
             ["revision": integer, "sketch": string, "distance": number, "direction": choice(["normal", "reverse", "symmetric", "twoSides"]),
              "mode": choice(["newBody", "join", "cut"]), "target": string, "reverseDepth": number, "startOffset": number,
              "draftAngle": number, "distanceFormula": string, "name": string, "preview": boolean], requiring: ["revision", "sketch", "distance"]),
        tool("set_parameters", "Replace the document's named parameter definitions using native {name, kind, formula} records. Read the manifest before changing a subset.",
             ["revision": integer, "parameters": ["type": "array", "items": object]], requiring: ["revision", "parameters"]),
        tool("set_body", "Set a body's name, appearance, or visibility as one undoable edit.",
             ["revision": integer, "body": string, "name": string, "visible": boolean,
              "appearance": choice(["default", "plastic", "steel", "aluminum"])], requiring: ["revision", "body"]),
        tool("set_sketch_visibility", "Show or hide a finished sketch in Solid.",
             ["revision": integer, "sketch": string, "visible": boolean], requiring: ["revision", "sketch", "visible"]),
        tool("set_units", "Set the document display length unit.", ["revision": integer, "unit": choice(["mm", "cm", "m", "in"])],
             requiring: ["revision", "unit"]),
        tool("history", "Undo or redo one committed edit.", ["revision": integer, "action": choice(["undo", "redo"])],
             requiring: ["revision", "action"]),
        tool("import_step", "Import a STEP file as native editable body references. A partial import leaves the document unchanged.",
             ["revision": integer, "path": string], requiring: ["revision", "path"]),
        tool("insert_reusable_part", "Preview or insert an editable local MacCad model. Omit body to copy the full model and its assembly joints.",
             ["revision": integer, "path": string, "body": string, "preview": boolean], requiring: ["revision", "path"]),
        tool("export_model", "Export visible or specified active bodies to STEP or STL. Set overwrite explicitly to replace a file.",
             ["format": choice(["step", "stl"]), "path": string, "bodies": strings, "overwrite": boolean], requiring: ["format", "path"]),
        tool("measure", "Measure exact B-rep mass properties, edge length, face area, vertex position, or body clearance. Results use millimeters.",
             ["body": string, "kind": choice(["mass", "length", "area", "vertex", "clearance"]),
              "reference": string, "otherBody": string], requiring: ["body", "kind"], readOnly: true),
        tool("select", "Select a feature, body, or persistent subshape in the visible MacCad window.",
             ["feature": string, "body": string, "kind": choice(["face", "edge", "vertex"]), "reference": string, "additive": boolean]),
        tool("set_view", "Set the native view orientation, projection, Blueprint divider, or world-axis section, and optionally fit the view. Use null to clear the divider or section.",
             ["orientation": choice(Camera.Orientation.allCases.map(\.rawValue)),
              "projection": choice(Camera.Projection.allCases.map(\.rawValue)), "fit": choice(["all", "selection"]),
              "blueprintSplit": ["type": ["number", "null"], "minimum": 0.05, "maximum": 0.95],
              "section": ["type": ["object", "null"], "properties": ["axis": choice(["x", "y", "z"]), "offset": number, "keepPositive": boolean],
                          "required": ["axis", "offset"], "additionalProperties": false]]),
        tool("shop_drawing", "Show, save, or export a body-specific shop drawing using its native layout settings. Choose PDF, SVG, or DXF with the export path extension.",
             ["body": string, "action": choice(["show", "saveLayout", "export"]), "settings": object,
              "revision": integer, "path": string, "overwrite": boolean], requiring: ["body", "action"])
    ]

    func call(_ name: String, _ values: Object) async throws -> Object {
        let args = Arguments(values: values)
        switch name {
        case "maccad_list_documents": return ["documents": application.mcpWindows.map(summary)]
        case "maccad_new_document": return summary(try application.mcpNewWindow())
        case "maccad_open_document": return summary(try await application.mcpOpen(args.path(extensions: ["maccad"])))
        default: break
        }
        let handle: String = try args.required("document")
        guard let window = application.mcpWindows.first(where: { $0.automationID == handle }) else {
            throw MCPFailure("The document window is closed or the handle is unknown. List documents again.")
        }
        let doc = window.sceneDocument
        switch name {
        case "maccad_focus_document":
            window.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        case "maccad_close_document":
            guard window.canRequestClose, !window.needsCloseCheck, !doc.hasPendingSaveRecovery else {
                throw MCPFailure("Save the document and finish any active operation before closing.")
            }
            window.window?.close()
            return ["closed": handle]
        case "maccad_save_document":
            let url = try (values["path"] == nil ? doc.url : args.path(extensions: ["maccad"]))
            guard let url else { throw MCPFailure("An untitled document needs an absolute .maccad path.") }
            try await application.mcpSave(doc, to: url, overwrite: args.optional("overwrite") ?? false)
        case "maccad_get_model":
            let features = doc.part.package.manifest.features.map { feature -> Object in
                let state = doc.part.states[feature.id]
                return ["id": feature.id.description, "state": state?.title ?? "Unavailable",
                        "message": state?.message.map { $0 as Any } ?? NSNull()]
            }
            return try ["document": summary(window), "manifest": json(doc.part.package.manifest), "featureStates": features]
        case "maccad_get_topology": return try topology(args, of: activeBody(args, in: doc), in: doc.part)
        case "maccad_edit_feature": return try await editFeature(args, in: doc)
        case "maccad_insert_reusable_part": return try await insertReusablePart(args, into: doc)
        case "maccad_create_sketch": return try await append(sketch(args), args: args, in: doc)
        case "maccad_extrude": return try await append(extrusion(args, in: doc), args: args, in: doc)
        case "maccad_set_parameters", "maccad_set_body", "maccad_set_sketch_visibility", "maccad_set_units":
            try await editMetadata(name, args: args, in: doc)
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
            await doc.openSTEP(try args.path(extensions: ["step", "stp"])).value
            if !doc.importIssues.isEmpty {
                let reasons = doc.importIssues
                doc.resolveImport(accept: false)
                throw MCPFailure("STEP import was incomplete. " + reasons.joined(separator: " "))
            }
            guard doc.part.package.manifest.features.count > before else {
                throw MCPFailure(doc.error ?? "STEP import did not create a feature.")
            }
        case "maccad_export_model": return try await export(args, from: doc)
        case "maccad_measure": return try await measure(args, in: doc)
        case "maccad_select": try select(args, in: doc)
        case "maccad_set_view": try setView(args, in: doc)
        case "maccad_shop_drawing": return try await drawing(args, in: window)
        default: throw MCPFailure("Unknown MacCad tool.")
        }
        return summary(window)
    }

    private func summary(_ window: DocumentWindow) -> Object {
        let doc = window.sceneDocument, manifest = doc.part.package.manifest
        return ["id": window.automationID, "documentID": manifest.documentId.description, "revision": manifest.revision,
                "path": doc.url.map { $0.path as Any } ?? NSNull(), "dirty": doc.dirty, "canUndo": doc.canUndo, "canRedo": doc.canRedo,
                "bodies": doc.part.assembledBodies.map(bodySummary), "selectedFeature": doc.selectedFeature.map { $0.description as Any } ?? NSNull(),
                "selectedBody": doc.selectedBody.map { $0.description as Any } ?? NSNull()]
    }

    private func bodySummary(_ body: EvaluatedBody) -> Object {
        let p = body.scene.properties
        return ["id": body.id.description, "featureID": body.version.featureId.description, "volumeMM3": p.volume,
                "minimumMM": vector(p.minimum), "maximumMM": vector(p.maximum)]
    }

    private func activeBody(_ args: Arguments, _ key: String = "body", in doc: SceneDocument, authored: Bool = false) throws -> EvaluatedBody {
        let id: CADID = try args.required(key)
        guard let version = doc.part.active[id], let body = authored ? doc.part.versions[version] : doc.part.assembledBody(version) else {
            throw MCPFailure("There is no active body with ID \(id). Read the current model.")
        }
        return body
    }

    private func topology(_ args: Arguments, of body: EvaluatedBody, in part: PartEvaluation) throws -> Object {
        let mesh = body.scene.mesh
        let kind: String = try args.required("kind")
        let references = try refs(kind, of: mesh)
        let offset: Int = try args.optional("offset") ?? 0
        let limit: Int = try args.optional("limit") ?? 100
        guard offset >= 0, (1...500).contains(limit) else { throw MCPFailure("Use a nonnegative offset and a limit from 1 to 500.") }
        let page = references.sorted { $0.key < $1.key }.dropFirst(min(offset, references.count)).prefix(limit)
        let caps = part.shellOpenings(for: body.version)
        let items = page.map { ordinal, reference -> Object in
            var entry: Object = ["ordinal": ordinal, "reference": reference]
            if kind == "face" {
                entry["surface"] = mesh.planarFaceKeys.contains(ordinal) ? "plane" : mesh.cylindricalFaceKeys.contains(ordinal) ? "cylinder" : "other"
                if reference == caps.start { entry["extrusionCap"] = "start" }
                if reference == caps.end { entry["extrusionCap"] = "end" }
            } else if kind == "edge", let edge = mesh.edges.first(where: { $0.key == ordinal }) {
                entry["curve"] = edge.isStraight ? "line" : edge.isCircular ? "circle" : edge.isSpline ? "spline" : "other"
                if let circle = mesh.circularEdges.first(where: { $0.key == ordinal }) {
                    entry["radiusMM"] = circle.radius
                    entry["centerMM"] = vector(mesh.worldPoint(circle.center))
                }
            }
            return entry
        }
        return ["body": body.id.description, "featureID": body.version.featureId.description, "kind": kind,
                "total": references.count, "offset": offset, "items": items]
    }

    private func refs(_ kind: String, of mesh: DisplayMesh) throws -> [UInt32: String] {
        switch kind {
        case "face": mesh.faceReferences
        case "edge": mesh.edgeReferences
        case "vertex": mesh.vertexReferences
        default: throw MCPFailure("Choose face, edge, or vertex.")
        }
    }

    private func editFeature(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        let action: String = try args.required("action"), revision: UInt64 = try args.required("revision")
        var package = doc.part.package
        if action == "append" { return try await append(feature(args), args: args, in: doc) }
        let id: CADID = try args.required("featureID")
        guard let index = package.manifest.features.firstIndex(where: { $0.id == id }) else {
            throw MCPFailure("Unknown feature ID.")
        }
        let prior = package.manifest.features[index]
        let allow = try args.optional("allowDownstreamProblems") ?? false
        let preview = try args.optional("preview") ?? false
        let result: PartEvaluation
        if action == "move" {
            let destination: Int = try args.required("index")
            result = try await doc.evaluateMCPModel(at: revision, selection: id, preview: preview, allowDownstreamProblems: allow) {
                try await $0.prepareMove(id, to: destination)
            }
        } else {
            switch action {
            case "replace":
                if case .importSTEP = prior.parameters { throw MCPFailure("Use import_step to create imported geometry.") }
                package.manifest.features[index] = try feature(args, replacing: prior)
            case "suppress", "restore": package.manifest.features[index].enabled = action == "restore"
            case "delete": SceneDocument.remove(prior, from: &package)
            default: throw MCPFailure("Unknown feature edit.")
            }
            let removesResult = action == "suppress" || action == "delete"
            result = try await doc.evaluateMCPModel(at: revision, selection: action == "delete" ? nil : id,
                                                   preview: preview, allowDownstreamProblems: allow) {
                try await $0.prepare(package, editing: removesResult ? nil : id, deletingOrSuppressing: removesResult ? id : nil)
            }
        }
        return ["feature": id.description, "revision": doc.part.package.manifest.revision,
                "preview": preview, "bodies": result.assembledBodies.map(bodySummary)]
    }

    private func feature(_ args: Arguments, replacing prior: Feature? = nil) throws -> Feature {
        var payload = try args.object("feature")
        if let prior {
            let claimed = payload["id"] as? String
            guard claimed == nil || claimed == prior.id.description else { throw MCPFailure("A replacement must keep the original feature ID.") }
            payload["id"] = prior.id.description
            payload["outputs"] = try json(prior.outputs)
        }
        payload["id"] = payload["id"] ?? CADID().description
        payload["name"] = payload["name"] ?? "Feature"
        payload["enabled"] = payload["enabled"] ?? prior?.enabled ?? true
        payload["outputs"] = payload["outputs"] ?? []
        let feature: Feature = try Arguments.decode(payload)
        if case .importSTEP = feature.parameters { throw MCPFailure("Use import_step to load geometry payloads from a STEP file.") }
        return feature
    }

    private func append(_ feature: Feature, args: Arguments, in doc: SceneDocument) async throws -> Object {
        let revision: UInt64 = try args.required("revision")
        let preview = try args.optional("preview") ?? false
        var package = doc.part.package
        package.manifest.features.append(feature)
        let result = try await doc.evaluateMCPModel(at: revision, selection: feature.id, preview: preview) {
            try await $0.prepare(package, editing: feature.id)
        }
        return try ["feature": json(result.package.manifest.features.last ?? feature), "revision": doc.part.package.manifest.revision,
                    "preview": preview, "bodies": result.assembledBodies.map(bodySummary)]
    }

    private func sketch(_ args: Arguments) throws -> Feature {
        let plane: DatumPlane = try args.required("plane")
        let position: [Double] = try args.optional("origin") ?? [0, 0]
        guard position.count == 2 else { throw MCPFailure("Enter two local coordinates in origin.") }
        let point = Point2(position[0], position[1])
        var draft = SketchDraft()
        switch try args.required("shape") as String {
        case "rectangle":
            try draft.positionedRectangle(anchor: point, placement: .lowerLeft, width: args.required("width"), height: args.required("height"))
        case "circle": try draft.positionedCircle(center: point, radius: args.required("radius"))
        default: throw MCPFailure("Choose rectangle or circle.")
        }
        return try Feature(.sketch(.init(frame: SketchFrame(plane), draft: draft, planeOffset: args.optional("offset") ?? 0)),
                           inputs: [.datum(plane)], name: args.optional("name"))
    }

    private func extrusion(_ args: Arguments, in doc: SceneDocument) throws -> Feature {
        let sketch: CADID = try args.required("sketch")
        let mode: ExtrudeParameters.Mode = try args.optional("mode") ?? .newBody
        var inputs: [FeatureInput] = [.profile(sketch)]
        if mode != .newBody { inputs.append(.target(try activeBody(args, "target", in: doc).version)) }
        let angle: Double? = try args.optional("draftAngle")
        let parameters = try ExtrudeParameters(distance: args.required("distance"), direction: args.optional("direction") ?? .normal,
                                               mode: mode, startOffset: args.optional("startOffset"),
                                               reverseDistance: args.optional("reverseDepth"), draftAngle: angle.map { $0 * .pi / 180 })
        let formula: String? = try args.optional("distanceFormula")
        let expressions: [FeatureExpression] = try formula.map {
            [FeatureExpression(field: .amount, formula: try ParameterFormula($0, unit: doc.unit, locale: Locale(identifier: "en_US_POSIX")))]
        } ?? []
        return Feature(.extrude(parameters), inputs: inputs, name: try args.optional("name"), expressions: expressions)
    }

    private func editMetadata(_ name: String, args: Arguments, in doc: SceneDocument) async throws {
        let revision: UInt64 = try args.required("revision")
        var package = doc.part.package
        switch name {
        case "maccad_set_parameters": package.manifest.setParameters(try args.required("parameters"))
        case "maccad_set_body":
            let body = try activeBody(args, in: doc)
            guard let index = package.manifest.bodies.firstIndex(where: { $0.id == body.id }) else { throw MCPFailure("Unknown body.") }
            let record = package.manifest.bodies[index]
            package.manifest.bodies[index] = try BodyRecord(id: body.id, name: args.optional("name") ?? record.name,
                                                          visible: args.optional("visible") ?? record.visible,
                                                          appearance: args.optional("appearance") ?? record.appearance)
        case "maccad_set_sketch_visibility":
            let sketch: CADID = try args.required("sketch")
            guard package.manifest.features.contains(where: {
                guard $0.id == sketch, case .sketch = $0.parameters else { return false }
                return true
            }) else { throw MCPFailure("Unknown sketch.") }
            package.manifest.sketchVisibility[sketch.description] = try args.required("visible")
        case "maccad_set_units": package.manifest.displayLengthUnit = try args.required("unit")
        default: throw MCPFailure("Unknown metadata edit.")
        }
        try await doc.evaluateMCPModel(at: revision) { history in
            if name == "maccad_set_parameters" { return try await history.prepareParameterEdit(package) }
            return try await history.prepare(package)
        }
    }

    private func requireRevision(_ args: Arguments, in doc: SceneDocument) throws {
        let revision: UInt64 = try args.required("revision")
        guard revision == doc.part.package.manifest.revision, !doc.editing, !doc.saving else {
            throw MCPFailure("Read the current revision and finish any active operation before editing.")
        }
    }

    private func export(_ args: Arguments, from doc: SceneDocument) async throws -> Object {
        let format: String = try args.required("format")
        let suffixes = format == "step" ? ["step", "stp"] : ["stl"]
        guard format == "step" || format == "stl" else { throw MCPFailure("Choose step or stl.") }
        let url = try args.path(extensions: suffixes)
        let overwrite = try args.optional("overwrite") ?? false
        let ids: [CADID]? = try args.optional("bodies")
        let scope = doc.exportScope()
        let bodies = ids.map { scope.chosen(Set($0)) } ?? scope.visible
        guard !bodies.isEmpty, ids.map({ Set($0).count == bodies.count }) ?? true else {
            throw MCPFailure("Choose one or more active bodies to export.")
        }
        let geometry = doc.geometry
        try await STEPDestination.write(to: url, replacingExisting: overwrite) { staged in
            if format == "step" { try await geometry.writeVerifiedSTEPExchange(bodies, to: staged) }
            else { try await geometry.writeSTL(bodies, to: staged) }
        }
        return ["path": url.path, "bodies": bodies.count]
    }

    private func insertReusablePart(_ args: Arguments, into doc: SceneDocument) async throws -> Object {
        try requireRevision(args, in: doc)
        let revision: UInt64 = try args.required("revision")
        let body: CADID? = try args.optional("body")
        let selection = body.map(NativePartInsertion.Selection.body) ?? .all
        let preview: Bool = try args.optional("preview") ?? false
        let package = try await NativePackage.open(args.path(extensions: ["maccad"]))
        try Task.checkCancellation()
        let existing = Set(doc.part.active.keys)
        let result = try await doc.evaluateMCPModel(at: revision, preview: preview) { history in
            let source = try await history.prepareOpen(package)
            return try await history.prepareNativeInsertion(source, selection: selection)
        }
        return ["revision": result.package.manifest.revision, "preview": preview,
                "insertedBodies": result.assembledBodies.filter { !existing.contains($0.id) }.map(bodySummary)]
    }

    private func measure(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        let body = try activeBody(args, in: doc), solid = body.scene.solid, geometry = doc.geometry
        let kind: String = try args.required("kind")
        switch kind {
        case "mass":
            let p = try await geometry.massProperties(of: solid)
            return ["volumeMM3": p.volume, "surfaceAreaMM2": p.surfaceArea, "centroidMM": vector(p.centroid),
                    "inertiaDiagonalMM5": vector(p.inertiaDiagonal), "inertiaOffDiagonalMM5": vector(p.inertiaOffDiagonal)]
        case "clearance":
            let second = try activeBody(args, "otherBody", in: doc)
            guard second.id != body.id else { throw MCPFailure("Choose two different bodies.") }
            let c = try await geometry.clearance(between: solid, and: second.scene.solid)
            return ["distanceMM": c.distance, "overlapMM3": c.overlapVolume,
                    "firstPointMM": vector(c.firstPoint), "secondPointMM": vector(c.secondPoint)]
        case "length", "area", "vertex":
            let reference: String = try args.required("reference")
            let type = kind == "length" ? "edge" : kind == "area" ? "face" : "vertex"
            guard try refs(type, of: body.scene.mesh).values.contains(reference) else {
                throw MCPFailure("Read the current topology for the requested subshape.")
            }
            let mode: GeometryService.Measurement = kind == "length" ? .length : kind == "area" ? .area : .vertex
            let (value, point) = try await geometry.measure(solid, key: reference, kind: mode)
            if kind == "vertex" { return ["positionMM": vector(point)] }
            return [kind == "area" ? "areaMM2" : "lengthMM": value, "pointMM": vector(point)]
        default: throw MCPFailure("Unknown measurement.")
        }
    }

    private func select(_ args: Arguments, in doc: SceneDocument) throws {
        guard !doc.editing else { throw MCPFailure("Finish the current command before changing selection.") }
        if let id: CADID = try args.optional("feature") {
            guard doc.part.states[id] != nil else { throw MCPFailure("Unknown feature.") }
            doc.selectFeature(id)
        } else if args.values["body"] != nil {
            let body = try activeBody(args, in: doc)
            guard let reference: String = try args.optional("reference") else { doc.selectBody(body.id); return }
            let kind: String = try args.required("kind")
            guard let pick = SceneDocument.Pick.Kind.subshapes.first(where: { $0.rawValue.lowercased() == kind }),
                  try refs(kind, of: body.scene.mesh).values.contains(reference) else {
                throw MCPFailure("Read the current topology for the requested subshape.")
            }
            doc.select(.init(kind: pick, version: body.version, key: reference), additive: try args.optional("additive") ?? false,
                       generation: doc.viewportGeneration)
        } else {
            doc.select(nil, additive: false, generation: doc.viewportGeneration)
        }
    }

    private func setView(_ args: Arguments, in doc: SceneDocument) throws {
        let orientation: String? = try args.optional("orientation"), projection: String? = try args.optional("projection")
        let fit: String? = try args.optional("fit")
        let split: Double? = try args.nullable("blueprintSplit")
        if let split, !(0.05...0.95).contains(split) { throw MCPFailure("The Blueprint divider must be between 0.05 and 0.95.") }
        var section: ViewportSection?
        if args.values["section"] != nil, !(args.values["section"] is NSNull) {
            let plane = Arguments(values: try args.object("section"))
            let axis: String = try plane.required("axis")
            let offset: Double = try plane.required("offset")
            let positive = try plane.optional("keepPositive") ?? true
            guard let index = ["x", "y", "z"].firstIndex(of: axis), let direction = ViewportSection.Axis(rawValue: index),
                  abs(offset) <= SketchCoordinateSpace.worldLimit else {
                throw MCPFailure("Specify an x, y, or z section at a supported world offset.")
            }
            section = ViewportSection(axis: direction, offset: offset, keepPositive: positive)
        }
        if let orientation = orientation.flatMap(Camera.Orientation.init(rawValue:)) { doc.orient(orientation, animated: false) }
        if let projection = projection.flatMap(Camera.Projection.init(rawValue:)) { doc.setProjection(projection, animated: false) }
        if args.values["blueprintSplit"] != nil { doc.blueprintSplit = split }
        if args.values["section"] != nil { doc.viewportSection = section }
        if fit == "all" { doc.fit() }
        if fit == "selection" { doc.fitSelection() }
    }

    private func drawing(_ args: Arguments, in window: DocumentWindow) async throws -> Object {
        let doc = window.sceneDocument, body = try activeBody(args, in: doc, authored: true), part = doc.part
        let action: String = try args.required("action")
        let specified: ShopDrawingSettings? = try args.optional("settings")
        let saved = part.package.manifest.shopDrawings.first(where: { $0.bodyID == body.id })
        let settings = try specified ?? saved ?? ShopDrawingSettings(bodyID: body.id)
        guard settings.bodyID == body.id else { throw MCPFailure("The layout body must match the selected body.") }
        switch action {
        case "show":
            guard doc.canShowShopDrawing else { throw MCPFailure("Finish the current operation before opening the drawing.") }
            doc.selectBody(body.id)
            window.showShopDrawing()
            return ["body": body.id.description, "shown": true]
        case "saveLayout":
            try requireRevision(args, in: doc)
            guard doc.saveShopDrawing(settings) else { throw MCPFailure(doc.error ?? "The drawing layout could not be saved.") }
            return try ["settings": json(settings), "revision": doc.part.package.manifest.revision]
        case "export":
            guard !doc.editing else { throw MCPFailure("Finish the current operation before exporting a drawing.") }
            guard let modelWindow = window.window else { throw MCPFailure("The document window is closed.") }
            let url = try args.path(extensions: ShopDrawingExportFormat.allCases.map(\.rawValue))
            guard let format = ShopDrawingExportFormat(rawValue: url.pathExtension.lowercased()) else {
                throw MCPFailure("Choose a PDF, SVG, or DXF drawing destination.")
            }
            let overwrite = try args.optional("overwrite") ?? false
            let ticket = ShopDrawingExportTicket()
            let partChange = doc.$part.dropFirst().sink { _ in ticket.stop(.drawingChanged) }
            let windowClose = NotificationCenter.default.publisher(for: NSWindow.willCloseNotification, object: modelWindow)
                .sink { _ in ticket.stop(.closed) }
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
            try await STEPDestination.write(to: url, replacingExisting: overwrite, beforeReplacement: validate) { staged in
                try validate()
                let sheet = try await ShopDrawingSheet.prepare(for: body, sectionPosition: settings.sectionPosition,
                                                               sectionAxis: settings.sectionAxis, sectionReversed: settings.sectionReversed,
                                                               includesHiddenEdges: settings.hiddenEdges, includesIsometricView: settings.isometricView,
                                                               in: part, geometry: geometry)
                let drawing = try await ShopDrawingPDF.renderPreview {
                    try validate()
                    return try ShopDrawingPDF.render(sheet, dimensions: settings.dimensions, centerMarks: settings.centerMarks,
                                                     boltCircles: settings.boltCircles, holeDimensionGuides: settings.holeDimensionGuides,
                                                     hiddenEdges: settings.hiddenEdges, isometricView: settings.isometricView,
                                                     paperSize: settings.paperSize, printScale: settings.printScale,
                                                     titleBlock: settings.titleBlock, overallTolerances: settings.overallTolerances,
                                                     detailView: settings.detailView, pocketDimensions: settings.pocketDimensions,
                                                     captureVectors: format != .pdf)
                }
                try validate()
                let data = try format.encode(drawing)
                let isEditing = await doc.editing
                guard !isEditing else { throw MCPFailure("The document changed while the drawing was being prepared.") }
                try validate()
                try data.write(to: staged)
            }
            return ["path": url.path, "revision": part.package.manifest.revision]
        default: throw MCPFailure("Unknown shop drawing action.")
        }
    }

    private func json<T: Encodable>(_ value: T) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value), options: .fragmentsAllowed)
    }

    private func vector(_ point: SIMD3<Double>) -> [Double] { [point.x, point.y, point.z] }

    private struct Arguments {
        let values: Object

        func required<T: Decodable>(_ name: String) throws -> T {
            guard let value = values[name] else { throw MCPFailure("Missing argument \(name).") }
            do { return try Self.decode(value) }
            catch { throw MCPFailure("Invalid \(name). \(error.localizedDescription)") }
        }

        func optional<T: Decodable>(_ name: String) throws -> T? {
            guard values[name] != nil else { return nil }
            return try required(name)
        }

        func nullable<T: Decodable>(_ name: String) throws -> T? {
            if values[name] is NSNull { return nil }
            return try optional(name)
        }

        func object(_ name: String) throws -> Object {
            guard let value = values[name] as? Object else { throw MCPFailure("Expected an object for \(name).") }
            return value
        }

        func path(extensions: [String]) throws -> URL {
            let path: String = try required("path")
            guard path.hasPrefix("/"), !path.contains("\0") else { throw MCPFailure("Enter an absolute local file path.") }
            let url = URL(fileURLWithPath: path).standardizedFileURL
            guard extensions.contains(url.pathExtension.lowercased()) else { throw MCPFailure("Use a file extension from \(extensions.joined(separator: ", ")).") }
            return url
        }

        static func decode<T: Decodable>(_ value: Any) throws -> T {
            try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed))
        }
    }
}
