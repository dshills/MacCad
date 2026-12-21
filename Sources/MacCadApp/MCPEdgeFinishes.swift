import Foundation
import MacCadCore
import MacCadSketch

/// Freeze the chosen edge set when the preview is issued. Later design edits
/// must never add a newly created edge to an already approved chamfer.
enum EdgeBreakScope: String, CaseIterable, Codable {
    case allSharp, straight, circular
    var title: String {
        switch self {
        case .allSharp: "All sharp edges"
        case .straight: "Straight edges"
        case .circular: "Round edges"
        }
    }
    func references(in mesh: DisplayMesh) throws -> [String] {
        let candidates = mesh.edges.filter {
            $0.role == .feature && (self == .allSharp || (self == .straight ? $0.isStraight : $0.isCircular))
        }
        let references = candidates.compactMap { mesh.edgeReferences[$0.key] }
        guard (1...256).contains(candidates.count), references.count == candidates.count,
              Set(references).count == candidates.count, references.allSatisfy(\.isProvenanceKey) else {
            throw MCPFailure("Choose 1–256 sharp edges with distinct persistent references, or select edges individually.")
        }
        return references
    }
}

extension MacCadMCP {
    private static let finishTarget: Object = ["revision": integer, "target": string, "featureID": string, "name": string, "edges": uniqueStrings]

    static var filletTool: Tool {
        let length = range(VariableFilletParameters.radiusRange), percent = range(VariableFilletParameters.percentRange)
        let station = modelingObject(["radius": length, "percent": percent, "formulas": formulaObject(["radius", "percent"])],
                                     requiring: ["radius", "percent"])
        let arm = modelingObject(["radius": length, "setback": length, "formulas": formulaObject(["radius", "setback"])],
                                 requiring: ["radius", "setback"])
        return tool("fillet", "Stage a native Fillet on persistent solid edges. For three edges meeting at one vertex, supply cornerArms in selection order. Each radius is reached at its setback in mm from the vertex, beyond the shared radius. Each arm accepts formulas. Otherwise set endRadius for a variable fillet along one open tangent path. Optionally supply middleRadius at middlePercent (default 50), or 1–8 stations with radius and strictly increasing percent (1–99) along the full path from the start. Put station formulas in each row. Omit both endpoints to use the native contour direction, or supply both persistent endpoint references. Apply or cancel the returned modeling plan.",
                    finishTarget.merging(["radius": length, "endRadius": length, "startVertex": string, "endVertex": string,
                                          "middleRadius": length, "middlePercent": percent,
                                          "cornerArms": array(arm, min: 3, max: 3),
                                          "stations": array(station, min: 1, max: VariableFilletParameters.maxStations),
                                          "formulas": formulaObject(["radius", "endRadius", "middleRadius", "middlePercent"])]) { cur, _ in cur },
                    requiring: ["revision", "target", "edges", "radius"])
    }

    static var chamferTool: Tool {
        let length = range(TwoDistanceChamferParameters.distanceRange)
        return tool("chamfer", "Stage a native Chamfer on persistent solid edges. Supply edges or use automaticEdges on a symmetric edge break to capture up to 256 sharp edges, excluding seams and tangencies. Try distance 0.1 mm. For two distances or distance and angle, supply a shared planar face on the target and either otherDistance or angleDegrees. Distance is measured on that reference face. Apply or cancel the returned modeling plan.",
                    finishTarget.merging(["automaticEdges":choice(EdgeBreakScope.self), "distance": length, "otherDistance": length, "angleDegrees": range(0...180), "face": faceSelector,
                                          "formulas": formulaObject(["distance", "otherDistance", "angleDegrees"])]) { cur, _ in cur },
                    requiring: ["revision", "target", "distance"])
    }

