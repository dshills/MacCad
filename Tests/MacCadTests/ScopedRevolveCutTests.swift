import Foundation
import MacCadSketch
import XCTest
@testable import MacCadCore

final class ScopedRevolveCutTests: XCTestCase {
    @MainActor func testDirectedReferenceEdgeCutsTwoBodiesAndLateMissPublishesNothing() async throws {
        let history = makeHistory()
        let axis = try await referenceAxis(in: history)
        let lower = try await disk(at: 0, depth: 1, name: "Lower Disk", in: history)
        let upper = try await disk(at: 2, depth: 2, name: "Upper Disk", in: history)
        let unselected = try await disk(at: 5, depth: 0.5, name: "Unselected Disk", in: history)
        let far = try await disk(at: 1, depth: 1, centerX: 40, name: "Disjoint Disk", in: history)
        let profile = try await turningProfile(in: history)
        let baseline = history.current
        let scope = [upper.version, lower.version]
        let cut = revolve(profile.id, axis: axis, targets: scope)
        var package = baseline.package
        package.manifest.features.append(cut)
        let candidate = try await history.prepare(package, editing: cut.id)
        XCTAssertEqual(history.current.active, baseline.active)
        let evaluated = candidate.result
        let removals = try XCTUnwrap(evaluated.scopedCutRemovals[cut.id])
        XCTAssertEqual(removals.map(\.target), scope)
        XCTAssertEqual(removals[0].removedVolume, 8 * .pi, accuracy: 1e-7)
        XCTAssertEqual(removals[1].removedVolume, 4 * .pi, accuracy: 1e-7)
        XCTAssertEqual(evaluated.active[unselected.id], unselected.version)
        XCTAssertEqual(evaluated.active[axis.owner.bodyId], axis.owner)
        let record = try XCTUnwrap(evaluated.package.manifest.features.last)
        XCTAssertTrue(record.isScopedProfileCut)
        XCTAssertEqual(record.inputs.last, .edge(axis.owner, axis.key))
        XCTAssertEqual(record.outputs.map(\.bodyId), [upper.id, lower.id])
        for (source, station) in [(lower, 0.5), (upper, 3.0)] {
            let version = BodyVersion(source.id, cut.id)
            let body = try XCTUnwrap(evaluated.versions[version])
            XCTAssertEqual(evaluated.consumer(of: source.version), cut.id)
            assertDistance(evaluated.authoredPlacement(for: version).translation, baseline.authoredPlacement(for: source.version).translation)
            XCTAssertEqual(body.scene.properties.solidCount, 1)
            // Relative to the wrong datum axis (x = 0) this witness is inside radius 7.
            let removed = try await overlapAt(SIMD3(4.7, 3.94, station), on: body.scene.solid)
            let retained = try await overlapAt(SIMD3(4.7, -3.94, station), on: body.scene.solid)
            XCTAssertEqual(removed, 0, accuracy: 1e-10)
            XCTAssertEqual(retained, 0.008, accuracy: 1e-9)
        }
        try history.commit(candidate)
        history.undo()
        XCTAssertEqual(history.current.active, baseline.active)
        history.redo()
        XCTAssertEqual(history.current.active, evaluated.active)

        var rejected = history.current.package
        rejected.manifest.features[rejected.manifest.features.count - 1] = revolve(profile.id, axis: axis,
                                                                                  targets: scope + [far.version], id: cut.id)
        do {
            _ = try await history.prepare(rejected, editing: cut.id)
            XCTFail("A late disjoint target accepted a partial Revolve Cut.")
        } catch let error as GeometryFailure {
            XCTAssertEqual(error.fields, [.target])
            XCTAssertEqual(error.inputIndex, 2)
            XCTAssertEqual(error.kind, .noMaterialEffect)
            XCTAssertTrue(error.message.contains("Disjoint Disk"), error.message)
        }
        XCTAssertEqual(history.current.active, evaluated.active)
        let failed = try await PartEvaluator(geometry: geometry).evaluate(rejected)
        XCTAssertEqual(failed.active, baseline.active)
        XCTAssertNil(failed.scopedCutRemovals[cut.id])
        XCTAssertTrue(scope.allSatisfy { failed.consumer(of: $0) == nil })

        let reopened = try await roundTrip(history, named: "Quarter Turn Disks.maccad")
        XCTAssertEqual(reopened.active, evaluated.active)
        XCTAssertEqual(reopened.scopedCutRemovals[cut.id]?.map(\.target), scope)
    }

