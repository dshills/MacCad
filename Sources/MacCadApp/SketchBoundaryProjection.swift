import MacCadCore
import MacCadSketch
import simd

extension Array where Element == FeatureInput {
    var projectedEntityIDs: [CADID] {
        compactMap { if case .projectedEdge(_, _, let id) = $0 { id } else { nil } }
    }
}

/// Shared geometry and identity checks for the sketch inspector and native modeling plans.
struct SketchBoundaryProjection {
    var draft: SketchDraft
    var links: [FeatureInput] = []

    static func project(edge: String, on body: EvaluatedBody, frame: SketchFrame, owner: CADID?,
                        evaluation: PartEvaluation, geometry: GeometryService, draft: SketchDraft,
                        existing: [FeatureInput], entity: CADID, replacing: Bool, construction: Bool) async throws -> Self {
        let mesh = body.scene.mesh, key = mesh.preferredEdgeReference(edge)
        for case .projectedEdge(let version, let reference, let id) in existing
            where id != entity && version == body.version && mesh.preferredEdgeReference(reference) == key {
            throw SketchError.invalid("This edge is already linked to the sketch.")
        }
        let source = try await PartEvaluator(geometry: geometry).projectableEdge(key, on: body,
            destinationComponentID: owner, in: evaluation)
        let curve = try SketchProjection.curve(source, in: frame, coordinateSpace: draft.coordinateSpace)
        var result = Self(draft: draft, links: [.projectedEdge(body.version, key, entity)])
        if replacing { try SketchProjection.update(curve, entity: entity, in: &result.draft) }
        else { try SketchProjection.add(curve, id: entity, to: &result.draft, construction: construction) }
        return result
    }

    static func project(face: String, on body: EvaluatedBody, frame: SketchFrame, owner: CADID?,
                        evaluation: PartEvaluation, geometry: GeometryService, draft: SketchDraft,
                        existing: [FeatureInput], replacing: Set<CADID>, construction: Bool) async throws -> Self {
        let mesh = body.scene.mesh
        let plane = try await geometry.plane(ofFace: face, on: body.scene.solid)
        let inverse = evaluation.package.manifest.componentPlacement(owner).rigidPose.inverse
        let normal = inverse.rotation.act(evaluation.componentPlacement(for: body.version).rotation.act(plane.normal))
        guard simd_length(simd_cross(normal, frame.normal)) <= sin(SketchSolver.angularTolerance) else {
            throw SketchError.invalid("Choose a planar face parallel to the sketch plane.")
        }
        let ordinals = try await geometry.projectionBoundaryEdges(ofFace: face, on: body.scene.solid)
        let keys = ordinals.compactMap { mesh.edgeReferences[$0].map(mesh.preferredEdgeReference) }
        guard keys.count == ordinals.count, !keys.isEmpty, Set(keys).count == keys.count else {
            throw SketchError.invalid("The face boundary needs a persistent reference for every edge.")
        }
        var linked: Set<CADID> = [], used: Set<String> = []
        for case .projectedEdge(let version, let key, let id) in existing {
            linked.insert(id)
            if version == body.version, !replacing.contains(id) { used.insert(mesh.preferredEdgeReference(key)) }
        }
        guard used.isDisjoint(with: keys) else {
            throw SketchError.invalid("The boundary includes an edge already linked to this sketch.")
        }
        var candidates = draft.entities.filter { replacing.contains($0.id) }
        guard replacing.isEmpty || (replacing.isSubset(of: linked) && candidates.count == keys.count) else {
            throw SketchError.invalid("Select all linked curves of one boundary, including its openings. The face has \(keys.count) edges.")
        }
        var occupied = draft.entities.filter { linked.contains($0.id) && !replacing.contains($0.id) }.map(\.curve)
        var result = Self(draft: draft)
        let evaluator = PartEvaluator(geometry: geometry)
        for key in keys {
            try Task.checkCancellation()
            let edge = try await evaluator.projectableEdge(key, on: body, destinationComponentID: owner, in: evaluation)
            let curve = try SketchProjection.curve(edge, in: frame, coordinateSpace: draft.coordinateSpace)
            guard !occupied.contains(where: { $0.coincidesWithWholeCurve(curve) }) else {
                throw SketchError.invalid("A boundary edge coincides with another projected curve. Choose a different face.")
            }
            occupied.append(curve)
            let id: CADID
            if replacing.isEmpty {
                id = CADID()
                try SketchProjection.add(curve, id: id, to: &result.draft, construction: construction)
            } else {
                // Opposite caps can enumerate wires in reverse order. Never pair edges by ordinal.
                let matches = candidates.indices.filter { candidates[$0].curve.coincidesWithWholeCurve(curve) }
                guard matches.count == 1, let index = matches.first else {
                    throw SketchError.invalid("Choose a face whose projected outline and openings match the linked curves exactly.")
                }
                id = candidates.remove(at: index).id
                try SketchProjection.update(curve, entity: id, in: &result.draft)
            }
            result.links.append(.projectedEdge(body.version, key, id))
        }
        if !replacing.isEmpty, merging(result.links, into: existing, replacing: replacing) == existing {
            throw SketchError.invalid("This boundary is already linked to that face. Choose another face.")
        }
        return result
    }

    static func merging(_ links: [FeatureInput], into inputs: [FeatureInput], replacing ids: Set<CADID>) -> [FeatureInput] {
        guard !ids.isEmpty else { return inputs + links }
        var replacements: [CADID: FeatureInput] = [:]
        for link in links {
            if case .projectedEdge(_, _, let entity) = link { replacements[entity] = link }
        }
        return inputs.map { input in
            if case .projectedEdge(_, _, let entity) = input, ids.contains(entity), let link = replacements[entity] { return link }
            return input
        }
    }
}
