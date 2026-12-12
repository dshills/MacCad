import Foundation
import MacCadSketch
import XCTest
@testable import MacCadCore

final class GroupedProfileJoinTests: XCTestCase {
    @MainActor func testExtrudeBridgeUsesOrderedPrimaryAndRecordsEveryAbsorption() async throws {
        let history = makeHistory()
        let (stocks, bridge) = try await fixture(in: history)
        let ordered = [stocks[2], stocks[0], stocks[1]]
        let versions = ordered.map(\.version)
        let feature = join(bridge.id, targets: versions)
        let baseline = history.current
        let primaryFace = try await ordered[0].planarFace(normal: SIMD3(1, 0, 0), offset: 50, geometry: geometry)
        let candidate = try await prepare(feature, in: history)
        let result = candidate.result
        let evidence = try XCTUnwrap(result.scopedJoinResults[feature.id])
        XCTAssertEqual(evidence.primary, versions[0])
        XCTAssertEqual(evidence.absorbed, Array(versions.dropFirst()))
        XCTAssertEqual(evidence.addedVolume, 160, accuracy: 1e-7)
        XCTAssertEqual(history.current.active, baseline.active)

        let output = BodyVersion(ordered[0].id, feature.id)
        let body = try XCTUnwrap(result.versions[output])
        XCTAssertEqual(body.scene.properties.solidCount, 1)
        XCTAssertEqual(body.scene.properties.volume, 1360, accuracy: 1e-7)
        XCTAssertEqual(result.active[ordered[0].id], output)
        XCTAssertNil(result.active[ordered[1].id])
        XCTAssertNil(result.active[ordered[2].id])
        let record = try XCTUnwrap(result.package.manifest.features.last)
        XCTAssertEqual(record.profileJoinTargets, versions)
        XCTAssertEqual(record.outputs, [.init(ordered[0].id, .update, "target/\(ordered[0].id)")])
        XCTAssertEqual(result.package.manifest.bodies, baseline.package.manifest.bodies)
        XCTAssertEqual(result.package.manifest.bodies.first { $0.id == ordered[0].id }?.appearance, .steel)
        assertDistance(result.authoredPlacement(for: output).translation,
                       baseline.authoredPlacement(for: versions[0]).translation)
        let (centroid, _) = try await geometry.planarFaceCentroid(of: primaryFace, on: body.scene.solid)
        assertDistance(centroid, SIMD3(50, 5, 2))
        XCTAssertTrue(versions.allSatisfy { result.consumer(of: $0) == feature.id })

        try history.commit(candidate)
        history.undo()
        XCTAssertEqual(history.current.active, baseline.active)
        history.redo()
        XCTAssertEqual(history.current.active, result.active)
        let cached = try await history.prepare(history.current.package)
        XCTAssertEqual(cached.result.scopedJoinResults[feature.id]?.absorbed, Array(versions.dropFirst()))
        XCTAssertEqual(cached.result.versions[output]?.scene.mesh.id, body.scene.mesh.id)
        XCTAssertTrue(versions.allSatisfy { cached.result.consumer(of: $0) == feature.id })

        let later = try await add(.transform(.init(translation: SIMD3(0, 1, 0))), inputs: [.target(output)], to: history)
        let replay = try await roundTrip(history, named: "Three Plate Bridge.maccad")
        let prefix = try XCTUnwrap(replay.historyPrefix(before: later.id))
        XCTAssertEqual(prefix.active, result.active)
        XCTAssertEqual(prefix.scopedJoinResults[feature.id]?.absorbed, Array(versions.dropFirst()))
        XCTAssertTrue(versions.allSatisfy { prefix.consumer(of: $0) == feature.id })
    }