    @MainActor func testPatternedRevolveCaptureAndCutKeepEachTargetsActualCopyResults() async throws {
        let history = makeHistory()
        let axis = try await referenceAxis(in: history)
        let seed = try await disk(at: 0, depth: 1, name: "Seed Material", in: history)
        let copy = try await disk(at: 9, depth: 1, name: "Copy Material", in: history)
        let faceContact = try await disk(at: 6, depth: 1, name: "Face Contact Only", in: history)
        let far = try await disk(at: 0, depth: 1, centerX: 40, name: "Disjoint", in: history)
        let profile = try await turningProfile(in: history)
        let grid = try CutPattern.rectangular(.init(columns: 1, rows: 2, columnSpacing: 0, rowSpacing: 9))
        let pattern = revolve(profile.id, axis: axis, targets: [], pattern: grid)
        var hidden = history.current.package
        let copyIndex = try XCTUnwrap(hidden.manifest.bodies.firstIndex { $0.id == copy.id })
        hidden.manifest.bodies[copyIndex].visible = false
        let evaluator = PartEvaluator(geometry: geometry)
        let prefix = try await evaluator.evaluate(hidden)
        let order = try await evaluator.captureIntersectedProfileCutTargets(pattern, in: prefix)
        XCTAssertEqual(order, [seed.version, copy.version])
        XCTAssertEqual(prefix.active[faceContact.id], faceContact.version)
        XCTAssertEqual(prefix.active[far.id], far.version)
        XCTAssertFalse(prefix.visibleBodies.contains { $0.id == copy.id })

        let scoped = revolve(profile.id, axis: axis, targets: order.reversed(), pattern: grid)
        var proposed = prefix.package
        proposed.manifest.features.append(scoped)
        let result = try await evaluator.evaluate(proposed)
        let removals = try XCTUnwrap(result.scopedCutRemovals[scoped.id])
        XCTAssertEqual(removals.map(\.target), [copy.version, seed.version])
        XCTAssertEqual(removals[0].patternDiagnostics?.positionsWithoutMaterial, [1])
        XCTAssertEqual(removals[1].patternDiagnostics?.positionsWithoutMaterial, [2])
        for removal in removals { XCTAssertEqual(removal.removedVolume, 4 * .pi, accuracy: 1e-7) }
        XCTAssertNil(result.patternCutDiagnostics[scoped.id])
        XCTAssertEqual(result.active[faceContact.id], faceContact.version)

        // An existing feature ID limits capture to its historical inputs even when given the whole model.
        let recapture = revolve(profile.id, axis: axis, targets: [], pattern: grid, id: scoped.id)
        let current = try await evaluator.captureIntersectedProfileCutTargets(recapture, in: result)
        XCTAssertEqual(current, order)
    }

    @MainActor func testPatternedExtrudeScopeAndShiftedCaptureUseTheSameTool() async throws {
        let history = makeHistory()
        let seed = try await disk(at: 3, depth: 1, name: "Seed", in: history)
        let copy = try await disk(at: 3, depth: 1, centerX: 24, name: "Copy", in: history)
        let behind = try await disk(at: 0, depth: 2, name: "Behind Start", in: history)
        let profile = try await add(Feature.rectSketch(Point2(3, -1), Point2(5, 1)), to: history)
        let grid = try CutPattern.rectangular(.init(columns: 2, rows: 1, columnSpacing: 20, rowSpacing: 0))
        var parameters = ExtrudeParameters(distance: 1, mode: .cut, extent: .throughAll, pattern: grid, startOffset: 2)
        let evaluator = PartEvaluator(geometry: geometry)
        let prefix = history.current
        let recipe = Feature(.extrude(parameters), inputs: [.profile(profile.id)])
        let targets = try await evaluator.captureIntersectedProfileCutTargets(recipe, in: prefix)
        XCTAssertEqual(targets, [seed.version, copy.version])
        parameters.multipleTargets = true
        let scoped = Feature(.extrude(parameters), inputs: [.profile(profile.id)] + targets.map(FeatureInput.target))
        try await append(scoped, to: history)
        let rows = try XCTUnwrap(history.current.scopedCutRemovals[scoped.id])
        XCTAssertEqual(rows[0].patternDiagnostics?.positionsWithoutMaterial, [2])
        XCTAssertEqual(rows[1].patternDiagnostics?.positionsWithoutMaterial, [1])
        for row in rows { XCTAssertEqual(row.removedVolume, 4, accuracy: 1e-8) }
        XCTAssertEqual(history.current.active[behind.id], behind.version)
    }