    func fillet(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService) async throws -> Feature {
        let (target, edges) = try finishEdges(args, in: part), radius: Double = try args.required("radius")
        guard VariableFilletParameters.radiusRange.contains(radius) else { throw MCPFailure("Enter a fillet radius from 0.001 to 100,000 mm.") }
        let endRadius: Double? = try args.optional("endRadius")
        let middleRadius: Double? = try args.optional("middleRadius"), middlePercent: Double? = try args.optional("middlePercent")
        guard middleRadius == nil || endRadius != nil, middlePercent == nil || middleRadius != nil else {
            throw MCPFailure("A middle radius requires endRadius. Supply middleRadius before setting middlePercent.")
        }
        var stations: [VariableFilletParameters.Middle] = [], stationExpressions: [FeatureExpression] = []
        var fields: [String: ModelInputError.Field] = ["radius": .amount, "endRadius": .filletEndRadius]
        if args.has("stations") {
            guard endRadius != nil, middleRadius == nil, middlePercent == nil else {
                throw MCPFailure("Supply endRadius with stations and omit middleRadius and middlePercent.")
            }
            let rows = try args.array("stations")
            guard (1...VariableFilletParameters.maxStations).contains(rows.count) else { throw MCPFailure("Supply one to eight fillet stations.") }
            for (index, value) in rows.enumerated() {
                let message = "Use radius, percent and optional formulas for fillet station \(index + 1)."
                guard let row = value as? Object else { throw MCPFailure(message) }
                let station = Arguments(values: row)
                try station.requireKeys(["radius", "percent", "formulas"], message)
                stations.append(try .init(radius: station.required("radius"), percent: station.required("percent")))
                stationExpressions += try finishExpressions(station, fields: ["radius": .filletRadius(at: index), "percent": .filletPercent(at: index)])
            }
        } else if let middleRadius {
            stations.append(.init(radius: middleRadius, percent: middlePercent ?? 50))
            fields["middleRadius"] = .filletMiddleRadius; fields["middlePercent"] = .filletMiddlePercent
        }
        let startVertex: String? = try args.optional("startVertex"), endVertex: String? = try args.optional("endVertex")
        let parameters: Feature.Parameters
        if args.has("cornerArms") {
            let rows = try args.array("cornerArms")
            guard edges.count == 3, rows.count == 3, endRadius == nil, startVertex == nil, endVertex == nil else {
                throw MCPFailure("Choose three edges with three cornerArms. Omit variable fillet options.")
            }
            let arms = try rows.enumerated().map { i, value -> CornerFilletParameters.Arm in
                let message = "Each corner arm needs radius and setback in mm, with optional formulas."
                guard let row = value as? Object else { throw MCPFailure(message) }
                let item = Arguments(values: row)
                try item.requireKeys(["radius", "setback", "formulas"], message)
                stationExpressions += try finishExpressions(item, fields: ["radius": .cornerRadius(i), "setback": .cornerSetback(i)])
                return try .init(radius: item.required("radius"), setback: item.required("setback"))
            }
            parameters = .cornerFillet(try .init(radius: radius, arms: arms))
        } else if let endRadius {
            guard edges.count == 1, let edge = edges.first else { throw MCPFailure("Choose one edge to start the variable-radius fillet.") }
            guard (startVertex == nil) == (endVertex == nil) else { throw MCPFailure("Supply both persistent fillet endpoints or omit both.") }
            let contour = try await geometry.variableFilletEndpoints(on: target.scene.solid, edge: edge)
            let start = startVertex ?? contour.start.key, end = endVertex ?? contour.end.key
            guard Set([start, end]) == Set([contour.start.key, contour.end.key]) else {
                throw MCPFailure("The start and end vertices must match the two persistent endpoints of the current fillet path.")
            }
            parameters = .variableFillet(try .init(startRadius: radius, endRadius: endRadius, startVertexKey: start, endVertexKey: end, stations: stations))
        } else {
            guard startVertex == nil, endVertex == nil else { throw MCPFailure("A variable fillet requires an endRadius with its endpoints.") }
            parameters = .fillet(radius)
        }
        return try edgeFinish(parameters, target: target.version, edges: edges, formulaFields: fields,
                              stationExpressions: stationExpressions, args: args, in: part)
    }

