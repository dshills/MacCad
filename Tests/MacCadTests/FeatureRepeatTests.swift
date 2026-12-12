import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCadCore

final class FeatureRepeatTests: XCTestCase {
    @MainActor func testNamedHoleAndRepeatSurviveRigidMoveUndoAndSave() async throws {
        let history = makeHistory()
        let (stock, _) = try await makeStock(in: history, thickness: 8)
        try await setParameters([parameter("drill", "4"), parameter("copies", "3", kind: .number)], in: history)
        let source = try await drill(stock, at: Point2(10, 20), top: 8, diameterExpression: "drill", in: history)
        let drilled = try bodyFor(source.id, in: history)
        let move = try await add(.transform(.init(translation: SIMD3(5, 2, 0))), inputs: [.target(drilled.version)], to: history)
        let moved = try bodyFor(move.id, in: history)
        let repeatFeature = try repeatOperation(source.id, targets: [moved.version], arrangement: .linearX, spacing: 15,
                                                expressions: [.init(field: .columns, formula: ParameterFormula("copies", unit: .mm))])
        let original = history.current
        XCTAssertEqual(try original.repeatTargetVersions(source: source.id, mode: .cut), [moved.version])
        let frame = try XCTUnwrap(original.repeatSourceFrame(source: source.id))
        assertDistance(frame.origin, SIMD3(5, 2, 8))

        try await append(repeatFeature, to: history)
        let final = try bodyFor(repeatFeature.id, in: history)
        XCTAssertEqual(final.id, stock.id)
        XCTAssertEqual(final.scene.properties.volume, 19200 - 96 * .pi, accuracy: 1e-6)
        XCTAssertEqual(history.current.repeatResults[repeatFeature.id]?.first?.positions, [1, 2])
        XCTAssertEqual(history.current.consumer(of: moved.version), repeatFeature.id)
        let cap = try await final.topFace(at: 8, geometry: geometry)
        for x in [15.0, 30, 45] {
            let material = try await geometry.contains(SIMD3(x, 22, 8), onPlanarFace: cap.key, of: final.scene.solid)
            XCTAssertFalse(material)
        }
        try await setParameters([parameter("drill", "6"), parameter("copies", "3", kind: .number)], in: history, checkDownstream: true)
        XCTAssertEqual(try bodyFor(repeatFeature.id, in: history).scene.properties.volume, 19200 - 216 * .pi, accuracy: 1e-6)
        history.undo()
        XCTAssertEqual(try bodyFor(repeatFeature.id, in: history).scene.properties.volume, 19200 - 96 * .pi, accuracy: 1e-6)
        history.redo()
        let replay = try await roundTrip(history, named: "Linked Hole Repeat.maccad")
        XCTAssertEqual(replay.package.manifest.features.last?.repeatSourceID, source.id)
        XCTAssertEqual(replay.package.manifest.features.last?.repeatTargets, [moved.version])
        XCTAssertEqual(try bodyFor(repeatFeature.id, in: replay).scene.properties.volume, 19200 - 216 * .pi, accuracy: 1e-6)
        XCTAssertEqual(replay.repeatResults[repeatFeature.id]?.first?.positions, [1, 2])
    }

    @MainActor func testOverlapAndLateMissKeepSourceAndRepairUsesEarlierValidSource() async throws {
        let history = makeHistory()
        let (stock, _) = try await makeStock(in: history, thickness: 8)
        let first = try await drill(stock, at: Point2(10, 10), top: 8, in: history)
        let firstBody = try bodyFor(first.id, in: history)
        let second = try await drill(firstBody, at: Point2(10, 30), top: 8, in: history)
        let secondBody = try bodyFor(second.id, in: history)
        for spacing in [2.0, 30] {
            let invalid = try repeatOperation(first.id, targets: [secondBody.version], arrangement: .linearX, spacing: spacing)
            do {
                _ = try await prepare(invalid, in: history)
                XCTFail("Overlap or a late missed copy must fail atomically.")
            } catch let failure as GeometryFailure {
                XCTAssertEqual(failure.fields, [.columns])
                XCTAssertEqual(failure.inputIndex, spacing == 2 ? 1 : 2)
                XCTAssertTrue(failure.message.hasPrefix(spacing == 2 ? "Position 2." : "Position 3."))
            }
            XCTAssertEqual(history.current.active[stock.id], secondBody.version)
        }
        let repeatFeature = try repeatOperation(first.id, targets: [secondBody.version], arrangement: .linearX, spacing: 15)
        try await append(repeatFeature, to: history)
        let repair = try await prepareFeatureEdit(repeatFeature.id, in: history) {
            $0.inputs[0] = .featureSource(second.id)
        }
        let repaired = try bodyFor(repeatFeature.id, in: repair.result)
        let top = try await repaired.topFace(at: 8, geometry: geometry)
        let firstRowMaterial = try await geometry.contains(SIMD3(25, 10, 8), onPlanarFace: top.key, of: repaired.scene.solid)
        let secondRowMaterial = try await geometry.contains(SIMD3(25, 30, 8), onPlanarFace: top.key, of: repaired.scene.solid)
        XCTAssertTrue(firstRowMaterial)
        XCTAssertFalse(secondRowMaterial)
        XCTAssertEqual(repaired.scene.properties.volume, 19200 - 128 * .pi, accuracy: 1e-6)
        try history.commit(repair)
        try await edit(history, deletingOrSuppressing: second.id) { package in
            let index = try XCTUnwrap(package.manifest.features.firstIndex { $0.id == second.id })
            package.manifest.features[index].enabled = false
        }
        XCTAssertEqual(history.current.blockingReference(for: repeatFeature.id)?.field, .profile)
        XCTAssertEqual(history.current.active[stock.id], firstBody.version)
        XCTAssertNil(history.current.repeatResults[repeatFeature.id])
    }

