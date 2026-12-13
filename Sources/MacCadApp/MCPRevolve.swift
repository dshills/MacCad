import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    private enum RevolveAxisSource: String, CaseIterable, Decodable {
        case sketchX, sketchY, constructionLine, referenceEdge
    }

    static var revolveTool: Tool {
        let edge: Object = ["type": "object", "properties": ["body": string, "featureID": string, "reference": string],
                            "required": ["body", "reference"], "additionalProperties": false]
        let axis: Object = ["type": "object",
                            "properties": ["type": choice(RevolveAxisSource.allCases.map(\.rawValue)), "entity": string, "edge": edge],
                            "required": ["type"], "additionalProperties": false]
        return tool("revolve", "Stage a native Revolve as a new body, Join, or Cut. Use signed degrees and a sketch or persistent straight edge axis. Set symmetric to true to sweep half the total angle on each side of the sketch. \(thinWallDescription) Omit profileCurves and profileRegion for a thin wall. Use angleFormula for the angle and formulas for enabled wall and pattern dimensions. Supply ordered targets or capture intersecting stock. Apply or cancel the returned modeling plan.",
                    ["revision": integer, "sketch": string, "axis": axis,
                     "angleDegrees": ["type": "number", "minimum": -360, "maximum": 360], "angleFormula": string, "symmetric": boolean,
                     "thinWallThickness": number, "thinWallPlacement": thinWallPlacements, "thinWallAnchor": string,
                     "formulas": modelingObject(revolveFields.mapValues { _ in string }, requiring: []),
                     "mode": choice(["newBody", "join", "cut"]), "target": string, "targets": strings,
                     "captureTargets": boolean, "primaryTarget": string, "profileCurves": strings,
                     "profileRegion": object, "pattern": cutPatternSelector, "name": string],
                    requiring: ["revision", "sketch", "axis", "angleDegrees"])
    }

    func revolve(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService) async throws -> Feature {
        let sketch: CADID = try args.required("sketch")
        let mode: ExtrudeParameters.Mode = try args.optional("mode") ?? .newBody
        let degrees: Double = try args.required("angleDegrees")
        let symmetric: Bool = try args.optional("symmetric") ?? false
        let (axis, axisInput) = try revolveAxis(Arguments(values: args.object("axis")), in: part)
        let curveIDs: [CADID]? = try args.optional("profileCurves")
        let region: SketchRegionReference? = try args.optional("profileRegion")
        let pattern = try cutPattern(args)
        let wall = try thinWall(args, sketch: sketch, in: part)
        var parameters = RevolveParameters(angle: degrees * .pi / 180, mode: mode, axis: axis,
                                           profileCurveIDs: curveIDs, pattern: pattern, profileRegion: region,
                                           thinWallThickness: wall.thickness, thinWallPlacement: wall.placement,
                                           thinWallAnchor: wall.anchor, symmetric: symmetric)
        let profile = FeatureInput.profile(sketch)
        let axisInputs = axisInput.map { [$0] } ?? []
        let formula: String? = try args.optional("angleFormula")
        var expressions: [FeatureExpression] = try formula.map {
            [.init(field: .amount, formula: try ParameterFormula($0, unit: part.package.manifest.displayLengthUnit,
                                                                locale: Locale(identifier: "en_US_POSIX")))]
        } ?? []
        expressions += try dimensionExpressions(args, parameters: .revolve(parameters), fields: Self.revolveFields)
        var feature = try Feature(.revolve(parameters), inputs: [profile] + axisInputs, name: args.optional("name"),
                                  expressions: expressions, componentID: part.package.manifest.componentOwner(ofFeature: sketch))
        let capture = try args.optional("captureTargets") ?? false
        let primary: CADID? = try args.optional("primaryTarget")
        guard primary == nil || (capture && mode == .join) else {
            throw MCPFailure("Specify a primaryTarget only for captured Revolve Join.")
        }

        if capture {
            guard args.values["target"] == nil, args.values["targets"] == nil else {
                throw MCPFailure("Capture intersecting stock for Revolve Join or Cut without explicit targets.")
            }
            return try await capturingTargets(for: feature, primary: primary, in: part, geometry: geometry)
        }
        let targets = try extrusionTargets(args, mode: mode, in: part)
        parameters.multipleTargets = targets.count > 1
        feature.parameters = .revolve(parameters)
        feature.inputs = [profile] + targets.map(FeatureInput.target) + axisInputs
        return feature
    }

    private func revolveAxis(_ args: Arguments, in part: PartEvaluation) throws -> (RevolveParameters.Axis, FeatureInput?) {
        let type: RevolveAxisSource = try args.required("type")
        guard (args.values["entity"] != nil) == (type == .constructionLine),
              (args.values["edge"] != nil) == (type == .referenceEdge) else {
            throw MCPFailure("Supply entity for a construction line or edge for a persistent reference edge.")
        }
        switch type {
        case .sketchX: return (.sketchX, nil)
        case .sketchY: return (.sketchY, nil)
        case .constructionLine: return (.constructionLine(try args.required("entity")), nil)
        case .referenceEdge:
            let edge = Arguments(values: try args.object("edge"))
            let id: CADID = try edge.required("body")
            let body = try activeBody(id, in: part, authored: true)
            let producer: CADID? = try edge.optional("featureID")
            guard producer == nil || producer == body.version.featureId else {
                throw MCPFailure("The axis body has a newer feature version. Read its current edge references.")
            }
            let reference: String = try edge.required("reference")
            let key = body.scene.mesh.preferredEdgeReference(reference)
            guard key.isProvenanceKey, body.scene.mesh.edgeReferences.values.contains(key) else {
                throw MCPFailure("Choose a persistent reference edge on the current axis body.")
            }
            return (.referenceEdge, .edge(body.version, key))
        }
    }
}
