import Foundation
import MacCadCore
import MacCadSketch
import simd

extension MacCadMCP {
    static var sweepTool: Tool {
        tool("sweep", "Preview a solid or hollow Sweep with a circle, rectangle, rounded rectangle or convex polygon (3 to 16 sides, vertex average at the path start). Polygon walls offset perpendicular to each side. Supply a section sketch, path sketch and either ordered segments or startSegment to trace a connected route. Path arcs accept signed sweepDegrees including ±180 and ±270. Use a circle for a complete turn. For Join or Cut pass one target. Set wallThickness to the total thickness in mm. Choose wallPlacement inward (default) to hold the exterior, centered to split the wall, or outward to hold the opening. Use replace for the complete definition of a saved sweep on its original stock.",
             ["revision": integer, "section": string, "path": string, "segments": strings, "startSegment": string,
              "mode": choice(ExtrudeParameters.Mode.allCases.map(\.rawValue)), "target": string, "featureID": string,
              "wallThickness": number, "wallPlacement": choice(SweepParameters.WallPlacement.allCases.map(\.rawValue)),
              "wallFormula": string, "replace": string, "name": string],
             requiring: ["revision", "section", "path"])
    }

    func sweepFeature(_ args: Arguments, in part: PartEvaluation) throws -> Feature {
        let section: CADID = try args.required("section"), path: CADID = try args.required("path")
        let source: PartEvaluation
        var saved: Feature?
        if let id: CADID = try args.optional("replace") {
            guard let feature = part.package.manifest.features.first(where: { $0.id == id }),
                  feature.enabled, case .sweep = feature.parameters,
                  let prefix = part.historyPrefix(before: id) else {
                throw MCPFailure("Choose an active Sweep to replace.")
            }
            source = prefix
            saved = feature
        } else {
            source = part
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
        let segments: [CADID]
        var closesAtStation = false
        if let first: CADID = try args.optional("startSegment") {
            guard args.values["segments"] == nil else { throw MCPFailure("Choose a traced route or an explicit segment list.") }
            let offset = profile.frame.world(shape.center) - route.frame.origin
            let center = Point2(simd_dot(offset, route.frame.xDirection), simd_dot(offset, route.frame.yDirection))
            (segments, closesAtStation) = try source.connectedSweepPath(section: section, path: path, startingAt: first, near: center)
        } else {
            segments = try args.required("segments")
        }
        let wall: Double? = try args.optional("wallThickness")
        let placement: SweepParameters.WallPlacement = try args.optional("wallPlacement") ?? .inward
        let parameters = try SweepParameters(pathEntityIds: segments, wallThickness: wall, mode: mode,
                                             closesAtStation: closesAtStation, wallPlacement: placement)
        var expressions: [FeatureExpression] = []
        if let formula: String = try args.optional("wallFormula") {
            guard wall != nil else { throw MCPFailure("Supply wallThickness to enable a hollow section.") }
            expressions.append(.init(field: .amount, formula: try sketchFormula(formula)))
        }
        var inputs: [FeatureInput] = [.profile(section), .profile(path)]
        if let target { inputs.append(.target(target)) }
        let name: String? = try args.optional("name")
        let owner = source.package.manifest.componentOwner(ofFeature: target?.featureId ?? section)
        if var feature = saved, case .sweep(let original) = feature.parameters {
            guard original.mode == mode, feature.inputs.dropFirst(2).elementsEqual(inputs.dropFirst(2)),
                  feature.componentID == owner else {
                throw MCPFailure("Keep the saved sweep mode, target and component.")
            }
            feature.parameters = .sweep(parameters)
            feature.inputs = inputs
            feature.expressions = expressions
            if let name { feature.name = name }
            return feature
        }
        return Feature(.sweep(parameters), inputs: inputs, name: name, expressions: expressions, componentID: owner)
    }
}
