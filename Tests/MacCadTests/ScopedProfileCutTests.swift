import Foundation
import MacCadSketch
import XCTest
@testable import MacCadCore

final class ScopedProfileCutTests: XCTestCase {
    @MainActor func testThroughAllPreservesScopeBodyIDsAndEachAuthoredPlacement() async throws {
        let history = makeHistory()
        let lower = try await plate("Lower Plate", height: 5, offset: SIMD3(2, 3, 2), in: history)
        let upper = try await plate("Upper Plate", height: 7, offset: SIMD3(-1, 2, 13), in: history)
        let unselected = try await plate("Unselected Plate", height: 4, offset: SIMD3(0, 0, 8), in: history)
        let profile = try await slotProfile(in: history)
        let inputs = [upper.version, lower.version]
        let command = scopedCut(profile.id, on: inputs, extent: .throughAll)
        let baseline = history.current
        var proposed = baseline.package
        proposed.manifest.features.append(command)
        let candidate = try await history.prepare(proposed, editing: command.id)
        XCTAssertEqual(history.current.active, baseline.active)
        let evaluated = candidate.result
        let saved = try XCTUnwrap(evaluated.package.manifest.features.last)
        XCTAssertEqual(saved.profileCutTargets, inputs)
        XCTAssertEqual(saved.outputs, inputs.map { FeatureOutput($0.bodyId, .update, "target/\($0.bodyId)") })
        assertRemovals(evaluated, cut: command.id, targets: inputs, volumes: [280, 200])
        XCTAssertEqual(evaluated.active[unselected.id], unselected.version)
        XCTAssertEqual(evaluated.versions[unselected.version]?.scene.mesh.id, unselected.scene.mesh.id)
        for plate in [upper, lower] {
            let output = BodyVersion(plate.id, command.id)
            let body = try XCTUnwrap(evaluated.versions[output])
            XCTAssertEqual(evaluated.active[plate.id], output)
            XCTAssertEqual(evaluated.consumer(of: plate.version), command.id)
            XCTAssertEqual(body.scene.properties.solidCount, 1)
            XCTAssertEqual(body.scene.properties.minimum, plate.scene.properties.minimum)
            XCTAssertEqual(body.scene.properties.maximum, plate.scene.properties.maximum)
            assertDistance(evaluated.authoredPlacement(for: output).translation,
                           baseline.authoredPlacement(for: plate.version).translation)
        }

        try history.commit(candidate)
        history.undo()
        XCTAssertEqual(history.current.active, baseline.active)
        history.redo()
        XCTAssertEqual(history.current.active, evaluated.active)
        let unchanged = try await history.prepare(history.current.package)
        assertRemovals(unchanged.result, cut: command.id, targets: inputs, volumes: [280, 200])
        for plate in [upper, lower] {
            let version = BodyVersion(plate.id, command.id)
            XCTAssertEqual(unchanged.result.versions[version]?.scene.mesh.id, evaluated.versions[version]?.scene.mesh.id)
            XCTAssertEqual(unchanged.result.consumer(of: plate.version), command.id)
        }

        let follow = Feature(.transform(.init(translation: SIMD3(1, 0, 0))), inputs: [.target(BodyVersion(upper.id, command.id))])
        try await append(follow, to: history)
        try await setParameters([width(6)], in: history)
        assertRemovals(history.current, cut: command.id, targets: inputs, volumes: [420, 300])
        XCTAssertEqual(history.current.active[upper.id], BodyVersion(upper.id, follow.id))
        XCTAssertEqual(history.current.states[follow.id], .valid)
        let reopened = try await roundTrip(history, named: "Stacked Plates.maccad")
        assertRemovals(reopened, cut: command.id, targets: inputs, volumes: [420, 300])
        XCTAssertEqual(reopened.active, history.current.active)
        XCTAssertEqual(reopened.package.manifest.features.first { $0.id == command.id }?.profileCutTargets, inputs)
    }

