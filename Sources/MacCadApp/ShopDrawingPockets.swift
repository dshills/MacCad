import Foundation
import MacCadCore
import MacCadSketch
import simd

struct ShopDrawingPocketCandidate: Identifiable, Sendable {
    struct ID: Hashable, Sendable {
        let cutID: CADID
        let edgeID: CADID?
        let kind: ShopDrawingPocketDimension.Kind
        let view: ShopDrawingDimension.View
    }

    let cutID: CADID
    let edgeID: CADID?
    let kind: ShopDrawingPocketDimension.Kind
    let view: ShopDrawingDimension.View
    let title: String
    let value: Double
    /// Projected model coordinates in millimeters, relative to the sheet origin.
    let start: SIMD2<Double>
    let end: SIMD2<Double>

    var id: ID { ID(cutID: cutID, edgeID: edgeID, kind: kind, view: view) }

    func matches(_ dimension: ShopDrawingPocketDimension) -> Bool {
        cutID == dimension.cutID && edgeID == dimension.edgeID && kind == dimension.kind && view == dimension.view
    }
}

enum ShopDrawingPocket {
    private static let linearTolerance = SketchSolver.linearTolerance
    private static let angularTolerance = sin(SketchSolver.angularTolerance)
    private static let maximumWitnessChecks = 512

    private struct ProfileSide {
        let id: CADID
        let start: Point2
        let end: Point2

        var reversed: Self { Self(id: id, start: end, end: start) }
    }

    private struct Source {
        let cut: Feature
        let stock: Solid
        let sides: [ProfileSide]
        let entry: [SIMD3<Double>]
        let floor: [SIMD3<Double>]
        let outward: SIMD3<Double>
    }

    private struct RetainedPocket {
        var witness: GeometryService.RectangularPocketWitness
        var hasEntry: Bool

        mutating func retain(_ next: GeometryService.RectangularPocketWitness, after feature: Feature) {
            witness = next
            if case .hole = feature.parameters { hasEntry = hasEntry && next.hasIntactEntry }
            else { hasEntry = false }
        }
    }

    private struct VerificationBudget {
        struct Exhausted: Error {}
        var remaining = ShopDrawingPocket.maximumWitnessChecks

        mutating func witness(of solid: Solid, for source: Source, geometry: GeometryService) async throws
            -> GeometryService.RectangularPocketWitness? {
            try Task.checkCancellation()
            guard remaining > 0 else { throw Exhausted() }
            remaining -= 1
            return try await geometry.rectangularPocketWitness(of: solid, entryCorners: source.entry, floorCorners: source.floor)
        }
    }

    static func resolve(for body: EvaluatedBody, in part: PartEvaluation, origin: SIMD3<Double>, pose: AssemblyRigidPose? = nil,
                        geometry: GeometryService) async throws -> [ShopDrawingPocketCandidate] {
        guard part.active[body.id] == body.version else { return [] }
        let steps = BodyFeatureHistory(of: body, in: part).steps.prefix { step in
            guard step.body.id == body.id, step.copy == nil else { return false }
            // The expected profile is in world coordinates. Older measurements need a
            // placement proof before they can follow a move, scale, or independent copy.
            switch step.feature.parameters {
            case .transform, .bodyScale, .bodyInstance: return false
            default: return true
            }
        }
        let labels = cutLabels(for: steps.reversed().map(\.feature))
        var result: [ShopDrawingPocketCandidate] = []
        var budget = VerificationBudget()
        for index in steps.indices {
            try Task.checkCancellation()
            guard budget.remaining >= 2 else { break }
            let cut = steps[index]
            do {
                guard let source = try await source(for: cut.feature, on: body.id, in: part, geometry: geometry),
                      try await budget.witness(of: source.stock, for: source, geometry: geometry) == nil,
                      let initial = try await budget.witness(of: cut.body.scene.solid, for: source, geometry: geometry),
                      initial.hasIntactEntry else { continue }
                var pocket = RetainedPocket(witness: initial, hasEntry: true)
                // A native floor must survive every stage. A later coincident edge cannot revive it.
                var floorRetained = true
                for step in steps[..<index].reversed() {
                    guard let next = try await budget.witness(of: step.body.scene.solid, for: source, geometry: geometry) else {
                        floorRetained = false
                        break
                    }
                    pocket.retain(next, after: step.feature)
                }
                if floorRetained {
                    let title = labels[cut.feature.id] ?? cut.feature.name
                    result += candidates(source, title: title, witness: pocket.witness, hasRetainedEntry: pocket.hasEntry,
                                          origin: origin, pose: pose)
                }
            } catch is VerificationBudget.Exhausted {
                break
            } catch is GeometryFailure {
                // An unproved pocket stays unavailable while other valid drawing geometry remains.
                try Task.checkCancellation()
            }
        }
        return result
    }

    private static func cutLabels(for features: [Feature]) -> [CADID: String] {
        let cuts = features.filter { feature in
            if case .extrude(let parameters) = feature.parameters { return parameters.mode == .cut }
            return false
        }
        let counts = Dictionary(grouping: cuts, by: \.name).mapValues(\.count)
        var indices: [String: Int] = [:]
        return Dictionary(uniqueKeysWithValues: cuts.map { cut in
            let count = counts[cut.name] ?? 1
            guard count > 1 else { return (cut.id, cut.name) }
            indices[cut.name, default: 0] += 1
            return (cut.id, "\(cut.name) (\(indices[cut.name, default: 0]) of \(count))")
        })
    }

