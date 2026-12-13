import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    private static let finishTarget: Object = [
        "revision": integer, "target": string, "featureID": string, "name": string,
        "edges": ["type": "array", "items": string, "minItems": 1, "uniqueItems": true]
    ]

    static var filletTool: Tool {
        let radius = VariableFilletParameters.radiusRange
        let length: Object = ["type": "number", "minimum": radius.lowerBound, "maximum": radius.upperBound]
        return tool("fillet", "Stage a native Fillet on persistent solid edges. Set endRadius for a variable fillet along one open tangent path. Optionally set middleRadius at middlePercent (1–99, default 50) along the full path from the start. Omit both endpoints to use the native contour direction, or supply both persistent endpoint references. Apply or cancel the returned modeling plan.",
                    finishTarget.merging([
                        "radius": length, "endRadius": length, "startVertex": string, "endVertex": string,
                        "middleRadius": length, "middlePercent": ["type": "number", "minimum": 1, "maximum": 99],
                        "formulas": modelingObject(["radius": string, "endRadius": string,
                                                    "middleRadius": string, "middlePercent": string], requiring: [])
                    ], uniquingKeysWith: { current, _ in current }),
                    requiring: ["revision", "target", "edges", "radius"])
    }

    static var chamferTool: Tool {
        let distance = TwoDistanceChamferParameters.distanceRange
        let length: Object = ["type": "number", "minimum": distance.lowerBound, "maximum": distance.upperBound]
        return tool("chamfer", "Stage a native Chamfer on persistent solid edges. For two distances or distance and angle, supply a shared planar face on the target and either otherDistance or angleDegrees. Distance is measured on that reference face. Apply or cancel the returned modeling plan.",
                    finishTarget.merging([
                        "distance": length, "otherDistance": length,
                        "angleDegrees": ["type": "number", "minimum": 0, "maximum": 180], "face": faceSelector,
                        "formulas": modelingObject(["distance": string, "otherDistance": string, "angleDegrees": string], requiring: [])
                    ], uniquingKeysWith: { current, _ in current }),
                    requiring: ["revision", "target", "edges", "distance"])
    }

    func fillet(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService) async throws -> Feature {
        let (target, edges) = try finishEdges(args, in: part)
        let radius: Double = try args.required("radius")
        guard VariableFilletParameters.radiusRange.contains(radius) else {
            throw MCPFailure("Enter a fillet radius from 0.001 to 100,000 mm.")
        }
        let endRadius: Double? = try args.optional("endRadius")
        let middleRadius: Double? = try args.optional("middleRadius")
        let middlePercent: Double? = try args.optional("middlePercent")
        guard middleRadius == nil || endRadius != nil, middlePercent == nil || middleRadius != nil else {
            throw MCPFailure("A middle radius requires endRadius. Supply middleRadius before setting middlePercent.")
        }
        let startVertex: String? = try args.optional("startVertex")
        let endVertex: String? = try args.optional("endVertex")
        let parameters: Feature.Parameters
        if let endRadius {
            guard edges.count == 1, let edge = edges.first else {
                throw MCPFailure("Choose one edge to start the variable-radius fillet.")
            }
            guard (startVertex == nil) == (endVertex == nil) else {
                throw MCPFailure("Supply both persistent fillet endpoints or omit both.")
            }
            let contour = try await geometry.variableFilletEndpoints(on: target.scene.solid, edge: edge)
            let start = startVertex ?? contour.start.key, end = endVertex ?? contour.end.key
            guard Set([start, end]) == Set([contour.start.key, contour.end.key]) else {
                throw MCPFailure("The start and end vertices must match the two persistent endpoints of the current fillet path.")
            }
            parameters = .variableFillet(try .init(startRadius: radius, endRadius: endRadius,
                                                    startVertexKey: start, endVertexKey: end, middleRadius: middleRadius,
                                                    middlePercent: middleRadius == nil ? nil : (middlePercent ?? 50)))
        } else {
            guard startVertex == nil, endVertex == nil else {
                throw MCPFailure("A variable fillet requires an endRadius with its endpoints.")
            }
            parameters = .fillet(radius)
        }
        return try edgeFinish(parameters, target: target.version, edges: edges,
                              formulaFields: ["radius": .amount, "endRadius": .filletEndRadius, "middleRadius": .filletMiddleRadius,
                                              "middlePercent": .filletMiddlePercent], args: args, in: part)
    }

    func chamfer(_ args: Arguments, in part: PartEvaluation) throws -> Feature {
        let (target, edges) = try finishEdges(args, in: part)
        let distance: Double = try args.required("distance")
        guard TwoDistanceChamferParameters.distanceRange.contains(distance) else {
            throw MCPFailure("Enter a chamfer distance from 0.001 to 100,000 mm.")
        }
        let otherDistance: Double? = try args.optional("otherDistance")
        let angle: Double? = try args.optional("angleDegrees")
        guard otherDistance == nil || angle == nil else {
            throw MCPFailure("Specify one otherDistance or angleDegrees for an asymmetric chamfer.")
        }
        let usesFace = otherDistance != nil || angle != nil
        guard usesFace == (args.values["face"] != nil) else {
            throw MCPFailure("Choose a reference face for a two-distance or distance-and-angle chamfer only.")
        }
        let face: FeatureInput?
        if usesFace {
            let selected = try planarFace(Arguments(values: args.object("face")), in: part)
            guard selected.body.version == target.version else {
                throw MCPFailure("Choose a reference face on the current chamfer target.")
            }
            face = selected.input
        } else {
            face = nil
        }
        let parameters: Feature.Parameters
        if let otherDistance {
            parameters = .twoDistanceChamfer(try .init(distance: distance, otherDistance: otherDistance))
        } else if let angle {
            parameters = .distanceAngleChamfer(try .init(distance: distance, angle: angle * (.pi / 180)))
        } else {
            parameters = .chamfer(distance)
        }
        return try edgeFinish(parameters, target: target.version, edges: edges, face: face,
                              formulaFields: ["distance": .amount, "otherDistance": .otherChamferDistance,
                                              "angleDegrees": .chamferAngle], args: args, in: part)
    }

    private func finishEdges(_ args: Arguments, in part: PartEvaluation) throws -> (EvaluatedBody, [String]) {
        let id: CADID = try args.required("target")
        let body = try activeBody(id, in: part, authored: true)
        let producer: CADID? = try args.optional("featureID")
        guard producer == nil || producer == body.version.featureId else {
            throw MCPFailure("The target body has a newer feature version. Read its current edge references.")
        }
        let supplied: [String] = try args.required("edges")
        let mesh = body.scene.mesh, available = Set(mesh.edgeReferences.values)
        let keys = supplied.map(mesh.preferredEdgeReference)
        guard !keys.isEmpty, keys.allSatisfy({ $0.isProvenanceKey && available.contains($0) }) else {
            throw MCPFailure("Choose one or more persistent edge references on the current target body.")
        }
        guard Set(keys).count == keys.count else { throw MCPFailure("Choose each edge only once.") }
        return (body, keys)
    }

    private func edgeFinish(_ parameters: Feature.Parameters, target: BodyVersion, edges: [String], face: FeatureInput? = nil,
                            formulaFields: [String: ModelInputError.Field], args: Arguments, in part: PartEvaluation) throws -> Feature {
        let formulas: [String: String] = try args.optional("formulas") ?? [:]
        let active = Set(parameters.expressionFields.map(\.0))
        let expressions: [FeatureExpression] = try formulas.sorted { $0.key < $1.key }.map { name, value in
            guard let field = formulaFields[name], active.contains(field) else {
                throw MCPFailure("The formula for \(name) requires an enabled finish dimension.")
            }
            return .init(field: field, formula: try ParameterFormula(value, unit: .mm, locale: Locale(identifier: "en_US_POSIX")))
        }
        var inputs: [FeatureInput] = [.target(target)]
        if let face { inputs.append(face) }
        inputs += edges.map { .edge(target, $0) }
        return try Feature(parameters, inputs: inputs, name: args.optional("name"), expressions: expressions,
                           componentID: part.package.manifest.componentOwner(ofBody: target.bodyId))
    }
}