    @MainActor func testThroughAllUsesCurrentStockDepthAfterJoinAndRotation() async throws {
        let history = makeHistory()
        let (plate, _) = try await makeStock(in: history, thickness: 8)
        let source = try await drill(plate, at: Point2(10, 20), top: 8, in: history)
        let drilled = try bodyFor(source.id, in: history)
        let profile = try await add(Feature.rectSketch(Point2(20, 0), Point2(60, 40), offset: -10), to: history)
        let backer = try await add(.extrude(.init(distance: 11, mode: .join)),
                                   inputs: [.profile(profile.id), .target(drilled.version)], to: history)
        let builtUp = try bodyFor(backer.id, in: history)
        XCTAssertEqual(builtUp.scene.properties.volume, 35200 - 32 * .pi, accuracy: 1e-6)
        let move = try await add(.transform(.init(rotation: SIMD3(0, .pi / 2, 0), translation: SIMD3(5, 6, 7))),
                                 inputs: [.target(builtUp.version)], to: history)
        let moved = try bodyFor(move.id, in: history)
        let repeatFeature = try repeatOperation(source.id, targets: [moved.version], arrangement: .linearX, spacing: 15)
        try await append(repeatFeature, to: history)

        let finished = try bodyFor(repeatFeature.id, in: history)
        XCTAssertEqual(finished.scene.properties.volume, 35200 - 176 * .pi, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(history.current.repeatResults[repeatFeature.id]?.first?.volumeChange), -144 * .pi, accuracy: 1e-6)
        XCTAssertEqual(history.current.versions[drilled.version]?.scene.mesh.id, drilled.scene.mesh.id)
        XCTAssertEqual(try XCTUnwrap(history.current.versions[drilled.version]?.scene.properties.volume), 19200 - 32 * .pi, accuracy: 1e-6)
    }

    @MainActor func testSignedCircularPocketUsesYZAndBossAddsNativeVolume() async throws {
        let history = makeHistory()
        let (stock, _) = try await makeStock(in: history, size: Point2(40, 36), thickness: 8, plane: .yz)
        let pocket = try await add(Feature.rectSketch(Point2(28, 16), Point2(32, 20), on: .yz, offset: 8), to: history)
        let cut = try await add(.extrude(.init(distance: 2, direction: .reverse, mode: .cut)),
                                inputs: [.profile(pocket.id), .target(stock.version)], to: history)
        let bored = try bodyFor(cut.id, in: history)
        let circular = try FeatureRepeatParameters(mode: .cut, arrangement: .circular, count: 3,
                                                    center: Point2(20, 18), sweep: -.pi)
        let repeatFeature = Feature(.repeatFeature(circular), inputs: [.featureSource(cut.id), .target(bored.version)])
        try await append(repeatFeature, to: history)
        let patterned = try bodyFor(repeatFeature.id, in: history)
        XCTAssertEqual(patterned.scene.properties.volume, 40 * 36 * 8 - 3 * 32, accuracy: 1e-6)
        let key = try await patterned.planarFace(normal: SIMD3(1, 0, 0), offset: 8, geometry: geometry)
        let expectedVoid = try await geometry.contains(SIMD3(8, 20, 8), onPlanarFace: key, of: patterned.scene.solid)
        let oppositeSide = try await geometry.contains(SIMD3(8, 20, 28), onPlanarFace: key, of: patterned.scene.solid)
        XCTAssertFalse(expectedVoid)
        XCTAssertTrue(oppositeSide)

        let additive = makeHistory()
        let (plate, _) = try await makeStock(in: additive, thickness: 8)
        let profile = try await add(Feature.rectSketch(Point2(8, 18), Point2(12, 22), offset: 8), to: additive)
        let join = try await add(.extrude(.init(distance: 5.5, mode: .join, startOffset: -0.5)),
                                 inputs: [.profile(profile.id), .target(plate.version)], to: additive)
        let raised = try bodyFor(join.id, in: additive)
        let bosses = try repeatOperation(join.id, targets: [raised.version], mode: .join, arrangement: .linearX, spacing: 15)
        try await append(bosses, to: additive)
        let joined = try bodyFor(bosses.id, in: additive)
        XCTAssertEqual(joined.id, plate.id)
        XCTAssertEqual(joined.scene.properties.volume, 19200 + 240, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(additive.current.repeatResults[bosses.id]?.first?.volumeChange), 160, accuracy: 1e-6)
        let wrongMode = try repeatOperation(join.id, targets: [joined.version], arrangement: .linearY, spacing: 10)
        do {
            _ = try await prepare(wrongMode, in: additive)
            XCTFail("An additive source must not silently switch a repeat to Cut.")
        } catch let failure as GeometryFailure { XCTAssertEqual(failure.fields, [.profile]) }
    }