    func chamfer(_ args: Arguments, in part: PartEvaluation) throws -> Feature {
        var values = args.values
        if let scope: EdgeBreakScope = try args.optional("automaticEdges") {
            guard !["edges","otherDistance","angleDegrees","face"].contains(where: args.has) else {
                throw MCPFailure("Automatic edge breaks need a symmetric chamfer and no explicit edges.")
            }
            let body = try activeBody(args.required("target"), in: part, authored:true)
            values["edges"] = try scope.references(in:body.scene.mesh)
        }
        let (target, edges) = try finishEdges(Arguments(values:values), in: part), distance: Double = try args.required("distance")
        guard TwoDistanceChamferParameters.distanceRange.contains(distance) else { throw MCPFailure("Enter a chamfer distance from 0.001 to 100,000 mm.") }
        let otherDistance: Double? = try args.optional("otherDistance"), angle = try args.optionalRadians("angleDegrees")
        guard otherDistance == nil || angle == nil else { throw MCPFailure("Specify one otherDistance or angleDegrees for an asymmetric chamfer.") }
        let usesFace = otherDistance != nil || angle != nil
        guard usesFace == args.has("face") else { throw MCPFailure("Choose a reference face for a two-distance or distance-and-angle chamfer only.") }
        var face: FeatureInput?
        if usesFace {
            let selected = try planarFace(args.sub("face"), in: part)
            guard selected.body.version == target.version else { throw MCPFailure("Choose a reference face on the current chamfer target.") }
            face = selected.input
        }
        let parameters: Feature.Parameters = if let otherDistance { .twoDistanceChamfer(try .init(distance: distance, otherDistance: otherDistance)) }
            else if let angle { .distanceAngleChamfer(try .init(distance: distance, angle: angle)) }
            else { .chamfer(distance) }
        return try edgeFinish(parameters, target: target.version, edges: edges, face: face,
                              formulaFields: ["distance": .amount, "otherDistance": .otherChamferDistance, "angleDegrees": .chamferAngle],
                              args: args, in: part)
    }

    private func finishEdges(_ args: Arguments, in part: PartEvaluation) throws -> (EvaluatedBody, [String]) {
        let body = try activeBody(args.required("target"), in: part, authored: true), producer: CADID? = try args.optional("featureID")
        guard producer == nil || producer == body.version.featureId else {
            throw MCPFailure("The target body has a newer feature version. Read its current edge references.")
        }
        let mesh = body.scene.mesh, available = Set(mesh.edgeReferences.values)
        let keys = (try args.required("edges") as [String]).map(mesh.preferredEdgeReference)
        guard !keys.isEmpty, keys.allSatisfy({ $0.isProvenanceKey && available.contains($0) }) else {
            throw MCPFailure("Choose one or more persistent edge references on the current target body.")
        }
        guard Set(keys).count == keys.count else { throw MCPFailure("Choose each edge only once.") }
        return (body, keys)
    }

    private func finishExpressions(_ args: Arguments, fields: [String: ModelInputError.Field],
                                   active: Set<ModelInputError.Field>? = nil) throws -> [FeatureExpression] {
        try parseFormulas(args, fields: fields, active: active) { "The formula for \($0) requires an enabled finish dimension." }
    }

    private func edgeFinish(_ parameters: Feature.Parameters, target: BodyVersion, edges: [String], face: FeatureInput? = nil,
                            formulaFields: [String: ModelInputError.Field], stationExpressions: [FeatureExpression] = [],
                            args: Arguments, in part: PartEvaluation) throws -> Feature {
        let expressions = try finishExpressions(args, fields: formulaFields, active: Set(parameters.expressionFields.map(\.0))) + stationExpressions
        var inputs: [FeatureInput] = [.target(target)]
        if let face { inputs.append(face) }
        return try Feature(parameters, inputs: inputs + edges.map { .edge(target, $0) }, name: args.optional("name"),
                           expressions: expressions, componentID: part.package.manifest.componentOwner(ofBody: target.bodyId))
    }
}
