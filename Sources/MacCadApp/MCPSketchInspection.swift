import Foundation
import MacCadCore
import MacCadSketch
import simd

extension MacCadMCP {
    static var inspectSketchTool: Tool {
        tool("get_sketch", "Inspect a solved sketch in the document or a staged plan. Returns degrees of freedom, world frame and a page of entities (default), constraints or linked patterns. Use entity to isolate one curve, its constraints or its patterns. Patterns return reusable layout values including formula strings and the solved angleDegrees for rectangular grids. Coordinates in mm, angles in degrees. Set expectedDegreesOfFreedom to stop a plan on an unexpected solve.",
             ["sketch": string, "list": choice(["entities", "constraints", "patterns"]), "entity": string,
              "offset": integer, "limit": integer, "expectedDegreesOfFreedom": integer],
             requiring: ["sketch"], readOnly: true)
    }

    func inspectSketch(_ args: Arguments, in part: PartEvaluation) throws -> Object {
        let id: CADID = try args.required("sketch")
        let entity: CADID? = try args.optional("entity")
        let offset: Int = try args.optional("offset") ?? 0, limit: Int = try args.optional("limit") ?? 25
        let list: String = try args.optional("list") ?? "entities"
        let manifest = part.package.manifest
        guard let feature = manifest.features.first(where: { $0.id == id }), let solved = part.sketches[id],
              solved.solution.status.accepted, let freedom = solved.solution.degreesOfFreedom else {
            throw MCPFailure("Choose a sketch with a valid solution.")
        }
        guard offset >= 0, (1...100).contains(limit) else { throw MCPFailure("Use a nonnegative offset and a page size from 1 to 100.") }
        if let expected: Int = try args.optional("expectedDegreesOfFreedom"), expected != freedom {
            throw MCPFailure("Expected \(expected) degrees of freedom, but the sketch has \(freedom).")
        }
        let draft = solved.solution.sketch
        if let entity, !draft.entities.contains(where: { $0.id == entity }) {
            throw MCPFailure("Choose an entity in this sketch.")
        }
        let pose = manifest.componentPlacement(manifest.componentOwner(ofFeature: id)).rigidPose
        let frame = SketchFrame(origin: pose.point(solved.frame.origin), xDirection: pose.rotation.act(solved.frame.xDirection),
                                yDirection: pose.rotation.act(solved.frame.yDirection))
        let total: Int, items: [Object]
        if list == "entities" {
            let entities = draft.entities.filter { entity == nil || $0.id == entity }
            total = entities.count
            let generated = draft.linkedGeneratedEntities
            var sources: [CADID: Object] = [:]
            for case .projectedEdge(let body, let key, let curve) in feature.inputs {
                sources[curve] = ["body": body.bodyId.description, "featureID": body.featureId.description, "reference": key]
            }
            items = entities.dropFirst(min(offset, total)).prefix(limit).map { entity in
                var item = solvedCurve(entity, frame: frame)
                item["projectedFrom"] = sources[entity.id]
                item["linkedOutput"] = generated.contains(entity.id)
                return item
            }
        } else if list == "patterns" {
            let patterns = sketchPatternEntries(draft, expressions: feature.expressions, entity: entity)
            total = patterns.count
            items = Array(patterns.dropFirst(min(offset, total)).prefix(limit))
        } else {
            let constraints = draft.constraints.filter { constraint in
                entity == nil || constraint.refs.contains { $0.entityId == entity }
            }
            total = constraints.count
            var formulas: [SketchDimensionField: String] = [:]
            for expression in feature.expressions {
                if case .sketchDimension(let field) = expression.field { formulas[field] = expression.formula.text }
            }
            items = constraints.dropFirst(min(offset, total)).prefix(limit).map { constraint in
                solvedConstraint(constraint, formulas: formulas)
            }
        }
        let world: Object = ["originMM": vector(frame.origin), "xDirection": vector(frame.xDirection),
                             "yDirection": vector(frame.yDirection), "normal": vector(frame.normal)]
        return ["sketch": id.description, "name": feature.name, "revision": manifest.revision, "frame": world,
                "status": solved.solution.status.rawValue, "degreesOfFreedom": freedom,
                "entityCount": draft.entities.count, "constraintCount": draft.constraints.count,
                "list": list, "offset": offset, "total": total, "items": items]
    }

