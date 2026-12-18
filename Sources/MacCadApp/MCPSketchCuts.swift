import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    func verifiedClosingEdge(_ edge: CADID, sketchID: CADID, before: PartEvaluation, after: PartEvaluation,
                             geometry: GeometryService) async throws -> Object {
        guard let solved = after.sketches[sketchID]?.solution.sketch,
              let entity = solved.entities.first(where: { $0.id == edge }),
              case .line(let start, let end) = entity.curve else { throw MCPFailure("The repaired sketch has no closing line.") }
        try await Self.runDetached { try solved.validateClosedProfile() }
        for feature in before.package.manifest.features where before.invalidProfile(for: feature.id)?.sketch == sketchID {
            guard after.states[feature.id] == .valid else {
                throw MCPFailure(after.states[feature.id]?.message ?? "The repaired sketch did not restore \(feature.name).")
            }
        }
        try await solved.validateClosingSolid(using: geometry)
        let joints = solved.constraints.filter { $0.kind == .coincident && $0.refs.contains { $0.entityId == edge } }
        return ["entityID": edge.description, "startMM": [start.x, start.y], "endMM": [end.x, end.y], "constraintIDs": joints.map(\.id.description)]
    }

    func releasedSketchConstraints(_ released: [SketchConstraint], formulas: [SketchDimensionField: ParameterFormula]) -> [Object] {
        released.map {
            ["id": $0.id.description, "kind": $0.kind.rawValue, "formulas": SketchDimensionField.fields(of: $0).compactMap { formulas[$0]?.text }]
        }
    }

    func sketchSpanChange(_ args: Arguments, entity: CADID, draft: SketchDraft,
                          formulas: [SketchDimensionField: ParameterFormula]) async throws -> (draft: SketchDraft, receipt: Object) {
        let type: String = try args.required("type"), cursor = try type == "trim" ? point2(args, "nearMM") : nil
        let role: SketchRef.Role? = try args.optional("endpoint")
        let (solved, span, released, suggestions) = try await Self.runDetached {
            var candidate = draft
            let span: Curve, released: [SketchConstraint], suggestions: [SketchConstraint]
            if let cursor {
                let trim = try candidate.previewTrim(entity, near: cursor)
                span = trim.removed; released = trim.releasedConstraints
                suggestions = try candidate.applyTrim(trim, releasingConstraints: true)
            } else {
                guard let role else { throw SketchError.invalid("Choose the start or end of a line or arc.") }
                let change = try candidate.previewExtend(entity, endpoint: role)
                span = change.added; released = change.releasedConstraints
                suggestions = try candidate.applyExtend(change, releasingConstraints: true)
            }
            let solution = try SketchSolver().solve(candidate, suggestedJoints: suggestions)
            guard solution.status.accepted else { throw SketchError.invalid("The changed sketch could not be solved.") }
            return (solution.sketch, span, released, suggestions)
        }
        try Task.checkCancellation()
        let previous = Set(draft.entities.map(\.id)), accepted = Set(solved.constraints.map(\.id))
        let pieces = solved.entities.filter { $0.id == entity || !previous.contains($0.id) }
        let joints = suggestions.filter { accepted.contains($0.id) }.map { ["id": $0.id.description, "kind": $0.kind.rawValue] }
        var geometry: Object = ["type": span.kind.rawValue]
        for point in [SketchRef.Role.start, .end, .center, .control1, .control2] {
            if let p = span.point(point) { geometry[point.rawValue] = [p.x, p.y] }
        }
        if case .arc(_, let radius, _, let sweep) = span { geometry["radius"] = radius; geometry["sweepDegrees"] = Self.deg(sweep) }
        return (solved, ["type": type, "entity": entity.description, "spanMM": geometry, "retainedIDs": pieces.map(\.id.description),
                         "joints": joints, "releasedConstraints": releasedSketchConstraints(released, formulas: formulas)])
    }
}
