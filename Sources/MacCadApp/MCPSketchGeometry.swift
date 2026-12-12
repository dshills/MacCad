import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    private static let sketchEntityFields: [Curve.Kind: Set<String>] = [
        .point: ["position"], .line: ["start", "end"], .circle: ["center", "radius"],
        .arc: ["center", "radius", "startAngleDegrees", "sweepDegrees"],
        .spline: ["start", "control1", "control2", "end"]
    ]

    private static var planeVertices: Object {
        let vertex = modelingObject(["body": string, "featureID": string, "reference": string],
                                    requiring: ["body", "featureID", "reference"])
        return ["type": "array", "items": vertex, "minItems": 3, "maxItems": 3]
    }

    static var vertexPlaneTool: Tool {
        tool("replace_vertex_plane", "Preview changing a three-vertex sketch plane. Read authored vertex selectors with get_topology beforeFeatureID set to the sketch ID. Pass origin, +X and +Y side in order. Review the rebuilt model before Apply.",
             ["revision": integer, "sketch": string, "vertices": planeVertices], requiring: ["revision", "sketch", "vertices"])
    }

    private func vertexSupports(_ args: Arguments, in part: PartEvaluation, before sketchID: CADID? = nil) throws -> [FeatureInput] {
        guard let vertices = try args.array("vertices") as? [Object], vertices.count == 3 else {
            throw MCPFailure("Choose an origin, +X vertex and +Y side vertex.")
        }
        let stock = sketchID.map { part.bodies(before: $0) } ?? part.bodies
        let supports = try vertices.map { value -> FeatureInput in
            let pick = Arguments(values: value)
            let id: CADID = try pick.required("body"), producer: CADID = try pick.required("featureID")
            let key: String = try pick.required("reference")
            guard let body = stock.first(where: { $0.id == id }), body.version.featureId == producer,
                  body.scene.mesh.vertexReferences.values.contains(key) else {
                throw MCPFailure("Choose a persistent vertex from stock available at this sketch step.")
            }
            return .vertex(body.version, key)
        }
        let manifest = part.package.manifest
        let owner = sketchID.map { manifest.componentOwner(ofFeature: $0) } ?? manifest.componentOwner(of: supports[0])
        guard supports.allSatisfy({ manifest.componentOwner(of: $0) == owner }) else {
            throw MCPFailure("All three supports must belong to the sketch component.")
        }
        return supports
    }

    func replacingVertexPlane(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService) async throws -> Feature {
        let id: CADID = try args.required("sketch")
        guard var sketch = part.package.manifest.features.first(where: { $0.id == id }),
              sketch.enabled, sketch.isThreeVertexSketch, case .sketch(var parameters) = sketch.parameters else {
            throw MCPFailure("Choose an enabled three-vertex sketch.")
        }
        let supports = try vertexSupports(args, in: part, before: id)
        guard supports != sketch.sketchPlaneInputs else { throw MCPFailure("The plane already uses these ordered vertices.") }
        parameters.frame = try await PartEvaluator(geometry: geometry).vertexSketchFrame(supports: supports, in: part)
        sketch.inputs = supports + sketch.projectedEdgeInputs
        sketch.parameters = .sketch(parameters)
        return sketch
    }

    static var sketchGeometryTool: Tool {
        let point: Object = ["type": "array", "items": number, "minItems": 2, "maxItems": 2]
        let entity = modelingObject([
            "id": string, "type": choice(sketchEntityFields.keys.map(\.rawValue).sorted()), "construction": boolean,
            "position": point, "start": point, "end": point, "center": point, "radius": number,
            "startAngleDegrees": number, "sweepDegrees": number, "control1": point, "control2": point
        ], requiring: ["id", "type"])
        return tool("create_sketch_geometry", "Stage a native sketch on one datum plane, persistent planar face or three ordered vertices (origin, +X, +Y side) from authored topology. Supply local millimeter coordinates, angles in degrees, and ordered constraints by entity alias. Optionally project a parallel boundaryFace with all openings. Use entities: [] for only the boundary. The receipt maps aliases to stable IDs and lists projectedEntityIDs. Apply or cancel the returned modeling plan.",
                    ["revision": integer, "name": string, "componentID": string, "plane": choice(DatumPlane.allCases.map(\.rawValue)),
                     "support": faceSelector, "vertices": planeVertices, "offset": number, "offsetFormula": string,
                     "boundaryFace": faceSelector, "entities": ["type": "array", "items": entity],
                     "constraints": ["type": "array", "items": sketchConstraintDefinition]], requiring: ["revision", "entities"])
    }

    static var sketchConstraintDefinition: Object {
        let reference = modelingObject([
            "entity": string, "role": choice(["origin", "entity", "point", "start", "end", "center", "control1", "control2"])
        ], requiring: ["role"])
        return modelingObject([
            "id": string, "type": choice(SketchConstraint.Kind.allCases.filter { $0 != .lockCurve }.map(\.rawValue)),
            "references": ["type": "array", "items": reference, "minItems": 1, "maxItems": 3],
            "value": ["type": ["number", "array"], "items": number, "minItems": 2, "maxItems": 2],
            "formula": string, "xFormula": string, "yFormula": string
        ], requiring: ["id", "type", "references"])
    }

    func sketchGeometry(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService, componentID: CADID?) async throws
        -> (feature: Feature, entityIDs: [String: CADID], constraintIDs: [String: CADID]) {
        let plane: DatumPlane? = try args.optional("plane")
        let supports: [FeatureInput], frame: SketchFrame, space: SketchCoordinateSpace, owner: CADID?
        switch (plane, args.values["support"] != nil, args.values["vertices"] != nil) {
        case (let plane?, false, false):
            supports = [.datum(plane)]; frame = SketchFrame(plane); space = .datum
            owner = try componentOwner(args, in: part, fallback: componentID)
        case (nil, true, false):
            guard args.values["componentID"] == nil else { throw MCPFailure("A face sketch inherits its supporting component.") }
            let face = try planarFace(Arguments(values: args.object("support")), in: part)
            supports = [face.input]
            frame = try await geometry.frame(of: face.key, on: face.body.scene.solid)
            space = .planarFace
            owner = part.package.manifest.componentOwner(of: face.input)
        case (nil, false, true):
            guard args.values["componentID"] == nil else { throw MCPFailure("A vertex plane inherits its supporting component.") }
            supports = try vertexSupports(args, in: part)
            frame = try await PartEvaluator(geometry: geometry).vertexSketchFrame(supports: supports, in: part)
            space = .planarFace
            owner = part.package.manifest.componentOwner(of: supports[0])
        default: throw MCPFailure("Choose a single support type for the sketch plane.")
        }
        let offset: Double = try args.optional("offset") ?? 0
        var draft = SketchDraft(coordinateSpace: space), expressions: [FeatureExpression] = []
        var entityIDs: [String: CADID] = [:], constraintIDs: [String: CADID] = [:]
        guard let entities = try args.array("entities") as? [Object], !entities.isEmpty || args.values["boundaryFace"] != nil else {
            throw MCPFailure("Supply at least one sketch entity.")
        }
        for entry in entities {
            try Task.checkCancellation()
            let entity = Arguments(values: entry)
            let alias = try sketchAlias(entity, availableIn: entityIDs, subject: "entity")
            let curve = try sketchCurve(entity, alias: alias)
            guard curve.isValid(in: space) else {
                throw MCPFailure("Sketch entity \(alias) is outside the supported geometry range or has degenerate dimensions.")
            }
            let stored = SketchEntity(curve, construction: try entity.optional("construction") ?? false)
            entityIDs[alias] = stored.id
            draft.entities.append(stored)
        }
        for entry in (args.values["constraints"] == nil ? [] : try args.array("constraints")) {
            try Task.checkCancellation()
            guard let value = entry as? Object else { throw MCPFailure("Each constraint must be an object.") }
            let constraint = Arguments(values: value)
            let alias = try sketchAlias(constraint, availableIn: constraintIDs, subject: "constraint")
            let kind: SketchConstraint.Kind = try constraint.required("type")
            let references = try constraint.array("references").map { value in
                try sketchReference(value) { reference in
                    let alias: String = try reference.required("entity")
                    guard let entity = entityIDs[alias] else { throw MCPFailure("There is no sketch entity with alias \(alias).") }
                    return entity
                }
            }
            guard let choice = draft.constraintChoices(for: references).first(where: { $0.kind == kind }) else {
                throw MCPFailure("Sketch constraint \(alias) duplicates a relation or needs compatible \(kind.title) references.")
            }
            let id = CADID()
            let dimension = try sketchConstraintValue(constraint, choice: choice, id: id, in: space)
            constraintIDs[alias] = id
            draft.constraints.append(.init(choice.kind, choice.references, dimension.value, id: id))
            expressions += dimension.expressions
        }
        if let offsetFormula: String = try args.optional("offsetFormula") {
            expressions.append(try sketchExpression(.planeOffset, offsetFormula))
        }
        var inputs = supports
        var worldIDs: Set<CADID> = []
        if args.values["boundaryFace"] != nil {
            let face = try planarFace(Arguments(values: args.object("boundaryFace")), in: part)
            let boundary = try await SketchBoundaryProjection.project(face: face.key, on: face.body, frame: frame, owner: owner,
                evaluation: part, geometry: geometry, draft: draft, existing: [], replacing: [], construction: false)
            draft = boundary.draft
            inputs += boundary.links
            worldIDs.formUnion(boundary.links.projectedEntityIDs)
        }
        let feature = Feature(.sketch(.init(frame: frame, draft: draft, planeOffset: offset,
                                           worldProjectedEdgeIDs: worldIDs)), inputs: inputs,
                              name: try args.optional("name"), expressions: expressions, componentID: owner)
        return (feature, entityIDs, constraintIDs)
    }

    func sketchAlias(_ args: Arguments, availableIn aliases: [String: CADID], subject: String) throws -> String {
        let alias: String = try args.required("id")
        guard alias.wholeMatch(of: #/[A-Za-z_][A-Za-z0-9_]{0,47}/#) != nil, aliases[alias] == nil else {
            throw MCPFailure("Each sketch \(subject) needs a unique alias of up to 48 ASCII letters, digits, or underscores, beginning with a letter or underscore.")
        }
        return alias
    }

    private func sketchCurve(_ args: Arguments, alias: String) throws -> Curve {
        let kind: Curve.Kind = try args.required("type")
        let fields = Self.sketchEntityFields[kind, default: []]
        let supplied = Set(args.values.keys).subtracting(["id", "type", "construction"])
        guard supplied == fields else {
            throw MCPFailure("Sketch entity \(alias) needs these \(kind.rawValue) fields: \(fields.sorted().joined(separator: ", ")).")
        }
        switch kind {
        case .point: return try .point(point2(args, "position"))
        case .line: return try .line(point2(args, "start"), point2(args, "end"))
        case .circle: return try .circle(center: point2(args, "center"), radius: args.required("radius"))
        case .arc:
            let start: Double = try args.required("startAngleDegrees"), sweep: Double = try args.required("sweepDegrees")
            return try .arc(center: point2(args, "center"), radius: args.required("radius"),
                            startAngle: Curve.positiveAngle(start.truncatingRemainder(dividingBy: 360) * (.pi / 180)),
                            sweep: sweep * (.pi / 180))
        case .spline:
            return try .spline(start: point2(args, "start"), control1: point2(args, "control1"),
                               control2: point2(args, "control2"), end: point2(args, "end"))
        }
    }

    func sketchReference(_ value: Any, entity: (Arguments) throws -> CADID) throws -> SketchRef {
        guard let object = value as? Object else { throw MCPFailure("Each sketch reference must be an object.") }
        let args = Arguments(values: object)
        let role: SketchRef.Role = try args.required("role")
        if role == .origin {
            guard object["entity"] == nil else { throw MCPFailure("Use the origin role without an entity.") }
            return .origin
        }
        return SketchRef(try entity(args), role)
    }

    func sketchConstraintValue(_ args: Arguments, choice: SketchDraft.ConstraintChoice, id: CADID,
                               in space: SketchCoordinateSpace) throws
        -> (value: SketchConstraint.Value?, expressions: [FeatureExpression]) {
        let formula: String? = try args.optional("formula")
        let xFormula: String? = try args.optional("xFormula"), yFormula: String? = try args.optional("yFormula")
        let value: SketchConstraint.Value?
        var expressions: [FeatureExpression] = []
        switch choice.currentValue {
        case .scalar(let seed):
            guard xFormula == nil, yFormula == nil else { throw MCPFailure("Use formula for a scalar sketch dimension.") }
            let amount: Double? = try args.optional("value")
            value = .scalar(amount.map { choice.kind == .angle ? $0 * (.pi / 180) : $0 } ?? seed)
            if let formula { expressions.append(try sketchExpression(.sketchDimension(.scalar(id)), formula)) }
        case .point(let seed):
            guard formula == nil else { throw MCPFailure("Use xFormula or yFormula for a Fix Point coordinate.") }
            let point = args.values["value"] == nil ? seed : try point2(args, "value")
            guard space.contains(point) else { throw MCPFailure("Choose a fixed point within the sketch coordinate limits.") }
            value = .point(point)
            if let xFormula { expressions.append(try sketchExpression(.sketchDimension(.coordinate(id, 0)), xFormula)) }
            if let yFormula { expressions.append(try sketchExpression(.sketchDimension(.coordinate(id, 1)), yFormula)) }
        case nil:
            guard args.values["value"] == nil, formula == nil, xFormula == nil, yFormula == nil else {
                throw MCPFailure("The \(choice.kind.title) relation takes references without a value or formula.")
            }
            value = nil
        }
        return (value, expressions)
    }

    private func sketchExpression(_ field: ModelInputError.Field, _ source: String) throws -> FeatureExpression {
        .init(field: field, formula: try sketchFormula(source))
    }

    func sketchFormula(_ source: String) throws -> ParameterFormula {
        try ParameterFormula(source, unit: .mm, locale: Locale(identifier: "en_US_POSIX"))
    }
}