    @MainActor func testLateDisjointTargetLeavesAllBodiesAndLastValidCandidateIntact() async throws {
        let history = makeHistory()
        let first = try await plate("First Plate", height: 3, offset: SIMD3(0, 0, -4), in: history)
        let second = try await plate("Second Plate", height: 5, offset: SIMD3(0, 0, -12), in: history)
        let disjoint = try await plate("Far Plate", height: 4, offset: SIMD3(60, 0, -6), in: history)
        let profile = try await slotProfile(in: history)
        let targets = [first.version, second.version]
        let accepted = scopedCut(profile.id, on: targets, extent: .distance, direction: .reverse)
        try await append(accepted, to: history)
        assertRemovals(history.current, cut: accepted.id, targets: targets, volumes: [120, 120])
        let settled = history.current

        var rejected = settled.package
        rejected.manifest.features[rejected.manifest.features.count - 1].inputs.append(.target(disjoint.version))
        rejected.manifest.features[rejected.manifest.features.count - 1].outputs = []
        do {
            _ = try await history.prepare(rejected, editing: accepted.id)
            XCTFail("A disjoint late target must fail every cut in the scope.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .noMaterialEffect)
            XCTAssertEqual(failure.fields, [.target])
            XCTAssertEqual(failure.inputIndex, 2)
            XCTAssertTrue(failure.message.contains("Far Plate"), failure.message)
        }
        XCTAssertEqual(history.current.active, settled.active)
        for target in targets {
            let output = BodyVersion(target.bodyId, accepted.id)
            XCTAssertEqual(history.current.versions[output]?.scene.mesh.id, settled.versions[output]?.scene.mesh.id)
        }

        let failed = try await PartEvaluator(geometry: geometry).evaluate(rejected)
        XCTAssertNil(failed.scopedCutRemovals[accepted.id])
        XCTAssertEqual(failed.package.manifest.features.last?.outputs, [])
        for source in [first, second, disjoint] {
            XCTAssertEqual(failed.active[source.id], source.version)
            XCTAssertNil(failed.versions[BodyVersion(source.id, accepted.id)])
            XCTAssertNil(failed.consumer(of: source.version))
            XCTAssertEqual(failed.upstreamFailures[source.version]?.map(\.id), [accepted.id])
        }
    }

    @MainActor func testSymmetricThroughAllInsertionContinuesEachSelectedBody() async throws {
        let history = makeHistory()
        let lower = try await plate("Below", height: 5, offset: SIMD3(0, 0, -9), in: history)
        let upper = try await plate("Above", height: 7, offset: SIMD3(0, 0, 7), in: history)
        let profile = try await slotProfile(in: history)
        let shift = RigidTransform(translation: SIMD3(1, 0, 0))
        let lowerMove = try await add(.transform(shift), inputs: [.target(lower.version)], to: history)
        let upperMove = try await add(.transform(shift), inputs: [.target(upper.version)], to: history)
        let targets = [lower.version, upper.version]
        let command = scopedCut(profile.id, on: targets, extent: .throughAll, direction: .symmetric)
        let candidate = try await history.prepareInsertion(command, before: lowerMove.id, continuingBody: true)
        XCTAssertTrue(candidate.downstreamProblems.isEmpty)
        assertRemovals(candidate.result, cut: command.id, targets: targets, volumes: [200, 280])
        for (body, move) in [(lower, lowerMove), (upper, upperMove)] {
            let saved = try XCTUnwrap(candidate.result.package.manifest.features.first { $0.id == move.id })
            XCTAssertEqual(saved.inputs, [.target(BodyVersion(body.id, command.id))])
            XCTAssertEqual(candidate.result.active[body.id], BodyVersion(body.id, move.id))
            XCTAssertEqual(candidate.result.states[move.id], .valid)
        }
    }

    func testScopeWireRequiresOptInAndExactlyMatchingOrderedOutputs() throws {
        let profile = CADID()
        let targets = (0..<64).map { _ in BodyVersion(CADID(), CADID()) }
        let valid = scopedCut(profile, on: targets, extent: .throughAll)
        var manifest = PartManifest(occt: geometry.version)
        manifest.features = [valid]
        try manifest.validate()
        let data = try JSONEncoder().encode(manifest)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"multipleTargets\":true"))
        XCTAssertEqual(try JSONDecoder().decode(PartManifest.self, from: data).features.first?.profileCutTargets, targets)