    private static func source(for cut: Feature, on bodyID: CADID, in part: PartEvaluation,
                               geometry: GeometryService) async throws -> Source? {
        guard case .extrude(let parameters) = cut.parameters, parameters.mode == .cut, parameters.extent == .distance,
              parameters.pattern == nil, parameters.thinWallThickness == nil, (parameters.draftAngle ?? 0) == 0,
              (parameters.startOffset ?? 0) == 0, parameters.direction == .normal || parameters.direction == .reverse,
              case .profile(let sketchID)? = cut.inputs.first, let targetVersion = cut.targetVersion(for: bodyID),
              let target = part.versions[targetVersion],
              let sketchFeature = part.package.manifest.features.first(where: { $0.id == sketchID }),
              case .sketch(let authored) = sketchFeature.parameters, authored.planeOffset == 0,
              sketchFeature.sketchPlaneInputs.count == 1,
              case .face(let supportVersion, let key)? = sketchFeature.sketchPlaneInputs.first,
              supportVersion.bodyId == targetVersion.bodyId, key.isProvenanceKey,
              let sketch = part.sketches[sketchID],
              let sides = rectangle(sketch.solution.sketch, selecting: parameters.profileCurveIDs) else { return nil }

        let frame = sketch.frame
        let plane = try await geometry.plane(ofFace: key, on: target.scene.solid)
        let inward = parameters.direction == .reverse ? -frame.normal : frame.normal
        guard simd_dot(inward, plane.normal) < 0, simd_length(simd_cross(inward, plane.normal)) <= angularTolerance,
              abs(simd_dot(frame.origin - plane.origin, plane.normal)) <= linearTolerance else { return nil }
        let entry = sides.map { frame.world($0.start) }
        let floor = entry.map { $0 + inward * parameters.distance }
        return Source(cut: cut, stock: target.scene.solid, sides: sides, entry: entry, floor: floor, outward: plane.normal)
    }

    private static func rectangle(_ draft: SketchDraft, selecting curveIDs: [CADID]?) -> [ProfileSide]? {
        let selected = curveIDs.map(Set.init)
        let entities = draft.entities.filter { !$0.construction && (selected?.contains($0.id) ?? true) }
        guard entities.count == 4, selected == nil || selected?.count == entities.count else { return nil }
        var remaining = entities.compactMap { entity -> ProfileSide? in
            guard case .line(let start, let end) = entity.curve, simd_distance(start, end) > linearTolerance else { return nil }
            return ProfileSide(id: entity.id, start: start, end: end)
        }
        guard remaining.count == 4 else { return nil }

        func near(_ first: Point2, _ second: Point2) -> Bool { simd_distance(first, second) <= linearTolerance }
        var cycle = [remaining.removeFirst()]
        while !remaining.isEmpty {
            let junction = cycle[cycle.count - 1].end
            let matches = remaining.indices.filter { near(remaining[$0].start, junction) || near(remaining[$0].end, junction) }
            guard matches.count == 1, let index = matches.first else { return nil }
            let side = remaining.remove(at: index)
            cycle.append(near(side.start, junction) ? side : side.reversed)
        }
        guard near(cycle[3].end, cycle[0].start) else { return nil }
        let tangents = cycle.indices.map { index in cycle[(index + 1) % 4].start - cycle[index].start }
        guard tangents.allSatisfy({ simd_length($0) > linearTolerance }) else { return nil }
        let unit = tangents.map { simd_normalize($0) }
        guard unit.indices.allSatisfy({ abs(simd_dot(unit[$0], unit[($0 + 1) % 4])) <= angularTolerance }) else { return nil }
        return cycle
    }

    private static func candidates(_ source: Source, title: String, witness: GeometryService.RectangularPocketWitness,
                                   hasRetainedEntry: Bool, origin: SIMD3<Double>, pose: AssemblyRigidPose?) -> [ShopDrawingPocketCandidate] {
        guard witness.floorEdges.count == source.sides.count else { return [] }
        let outward = pose?.rotation.act(source.outward) ?? source.outward
        func projected(_ point: SIMD3<Double>, in view: ShopDrawingSheet.View) -> SIMD2<Double> {
            view.project((pose?.point(point) ?? point) - origin)
        }
        var candidates: [ShopDrawingPocketCandidate] = []
        for view in ShopDrawingDimension.View.allCases {
            let projection = ShopDrawingSheet.View(dimensionView: view)
            let alignment = simd_dot(projection.towardViewer, outward)
            if alignment > 0, simd_length(simd_cross(projection.towardViewer, outward)) <= angularTolerance {
                for (index, side) in witness.floorEdges.enumerated() where side.isVisibleEndOn {
                    let length = simd_distance(side.start, side.end)
                    guard length.isFinite, length > linearTolerance else { continue }
                    candidates.append(ShopDrawingPocketCandidate(cutID: source.cut.id, edgeID: source.sides[index].id,
                                                                kind: .width, view: view,
                                                                title: "\(title) · Floor edge \(index + 1)", value: length,
                                                                start: projected(side.start, in: projection),
                                                                end: projected(side.end, in: projection)))
                }
            } else if hasRetainedEntry, abs(alignment) <= angularTolerance {
                let depth = simd_dot(witness.entryCenter - witness.floorCenter, source.outward)
                guard depth.isFinite, depth > linearTolerance else { continue }
                candidates.append(ShopDrawingPocketCandidate(cutID: source.cut.id, edgeID: nil, kind: .depth, view: view,
                                                            title: "\(title) · Depth", value: depth,
                                                            start: projected(witness.entryCenter, in: projection),
                                                            end: projected(witness.floorCenter, in: projection)))
            }
        }
        return candidates
    }
}