    func sketchPatternEntries(_ draft: SketchDraft, expressions: [FeatureExpression], entity: CADID? = nil) -> [Object] {
        var bindings: [CADID: [String: String]] = [:]
        for expression in expressions {
            if case .sketchDimension(.pattern(let id, let field)) = expression.field {
                bindings[id, default: [:]][Self.sketchLayoutKey(field)] = expression.formula.text
            }
        }
        func entry(_ id: CADID, _ type: String, sources: [CADID], copies: [CADID], layout: Object) -> Object? {
            if let entity, !sources.contains(entity), !copies.contains(entity) { return nil }
            var values = layout
            if let formulas = bindings[id] {
                for (key, text) in formulas { values[key] = text }
            }
            var result: Object = ["patternID": id.description, "type": type, "layout": values,
                                  "sourceIDs": sources.map(\.description), "copyIDs": copies.map(\.description)]
            result["angleDegrees"] = layout["angleDegrees"]
            return result
        }
        let grids = draft.rectangularPatterns.compactMap { grid in
            entry(grid.id, "rectangularPattern", sources: grid.sourceIDs, copies: grid.activeOutputIDs,
                  layout: ["columns": grid.columns, "rows": grid.rows, "columnSpacing": grid.columnSpacing,
                           "rowSpacing": grid.rowSpacing, "angleDegrees": grid.angle * 180 / .pi])
        }
        let orbits = draft.circularPatterns.compactMap { orbit in
            entry(orbit.id, "circularPattern", sources: orbit.sourceIDs, copies: orbit.activeOutputIDs,
                  layout: ["instances": orbit.count, "centerX": orbit.center.x, "centerY": orbit.center.y,
                           "sweep": orbit.sweep * 180 / .pi])
        }
        return grids + orbits
    }

    private func solvedCurve(_ entity: SketchEntity, frame: SketchFrame) -> Object {
        let curve = entity.curve
        var local: Object = [:], world: Object = [:]
        for role in [SketchRef.Role.point, .start, .end, .center, .control1, .control2] {
            if let p = curve.point(role) {
                local[role.rawValue] = [p.x, p.y]
                world[role.rawValue] = vector(frame.world(p))
            }
        }
        var item: Object = ["id": entity.id.description, "type": curve.kind.rawValue,
                            "construction": entity.construction, "localMM": local, "worldMM": world]
        switch curve {
        case .line(let a, let b): item["lengthMM"] = simd_distance(a, b)
        case .circle(_, let radius):
            item["radiusMM"] = radius
            item["lengthMM"] = 2 * .pi * radius
        case .arc(_, let radius, let angle, let sweep):
            item["radiusMM"] = radius
            item["startAngleDegrees"] = angle * 180 / .pi
            item["sweepDegrees"] = sweep * 180 / .pi
            item["lengthMM"] = radius * abs(sweep)
        case .point, .spline: break
        }
        return item
    }

    private func solvedConstraint(_ constraint: SketchConstraint, formulas: [SketchDimensionField: String]) -> Object {
        let refs = constraint.refs.map { ref -> Object in
            var item: Object = ["role": ref.role.rawValue]
            item["entity"] = ref.entityId?.description
            return item
        }
        var item: Object = ["id": constraint.id.description, "type": constraint.kind.rawValue, "references": refs]
        switch constraint.value {
        case .scalar(let value):
            item["value"] = constraint.kind == .angle ? value * 180 / .pi : value
            item["formula"] = formulas[.scalar(constraint.id)]
        case .point(let point):
            item["value"] = [point.x, point.y]
            item["xFormula"] = formulas[.coordinate(constraint.id, 0)]
            item["yFormula"] = formulas[.coordinate(constraint.id, 1)]
        case nil: break
        }
        return item
    }
}
