import Foundation
import MacCadCore
import MacCadSketch
import simd

extension PhotoTrace {
    enum Mode: String, Codable, CaseIterable, Sendable {
        case sketch, plate, ring, caseShell, pocket, adapter
    }

    struct Design: Sendable {
        var mode: Mode = .sketch
        var clearanceMM = 0.0
        var wallMM = 2.0
        var depthMM = 8.0
        var floorMM = 2.0
    }

    /// MOD-130. Preserve the dimensions and native constraints of recognized primitives.
    /// Free outlines have editable coincident ends and exact axis alignments.
    private static func append(_ loop: Loop, to draft: inout SketchDraft) throws -> [CADID] {
        let start = draft.entities.count, size = loop.sizeMM
        let angle = loop.angleDegrees == 0 ? nil : loop.angleDegrees * .pi / 180
        switch loop.kind {
        case "circle":
            try draft.positionedCircle(center: loop.center, radius: size.x / 2)
        case "rectangle":
            try draft.positionedRectangle(anchor: loop.center, placement: .center, width: size.x, height: size.y, angle: angle)
        case "roundedRectangle":
            try draft.positionedRoundedRectangle(anchor: loop.center, placement: .center, width: size.x, height: size.y,
                                                  radius: loop.radiusMM ?? 0, angle: angle)
        default:
            let edges = loop.segments.map { SketchEntity($0.curve) }
            draft.entities += edges
            for i in edges.indices {
                let edge = edges[i], next = edges[(i + 1) % edges.count]
                draft.constraints.append(SketchConstraint(.coincident, [SketchRef(edge.id, .end), SketchRef(next.id, .start)]))
                if case .line(let a, let b) = edge.curve, a.x == b.x || a.y == b.y {
                    draft.constraints.append(SketchConstraint(a.x == b.x ? .vertical : .horizontal, [SketchRef(edge.id, .entity)]))
                }
            }
        }
        let ids = draft.entities.dropFirst(start).filter(\.contributesToProfile).map(\.id)
        guard !ids.isEmpty else { throw SketchError.invalid("Choose a closed outline to trace.") }
        return ids
    }

    /// MOD-133. Keep the source contour and linked copies in one sketch so an edit
    /// to the traced dimensions propagates to both the opening and its outer wall.
    private static func offset(_ ids: [CADID], by distance: Double, in draft: inout SketchDraft) throws -> [CADID] {
        guard distance != 0, let seed = ids.first else { return ids }
        let result = try draft.linkedOffsetOutline(from: seed, distance: distance, outward: true)
        draft = result.draft
        return draft.entities.compactMap { result.copiedIDs.contains($0.id) ? $0.id : nil }
    }

    struct Stock {
        var features: [Feature]
        var cut: ExtrudeParameters?
    }