    @MainActor func testScopedRepeatKeepsSourceOrderAndRejectsSeparateMotion() async throws {
        let history = makeHistory()
        let rearSketch = try await add(Feature.rectSketch(.zero, Point2(60, 40), offset: -6), to: history)
        let rearFeature = try await add(Feature.extrude(rearSketch.id, distance: 4), to: history)
        let rear = try bodyFor(rearFeature.id, in: history)
        let entrySketch = try await add(Feature.rectSketch(.zero, Point2(60, 40)), to: history)
        let entryFeature = try await add(Feature.extrude(entrySketch.id, distance: 8), to: history)
        let entry = try bodyFor(entryFeature.id, in: history)
        let source = try await drill(entry, at: Point2(10, 20), top: 8, extras: [rear], in: history)
        let targets = [entry, rear].map { BodyVersion($0.id, source.id) }
        XCTAssertEqual(try history.current.repeatTargetVersions(source: source.id, mode: .cut), targets)
        let repeatFeature = try repeatOperation(source.id, targets: targets, arrangement: .linearX, spacing: 15)
        let candidate = try await prepare(repeatFeature, in: history)
        let results = try XCTUnwrap(candidate.result.repeatResults[repeatFeature.id])
        XCTAssertEqual(results.map(\.target), targets)
        XCTAssertEqual(results[0].volumeChange, -64 * .pi, accuracy: 1e-6)
        XCTAssertEqual(results[1].volumeChange, -32 * .pi, accuracy: 1e-6)
        XCTAssertEqual(results.map(\.positions), [[1, 2], [1, 2]])

        _ = try await add(.transform(.init(translation: SIMD3(2, 0, 0))), inputs: [.target(targets[1])], to: history)
        XCTAssertThrowsError(try history.current.repeatTargetVersions(source: source.id, mode: .cut)) { error in
            XCTAssertEqual((error as? GeometryFailure)?.inputIndex, 1)
        }
    }

    private func parameter(_ name: String, _ formula: String, kind: ParameterKind = .length) throws -> DocumentParameter {
        .init(name: name, kind: kind, formula: try ParameterFormula(formula, unit: .mm))
    }

    @MainActor private func drill(_ stock: EvaluatedBody, at center: Point2, top: Double, diameterExpression: String? = nil,
                                  extras: [EvaluatedBody] = [], in history: PartHistory) async throws -> Feature {
        let face = try await stock.topFace(at: top, geometry: geometry)
        let settings = try HoleParameters(frame: SketchFrame(.xy), center: center, diameter: 4, depth: .throughAll,
                                          multipleTargets: !extras.isEmpty)
        let formulas: [FeatureExpression] = try diameterExpression.map {
            [.init(field: .diameter, formula: try ParameterFormula($0, unit: .mm))]
        } ?? []
        return try await add(.hole(settings), inputs: [.target(stock.version), .face(stock.version, face.key)] + extras.map { .target($0.version) },
                             expressions: formulas, to: history)
    }

    private func repeatOperation(_ source: CADID, targets: [BodyVersion], mode: FeatureRepeatParameters.Mode = .cut,
                                 arrangement: FeatureRepeatParameters.Arrangement, spacing: Double,
                                 expressions: [FeatureExpression] = []) throws -> Feature {
        Feature(.repeatFeature(try FeatureRepeatParameters(mode: mode, arrangement: arrangement, count: 3, spacing: spacing)),
                inputs: [.featureSource(source)] + targets.map(FeatureInput.target), expressions: expressions)
    }

    @MainActor private func prepare(_ feature: Feature, in history: PartHistory) async throws -> PartHistory.Candidate {
        try await prepareEdit(history, editing: feature.id) { $0.manifest.features.append(feature) }
    }
}
