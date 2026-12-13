import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    private static let sketchEntityFields: [Curve.Kind: Set<String>] = [
        .point: ["position"], .line: ["start", "end"], .circle: ["center", "radius"],
        .arc: ["center", "radius", "startAngleDegrees", "sweepDegrees"],
        .spline: ["start", "control1", "control2", "end"]
    ]

    static var sketchSubshape: Object {
        modelingObject(["body": string, "featureID": string, "reference": string],
                       requiring: ["body", "featureID", "reference"])
    }

    private static var planeVertices: Object {
        ["type": "array", "items": sketchSubshape, "minItems": 3, "maxItems": 3]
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

    static var sketchEntityDefinition: Object {
        let point: Object = ["type": "array", "items": number, "minItems": 2, "maxItems": 2]
        return modelingObject([
            "id": string, "type": choice(sketchEntityFields.keys.map(\.rawValue).sorted()), "construction": boolean,
            "position": point, "start": point, "end": point, "center": point, "radius": number,
            "startAngleDegrees": number, "sweepDegrees": number, "control1": point, "control2": point
        ], requiring: ["id", "type"])
    }

    static var sketchGeometryTool: Tool {
        let angled = modelingObject(["face": faceSelector, "hinge": sketchSubshape, "angleDegrees": number,
                                     "angleFormula": string], requiring: ["face", "hinge", "angleDegrees"])
        let normal = modelingObject(["path": string, "segment": string, "position": choice(SketchPathEndpoint.allCases.map(\.rawValue)),
                                     "distance": number, "angleDegrees": number, "formula": string],
                                    requiring: ["path", "segment", "position"])
        return tool("create_sketch_geometry", "Stage a native sketch on one datum plane, planar face, ordered midplane face pair, angled face with straight hinge, pathNormal station on a sketch curve, or three ordered vertices (origin, +X, +Y side) from authored topology. Supply local millimeter coordinates, angles in degrees, and ordered constraints by entity alias. Optionally project a parallel boundaryFace with all openings. Add optional profiles for rectangle (x,y, width,height, anchor lowerLeft or center, optional angleDegrees for the width direction counterclockwise from +X strictly between 0 and 360), circle (center x,y and either diameter or radius), arc (same center and size plus counterclockwise startAngleDegrees and sweepDegrees both strictly between 0 and 360, profiles.<id>.arc returns the guide curve ID), shaft (center x,y, diameter or radius, positive center-to-flat flatOffset, flat defaults to top, doubleFlat adds the opposing flat), keyway (center x,y, diameter or radius, width, offset from center to slot floor, choose side (top by default) or angleDegrees strictly between 0 and 360 counterclockwise from +X toward the floor midpoint, editable via profiles.<id>.constraintIDs.angle. For a shaft use a positive offset below sqrt(radius² − width²/4), for a bore cut use an offset above the radius), splinedShaft (center x,y, rootRadius, larger tipRadius, width between parallel flanks, fixed integer teeth 4 to 16, first tooth centered on +X by default or use angleDegrees strictly between 0 and 360 counterclockwise from +X to its centerline, editable via profiles.<id>.constraintIDs.angle), slot (first center x,y, width, centerDistance and axis or angleDegrees), belt (closed uncrossed path about two pulleys, first center x,y, firstRadius, secondRadius, centerDistance at least the radii sum plus 0.001 mm, side toward the second center defaults to right, profiles.<id>.pathLengthMM reports the contact path), keyhole (head center x,y, radius or diameter, narrower neck width, centerDistance to the round end greater than the head radius, side top by default or right, bottom or left), arcSlot (center x,y, pathRadius, width or cap radius, counterclockwise startAngleDegrees and sweepDegrees both strictly between 0 and 360), roundedRectangle (same anchors and optional angleDegrees as rectangle, plus corner radius), dogboneRectangle (axis-aligned, nominal lowerLeft or center anchor, width and height each at least 0.001 mm greater than sqrt(2) times cutterDiameter, semicircular corner reliefs driven by profiles.<id>.constraintIDs.radius), tBoneRectangle (nominal lowerLeft or center anchor, width, height and cutterDiameter. Set axis to horizontal (default) for left and right reliefs. Require height ≥ 2 × cutterDiameter + 0.001 mm and width ≥ cutterDiameter. For vertical reliefs above and below, swap width and height limits. Edit the radius through profiles.<id>.constraintIDs.radius) and regularPolygon (center x,y, 3 to 16 sides, diameter or inscribedDiameter, choose orientation flatBottom (default) or vertexRight, or angleDegrees strictly between 0 and 360 counterclockwise from +X to the first vertex, editable via profiles.<id>.constraintIDs.angle). Each profile needs an id. Dimensions accept formulas. Use entities: [] for only profiles or a projected boundary. The receipt maps aliases to stable IDs and lists projectedEntityIDs. Apply or cancel the returned modeling plan.",
                    ["revision": integer, "name": string, "componentID": string, "plane": choice(DatumPlane.allCases.map(\.rawValue)),
                     "support": faceSelector, "vertices": planeVertices, "offset": number, "offsetFormula": string,
                     "midplane": ["type": "array", "items": faceSelector, "minItems": 2, "maxItems": 2], "angled": angled, "pathNormal": normal,
                     "profiles": ["type": "array", "items": precisionProfileDefinition],
                     "boundaryFace": faceSelector, "entities": ["type": "array", "items": sketchEntityDefinition],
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

    private struct SketchPlacement {
        let inputs: [FeatureInput]
        let frame: SketchFrame
        let space: SketchCoordinateSpace
        let owner: CADID?
        var angle: Double?
        var angleFormula: String?
        var pathAngle: Double?
        var pathDistance: Double?
        var stationFormula: String?
    }

    private func sketchPlacement(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService,
                                 componentID: CADID?) async throws -> SketchPlacement {
        let kinds = ["plane", "support", "vertices", "midplane", "angled", "pathNormal"].filter { args.values[$0] != nil }
        guard kinds.count == 1, let kind = kinds.first else { throw MCPFailure("Choose a single support type for the sketch plane.") }
        if kind == "plane" {
            let plane: DatumPlane = try args.required(kind)
            return try .init(inputs: [.datum(plane)], frame: SketchFrame(plane), space: .datum,
                             owner: componentOwner(args, in: part, fallback: componentID))
        }
        guard args.values["componentID"] == nil else { throw MCPFailure("A supported sketch inherits its supporting component.") }
        let manifest = part.package.manifest
        switch kind {
        case "pathNormal":
            let station = Arguments(values: try args.object(kind))
            let path: CADID = try station.required("path"), segment: CADID = try station.required("segment")
            let position: SketchPathEndpoint = try station.required("position")
            let distance: Double? = try station.optional("distance"), degrees: Double? = try station.optional("angleDegrees")
            let formula: String? = try station.optional("formula")
            guard let route = part.sketches[path],
                  let entity = route.solution.sketch.entities.first(where: { $0.id == segment && SweepParameters.isPathSegment($0) }),
                  SketchPathEndpoint.supportedPositions(for: entity.curve).contains(position) else {
                throw MCPFailure("Choose a supported position on a non-construction path segment.")
            }
            guard position.usesPathDistance == (distance != nil), (position == .customAngle) == (degrees != nil),
                  formula == nil || distance != nil || degrees != nil else {
                throw MCPFailure("Supply distance for a distance station or angleDegrees for a custom circle angle. Only these accept a formula.")
            }
            let angle = degrees.map { $0 * (.pi / 180) }
            let frame = try SketchFrame.perpendicularToPath(entity.curve, at: position, in: route.frame,
                                                           circleAngle: angle, pathDistance: distance)
            return .init(inputs: [.pathNormal(path, segment, position)], frame: frame, space: .planarFace,
                         owner: manifest.componentOwner(ofFeature: path), pathAngle: angle, pathDistance: distance, stationFormula: formula)
        case "vertices":
            let inputs = try vertexSupports(args, in: part)
            let frame = try await PartEvaluator(geometry: geometry).vertexSketchFrame(supports: inputs, in: part)
            return .init(inputs: inputs, frame: frame, space: .planarFace, owner: manifest.componentOwner(of: inputs[0]))
        case "midplane":
            guard let pair = try args.array(kind) as? [Object], pair.count == 2 else {
                throw MCPFailure("Choose two parallel faces for the midplane.")
            }
            let first = try planarFace(Arguments(values: pair[0]), in: part)
            let second = try planarFace(Arguments(values: pair[1]), in: part)
            let owner = manifest.componentOwner(of: first.input)
            guard owner == manifest.componentOwner(of: second.input) else {
                throw MCPFailure("Choose two midplane faces in the same component.")
            }
            let plane = try await geometry.midplane(first: first.key, on: first.body.scene.solid,
                                                    second: second.key, on: second.body.scene.solid)
            return .init(inputs: [first.input, second.input], frame: plane.frame, space: .planarFace, owner: owner)
        case "angled":
            let angled = Arguments(values: try args.object(kind))
            let face = try planarFace(Arguments(values: angled.object("face")), in: part)
            let edge = Arguments(values: try angled.object("hinge"))
            let id: CADID = try edge.required("body"), producer: CADID = try edge.required("featureID")
            let key: String = try edge.required("reference")
            guard id == face.body.id, producer == face.body.version.featureId,
                  face.body.scene.mesh.edgeReferences.values.contains(key) else {
                throw MCPFailure("Choose a hinge on the same version of the supporting body.")
            }
            let hinge = try await geometry.faceHinge(face: face.key, edge: key, on: face.body.scene.solid)
            let degrees: Double = try angled.required("angleDegrees")
            let angle = degrees * .pi / 180
            return try .init(inputs: [face.input, .edge(face.body.version, key)], frame: hinge.frame(angle: angle),
                             space: .planarFace, owner: manifest.componentOwner(of: face.input),
                             angle: angle, angleFormula: angled.optional("angleFormula"))
        default:
            let face = try planarFace(Arguments(values: args.object("support")), in: part)
            let frame = try await geometry.frame(of: face.key, on: face.body.scene.solid)
            return .init(inputs: [face.input], frame: frame, space: .planarFace, owner: manifest.componentOwner(of: face.input))
        }
    }

    func sketchGeometry(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService, componentID: CADID?) async throws
        -> (feature: Feature, entityIDs: [String: CADID], constraintIDs: [String: CADID], profiles: [String: Object]) {
        let placement = try await sketchPlacement(args, in: part, geometry: geometry, componentID: componentID)
        let frame = placement.frame, space = placement.space, owner = placement.owner
        let offset: Double = try args.optional("offset") ?? 0
        var draft = SketchDraft(coordinateSpace: space), expressions: [FeatureExpression] = []
        var entityIDs: [String: CADID] = [:], constraintIDs: [String: CADID] = [:]
        var profiles: [String: Object] = [:]
        if args.values["profiles"] != nil {
            for raw in try args.array("profiles") {
                try Task.checkCancellation()
                guard let profile = raw as? Object else { throw MCPFailure("Each profile must be an object.") }
                expressions += try addPrecisionProfile(Arguments(values: profile), in: part.package.manifest, to: &draft, profiles: &profiles)
            }
        }
        guard let entities = try args.array("entities") as? [Object], !entities.isEmpty || !profiles.isEmpty || args.values["boundaryFace"] != nil else {
            throw MCPFailure("Supply at least one sketch entity.")
        }
        try appendSketchEntities(entities, to: &draft, entityIDs: &entityIDs)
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
        if let formula = placement.angleFormula {
            expressions.append(try sketchExpression(.planeAngle, formula))
        }
        if let formula = placement.stationFormula {
            expressions.append(try sketchExpression(placement.pathDistance == nil ? .pathAngle : .pathDistance, formula))
        }
        var inputs = placement.inputs
        var worldIDs: Set<CADID> = []
        if args.values["boundaryFace"] != nil {
            let face = try planarFace(Arguments(values: args.object("boundaryFace")), in: part)
            let boundary = try await SketchBoundaryProjection.project(face: face.key, on: face.body, frame: frame, owner: owner,
                evaluation: part, geometry: geometry, draft: draft, existing: [], replacing: [], construction: false)
            draft = boundary.draft
            inputs += boundary.links
            worldIDs.formUnion(boundary.links.projectedEntityIDs)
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
            let entity = Arguments(values: entry)
            let alias = try sketchAlias(entity, availableIn: entityIDs, subject: "entity")
            let curve = try sketchCurve(entity, alias: alias)
            guard curve.isValid(in: draft.coordinateSpace) else {
                throw MCPFailure("Sketch entity \(alias) is outside the supported geometry range or has degenerate dimensions.")
            }
            let stored = SketchEntity(curve, construction: try entity.optional("construction") ?? false)
            entityIDs[alias] = stored.id
            draft.entities.append(stored)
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
