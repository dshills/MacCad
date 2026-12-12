import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    private static let solidTarget: Object = [
        "revision": integer, "target": string, "featureID": string, "name": string
    ]

    static var booleanTool: Tool {
        var fields = solidTarget
        fields["operation"] = choice(BooleanOperation.allCases.map(\.rawValue))
        fields["tools"] = ["type": "array", "items": string, "minItems": 1,
                           "maxItems": Feature.booleanToolLimit, "uniqueItems": true] as Object
        fields["keepTools"] = boolean
        return tool("boolean", "Preview union, cut or intersect with ordered tool body IDs. The target keeps its ID. Tools are consumed unless keepTools is true. Apply or cancel the plan.",
                    fields, requiring: ["revision", "target", "operation", "tools"])
    }

    private static var supportFields: Object {
        var fields = solidTarget
        fields["plane"] = choice(DatumPlane.allCases.map(\.rawValue))
        fields["face"] = faceSelector
        return fields
    }

    static var splitBodyTool: Tool {
        var fields = supportFields
        fields["sketch"] = string
        fields["offset"] = number
        fields["offsetFormula"] = string
        fields["result"] = choice(BodySplitParameters.Result.allCases.map(\.rawValue))
        return tool("split_body", "Preview Split Body using exactly one datum plane, planar face or earlier sketch ID. Offset is signed along the normal in mm, default zero. Result defaults to both. Apply or cancel the plan.",
                    fields, requiring: ["revision", "target"])
    }

    private static let patternFields: [String: ModelInputError.Field] = [
        "columns": .columns, "rows": .rows, "columnSpacing": .columnSpacing, "rowSpacing": .rowSpacing,
        "instances": .instances, "patternCenterX": .patternCenterX, "patternCenterY": .patternCenterY, "sweep": .sweep
    ]

    static var bodyPatternTool: Tool {
        var fields = supportFields
        fields["pattern"] = cutPatternSelector
        fields["result"] = choice(BodyCopyResult.allCases.map(\.rawValue))
        fields["formulas"] = modelingObject(patternFields.mapValues { _ in string }, requiring: [])
        return tool("body_pattern", "Preview a rectangular or circular pattern of a solid on one datum plane or planar face. Counts include the source. Supply lengths in mm, sweepDegrees in degrees. Default newBody, or joinSource for overlapping copies. Apply or cancel the plan.",
                    fields, requiring: ["revision", "target", "pattern"])
    }

    private func solidTarget(_ args: Arguments, in part: PartEvaluation) throws -> BodyVersion {
        let target = try activeBody(args.required("target"), in: part, authored: true).version
        if let expected: CADID = try args.optional("featureID"), expected != target.featureId {
            throw MCPFailure("The target body has changed. Read its current feature version.")
        }
        return target
    }

    func booleanFeature(_ args: Arguments, in part: PartEvaluation) throws -> Feature {
        let target = try solidTarget(args, in: part)
        let ids: [CADID] = try args.required("tools")
        guard (1...Feature.booleanToolLimit).contains(ids.count), Set(ids).count == ids.count,
              !ids.contains(target.bodyId) else {
            throw MCPFailure("Choose distinct tool bodies other than the target.")
        }
        let tools = try ids.map { try activeBody($0, in: part, authored: true).version }
        return try Feature(.boolean(args.required("operation"), keepTool: args.optional("keepTools") ?? false),
                           inputs: [.target(target)] + tools.map(FeatureInput.tool), name: args.optional("name"),
                           componentID: part.package.manifest.componentOwner(ofFeature: target.featureId))
    }

    func splitBody(_ args: Arguments, in part: PartEvaluation) throws -> Feature {
        let target = try solidTarget(args, in: part)
        guard ["plane", "face", "sketch"].filter({ args.values[$0] != nil }).count == 1 else {
            throw MCPFailure("Choose exactly one datum plane, planar face or sketch for Split Body.")
        }
        let support: FeatureInput
        if let plane: DatumPlane = try args.optional("plane") {
            support = .datum(plane)
        } else if let sketch: CADID = try args.optional("sketch") {
            guard part.sketches[sketch] != nil else { throw MCPFailure("Choose an earlier solved sketch.") }
            support = .profile(sketch)
        } else {
            support = try planarFace(Arguments(values: args.object("face")), in: part).input
        }
        let parameters = try BodySplitParameters(offset: args.optional("offset") ?? 0, result: args.optional("result") ?? .both)
        let formula: String? = try args.optional("offsetFormula")
        let expressions: [FeatureExpression] = try formula.map {
            [.init(field: .amount, formula: try ParameterFormula($0, unit: .mm, locale: Locale(identifier: "en_US_POSIX")))]
        } ?? []
        return try Feature(.bodySplit(parameters), inputs: [.target(target), support], name: args.optional("name"),
                           expressions: expressions, componentID: part.package.manifest.componentOwner(ofFeature: target.featureId))
    }

    func bodyPattern(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService) async throws -> Feature {
        let target = try solidTarget(args, in: part)
        guard (args.values["plane"] != nil) != (args.values["face"] != nil) else {
            throw MCPFailure("Choose exactly one datum plane or planar face for Body Pattern.")
        }
        guard let pattern = try cutPattern(args) else { throw MCPFailure("Choose a rectangular or circular pattern.") }
        let result: BodyCopyResult = try args.optional("result") ?? .newBody
        var inputs: [FeatureInput] = [.target(target)]
        let parameters: Feature.Parameters
        if let plane: DatumPlane = try args.optional("plane") {
            parameters = .bodyPattern(try .init(plane: plane, pattern: pattern, result: result))
        } else {
            let face = try planarFace(Arguments(values: args.object("face")), in: part)
            let frame = try await geometry.patternFaceFrame(of: face.key, on: face.body.scene.solid)
            parameters = .bodyPattern(try .init(faceFrame: frame, pattern: pattern, result: result))
            inputs.append(face.input)
        }
        let formulas: [String: String] = try args.optional("formulas") ?? [:]
        let active = Set(parameters.expressionFields.map(\.0))
        let expressions: [FeatureExpression] = try formulas.sorted { $0.key < $1.key }.map { name, value in
            guard let field = Self.patternFields[name], active.contains(field) else {
                throw MCPFailure("Pattern formula \(name) requires an enabled dimension.")
            }
            return .init(field: field, formula: try ParameterFormula(value, unit: .mm, locale: Locale(identifier: "en_US_POSIX")))
        }
        return try Feature(parameters, inputs: inputs, name: args.optional("name"), expressions: expressions,
                           componentID: part.package.manifest.componentOwner(ofFeature: target.featureId))
    }
}