    @MainActor func testDisconnectedOrZeroAdditionJoinNeverConsumesStock() async throws {
        let history = makeHistory()
        let (stocks, bridge) = try await fixture(in: history)
        let far = try await plate(at: 70, named: "Disjoint", in: history)
        let baseline = history.current
        let requested = join(bridge.id, targets: stocks.map(\.version) + [far.version])
        do {
            _ = try await prepare(requested, in: history)
            XCTFail("A disconnected late target allowed partial publication.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .multipleResults)
            XCTAssertEqual(failure.fields, [.target])
        }
        XCTAssertEqual(history.current.active, baseline.active)
        var package = baseline.package
        package.manifest.features.append(requested)
        let failed = try await PartEvaluator(geometry: geometry).evaluate(package)
        XCTAssertEqual(failed.active, baseline.active)
        XCTAssertNil(failed.scopedJoinResults[requested.id])
        XCTAssertTrue((stocks + [far]).allSatisfy { failed.consumer(of: $0.version) == nil })

        let overlap = makeHistory()
        let left = try await plate(at: 0, named: "Overlap A", in: overlap)
        let right = try await plate(at: 5, named: "Overlap B", in: overlap)
        let contained = try await add(Feature.rectSketch(Point2(6, 4), Point2(9, 6)), to: overlap)
        do {
            _ = try await prepare(join(contained.id, targets: [left.version, right.version]), in: overlap)
            XCTFail("Join counted the second stock as newly added material.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .noMaterialEffect)
        }
        XCTAssertEqual(overlap.current.active, [left.id: left.version, right.id: right.version])
    }

    @MainActor func testChangingPrimaryKeepsSavedConsumersAndPromptsAssemblyRepair() async throws {
        let history = makeHistory()
        let (stocks, bridge) = try await fixture(in: history)
        let far = try await plate(at: 70, named: "Assembly Partner", in: history)
        let original = [stocks[2], stocks[0], stocks[1]].map(\.version)
        let feature = join(bridge.id, targets: original)
        try await append(feature, to: history)
        let priorOutput = BodyVersion(original[0].bodyId, feature.id)
        let move = try await add(.transform(.init(translation: SIMD3(0, 1, 0))), inputs: [.target(priorOutput)], to: history)
        let anchor = try bodyFor(move.id, in: history)
        let parentFace = try await anchor.planarFace(normal: SIMD3(1, 0, 0), offset: 50, geometry: geometry)
        let childFace = try await far.planarFace(normal: SIMD3(-1, 0, 0), offset: -70, geometry: geometry)
        let joint = try AssemblyJoint(name: "Bridge Attachment", kind: .fixed,
                                      parent: .init(bodyID: anchor.id, faceKey: parentFace),
                                      child: .init(bodyID: far.id, faceKey: childFace))
        try await history.commit(history.prepareAssemblyJoints([joint]))
        XCTAssertNil(history.current.assembly.diagnostics[joint.id])

        let reordered = stocks.map(\.version)
        let swap = try await prepare(join(bridge.id, targets: reordered, id: feature.id), in: history)
        XCTAssertEqual(history.current.active[anchor.id], anchor.version)
        XCTAssertEqual(swap.result.scopedJoinResults[feature.id]?.primary, reordered[0])
        XCTAssertEqual(swap.result.package.manifest.features.first(where: { $0.id == move.id })?.inputs, [.target(priorOutput)])
        let newPrimary = BodyVersion(reordered[0].bodyId, feature.id)
        XCTAssertEqual(swap.result.active[newPrimary.bodyId], newPrimary)
        XCTAssertNil(swap.result.active[priorOutput.bodyId])
        XCTAssertEqual(swap.result.blockingReference(for: move.id),
                       BlockingReference(featureID: feature.id, field: .target, reason: .consumedBody))
        XCTAssertTrue(swap.result.states[move.id]?.message?.contains("absorbed") == true)
        XCTAssertTrue(swap.downstreamProblems.contains { $0.id == move.id && $0.isFailure })
        XCTAssertTrue(swap.downstreamProblems.contains { $0.id == joint.id && $0.isFailure })
        XCTAssertEqual(swap.result.package.manifest.assemblyJoints, [joint])

        try history.commit(swap)
        try await editFeature(move.id, in: history) {
            $0.inputs = [.target(newPrimary)]
            $0.outputs = []
        }
        XCTAssertEqual(history.current.states[move.id], .valid)
        XCTAssertEqual(history.current.active[newPrimary.bodyId], BodyVersion(newPrimary.bodyId, move.id))
    }

    @MainActor func testPatternedRevolveJoinUsesCombinedToolVolumeAndCapture() async throws {
        let history = makeHistory()
        let lower = try await disk(at: 0, in: history)
        let upper = try await disk(at: 3, in: history)
        var profile = SketchDraft()
        try profile.rectangle(Point2(7, -1), Point2(9, 5))
        let axis = SketchEntity(.line(Point2(4, -2), Point2(4, 10)), construction: true)
        profile.entities.append(axis)
        let section = try await add(Feature.sketch(profile, on: .xz), to: history)
        let grid = try CutPattern.rectangular(.init(columns: 1, rows: 2, columnSpacing: 0, rowSpacing: 4))
        let evaluator = PartEvaluator(geometry: geometry)
        var parameters = RevolveParameters(angle: 2 * .pi, mode: .join, axisEntityId: axis.id, pattern: grid)
        let recipe = Feature(.revolve(parameters), inputs: [.profile(section.id)])
        let scope = try await evaluator.captureIntersectedProfileTargets(recipe, in: history.current)
        XCTAssertEqual(scope, [lower.version, upper.version])
        parameters.multipleTargets = true
        let feature = Feature(.revolve(parameters), inputs: [.profile(section.id)] + scope.map(FeatureInput.target))
        let result = try await prepare(feature, in: history).result
        XCTAssertEqual(result.scopedJoinResults[feature.id]?.primary, lower.version)
        XCTAssertEqual(result.scopedJoinResults[feature.id]?.absorbed, [upper.version])
        XCTAssertEqual(try XCTUnwrap(result.scopedJoinResults[feature.id]?.addedVolume), 146 * .pi, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(result.bodies.first).scene.properties.volume, 178 * .pi, accuracy: 1e-6)
    }

    @MainActor private func fixture(in history: PartHistory) async throws -> ([EvaluatedBody], Feature) {
        let a = try await plate(at: 0, named: "Left", in: history)
        let b = try await plate(at: 20, named: "Middle", in: history)
        let c = try await plate(at: 40, named: "Right", appearance: .steel, in: history)
        let bridge = try await add(Feature.rectSketch(Point2(8, 4), Point2(42, 6)), to: history)
        return ([a, b, c], bridge)
    }

    @MainActor private func plate(at x: Double, named name: String, appearance: BodyAppearancePreset = .default,
                                  in history: PartHistory) async throws -> EvaluatedBody {
        let profile = try await add(Feature.rectSketch(.zero, Point2(10, 10)), to: history)
        let stock = try await add(Feature.extrude(profile.id, distance: 4), to: history)
        let raw = try bodyFor(stock.id, in: history)
        let move = try await add(.transform(.init(translation: SIMD3(x, 0, 0))), inputs: [.target(raw.version)], to: history)
        try await edit(history) { package in
            let index = try XCTUnwrap(package.manifest.bodies.firstIndex { $0.id == raw.id })
            package.manifest.bodies[index].name = name
            package.manifest.bodies[index].appearance = appearance
        }
        return try bodyFor(move.id, in: history)
    }

    @MainActor private func disk(at z: Double, in history: PartHistory) async throws -> EvaluatedBody {
        let draft = SketchDraft(entities: [SketchEntity(.circle(center: Point2(4, 0), radius: 4))])
        let sketch = try await add(Feature.sketch(draft, offset: z), to: history)
        let stock = try await add(Feature.extrude(sketch.id, distance: 1), to: history)
        return try bodyFor(stock.id, in: history)
    }

    private func join(_ profile: CADID, targets: [BodyVersion], id: CADID = CADID()) -> Feature {
        Feature(.extrude(.init(distance: 4, mode: .join, multipleTargets: true)),
                inputs: [.profile(profile)] + targets.map(FeatureInput.target), id: id)
    }

    @MainActor private func prepare(_ feature: Feature, in history: PartHistory) async throws -> PartHistory.Candidate {
        var package = history.current.package
        if let index = package.manifest.features.firstIndex(where: { $0.id == feature.id }) {
            package.manifest.features[index] = feature
        } else { package.manifest.features.append(feature) }
        return try await history.prepare(package, editing: feature.id)
    }
}
