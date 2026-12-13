import MacCadCore
import MacCadSketch

extension MacCadMCP {
    /// Re-evaluate the tool against the stock present at this point in history.
    /// The evaluator resolves expressions and restricts candidates to the owning component.
    func capturingTargets(for original: Feature, primary: CADID?, in part: PartEvaluation,
                          geometry: GeometryService) async throws -> Feature {
        guard original.enabled else { throw MCPFailure("Enable the feature before capturing stock.") }
        let joins: Bool
        switch original.parameters {
        case .extrude(let p) where p.mode != .newBody && p.extent != .toFace:
            joins = p.mode == .join
        case .revolve(let p) where p.mode != .newBody:
            joins = p.mode == .join
        case .hole where original.isSketchPlaneHole:
            joins = false
        default:
            throw MCPFailure("Capture supports fixed-depth or Through All cuts, fixed-depth joins, Revolve cuts and joins, and sketch-plane holes.")
        }
        guard primary == nil || joins else { throw MCPFailure("Only a Join can have a primaryTarget.") }

        var feature = original
        feature.outputs = []
        feature.inputs.removeAll { if case .target = $0 { true } else { false } }
        var targets = try await PartEvaluator(geometry: geometry).captureIntersectedProfileTargets(feature, in: part)
        try Task.checkCancellation()
        guard !targets.isEmpty else { throw MCPFailure("The feature has no measurable overlap with earlier stock.") }
        if joins, let preferred = primary ?? original.profileOperationTargets.first?.bodyId {
            if let index = targets.firstIndex(where: { $0.bodyId == preferred }) {
                let first = targets.remove(at: index)
                targets.insert(first, at: 0)
            } else if primary != nil {
                throw MCPFailure("The primary target was not captured by this Join.")
            }
        }
        let multiple = targets.count > 1
        switch feature.parameters {
        case .extrude(var parameters):
            parameters.multipleTargets = multiple
            feature.parameters = .extrude(parameters)
        case .revolve(var parameters):
            parameters.multipleTargets = multiple
            feature.parameters = .revolve(parameters)
        case .hole(let p):
            feature.parameters = .hole(try HoleParameters(frame: p.frame, center: p.center, diameter: p.diameter,
                depth: p.depth, entrance: p.entrance, drillPointAngle: p.drillPointAngle, sketchCenters: p.sketchCenters, preset: p.preset,
                multipleTargets: multiple, sketchDirection: p.sketchDirection))
        default: throw MCPFailure("This feature has no capturable stock.")
        }
        feature.inputs.insert(contentsOf: targets.map(FeatureInput.target), at: feature.isSketchPlaneHole ? 0 : 1)
        return feature
    }
}
