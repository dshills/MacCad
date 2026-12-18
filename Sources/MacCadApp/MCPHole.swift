import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static var holeTool: Tool {
        let centers = array(string, min: 1, max: HoleParameters.sketchCenterCount.upperBound)
        let stocks = array(string, min: 1, max: HoleParameters.sketchTargetCount.upperBound)
        let placement = modelingObject([
            "type": choice(["sketchPlane", "face"]), "sketch": string, "centers": centers,
            "direction": choice(HoleParameters.SketchDirection.self), "face": faceSelector, "center": coordinates,
            "layout": modelingObject(["sketch": string, "centers": centers], requiring: ["sketch", "centers"]),
            "pitchCircle": uniformObject(["diameter", "seedAngleDegrees"]), "origin": choice(HoleParameters.PlacementOrigin.self)
        ], requiring: ["type"])
        let depth = modelingObject(["type": choice(["blind", "throughAll", "toFace"]), "distance": number,
                                    "drillPointAngleDegrees": number, "face": faceSelector, "endOffset": number], requiring: ["type"])
        let entrance = modelingObject(["type": choice(["standard", "counterbore", "countersink"]),
                                       "diameter": number, "depth": number, "angleDegrees": number], requiring: ["type"])
        let preset = modelingObject(["size": choice(HolePreset.Size.self), "kind": choice(HolePreset.Kind.self)], requiring: ["size", "kind"])
        return tool("hole", "Preview a native Hole on a face or from a sketch plane. Choose diameter or preset. A socketHeadClearance preset supplies the shaft diameter and matching counterbore from the hardware catalog. Omit diameter, entrance and their formulas for this preset. Other holes accept an optional entrance of type counterbore (diameter and depth) or countersink (diameter and included angleDegrees). Bind formulas with entranceDiameter, entranceDepth or entranceAngle. Sketch-plane holes use ordered targets or captureTargets and blind or throughAll depth. The cutter starts once at the sketch plane, including any air gaps in the seat and blind depth. Face holes use the selected face's body and may specify additionalTargets. Rotate a rectangular pattern of single-center face holes with pattern.angleDegrees or formulas.gridAngle. Lengths use millimeters, angles use degrees. Apply or cancel the returned modeling plan.",
                    ["revision": integer, "placement": placement, "depth": depth, "diameter": number, "preset": preset,
                     "targets": stocks, "captureTargets": boolean, "additionalTargets": stocks,
                     "entrance": entrance, "pattern": cutPatternSelector, "omittedPositions": patternOmissions,
                     "formulas": formulaObject(holeFormulaFields), "name": string],
                    requiring: ["revision", "placement", "depth"])
    }

    private static let holeFormulaFields = patternFields.merging([
        "centerX": .centerX, "centerY": .centerY, "diameter": .diameter,
        "blindDepth": .blindDepth, "drillPointAngle": .drillPointAngle, "endOffset": .endOffset,
        "entranceDiameter": .entranceDiameter, "entranceDepth": .entranceDepth, "entranceAngle": .entranceAngle,
        "pitchDiameter": .pitchDiameter, "seedAngle": .seedAngle
    ]) { $1 }

    private struct HolePlacement {
        let frame: SketchFrame
        var center: Point2 = .zero, pitchCircle: HoleParameters.PitchCircle?, origin: HoleParameters.PlacementOrigin = .authoredFrame
        var sketch: CADID?, centers: [CADID]?, direction: HoleParameters.SketchDirection?
    }

    private struct HoleDimensions {
        let diameter: Double, preset: HolePreset?, depth: HoleParameters.Depth, end: FeatureInput?
        let endOffset: Double?, drillPointAngle: Double?, entrance: HoleParameters.Entrance
        let pattern: CutPattern?, omissions: Set<HolePatternPosition>

        func parameters(at placement: HolePlacement, multipleTargets: Bool) throws -> Feature.Parameters {
            .hole(try HoleParameters(frame: placement.frame, center: placement.center, diameter: diameter,
                                     depth: depth, entrance: entrance, pattern: pattern, pitchCircle: placement.pitchCircle,
                                     placementOrigin: placement.origin, omittedPositions: omissions,
                                     drillPointAngle: drillPointAngle, sketchCenters: placement.centers, endOffset: endOffset,
                                     preset: preset, multipleTargets: multipleTargets, sketchDirection: placement.direction))
        }
    }

    func hole(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService) async throws -> Feature {
        let dimensions = try holeDimensions(args, in: part), placement = try args.sub("placement")
        switch try placement.required("type") as String {
        case "sketchPlane": return try await sketchPlaneHole(args, placement: placement, dimensions: dimensions, in: part, geometry: geometry)
        case "face": return try await faceHole(args, placement: placement, dimensions: dimensions, in: part, geometry: geometry)
        default: throw MCPFailure("Choose a sketch plane or planar face for the Hole.")
        }
    }

    private func sketchPlaneHole(_ args: Arguments, placement: Arguments, dimensions: HoleDimensions,
                                 in part: PartEvaluation, geometry: GeometryService) async throws -> Feature {
        try placement.requireKeys(["type", "sketch", "centers", "direction"], "Sketch-plane placement accepts a layout, centers, and direction.")
        guard !args.has("additionalTargets") else { throw MCPFailure("Use targets for a sketch-plane Hole.") }
        let id: CADID = try placement.required("sketch")
        guard let layout = part.sketches[id] else { throw MCPFailure("Choose a solved layout sketch for the Hole.") }
        let pose = try HolePlacement(frame: layout.frame, sketch: id, centers: placement.required("centers"),
                                     direction: placement.optional("direction") ?? .normal)
        let capture: Bool = try args.optional("captureTargets") ?? false, explicit: [CADID]? = try args.optional("targets")
        guard capture ? explicit == nil : explicit != nil else {
            throw MCPFailure("Supply ordered targets or request captureTargets for the sketch-plane Hole.")
        }
        let parameters = try dimensions.parameters(at: pose, multipleTargets: false)
        var feature = try Feature(parameters, inputs: [.profile(id)], name: args.optional("name"),
                                  expressions: holeExpressions(args, for: parameters),
                                  componentID: part.package.manifest.componentOwner(ofFeature: id))
        if capture { return try await capturingTargets(for: feature, primary: nil, in: part, geometry: geometry) }
        let targets = try holeTargets(explicit ?? [], in: part, allowed: HoleParameters.sketchTargetCount)
        feature.parameters = try dimensions.parameters(at: pose, multipleTargets: targets.count > 1)
        feature.inputs = targets.map(FeatureInput.target) + [.profile(id)]
        return feature
    }

    private func faceHole(_ args: Arguments, placement: Arguments, dimensions: HoleDimensions,
                          in part: PartEvaluation, geometry: GeometryService) async throws -> Feature {
        try placement.requireKeys(["type", "face", "center", "layout", "pitchCircle", "origin"],
                                  "Face placement accepts an entry face, a center, a layout or a pitch circle, and an origin.")
        guard !args.hasAny(["targets", "captureTargets"]) else {
            throw MCPFailure("Select a face on the entry body and use additionalTargets for stacked stock.")
        }
        let layoutKinds = ["center", "layout", "pitchCircle"].filter(placement.has)
        guard let kind = layoutKinds.first, layoutKinds.count == 1 else {
            throw MCPFailure("Choose one local center, a layout sketch, or a pitch circle.")
        }
        let support = try planarFace(placement.sub("face"), in: part), version = support.body.version
        let frame = try await geometry.frame(of: support.key, on: support.body.scene.solid)
        var pose = try HolePlacement(frame: frame, origin: placement.optional("origin") ?? .authoredFrame)
        switch kind {
        case "center": pose.center = try point2(placement, "center")
        case "layout":
            let layout = try placement.sub("layout")
            pose.sketch = try layout.required("sketch"); pose.centers = try layout.required("centers")
        default:
            let pitch = try placement.sub("pitchCircle")
            pose.pitchCircle = try .init(diameter: pitch.required("diameter"), seedAngle: pitch.radians("seedAngleDegrees"))
        }
        let targets = try holeTargets(args.optional("additionalTargets") ?? [], in: part, excluding: [version.bodyId],
                                      allowed: 0...(HoleParameters.targetCount.upperBound - 1))
        var inputs: [FeatureInput] = [.target(version), support.input] + targets.map(FeatureInput.target)
        if let end = dimensions.end { inputs.append(end) }
        if let sketch = pose.sketch { inputs.append(.profile(sketch)) }
        let parameters = try dimensions.parameters(at: pose, multipleTargets: !targets.isEmpty)
        return try Feature(parameters, inputs: inputs, name: args.optional("name"),
                           expressions: holeExpressions(args, for: parameters),
                           componentID: part.package.manifest.componentOwner(ofBody: version.bodyId))
    }

    private func holeDimensions(_ args: Arguments, in part: PartEvaluation) throws -> HoleDimensions {
        let preset: HolePreset? = try args.optional("preset"), customDiameter: Double? = try args.optional("diameter")
        guard let diameter = preset?.diameter ?? customDiameter, preset == nil || customDiameter == nil else {
            throw MCPFailure("Choose one shaft diameter or catalog preset.")
        }
        let depthArgs = try args.sub("depth"), depth: HoleParameters.Depth
        var drillPoint: Double?, end: FeatureInput?, offset: Double?
        switch try depthArgs.required("type") as String {
        case "blind":
            try depthArgs.requireKeys(["type", "distance", "drillPointAngleDegrees"], "Blind depth accepts a distance and a drill point angle.")
            depth = .blind(try depthArgs.required("distance")); drillPoint = try depthArgs.optionalRadians("drillPointAngleDegrees")
        case "throughAll":
            try depthArgs.requireKeys(["type"], "Through All sets the depth from the stock."); depth = .throughAll
        case "toFace":
            try depthArgs.requireKeys(["type", "face", "endOffset"], "To Face accepts an end face and an optional end offset.")
            depth = .toFace; end = try planarFace(depthArgs.sub("face"), in: part).input; offset = try depthArgs.optional("endOffset")
        default: throw MCPFailure("Choose Blind, Through All, or To Face.")
        }
        let omissions: [HolePatternPosition] = try args.optional("omittedPositions") ?? []
        guard Set(omissions).count == omissions.count else { throw MCPFailure("Omit each hole pattern position at most once.") }
        return try .init(diameter: diameter, preset: preset, depth: depth, end: end, endOffset: offset, drillPointAngle: drillPoint,
                         entrance: holeEntrance(args, preset: preset), pattern: cutPattern(args), omissions: Set(omissions))
    }

    private func holeEntrance(_ args: Arguments, preset: HolePreset?) throws -> HoleParameters.Entrance {
        if let seat = preset?.socketHeadEntrance {
            guard !args.has("entrance") else { throw MCPFailure("Omit entrance for socketHeadClearance. The catalog supplies the counterbore.") }
            return seat
        }
        guard args.has("entrance") else { return .standard }
        let entry = try args.sub("entrance")
        switch try entry.required("type") as String {
        case "standard": try entry.requireKeys(["type"], "A standard Hole has a straight shaft."); return .standard
        case "counterbore":
            try entry.requireKeys(["type", "diameter", "depth"], "A counterbore accepts a diameter and a depth.")
            return try .counterbore(diameter: entry.required("diameter"), depth: entry.required("depth"))
        case "countersink":
            try entry.requireKeys(["type", "diameter", "angleDegrees"], "A countersink accepts a diameter and an included angle.")
            return try .countersink(diameter: entry.required("diameter"), angle: entry.radians("angleDegrees"))
        default: throw MCPFailure("Choose a standard Hole, counterbore, or countersink.")
        }
    }

    private func holeTargets(_ ids: [CADID], in part: PartEvaluation, excluding: Set<CADID> = [], allowed: ClosedRange<Int>) throws -> [BodyVersion] {
        let unique = Set(ids)
        guard allowed.contains(ids.count), unique.count == ids.count, excluding.isDisjoint(with: unique) else {
            throw MCPFailure("Choose from \(allowed.lowerBound) to \(allowed.upperBound) distinct target bodies for this Hole.")
        }
        return try ids.map { try activeBody($0, in: part, authored: true).version }
    }

    private func holeExpressions(_ args: Arguments, for parameters: Feature.Parameters) throws -> [FeatureExpression] {
        try parseFormulas(args, fields: Self.holeFormulaFields, active: Set(parameters.expressionFields.map(\.0))) {
            "Hole formula \($0) requires an enabled dimension."
        }
    }
}
