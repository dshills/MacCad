import Foundation
import MacCadCore
import MacCadSketch
import simd

extension MacCadMCP {
    static var inspectSketchTool: Tool {
        tool("get_sketch", "Inspect a solved sketch in the document or a staged plan. Returns degrees of freedom, world frame and a page of entities (default), constraints or linked patterns. Use list freedom for individually movable handles (axes may be coupled), suggestions for the ordered fullyDefine proposal (inferRelations defaults true), or conflict with trial set to one addConstraint definition to diagnose it without editing. Use entity to isolate one curve, its constraints or its patterns. Patterns return reusable layout values including formula strings and the solved angleDegrees for rectangular grids. Coordinates in mm, angles in degrees. Set expectedDegreesOfFreedom to stop a plan on an unexpected solve.",
             ["sketch": string, "list": choice(["entities", "constraints", "patterns", "freedom", "suggestions", "conflict"]), "entity": string,
              "inferRelations": boolean, "trial": sketchConstraintDefinition,
              "offset": integer, "limit": integer, "expectedDegreesOfFreedom": integer],
             requiring: ["sketch"], readOnly: true)
    }

    func inspectSketch(_ args: Arguments, in part: PartEvaluation) async throws -> Object {
        let id: CADID = try args.required("sketch"), entity: CADID? = try args.optional("entity")
        let offset: Int = try args.optional("offset") ?? 0, limit: Int = try args.optional("limit") ?? 25
        let list: String = try args.optional("list") ?? "entities", manifest = part.package.manifest
        guard let feature = manifest.features.first(where: { $0.id == id }), let solved = part.sketches[id],
              solved.solution.status.accepted, let freedom = solved.solution.degreesOfFreedom else {
            throw MCPFailure("Choose a sketch with a valid solution.")
        }
        guard offset >= 0, (1...100).contains(limit) else { throw MCPFailure("Use a nonnegative offset and a page size from 1 to 100.") }
        if let expected: Int = try args.optional("expectedDegreesOfFreedom"), expected != freedom {
            throw MCPFailure("Expected \(expected) degrees of freedom, but the sketch has \(freedom).")
        }
        let draft = solved.solution.sketch
        if let entity, !draft.entities.contains(where: { $0.id == entity }) { throw MCPFailure("Choose an entity in this sketch.") }
        let pose = manifest.componentPlacement(manifest.componentOwner(ofFeature: id)).rigidPose
        let frame = SketchFrame(origin: pose.point(solved.frame.origin), xDirection: pose.rotation.act(solved.frame.xDirection),
                                yDirection: pose.rotation.act(solved.frame.yDirection))
        func page<T>(_ rows: [T]) -> (Int, ArraySlice<T>) { (rows.count, rows.dropFirst(min(offset, rows.count)).prefix(limit)) }
        guard args.values["trial"] == nil || list == "conflict",
              args.values["inferRelations"] == nil || list == "suggestions" else {
            throw MCPFailure("Use trial with conflict, and inferRelations with suggestions.")
        }
        var diagnostics = Object()
        let total: Int, items: [Object]
        switch list {
        case "freedom", "suggestions":
            let infer: Bool = try args.optional("inferRelations") ?? true
            let plan = try await Self.runDetached { try SketchSolver().definition(draft, inferRelations: infer) }
            if list == "freedom" {
                let (count, slice) = page(plan.movable.filter { entity == nil || $0.reference.entityId == entity })
                total = count
                items = slice.map { handle in
                    var row: Object = ["axes": handle.axes, "role": handle.reference.role.rawValue]
                    row["entity"] = handle.reference.entityId?.description
                    return row
                }
            } else {
                let (count, slice) = page(plan.additions.filter { entity == nil || $0.refs.contains { $0.entityId == entity } })
                total = count
                items = slice.map { constraint in
                    var row = solvedConstraint(constraint, formulas: [:])
                    row.removeValue(forKey: "id")
                    return row
                }
            }
        case "conflict":
            var proposed = draft, bindings = [SketchDimensionField: ParameterFormula]()
            let addition = try addSavedSketchConstraint(args.sub("trial"), to: &proposed, added: [:],
                                                       projected: Set(feature.inputs.projectedEntityIDs), formulas: &bindings)
            let trial = proposed
            let (status, core) = try await Self.runDetached {
                let solver = SketchSolver(), status = try solver.solve(trial).status
                return (status, status.accepted || status == .nonconvergent ? [] : try solver.conflict(in: trial))
            }
            diagnostics["trialStatus"] = status.rawValue
            diagnostics["minimalConflictFound"] = !core.isEmpty
            let (count, slice) = page(core.filter { entity == nil || $0.refs.contains { $0.entityId == entity } })
            total = count
            items = slice.map { constraint in
                var row = solvedConstraint(constraint, formulas: [:])
                row["trial"] = constraint.id == addition.id
                if constraint.id == addition.id { row.removeValue(forKey: "id") }
                return row
            }
        case "entities":
            let (count, slice) = page(draft.entities.filter { entity == nil || $0.id == entity }), generated = draft.linkedGeneratedEntities
            total = count
            var sources: [CADID: Object] = [:]
            for case .projectedEdge(let b, let k, let c) in feature.inputs {
                sources[c] = ["body": b.bodyId.description, "featureID": b.featureId.description, "reference": k]
            }
            items = slice.map {
                var item = solvedCurve($0, frame: frame)
                item["projectedFrom"] = sources[$0.id]; item["linkedOutput"] = generated.contains($0.id); return item
            }
        case "patterns":
            let (count, slice) = page(sketchPatternEntries(draft, expressions: feature.expressions, entity: entity))
            total = count; items = Array(slice)
        default:
            let (count, slice) = page(draft.constraints.filter { entity == nil || $0.refs.contains { $0.entityId == entity } })
            total = count
            let formulas = Dictionary(feature.expressions.compactMap {
                if case .sketchDimension(let f) = $0.field { (f, $0.formula.text) } else { nil }
            }, uniquingKeysWith: { _, new in new })
            items = slice.map { solvedConstraint($0, formulas: formulas) }
        }
        let result: Object = ["sketch": id.description, "name": feature.name, "revision": manifest.revision,
                "frame": ["originMM": vector(frame.origin), "xDirection": vector(frame.xDirection),
                          "yDirection": vector(frame.yDirection), "normal": vector(frame.normal)],
                "status": solved.solution.status.rawValue, "degreesOfFreedom": freedom,
                "entityCount": draft.entities.count, "constraintCount": draft.constraints.count,
                "list": list, "offset": offset, "total": total, "items": items]
        return result.merging(diagnostics) { _, new in new }
    }

