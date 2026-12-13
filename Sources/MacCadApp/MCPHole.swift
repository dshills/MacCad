import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static var holeTool: Tool {
        let centers: Object = ["type": "array", "items": string, "minItems": 1,
                                "maxItems": HoleParameters.sketchCenterCount.upperBound]
        let stocks: Object = ["type": "array", "items": string, "minItems": 1,
                               "maxItems": HoleParameters.sketchTargetCount.upperBound]
        let placement = modelingObject([
            "type": choice(["sketchPlane", "face"]), "sketch": string, "centers": centers,
            "direction": choice(HoleParameters.SketchDirection.allCases.map(\.rawValue)),
            "face": faceSelector, "center": coordinates,
            "layout": modelingObject(["sketch": string, "centers": centers], requiring: ["sketch", "centers"]),
            "pitchCircle": modelingObject(["diameter": number, "seedAngleDegrees": number],
                                          requiring: ["diameter", "seedAngleDegrees"]),
            "origin": choice(HoleParameters.PlacementOrigin.allCases.map(\.rawValue))
        ], requiring: ["type"])
        let depth = modelingObject([
            "type": choice(["blind", "throughAll", "toFace"]),
            "distance": number, "drillPointAngleDegrees": number, "face": faceSelector, "endOffset": number
        ], requiring: ["type"])
        let entrance = modelingObject([
            "type": choice(["standard", "counterbore", "countersink"]), "diameter": number,
            "depth": number, "angleDegrees": number
        ], requiring: ["type"])
        let preset = modelingObject([
            "size": choice(HolePreset.Size.allCases.map(\.rawValue)),
            "kind": choice(HolePreset.Kind.allCases.map(\.rawValue))
        ], requiring: ["size", "kind"])
        let formulas = modelingObject(Dictionary(uniqueKeysWithValues: holeFormulaFields.keys.map { ($0, string) }), requiring: [])
        return tool("hole", "Preview a native Hole on a face or from a sketch plane. Choose diameter or preset. A socketHeadClearance preset supplies the shaft diameter and matching counterbore from the hardware catalog. Omit diameter, entrance and their formulas for this preset. Other holes accept an optional entrance of type counterbore (diameter and depth) or countersink (diameter and included angleDegrees). Bind formulas with entranceDiameter, entranceDepth or entranceAngle. Sketch-plane holes use ordered targets or captureTargets and blind or throughAll depth. The cutter starts once at the sketch plane, including any air gaps in the seat and blind depth. Face holes use the selected face's body and may specify additionalTargets. Lengths use millimeters, angles use degrees. Apply or cancel the returned modeling plan.",
                    ["revision": integer, "placement": placement, "depth": depth, "diameter": number, "preset": preset,
                     "targets": stocks, "captureTargets": boolean, "additionalTargets": stocks,
                     "entrance": entrance, "pattern": cutPatternSelector,
                     "omittedPositions": patternOmissions,
                     "formulas": formulas, "name": string],
                    requiring: ["revision", "placement", "depth"])
    }

    private static let holeFormulaFields: [String: ModelInputError.Field] = [
        "centerX": .centerX, "centerY": .centerY, "diameter": .diameter,
        "blindDepth": .blindDepth, "drillPointAngle": .drillPointAngle, "endOffset": .endOffset,
        "entranceDiameter": .entranceDiameter, "entranceDepth": .entranceDepth, "entranceAngle": .entranceAngle,
        "pitchDiameter": .pitchDiameter, "seedAngle": .seedAngle, "columns": .columns, "rows": .rows,
        "columnSpacing": .columnSpacing, "rowSpacing": .rowSpacing, "instances": .instances,
        "patternCenterX": .patternCenterX, "patternCenterY": .patternCenterY, "sweep": .sweep
    ]

    private struct HolePlacement {
        let frame: SketchFrame
        var center: Point2 = .zero
        var pitchCircle: HoleParameters.PitchCircle?
        var origin: HoleParameters.PlacementOrigin = .authoredFrame
        var sketch: CADID?
        var centers: [CADID]?
        var direction: HoleParameters.SketchDirection?
    }

    private struct HoleDimensions {
        let diameter: Double
        let preset: HolePreset?
        let depth: HoleParameters.Depth
        let end: FeatureInput?
        let endOffset: Double?
        let drillPointAngle: Double?
        let entrance: HoleParameters.Entrance
        let pattern: CutPattern?
        let omissions: Set<HolePatternPosition>

        func parameters(at placement: HolePlacement, multipleTargets: Bool) throws -> Feature.Parameters {
            .hole(try HoleParameters(frame: placement.frame, center: placement.center, diameter: diameter,
                                    depth: depth, entrance: entrance, pattern: pattern, pitchCircle: placement.pitchCircle,
                                    placementOrigin: placement.origin, omittedPositions: omissions,
                                    drillPointAngle: drillPointAngle, sketchCenters: placement.centers, endOffset: endOffset,
                                    preset: preset, multipleTargets: multipleTargets, sketchDirection: placement.direction))
        }
    }

    func hole(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService) async throws -> Feature {
        let dimensions = try holeDimensions(args, in: part)
        let placement = Arguments(values: try args.object("placement"))
        switch try placement.required("type") as String {
        case "sketchPlane":
            return try await sketchPlaneHole(args, placement: placement, dimensions: dimensions, in: part, geometry: geometry)
        case "face":
            return try await faceHole(args, placement: placement, dimensions: dimensions, in: part, geometry: geometry)
        default: throw MCPFailure("Choose a sketch plane or planar face for the Hole.")
        }
    }

    private func sketchPlaneHole(_ args: Arguments, placement: Arguments, dimensions: HoleDimensions,
                                 in part: PartEvaluation, geometry: GeometryService) async throws -> Feature {
        try requireHoleKeys(placement, ["type", "sketch", "centers", "direction"], "Sketch-plane placement accepts a layout, centers, and direction.")
        guard args.values["additionalTargets"] == nil else { throw MCPFailure("Use targets for a sketch-plane Hole.") }
        let id: CADID = try placement.required("sketch")
        guard let layout = part.sketches[id] else { throw MCPFailure("Choose a solved layout sketch for the Hole.") }
        let pose = try HolePlacement(frame: layout.frame, sketch: id, centers: placement.required("centers"),
                                     direction: placement.optional("direction") ?? .normal)
        let capture: Bool = try args.optional("captureTargets") ?? false
        let explicit: [CADID]? = try args.optional("targets")
        guard capture ? explicit == nil : explicit != nil else {
            throw MCPFailure("Supply ordered targets or request captureTargets for the sketch-plane Hole.")
        }

        let parameters = try dimensions.parameters(at: pose, multipleTargets: false)
        let expressions = try holeExpressions(args, for: parameters)
        let component = part.package.manifest.componentOwner(ofFeature: id)
        var feature = try Feature(parameters, inputs: [.profile(id)], name: args.optional("name"),
                                  expressions: expressions, componentID: component)
        if capture { return try await capturingTargets(for: feature, primary: nil, in: part, geometry: geometry) }
        let targets = try holeTargets(explicit ?? [], in: part, allowed: HoleParameters.sketchTargetCount)
        feature.parameters = try dimensions.parameters(at: pose, multipleTargets: targets.count > 1)
        feature.inputs = targets.map(FeatureInput.target) + [.profile(id)]
        return feature
    }

    private func faceHole(_ args: Arguments, placement: Arguments, dimensions: HoleDimensions,
                          in part: PartEvaluation, geometry: GeometryService) async throws -> Feature {
        try requireHoleKeys(placement, ["type", "face", "center", "layout", "pitchCircle", "origin"],
                            "Face placement accepts an entry face, a center, a layout or a pitch circle, and an origin.")
        guard args.values["targets"] == nil, args.values["captureTargets"] == nil else {
            throw MCPFailure("Select a face on the entry body and use additionalTargets for stacked stock.")
        }
        let layoutKinds = ["center", "layout", "pitchCircle"].filter { placement.values[$0] != nil }
        guard let kind = layoutKinds.first, layoutKinds.count == 1 else {
            throw MCPFailure("Choose one local center, a layout sketch, or a pitch circle.")
        }
        let support = try planarFace(Arguments(values: placement.object("face")), in: part)
        let version = support.body.version
        let frame = try await geometry.frame(of: support.key, on: support.body.scene.solid)
        var pose = try HolePlacement(frame: frame, origin: placement.optional("origin") ?? .authoredFrame)
        switch kind {
        case "center":
            pose.center = try point2(placement, "center")
        case "layout":
            let layout = Arguments(values: try placement.object("layout"))
            pose.sketch = try layout.required("sketch")
            pose.centers = try layout.required("centers")
        default:
            let pitch = Arguments(values: try placement.object("pitchCircle"))
            pose.pitchCircle = try .init(diameter: pitch.required("diameter"), seedAngle: holeRadians(pitch, "seedAngleDegrees"))
        }
        let additional: [CADID]? = try args.optional("additionalTargets")
        let targets = try holeTargets(additional ?? [], in: part, excluding: [version.bodyId],
                                      allowed: 0...(HoleParameters.targetCount.upperBound - 1))
        var inputs: [FeatureInput] = [.target(version), support.input]
        inputs += targets.map(FeatureInput.target)
        if let end = dimensions.end { inputs.append(end) }
        if let sketch = pose.sketch { inputs.append(.profile(sketch)) }
        let parameters = try dimensions.parameters(at: pose, multipleTargets: !targets.isEmpty)
        let expressions = try holeExpressions(args, for: parameters)
        return try Feature(parameters, inputs: inputs, name: args.optional("name"), expressions: expressions,
                           componentID: part.package.manifest.componentOwner(ofBody: version.bodyId))
    }

    private func holeDimensions(_ args: Arguments, in part: PartEvaluation) throws -> HoleDimensions {
        let preset: HolePreset? = try args.optional("preset")
        let customDiameter: Double? = try args.optional("diameter")
        guard let diameter = preset?.diameter ?? customDiameter, preset == nil || customDiameter == nil else {
            throw MCPFailure("Choose one shaft diameter or catalog preset.")
        }
        let depthArgs = Arguments(values: try args.object("depth"))
        let depth: HoleParameters.Depth
        let drillPoint: Double?
        let end: FeatureInput?
        let offset: Double?
        switch try depthArgs.required("type") as String {
        case "blind":
            try requireHoleKeys(depthArgs, ["type", "distance", "drillPointAngleDegrees"], "Blind depth accepts a distance and a drill point angle.")
            depth = .blind(try depthArgs.required("distance"))
            let angle: Double? = try depthArgs.optional("drillPointAngleDegrees")
            drillPoint = angle.map { $0 * (.pi / 180) }
            end = nil; offset = nil
        case "throughAll":
            try requireHoleKeys(depthArgs, ["type"], "Through All sets the depth from the stock.")
            depth = .throughAll; drillPoint = nil; end = nil; offset = nil
        case "toFace":
            try requireHoleKeys(depthArgs, ["type", "face", "endOffset"], "To Face accepts an end face and an optional end offset.")
            depth = .toFace; drillPoint = nil
            end = try planarFace(Arguments(values: depthArgs.object("face")), in: part).input
            offset = try depthArgs.optional("endOffset")
        default: throw MCPFailure("Choose Blind, Through All, or To Face.")
        }
        let omissions: [HolePatternPosition] = try args.optional("omittedPositions") ?? []
        guard Set(omissions).count == omissions.count else { throw MCPFailure("Omit each hole pattern position at most once.") }
        return try .init(diameter: diameter, preset: preset, depth: depth, end: end, endOffset: offset,
                         drillPointAngle: drillPoint, entrance: holeEntrance(args, preset: preset), pattern: cutPattern(args),
                         omissions: Set(omissions))
    }

    private func holeEntrance(_ args: Arguments, preset: HolePreset?) throws -> HoleParameters.Entrance {
        if let seat = preset?.socketHeadEntrance {
            guard args.values["entrance"] == nil else {
                throw MCPFailure("Omit entrance for socketHeadClearance. The catalog supplies the counterbore.")
            }
            return seat
        }
        guard args.values["entrance"] != nil else { return .standard }
        let entry = Arguments(values: try args.object("entrance"))
        switch try entry.required("type") as String {
        case "standard":
            try requireHoleKeys(entry, ["type"], "A standard Hole has a straight shaft.")
            return .standard
        case "counterbore":
            try requireHoleKeys(entry, ["type", "diameter", "depth"], "A counterbore accepts a diameter and a depth.")
            return try .counterbore(diameter: entry.required("diameter"), depth: entry.required("depth"))
        case "countersink":
            try requireHoleKeys(entry, ["type", "diameter", "angleDegrees"], "A countersink accepts a diameter and an included angle.")
            return try .countersink(diameter: entry.required("diameter"), angle: holeRadians(entry, "angleDegrees"))
        default: throw MCPFailure("Choose a standard Hole, counterbore, or countersink.")
        }
    }

    private func holeTargets(_ ids: [CADID], in part: PartEvaluation, excluding: Set<CADID> = [],
                             allowed: ClosedRange<Int>) throws -> [BodyVersion] {
        let unique = Set(ids)
        guard allowed.contains(ids.count), unique.count == ids.count, excluding.isDisjoint(with: unique) else {
            throw MCPFailure("Choose from \(allowed.lowerBound) to \(allowed.upperBound) distinct target bodies for this Hole.")
        }
        return try ids.map { try activeBody($0, in: part, authored: true).version }
    }

    private func holeExpressions(_ args: Arguments, for parameters: Feature.Parameters) throws -> [FeatureExpression] {
        let formulas: [String: String] = try args.optional("formulas") ?? [:]
        let active = Set(parameters.expressionFields.map(\.0))
        return try formulas.sorted { $0.key < $1.key }.map { name, value in
            guard let field = Self.holeFormulaFields[name], active.contains(field) else {
                throw MCPFailure("Hole formula \(name) requires an enabled dimension.")
            }
            return .init(field: field, formula: try ParameterFormula(value, unit: .mm, locale: Locale(identifier: "en_US_POSIX")))
        }
    }

    private func requireHoleKeys(_ args: Arguments, _ keys: Set<String>, _ message: String) throws {
        guard Set(args.values.keys).isSubset(of: keys) else { throw MCPFailure(message) }
    }

    private func holeRadians(_ args: Arguments, _ field: String) throws -> Double {
        let degrees: Double = try args.required(field)
        return degrees * (.pi / 180)
    }
}