    @MainActor func testCaptureRejectsMoreThanSixtyFourPositiveTargets() async throws {
        let history = makeHistory()
        let seed = try await disk(at: 0, depth: 1, name: "One of Many", in: history)
        let profile = try await add(Feature.rectSketch(Point2(3, -1), Point2(5, 1)), to: history)
        var package = history.current.package
        for index in 1...64 {
            let placement = RigidTransform(translation: SIMD3(0, 0, Double(index) * 2))
            package.manifest.features.append(Feature(.bodyInstance(placement), inputs: [.target(seed.version)]))
        }
        let evaluator = PartEvaluator(geometry: geometry)
        let evaluated = try await evaluator.evaluate(package)
        XCTAssertEqual(evaluated.active.count, 65)
        let cut = Feature(.extrude(.init(distance: 1, mode: .cut, extent: .throughAll)), inputs: [.profile(profile.id)])
        do {
            _ = try await evaluator.captureIntersectedProfileCutTargets(cut, in: evaluated)
            XCTFail("Capture silently truncated 65 matching bodies.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.fields, [.target])
            XCTAssertTrue(failure.message.contains("64"), failure.message)
        }
    }

    private struct Axis {
        let owner: BodyVersion
        let key: String
        let angle: Double
    }

    @MainActor private func referenceAxis(in history: PartHistory) async throws -> Axis {
        let profile = try await add(Feature.rectSketch(Point2(4, 0), Point2(5, 1), offset: -12), to: history)
        let solid = try await add(Feature.extrude(profile.id, distance: 5), to: history)
        let body = try bodyFor(solid.id, in: history)
        let key = try body.scene.mesh.edgeKey { points in
            points.count > 1 && points.allSatisfy { abs($0.x - 4) < 1e-8 && abs($0.y) < 1e-8 }
        }
        let axis = try await geometry.revolveAxis(ofEdge: key, on: body.scene.solid, in: SketchFrame(.xz))
        XCTAssertEqual(abs(axis.end.y - axis.start.y), 5, accuracy: 1e-9)
        return Axis(owner: body.version, key: key, angle: axis.end.y > axis.start.y ? .pi / 2 : -.pi / 2)
    }

    @MainActor private func turningProfile(in history: PartHistory) async throws -> Feature {
        try await add(Feature.rectSketch(Point2(7, -1), Point2(9, 6), on: .xz), to: history)
    }

    @MainActor private func disk(at z: Double, depth: Double, centerX: Double = 4, name: String,
                                 in history: PartHistory) async throws -> EvaluatedBody {
        let draft = SketchDraft(entities: [SketchEntity(.circle(center: Point2(centerX, 0), radius: 6))])
        let profile = try await add(Feature.sketch(draft, offset: z), to: history)
        let solid = try await add(Feature.extrude(profile.id, distance: depth), to: history)
        let body = try bodyFor(solid.id, in: history)
        try await edit(history) { package in
            let slot = try XCTUnwrap(package.manifest.bodies.firstIndex { $0.id == body.id })
            package.manifest.bodies[slot].name = name
        }
        return try bodyFor(solid.id, in: history)
    }

    private func revolve(_ profile: CADID, axis: Axis, targets: [BodyVersion], pattern: CutPattern? = nil,
                         id: CADID = CADID()) -> Feature {
        Feature(.revolve(.init(angle: axis.angle, mode: .cut, axis: .referenceEdge,
                               pattern: pattern, multipleTargets: !targets.isEmpty)),
                inputs: [.profile(profile)] + targets.map(FeatureInput.target) + [.edge(axis.owner, axis.key)], id: id)
    }

    @MainActor private func overlapAt(_ center: SIMD3<Double>, on solid: Solid) async throws -> Double {
        let probe = try await geometry.box(width: 0.2, depth: 0.2, height: 0.2)
        let placed = try await geometry.transform(probe, by: .init(translation: center - SIMD3(repeating: 0.1)))
        return try await geometry.overlapVolume(between: solid, and: placed)
    }
}