    func sketchPatternEntries(_ draft: SketchDraft, expressions: [FeatureExpression], entity: CADID? = nil) -> [Object] {
        var bindings: [CADID: [String: String]] = [:]
        for expr in expressions {
            if case .sketchDimension(.pattern(let id, let field)) = expr.field { bindings[id, default: [:]][Self.sketchLayoutKey(field)] = expr.formula.text }
        }
        func entry(_ id: CADID, _ type: String, sources: [CADID], copies: [CADID], layout: Object) -> Object? {
            if let entity, !sources.contains(entity), !copies.contains(entity) { return nil }
            var result: Object = ["patternID": id.description, "type": type, "layout": layout.merging(bindings[id] ?? [:]) { _, new in new },
                                  "sourceIDs": sources.map(\.description), "copyIDs": copies.map(\.description)]
            result["angleDegrees"] = layout["angleDegrees"]; return result
        }
        return draft.rectangularPatterns.compactMap {
            entry($0.id, "rectangularPattern", sources: $0.sourceIDs, copies: $0.activeOutputIDs,
                  layout: ["columns": $0.columns, "rows": $0.rows, "columnSpacing": $0.columnSpacing,
                           "rowSpacing": $0.rowSpacing, "angleDegrees": Self.deg($0.angle)])
        } + draft.circularPatterns.compactMap {
            entry($0.id, "circularPattern", sources: $0.sourceIDs, copies: $0.activeOutputIDs,
                  layout: ["instances": $0.count, "centerX": $0.center.x, "centerY": $0.center.y, "sweep": Self.deg($0.sweep)])
        }
    }

    private func solvedCurve(_ entity: SketchEntity, frame: SketchFrame) -> Object {
        let curve = entity.curve
        var local: Object = [:], world: Object = [:]
        for role in [SketchRef.Role.point, .start, .end, .center, .control1, .control2] {
            if let p = curve.point(role) { local[role.rawValue] = [p.x, p.y]; world[role.rawValue] = vector(frame.world(p)) }
        }
        var item: Object = ["id": entity.id.description, "type": curve.kind.rawValue,
                            "construction": entity.construction, "localMM": local, "worldMM": world]
        switch curve {
        case .line(let a, let b): item["lengthMM"] = simd_distance(a, b)
        case .circle(_, let r): item["radiusMM"] = r; item["lengthMM"] = 2 * .pi * r
        case .arc(_, let r, let a, let s):
            item["radiusMM"] = r; item["startAngleDegrees"] = Self.deg(a); item["sweepDegrees"] = Self.deg(s); item["lengthMM"] = r * abs(s)
        case .point, .spline: break
        }
        return item
    }

    private func solvedConstraint(_ constraint: SketchConstraint, formulas: [SketchDimensionField: String]) -> Object {
        let refs = constraint.refs.map { ref -> Object in
            var item: Object = ["role": ref.role.rawValue]; item["entity"] = ref.entityId?.description; return item
        }
        var item: Object = ["id": constraint.id.description, "type": constraint.kind.rawValue, "references": refs]
        switch constraint.value {
        case .scalar(let v):
            item["value"] = constraint.kind == .angle ? Self.deg(v) : v; item["formula"] = formulas[.scalar(constraint.id)]
        case .point(let p):
            item["value"] = [p.x, p.y]; item["xFormula"] = formulas[.coordinate(constraint.id, 0)]; item["yFormula"] = formulas[.coordinate(constraint.id, 1)]
        case nil: break
        }
        return item
    }
}
