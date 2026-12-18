import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    private static let sketchEntityFields: [Curve.Kind: Set<String>] = [
        .point: ["position"], .line: ["start", "end"], .circle: ["center", "radius"],
        .arc: ["center", "radius", "startAngleDegrees", "sweepDegrees"], .spline: ["start", "control1", "control2", "end"]
    ]

    private static let planeVertices = array(topologySelector, min: 3, max: 3)

    static var vertexPlaneTool: Tool {
        tool("replace_vertex_plane", "Preview changing a three-vertex sketch plane. Read authored vertex selectors with get_topology beforeFeatureID set to the sketch ID. Pass origin, +X and +Y side in order. Review the rebuilt model before Apply.",
             ["revision": integer, "sketch": string, "vertices": planeVertices], requiring: ["revision", "sketch", "vertices"])
    }

    func topologySelection(_ args: Arguments) throws -> (body: CADID, featureID: CADID, reference: String) {
        try (args.required("body"), args.required("featureID"), args.required("reference"))
    }

    private func vertexSupports(_ args: Arguments, in part: PartEvaluation, before sketchID: CADID? = nil) throws -> [FeatureInput] {
        guard let vertices = try args.array("vertices") as? [Object], vertices.count == 3 else {
            throw MCPFailure("Choose an origin, +X vertex and +Y side vertex.")
        }
        let stock = sketchID.map { part.bodies(before: $0) } ?? part.bodies, manifest = part.package.manifest
        let supports = try vertices.map { value -> FeatureInput in
            let (id, producer, key) = try topologySelection(Arguments(values: value))
            guard let body = stock.first(where: { $0.id == id }), body.version.featureId == producer,
                  body.scene.mesh.vertexReferences.values.contains(key) else {
                throw MCPFailure("Choose a persistent vertex from stock available at this sketch step.")
            }
            return .vertex(body.version, key)
        }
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
        sketch.inputs = supports + sketch.projectedEdgeInputs; sketch.parameters = .sketch(parameters)
        return sketch
    }

    static var sketchEntityDefinition: Object {
        modelingObject(["id": string, "type": choice(sketchEntityFields.keys.map(\.rawValue).sorted()), "construction": boolean,
                        "position": xy, "start": xy, "end": xy, "center": xy, "radius": number,
                        "startAngleDegrees": number, "sweepDegrees": number, "control1": xy, "control2": xy], requiring: ["id", "type"])
    }

    static var sketchGeometryTool: Tool {
        let angled = modelingObject(["face": faceSelector, "hinge": topologySelector, "angleDegrees": number, "angleFormula": string],
                                    requiring: ["face", "hinge", "angleDegrees"])
        let normal = modelingObject(["path": string, "segment": string, "position": choice(SketchPathEndpoint.self),
                                     "distance": number, "angleDegrees": number, "formula": string], requiring: ["path", "segment", "position"])
        return tool("create_sketch_geometry", "Stage a native sketch on one datum plane, planar face, ordered midplane face pair, angled face with straight hinge, pathNormal station on a sketch curve, or three ordered vertices (origin, +X, +Y side) from authored topology. Supply local millimeter coordinates, angles in degrees, and ordered constraints by entity alias. Optionally project a parallel boundaryFace with all openings. Add optional profiles for rectangle (x,y, width,height, anchor lowerLeft or center, optional angleDegrees for the width direction counterclockwise from +X strictly between 0 and 360), circle (center x,y and either diameter or radius), arc (same center and size plus counterclockwise startAngleDegrees and sweepDegrees both strictly between 0 and 360, profiles.<id>.arc returns the guide curve ID), shaft (center x,y, diameter or radius, positive center-to-flat flatOffset, flat defaults to top, doubleFlat adds the opposing flat), keyway (center x,y, diameter or radius, width, offset from center to slot floor, choose side (top by default) or angleDegrees strictly between 0 and 360 counterclockwise from +X toward the floor midpoint, editable via profiles.<id>.constraintIDs.angle. For a shaft use a positive offset below sqrt(radius² − width²/4), for a bore cut use an offset above the radius), splinedShaft (center x,y, rootRadius, larger tipRadius, width between parallel flanks, fixed integer teeth 4 to 16, first tooth centered on +X by default or use angleDegrees strictly between 0 and 360 counterclockwise from +X to its centerline, editable via profiles.<id>.constraintIDs.angle), slot (first center x,y, width, centerDistance and axis or angleDegrees), belt (closed uncrossed path about two pulleys, first center x,y, firstRadius, secondRadius, centerDistance at least the radii sum plus 0.001 mm, side toward the second center defaults to right, profiles.<id>.pathLengthMM reports the contact path), keyhole (head center x,y, radius or diameter, narrower neck width, centerDistance to the round end greater than the head radius, side top by default or right, bottom or left), arcSlot (center x,y, pathRadius, width or cap radius, counterclockwise startAngleDegrees and sweepDegrees both strictly between 0 and 360), roundedRectangle (same anchors and optional angleDegrees as rectangle, plus corner radius), dogboneRectangle (axis-aligned, nominal lowerLeft or center anchor, width and height each at least 0.001 mm greater than sqrt(2) times cutterDiameter, semicircular corner reliefs driven by profiles.<id>.constraintIDs.radius), tBoneRectangle (nominal lowerLeft or center anchor, width, height and cutterDiameter. Set axis to horizontal (default) for left and right reliefs. Require height ≥ 2 × cutterDiameter + 0.001 mm and width ≥ cutterDiameter. For vertical reliefs above and below, swap width and height limits. Edit the radius through profiles.<id>.constraintIDs.radius) and regularPolygon (center x,y, 3 to 16 sides, diameter or inscribedDiameter, choose orientation flatBottom (default) or vertexRight, or angleDegrees strictly between 0 and 360 counterclockwise from +X to the first vertex, editable via profiles.<id>.constraintIDs.angle). Each profile needs an id. Dimensions accept formulas. Use entities: [] for only profiles or a projected boundary. The receipt maps aliases to stable IDs and lists projectedEntityIDs. Apply or cancel the returned modeling plan.",
                    ["revision": integer, "name": string, "componentID": string, "plane": choice(DatumPlane.self),
                     "support": faceSelector, "vertices": planeVertices, "offset": number, "offsetFormula": string,
                     "midplane": array(faceSelector, min: 2, max: 2), "angled": angled, "pathNormal": normal,
                     "profiles": array(precisionProfileDefinition), "boundaryFace": faceSelector,
                     "entities": array(sketchEntityDefinition), "constraints": array(sketchConstraintDefinition)],
                    requiring: ["revision", "entities"])
    }

    static var sketchConstraintDefinition: Object {
        let reference = modelingObject(["entity": string, "role": choice(["origin", "entity", "point", "start", "end", "center", "control1", "control2"])],
                                       requiring: ["role"])
        return modelingObject(["id": string, "type": choice(SketchConstraint.Kind.allCases.filter { $0 != .lockCurve }.map(\.rawValue)),
                               "references": array(reference, min: 1, max: 3),
                               "value": ["type": ["number", "array"], "items": number, "minItems": 2, "maxItems": 2],
                               "formula": string, "xFormula": string, "yFormula": string], requiring: ["id", "type", "references"])
    }

    private struct SketchPlacement {
        let inputs: [FeatureInput], frame: SketchFrame, space: SketchCoordinateSpace, owner: CADID?
        var angle: Double?, angleFormula: String?, pathAngle: Double?, pathDistance: Double?, stationFormula: String?
    }

    private func sketchPlacement(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService, componentID: CADID?) async throws -> SketchPlacement {
        let kinds = ["plane", "support", "vertices", "midplane", "angled", "pathNormal"].filter(args.has)
        guard kinds.count == 1, let kind = kinds.first else { throw MCPFailure("Choose a single support type for the sketch plane.") }
        if kind == "plane" {
            let plane: DatumPlane = try args.required(kind)
            return try .init(inputs: [.datum(plane)], frame: SketchFrame(plane), space: .datum, owner: componentOwner(args, in: part, fallback: componentID))
        }
        guard !args.has("componentID") else { throw MCPFailure("A supported sketch inherits its supporting component.") }
        let manifest = part.package.manifest
        switch kind {
        case "pathNormal":
            let station = try args.sub(kind), path: CADID = try station.required("path"), segment: CADID = try station.required("segment")
            let position: SketchPathEndpoint = try station.required("position"), formula: String? = try station.optional("formula")
            let distance: Double? = try station.optional("distance"), angle = try station.optionalRadians("angleDegrees")
            guard let route = part.sketches[path],
                  let entity = route.solution.sketch.entities.first(where: { $0.id == segment && SweepParameters.isPathSegment($0) }),
                  SketchPathEndpoint.supportedPositions(for: entity.curve).contains(position) else {
                throw MCPFailure("Choose a supported position on a non-construction path segment.")
            }
            guard position.usesPathDistance == (distance != nil), (position == .customAngle) == (angle != nil),
                  formula == nil || distance != nil || angle != nil else {
                throw MCPFailure("Supply distance for a distance station or angleDegrees for a custom circle angle. Only these accept a formula.")
            }
            return .init(inputs: [.pathNormal(path, segment, position)],
                         frame: try SketchFrame.perpendicularToPath(entity.curve, at: position, in: route.frame, circleAngle: angle, pathDistance: distance),
                         space: .planarFace, owner: manifest.componentOwner(ofFeature: path),
                         pathAngle: angle, pathDistance: distance, stationFormula: formula)
        case "vertices":
            let inputs = try vertexSupports(args, in: part)
            return .init(inputs: inputs, frame: try await PartEvaluator(geometry: geometry).vertexSketchFrame(supports: inputs, in: part),
                         space: .planarFace, owner: manifest.componentOwner(of: inputs[0]))
        case "midplane":
            guard let pair = try args.array(kind) as? [Object], pair.count == 2 else { throw MCPFailure("Choose two parallel faces for the midplane.") }
            let first = try planarFace(Arguments(values: pair[0]), in: part), second = try planarFace(Arguments(values: pair[1]), in: part)
            let owner = manifest.componentOwner(of: first.input)
            guard owner == manifest.componentOwner(of: second.input) else { throw MCPFailure("Choose two midplane faces in the same component.") }
            let plane = try await geometry.midplane(first: first.key, on: first.body.scene.solid, second: second.key, on: second.body.scene.solid)
            return .init(inputs: [first.input, second.input], frame: plane.frame, space: .planarFace, owner: owner)
        case "angled":
            let angled = try args.sub(kind), face = try planarFace(angled.sub("face"), in: part)
            let (id, producer, key) = try topologySelection(angled.sub("hinge"))
            guard id == face.body.id, producer == face.body.version.featureId, face.body.scene.mesh.edgeReferences.values.contains(key) else {
                throw MCPFailure("Choose a hinge on the same version of the supporting body.")
            }
            let hinge = try await geometry.faceHinge(face: face.key, edge: key, on: face.body.scene.solid), angle = try angled.radians("angleDegrees")
            return try .init(inputs: [face.input, .edge(face.body.version, key)], frame: hinge.frame(angle: angle), space: .planarFace,
                             owner: manifest.componentOwner(of: face.input), angle: angle, angleFormula: angled.optional("angleFormula"))
        default:
            let face = try planarFace(args.sub("support"), in: part)
            return .init(inputs: [face.input], frame: try await geometry.frame(of: face.key, on: face.body.scene.solid),
                         space: .planarFace, owner: manifest.componentOwner(of: face.input))
        }
    }

    func sketchGeometry(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService, componentID: CADID?) async throws
        -> (feature: Feature, entityIDs: [String: CADID], constraintIDs: [String: CADID], profiles: [String: Object]) {
        let placement = try await sketchPlacement(args, in: part, geometry: geometry, componentID: componentID)
        let frame = placement.frame, space = placement.space, owner = placement.owner, offset: Double = try args.optional("offset") ?? 0
        var draft = SketchDraft(coordinateSpace: space), expressions: [FeatureExpression] = []
        var entityIDs: [String: CADID] = [:], constraintIDs: [String: CADID] = [:], profiles: [String: Object] = [:]
        for raw in (args.has("profiles") ? try args.array("profiles") : []) {
            try Task.checkCancellation()
            guard let profile = raw as? Object else { throw MCPFailure("Each profile must be an object.") }
            expressions += try addPrecisionProfile(Arguments(values: profile), in: part.package.manifest, to: &draft, profiles: &profiles)
        }
        guard let entities = try args.array("entities") as? [Object], !entities.isEmpty || !profiles.isEmpty || args.has("boundaryFace") else {
            throw MCPFailure("Supply at least one sketch entity.")
        }
        try appendSketchEntities(entities, to: &draft, entityIDs: &entityIDs)
        for entry in (args.has("constraints") ? try args.array("constraints") : []) {
            try Task.checkCancellation()
            guard let value = entry as? Object else { throw MCPFailure("Each constraint must be an object.") }
            let constraint = Arguments(values: value), alias = try sketchAlias(constraint, availableIn: constraintIDs, subject: "constraint")
            let kind: SketchConstraint.Kind = try constraint.required("type")
            let references = try constraint.array("references").map {
                try sketchReference($0) { ref in
                    let alias: String = try ref.required("entity")
                    guard let entity = entityIDs[alias] else { throw MCPFailure("There is no sketch entity with alias \(alias).") }
                    return entity
                }
            }
            guard let choice = draft.constraintChoices(for: references).first(where: { $0.kind == kind }) else {
                throw MCPFailure("Sketch constraint \(alias) duplicates a relation or needs compatible \(kind.title) references.")
            }
            let id = CADID(), dimension = try sketchConstraintValue(constraint, choice: choice, id: id, in: space)
            constraintIDs[alias] = id; draft.constraints.append(.init(choice.kind, choice.references, dimension.value, id: id))
            expressions += dimension.expressions
        }
        if let f: String = try args.optional("offsetFormula") { expressions.append(try sketchExpression(.planeOffset, f)) }
        if let f = placement.angleFormula { expressions.append(try sketchExpression(.planeAngle, f)) }
        if let f = placement.stationFormula { expressions.append(try sketchExpression(placement.pathDistance == nil ? .pathAngle : .pathDistance, f)) }
        var inputs = placement.inputs, worldIDs: Set<CADID> = []
        if args.has("boundaryFace") {
            let face = try planarFace(args.sub("boundaryFace"), in: part)
            let boundary = try await SketchBoundaryProjection.project(face: face.key, on: face.body, frame: frame, owner: owner,
                evaluation: part, geometry: geometry, draft: draft, existing: [], replacing: [], construction: false)
            draft = boundary.draft; inputs += boundary.links; worldIDs.formUnion(boundary.links.projectedEntityIDs)
        }
        let feature = Feature(.sketch(.init(frame: frame, draft: draft, planeOffset: offset, planeAngle: placement.angle,
                                            pathAngle: placement.pathAngle, pathDistance: placement.pathDistance,
                                            worldProjectedEdgeIDs: worldIDs)), inputs: inputs,
                              name: try args.optional("name"), expressions: expressions, componentID: owner)
        return (feature, entityIDs, constraintIDs, profiles)
    }

    func appendSketchEntities(_ entities: [Object], to draft: inout SketchDraft, entityIDs: inout [String: CADID]) throws {
        for entry in entities {
            try Task.checkCancellation()
            let entity = Arguments(values: entry), alias = try sketchAlias(entity, availableIn: entityIDs, subject: "entity")
            let curve = try sketchCurve(entity, alias: alias)
            guard curve.isValid(in: draft.coordinateSpace) else {
                throw MCPFailure("Sketch entity \(alias) is outside the supported geometry range or has degenerate dimensions.")
            }
            let stored = SketchEntity(curve, construction: try entity.optional("construction") ?? false)
            entityIDs[alias] = stored.id; draft.entities.append(stored)
        }
    }

    func sketchAlias<Value>(_ args: Arguments, availableIn aliases: [String: Value], subject: String) throws -> String {
        let alias: String = try args.required("id")
        guard alias.wholeMatch(of: #/[A-Za-z_][A-Za-z0-9_]{0,47}/#) != nil, aliases[alias] == nil else {
            throw MCPFailure("Each sketch \(subject) needs a unique alias of up to 48 ASCII letters, digits, or underscores, beginning with a letter or underscore.")
        }
        return alias
    }

    private func sketchCurve(_ args: Arguments, alias: String) throws -> Curve {
        let kind: Curve.Kind = try args.required("type"), fields = Self.sketchEntityFields[kind, default: []]
        guard Set(args.values.keys).subtracting(["id", "type", "construction"]) == fields else {
            throw MCPFailure("Sketch entity \(alias) needs these \(kind.rawValue) fields: \(fields.sorted().joined(separator: ", ")).")
        }
        switch kind {
        case .point: return try .point(point2(args, "position"))
        case .line: return try .line(point2(args, "start"), point2(args, "end"))
        case .circle: return try .circle(center: point2(args, "center"), radius: args.required("radius"))
        case .arc:
            let start: Double = try args.required("startAngleDegrees")
            return try .arc(center: point2(args, "center"), radius: args.required("radius"),
                            startAngle: Curve.positiveAngle(Self.rad(start.truncatingRemainder(dividingBy: 360))), sweep: args.radians("sweepDegrees"))
        case .spline: return try .spline(start: point2(args, "start"), control1: point2(args, "control1"), control2: point2(args, "control2"), end: point2(args, "end"))
        }
    }

    func sketchReference(_ value: Any, entity: (Arguments) throws -> CADID) throws -> SketchRef {
        guard let object = value as? Object else { throw MCPFailure("Each sketch reference must be an object.") }
        let args = Arguments(values: object), role: SketchRef.Role = try args.required("role")
        if role == .origin {
            guard !args.has("entity") else { throw MCPFailure("Use the origin role without an entity.") }
            return .origin
        }
        return SketchRef(try entity(args), role)
    }

    func sketchConstraintValue(_ args: Arguments, choice: SketchDraft.ConstraintChoice, id: CADID,
                               in space: SketchCoordinateSpace) throws -> (value: SketchConstraint.Value?, expressions: [FeatureExpression]) {
        let formula: String? = try args.optional("formula"), xFormula: String? = try args.optional("xFormula"), yFormula: String? = try args.optional("yFormula")
        var expressions: [FeatureExpression] = []
        switch choice.currentValue {
        case .scalar(let seed):
            guard xFormula == nil, yFormula == nil else { throw MCPFailure("Use formula for a scalar sketch dimension.") }
            let amount: Double? = try args.optional("value")
            if let formula { expressions.append(try sketchExpression(.sketchDimension(.scalar(id)), formula)) }
            return (.scalar(amount.map { choice.kind == .angle ? Self.rad($0) : $0 } ?? seed), expressions)
        case .point(let seed):
            guard formula == nil else { throw MCPFailure("Use xFormula or yFormula for a Fix Point coordinate.") }
            let point = args.has("value") ? try point2(args, "value") : seed
            guard space.contains(point) else { throw MCPFailure("Choose a fixed point within the sketch coordinate limits.") }
            if let xFormula { expressions.append(try sketchExpression(.sketchDimension(.coordinate(id, 0)), xFormula)) }
            if let yFormula { expressions.append(try sketchExpression(.sketchDimension(.coordinate(id, 1)), yFormula)) }
            return (.point(point), expressions)
        case nil:
            guard !args.has("value"), formula == nil, xFormula == nil, yFormula == nil else {
                throw MCPFailure("The \(choice.kind.title) relation takes references without a value or formula.")
            }
            return (nil, expressions)
        }
    }

    func sketchDimensionInput(_ args: Arguments, _ key: String, _ kind: ParameterKind = .length,
                              in manifest: PartManifest, parameters: [String: ParameterValue]? = nil) throws -> SketchDimensionInput {
        if let text = args.values[key] as? String {
            let formula = try sketchFormula(text), values = try parameters ?? manifest.parameterResolution().values
            return .init(value: try formula.evaluate(as: kind, parameters: values, namesByID: manifest.parameterNamesByID), formula: formula)
        }
        let value: Double = try args.required(key)
        return .init(value: kind == .angle ? Self.rad(value) : value)
    }

    private func sketchExpression(_ field: ModelInputError.Field, _ source: String) throws -> FeatureExpression {
        .init(field: field, formula: try sketchFormula(source))
    }

    func sketchFormula(_ source: String) throws -> ParameterFormula { try ParameterFormula(source, unit: .mm, locale: Self.posixLocale) }
}