    static func stock(_ loops: [Loop], reference: PhotoReference, design d: Design, componentID: CADID? = nil) throws -> Stock {
        let ordered = loops.sorted { $0.areaMM2 > $1.areaMM2 }
        guard let main = ordered.first, Set(loops.map(\.index)).count == loops.count else {
            throw SketchError.invalid("Select at least one contour, each just once.")
        }
        let cavity = d.mode == .caseShell || d.mode == .pocket
        let needsWall = cavity || d.mode == .ring || d.mode == .adapter
        guard d.clearanceMM.isFinite, d.clearanceMM >= 0,
              d.mode == .sketch || SketchConstraint.linearDimensionRange.contains(d.depthMM),
              !needsWall || SketchConstraint.linearDimensionRange.contains(d.wallMM),
              !cavity || SketchConstraint.linearDimensionRange.contains(d.floorMM) else {
            throw SketchError.invalid("Enter nonnegative clearance and positive depth, wall and floor dimensions.")
        }
        if (cavity || d.mode == .ring) && loops.count != 1 {
            throw SketchError.invalid("Choose one contour for the opening.")
        }
        var draft = SketchDraft()
        let base = try append(main, to: &draft)
        var profile = base, opening: [CADID] = []
        switch d.mode {
        case .sketch, .plate, .adapter:
            if d.mode != .sketch {
                profile = try offset(base, by: d.mode == .adapter ? d.wallMM : d.clearanceMM, in: &draft)
            }
            for loop in ordered.dropFirst() {
                let source = try append(loop, to: &draft)
                profile += try offset(source, by: d.mode == .adapter ? d.clearanceMM : 0, in: &draft)
            }
        case .ring, .caseShell, .pocket:
            opening = try offset(base, by: d.clearanceMM, in: &draft)
            if d.mode == .pocket {
                let lower = main.points.reduce(main.center, simd_min), upper = main.points.reduce(main.center, simd_max)
                let size = upper - lower + Point2(repeating: 2 * (d.wallMM + d.clearanceMM))
                let box = try draft.positionedRectangle(anchor: (lower + upper) / 2, placement: .center,
                                                        width: size.x, height: size.y)
                profile = box.edgeIDs
            } else {
                profile = try offset(opening, by: d.wallMM, in: &draft)
                if d.mode == .ring { profile += opening }
            }
        }
        let frame = SketchFrame(reference.plane)
        let params = SketchParameters(frame: frame, draft: draft, planeOffset: simd_dot(reference.frame.origin, frame.normal))
        let sketch = Feature(.sketch(params), inputs: [.datum(reference.plane)], name: "Photo trace", componentID: componentID)
        if d.mode == .sketch { return Stock(features: [sketch]) }
        let depth = d.depthMM + (cavity ? d.floorMM : 0)
        let body = Feature(.extrude(.init(distance: depth, profileCurveIDs: profile)), inputs: [.profile(sketch.id)],
                           name: cavity ? "Fitted blank" : "Traced " + d.mode.rawValue, componentID: componentID)
        let cut = cavity ? ExtrudeParameters(distance: d.depthMM, mode: .cut, startOffset: d.floorMM,
                                             profileCurveIDs: opening) : nil
        return Stock(features: [sketch, body], cut: cut)
    }

    @MainActor static func create(_ loops: [Loop], reference: PhotoReference, design: Design, in doc: SceneDocument,
                                  revision: UInt64, preview: Bool) async throws -> [Feature] {
        var package = doc.part.package
        let start = package.manifest.features.count, active = doc.activeComponentID
        let owner = active ?? package.manifest.components.first?.id
        guard package.manifest.componentPlacement(owner).rigidPose.isIdentity else {
            throw SketchError.invalid("Activate the assembly root to trace a photo on its datum plane.")
        }
        let plan = try stock(loops, reference: reference, design: design, componentID: owner)
        package.manifest.features += plan.features
        let selection = plan.cut == nil ? plan.features.last?.id : CADID()
        let result = try await doc.evaluateMCPModel(at: revision, selection: selection, preview: preview) { history in
            var staged = try await history.prepare(package, editing: plan.features.last?.id)
            if design.mode != .sketch {
                guard let solid = staged.result.package.manifest.features.last, solid.outputs.count == 1,
                      let target = solid.outputs.first?.bodyId,
                      staged.result.versions[BodyVersion(target, solid.id)]?.scene.properties.solidCount == 1 else {
                    throw SketchError.invalid("Choose one outer contour and only openings inside it.")
                }
                if let cut = plan.cut, let selection {
                    var next = staged.result.package
                    let inputs: [FeatureInput] = [.profile(plan.features[0].id), .target(BodyVersion(target, solid.id))]
                    next.manifest.features.append(Feature(.extrude(cut), inputs: inputs, name: "Fitted recess",
                                                          id: selection, componentID: owner))
                    staged = try await history.prepare(next, editing: selection)
                }
            }
            guard active == doc.activeComponentID else { throw MCPFailure("The active component changed. Try again.") }
            return staged
        }
        return Array(result.package.manifest.features.dropFirst(start))
    }
}