        func rejects(_ change: (inout Feature) -> Void) {
            var copy = manifest
            change(&copy.features[0])
            XCTAssertThrowsError(try copy.validate())
        }
        rejects { $0.inputs.append(.target(BodyVersion(CADID(), CADID()))) }
        rejects { $0.inputs[2] = .target(BodyVersion(targets[0].bodyId, CADID())) }
        rejects { $0.outputs = [FeatureOutput(targets[0].bodyId, .update, "target/\(targets[0].bodyId)")] }
        rejects { $0.outputs = targets.reversed().map { FeatureOutput($0.bodyId, .update, "target/\($0.bodyId)") } }
        rejects { $0.parameters = .extrude(.init(distance: 10, mode: .cut, extent: .throughAll)) }
        rejects { $0.parameters = .extrude(.init(distance: 10, mode: .join, extent: .throughAll, multipleTargets: true)) }
        rejects { $0.parameters = .extrude(.init(distance: 10, mode: .cut, extent: .toFace, multipleTargets: true)) }

        manifest.features = [Feature(.extrude(.init(distance: 5, mode: .cut)), inputs: [.profile(profile), .target(targets[0])])]
        let single = try JSONEncoder().encode(manifest)
        XCTAssertFalse(String(decoding: single, as: UTF8.self).contains("multipleTargets"))
        XCTAssertNoThrow(try JSONDecoder().decode(PartManifest.self, from: single))
    }

    @MainActor private func plate(_ name: String, height: Double, offset: SIMD3<Double>, in history: PartHistory) async throws -> EvaluatedBody {
        let profile = try await add(Feature.rectSketch(.zero, Point2(40, 30), on: .xy), to: history)
        let stock = try await add(Feature.extrude(profile.id, distance: height), to: history)
        let body = try bodyFor(stock.id, in: history)
        let move = try await add(.transform(.init(translation: offset)), inputs: [.target(body.version)], to: history)
        try await edit(history) { package in
            let index = try XCTUnwrap(package.manifest.bodies.firstIndex { $0.id == body.id })
            package.manifest.bodies[index].name = name
        }
        return try bodyFor(move.id, in: history)
    }

    private func width(_ value: Double) throws -> DocumentParameter {
        try DocumentParameter(name: "slot_width", kind: .length, formula: .init("\(value) mm", unit: .mm))
    }

    @MainActor private func slotProfile(in history: PartHistory) async throws -> Feature {
        try await setParameters([width(4)], in: history)
        var draft = SketchDraft()
        let lines = try draft.rectangle(Point2(10, 10), Point2(20, 14), dimensioned: true)
        let widthConstraint = try XCTUnwrap(draft.constraints.first { $0.kind == .length && $0.refs == [SketchRef(lines[1], .entity)] })
        let expression = FeatureExpression(field: .sketchDimension(.scalar(widthConstraint.id)), formula: try .init("slot_width", unit: .mm))
        let feature = Feature(.sketch(.init(frame: .init(.xy), draft: draft)), inputs: [.datum(.xy)], expressions: [expression])
        return try await add(feature, to: history)
    }

    private func scopedCut(_ profile: CADID, on targets: [BodyVersion], extent: ExtrudeParameters.Extent,
                           direction: ExtrudeParameters.Direction = .normal) -> Feature {
        Feature(.extrude(.init(distance: 10, direction: direction, mode: .cut, extent: extent, multipleTargets: true)),
                inputs: [.profile(profile)] + targets.map(FeatureInput.target))
    }

    private func assertRemovals(_ evaluation: PartEvaluation, cut: CADID, targets: [BodyVersion], volumes: [Double],
                                file: StaticString = #filePath, line: UInt = #line) {
        guard let rows = evaluation.scopedCutRemovals[cut] else { return XCTFail("Missing native Cut volume report.", file: file, line: line) }
        XCTAssertEqual(rows.map(\.target), targets, file: file, line: line)
        XCTAssertEqual(rows.count, volumes.count, file: file, line: line)
        for (row, volume) in zip(rows, volumes) { XCTAssertEqual(row.removedVolume, volume, accuracy: 1e-6, file: file, line: line) }
    }
}
