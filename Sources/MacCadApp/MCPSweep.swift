import Foundation
import MacCadCore
import MacCadSketch
import simd

extension MacCadMCP {
    static var sweepTool: Tool {
        tool("sweep", "Preview a solid or hollow Sweep with a circle, rectangle, rounded rectangle or convex polygon (3 to 16 sides, vertex average at the path start). Polygon walls offset perpendicular to each side. Supply a section sketch, path sketch and either ordered segments or startSegment to trace a connected route. Path arcs accept signed sweepDegrees including ±180 and ±270. Use a circle for a complete turn. For Join or Cut pass one target. Set wallThickness to the total thickness in mm. Choose wallPlacement inward (default) to hold the exterior, centered to split the wall, or outward to hold the opening. Use replace for the complete definition of a saved sweep on its original stock.",
             ["revision": integer, "section": string, "path": string, "segments": strings, "startSegment": string,
              "mode": choice(ExtrudeParameters.Mode.self), "target": string, "featureID": string,
              "wallThickness": number, "wallPlacement": choice(SweepParameters.WallPlacement.self),
              "wallFormula": string, "replace": string, "name": string],
             requiring: ["revision", "section", "path"])
    }

    func sweepFeature(_ args: Arguments, in part: PartEvaluation) throws -> Feature {
        let section: CADID = try args.required("section"), path: CADID = try args.required("path")
        let (source, saved) = try replaceContext(args, in: part, message: "Choose an active Sweep to replace.") {
            if case .sweep = $0 { true } else { false }
        }
        guard section != path, let profile = source.sketches[section], let route = source.sketches[path],
              let shape = SweepParameters.sectionProfile(in: profile.solution.sketch) else {
            throw MCPFailure("Choose a circle, rectangle, rounded rectangle or convex polygon section and a separate path sketch.")
        }
        let mode: ExtrudeParameters.Mode = try args.optional("mode") ?? .newBody
        let target = try extrusionTargets(args, mode: mode, in: source).first
        if let expected: CADID = try args.optional("featureID"), target?.featureId != expected {
            throw MCPFailure("The target version does not match the sweep input.")
        }
        let segments: [CADID], closesAtStation: Bool
        if let first: CADID = try args.optional("startSegment") {
            guard !args.has("segments") else { throw MCPFailure("Choose a traced route or an explicit segment list.") }
            let offset = profile.frame.world(shape.center) - route.frame.origin
            let center = Point2(simd_dot(offset, route.frame.xDirection), simd_dot(offset, route.frame.yDirection))
            (segments, closesAtStation) = try source.connectedSweepPath(section: section, path: path, startingAt: first, near: center)
        } else { segments = try args.required("segments"); closesAtStation = false }
        let wall: Double? = try args.optional("wallThickness")
        let parameters = try SweepParameters(pathEntityIds: segments, wallThickness: wall, mode: mode,
                                             closesAtStation: closesAtStation, wallPlacement: args.optional("wallPlacement") ?? .inward)
        var expressions: [FeatureExpression] = []
        if let formula: String = try args.optional("wallFormula") {
            guard wall != nil else { throw MCPFailure("Supply wallThickness to enable a hollow section.") }
            expressions.append(.init(field: .amount, formula: try sketchFormula(formula)))
        }
        let inputs: [FeatureInput] = [.profile(section), .profile(path)] + (target.map { [.target($0)] } ?? [])
        let owner = source.package.manifest.componentOwner(ofFeature: target?.featureId ?? section)
        if let feature = saved, case .sweep(let original) = feature.parameters {
            guard original.mode == mode, feature.inputs.dropFirst(2).elementsEqual(inputs.dropFirst(2)), feature.componentID == owner else {
                throw MCPFailure("Keep the saved sweep mode, target and component.")
            }
        }
        return try updatedFeature(saved, .sweep(parameters), inputs: inputs, expressions: expressions, args: args, componentID: owner)
    }
}
