import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCadCore

final class GroupedHoleTests: XCTestCase {
    @MainActor func testGridAngleResolvesOmittedCellsOnStackedStock() async throws {
        let history = makeHistory()
        let entry = try await plate(x: 0, offset: 8, height: 6, in: history)
        let rear = try await plate(x: 20, offset: 0, height: 5, in: history)
        let support = try await entry.topFace(at: 14, geometry: geometry)
        // The grid columns advance up the entry plate and the second row
        // moves 30 mm to the right, crossing only the rear plate.
        let grid = try CutPattern.rectangular(.init(columns: 2, rows: 2, columnSpacing: 10, rowSpacing: -30))
        var feature = try hole(entry: entry, key: support.key, extras: [rear], center: Point2(10, 5),
                               pattern: grid, omitted: [.rectangular(row: 2, column: 1)])
        feature.expressions = [.init(field: .gridAngle, formula: try .init("90 deg", unit: .mm))]
        try await append(feature, to: history)
        let result = try await roundTrip(history, named: "Quarter-turn holes.maccad")
        try assertRemoval(result, of: feature.id, [48 * .pi, 20 * .pi])
        let back = BodyVersion(rear.id, feature.id)
        XCTAssertEqual(result.holeCutPositionOffsets[BodyVersion(entry.id, feature.id)], [0, 1])
        XCTAssertEqual(result.holeCutPositionOffsets[back], [3])
        let mesh = try XCTUnwrap(result.versions[back]).scene.mesh
        XCTAssertTrue(mesh.circularEdges.contains { simd_distance(mesh.worldPoint($0.center), SIMD3(40, 15, 5)) < 1e-7 })
    }

    @MainActor func testThroughStackKeepsSeatOnEntryAndReplaysEachBody() async throws {
        let history = makeHistory()
        let rear = try await plate(x: 20, offset: 0, height: 5, in: history)
        let entry = try await plate(x: 0, offset: 8, height: 6, in: history)
        let support = try await entry.topFace(at: 14, geometry: geometry)
        let baseline = history.current
        let feature = try hole(entry: entry, key: support.key, extras: [rear], center: Point2(25, 10),
                               entrance: .counterbore(diameter: 6, depth: 2))
        let candidate = try await prepare(feature, in: history)
        let result = candidate.result
        XCTAssertEqual(history.current.active, baseline.active)
        let targets = [entry.version, rear.version]
        let versions = targets.map { BodyVersion($0.bodyId, feature.id) }
        XCTAssertEqual(result.package.manifest.features.last?.holeTargets, targets)
        XCTAssertEqual(result.package.manifest.features.last?.outputs.map(\.bodyId), targets.map(\.bodyId))
        try assertRemoval(result, of: feature.id, [34 * .pi, 20 * .pi])
        for (target, output) in zip(targets, versions) {
            XCTAssertEqual(result.active[target.bodyId], output)
            XCTAssertEqual(result.consumer(of: target), feature.id)
            XCTAssertEqual(result.holeCutPositionOffsets[output], [0])
            assertDistance(result.authoredPlacement(for: output).translation, baseline.authoredPlacement(for: target).translation)
        }
        let rearFace = try await rear.planarFace(normal: SIMD3(1, 0, 0), offset: 50, geometry: geometry)
        let rearCut = try XCTUnwrap(result.versions[versions[1]])
        let (centroid, _) = try await geometry.planarFaceCentroid(of: rearFace, on: rearCut.scene.solid)
        assertDistance(centroid, SIMD3(50, 10, 2.5))

        try history.commit(candidate)
        history.undo()
        XCTAssertEqual(history.current.active, baseline.active)
        history.redo()
        XCTAssertEqual(history.current.active, result.active)
        let reused = try await history.prepare(history.current.package).result
        XCTAssertEqual(reused.holeCutPositionOffsets, result.holeCutPositionOffsets)
        XCTAssertEqual(reused.versions[versions[1]]?.scene.mesh.id, rearCut.scene.mesh.id)
        let move = try await add(.transform(.init(translation: SIMD3(0, 1, 0))), inputs: [.target(versions[1])], to: history)
        let replay = try await roundTrip(history, named: "Stacked Counterbore.maccad")
        XCTAssertEqual(replay.states[move.id], .valid)
        let prefix = try XCTUnwrap(replay.historyPrefix(before: move.id))
        XCTAssertEqual(prefix.active, result.active)
        XCTAssertEqual(prefix.holeCutPositionOffsets, result.holeCutPositionOffsets)
        try assertRemoval(prefix, of: feature.id, [34 * .pi, 20 * .pi])
    }

    @MainActor func testNamedBlindDepthAndMissingTargetRepair() async throws {
        let history = makeHistory()
        let entry = try await plate(x: 0, offset: 8, height: 6, in: history)
        let rear = try await plate(x: 20, offset: 0, height: 5, in: history)
        let spare = try await plate(x: 22, offset: -7, height: 5, in: history)
        let support = try await entry.topFace(at: 14, geometry: geometry)
        func depth(_ value: Int) throws -> DocumentParameter {
            .init(name: "drill_depth", kind: .length, formula: try ParameterFormula("\(value)", unit: .mm))
        }
        try await setParameters([depth(11)], in: history)
        var feature = try hole(entry: entry, key: support.key, extras: [rear], center: Point2(25, 10), depth: .blind(6))
        feature.expressions = [.init(field: .blindDepth, formula: try ParameterFormula("drill_depth", unit: .mm))]
        try await append(feature, to: history)
        try assertRemoval(history.current, of: feature.id, [24 * .pi, 8 * .pi])

        let failedEdit = try await prepareEdit(history) { $0.manifest.setParameters([try depth(7)]) }
        XCTAssertNil(failedEdit.result.scopedCutRemovals[feature.id])
        XCTAssertEqual(failedEdit.result.active[entry.id], entry.version)
        XCTAssertEqual(failedEdit.result.active[rear.id], rear.version)
        XCTAssertEqual(history.current.active[rear.id], BodyVersion(rear.id, feature.id))

        try await edit(history, deletingOrSuppressing: rear.version.featureId) { package in
            let index = try XCTUnwrap(package.manifest.features.firstIndex { $0.id == rear.version.featureId })
            package.manifest.features[index].enabled = false
        }
        XCTAssertEqual(history.current.blockedInputIndex(for: feature.id), 1)
        XCTAssertEqual(history.current.active[entry.id], entry.version)
        try await edit(history, editing: feature.id) { package in
            package.manifest.setParameters([try depth(18)])
            let index = try XCTUnwrap(package.manifest.features.firstIndex { $0.id == feature.id })
            package.manifest.features[index].inputs[2] = .target(spare.version)
            package.manifest.features[index].outputs = []
        }
        XCTAssertEqual(history.current.package.manifest.features.last?.holeTargets, [entry.version, spare.version])
        try assertRemoval(history.current, of: feature.id, [24 * .pi, 8 * .pi])
        history.undo()
        XCTAssertEqual(history.current.blockedInputIndex(for: feature.id), 1)
        history.redo()
        XCTAssertEqual(history.current.active[spare.id], BodyVersion(spare.id, feature.id))
    }

    @MainActor func testLayoutCentersCanDrillDifferentBodiesButCannotMissTheStack() async throws {
        let history = makeHistory()
        let entry = try await plate(x: 0, offset: 8, height: 6, in: history)
        let rear = try await plate(x: 20, offset: 0, height: 5, in: history)
        let support = try await entry.topFace(at: 14, geometry: geometry)
        let curves = [40.0, 10.0, 65.0].map { SketchEntity(.circle(center: Point2($0, 10), radius: 3)) }
        let layout = try await add(Feature.sketch(SketchDraft(entities: curves), offset: 2), to: history)
        let baseline = history.current
        let bad = try hole(entry: entry, key: support.key, extras: [rear], center: .zero,
                           layout: layout.id, centers: curves.map(\.id))
        do {
            _ = try await prepare(bad, in: history)
            XCTFail("The third center missed every stock.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.fields, [.profile])
            XCTAssertEqual(failure.inputIndex, 2)
            XCTAssertTrue(failure.affectedSketchEntities.contains(curves[2].id.description))
        }
        XCTAssertEqual(history.current.active, baseline.active)
        let repaired = try hole(entry: entry, key: support.key, extras: [rear], center: .zero,
                                layout: layout.id, centers: curves.prefix(2).map(\.id))
        let result = try await prepare(repaired, in: history).result
        try assertRemoval(result, of: repaired.id, [24 * .pi, 20 * .pi])
        XCTAssertEqual(result.holeCutPositionOffsets[BodyVersion(entry.id, repaired.id)], [1])
        XCTAssertEqual(result.holeCutPositionOffsets[BodyVersion(rear.id, repaired.id)], [0])
        XCTAssertEqual(result.patternCutDiagnostics[repaired.id]?.positionsWithoutMaterial, [])
        XCTAssertEqual(result.scopedCutRemovals[repaired.id]?.first?.patternDiagnostics?.positionsWithoutMaterial, [1])
        XCTAssertEqual(result.scopedCutRemovals[repaired.id]?.last?.patternDiagnostics?.positionsWithoutMaterial, [2])
    }

    @MainActor func testCircularOmissionInXZAndLateDisjointTargetAreAtomic() async throws {
        let history = makeHistory()
        let entry = try await plate(x: 0, offset: 8, height: 6, on: .xz, in: history)
        let rear = try await plate(x: 20, offset: 0, height: 5, on: .xz, in: history)
        let disjoint = try await plate(x: 65, offset: -4, height: 3, on: .xz, in: history)
        let frame = SketchFrame(.xz)
        let key = try await entry.planarFace(normal: frame.normal, offset: 14, geometry: geometry)
        let pattern = try CutPattern.circular(.init(count: 3, center: Point2(25, 10), sweep: .pi))
        let omitted: Set<HolePatternPosition> = [.circular(instance: 2)]
        let failed = try hole(entry: entry, key: key, extras: [rear, disjoint], frame: frame, center: Point2(10, 10),
                              pattern: pattern, omitted: omitted)
        var package = history.current.package
        package.manifest.features.append(failed)
        let result = try await PartEvaluator(geometry: geometry).evaluate(package)
        XCTAssertEqual(result.active, history.current.active)
        XCTAssertTrue(result.holeCutPositionOffsets.isEmpty)
        XCTAssertNil(result.scopedCutRemovals[failed.id])
        do {
            _ = try await prepare(failed, in: history)
            XCTFail("The last target is outside the circular array.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.fields, [.target])
            XCTAssertEqual(failure.inputIndex, 2)
        }
        let valid = try hole(entry: entry, key: key, extras: [rear], frame: frame, center: Point2(10, 10),
                             pattern: pattern, omitted: omitted)
        let cut = try await prepare(valid, in: history).result
        try assertRemoval(cut, of: valid.id, [24 * .pi, 20 * .pi])
        XCTAssertEqual(cut.holeCutPositionOffsets[BodyVersion(entry.id, valid.id)], [0])
        XCTAssertEqual(cut.holeCutPositionOffsets[BodyVersion(rear.id, valid.id)], [2])
        XCTAssertEqual(cut.patternCutDiagnostics[valid.id]?.positionsWithoutMaterial, [])
        XCTAssertEqual(cut.patternCutDiagnostics[valid.id]?.omittedPositions, [2])

        var duplicate = valid
        duplicate.inputs[2] = .target(entry.version)
        package.manifest.features[package.manifest.features.count - 1] = duplicate
        XCTAssertThrowsError(try package.manifest.validateResolved())
        XCTAssertThrowsError(try HoleParameters(frame: frame, center: .zero, diameter: 4, depth: .toFace, multipleTargets: true))
    }

    @MainActor private func plate(x: Double, offset: Double, height: Double, on plane: DatumPlane = .xy,
                                  in history: PartHistory) async throws -> EvaluatedBody {
        let sketch = try await add(Feature.rectSketch(Point2(x, 0), Point2(x + 30, 20), on: plane, offset: offset), to: history)
        let extrusion = try await add(Feature.extrude(sketch.id, distance: height), to: history)
        return try bodyFor(extrusion.id, in: history)
    }

    private func hole(entry: EvaluatedBody, key: String, extras: [EvaluatedBody], frame: SketchFrame = SketchFrame(.xy),
                      center: Point2, depth: HoleParameters.Depth = .throughAll, entrance: HoleParameters.Entrance = .standard,
                      pattern: CutPattern? = nil, omitted: Set<HolePatternPosition> = [],
                      layout: CADID? = nil, centers: [CADID]? = nil) throws -> Feature {
        let settings = try HoleParameters(frame: frame, center: center, diameter: 4, depth: depth, entrance: entrance,
                                          pattern: pattern, omittedPositions: omitted, sketchCenters: centers, multipleTargets: true)
        let references: [FeatureInput] = [.target(entry.version), .face(entry.version, key)]
            + extras.map { .target($0.version) } + (layout.map { [.profile($0)] } ?? [])
        return Feature(.hole(settings), inputs: references)
    }

    @MainActor private func prepare(_ feature: Feature, in history: PartHistory) async throws -> PartHistory.Candidate {
        try await prepareEdit(history, editing: feature.id) { $0.manifest.features.append(feature) }
    }

    private func assertRemoval(_ result: PartEvaluation, of feature: CADID, _ expected: [Double],
                               file: StaticString = #filePath, line: UInt = #line) throws {
        let actual = try XCTUnwrap(result.scopedCutRemovals[feature], file: file, line: line).map(\.removedVolume)
        XCTAssertEqual(actual.count, expected.count, file: file, line: line)
        for (volume, target) in zip(actual, expected) { XCTAssertEqual(volume, target, accuracy: 1e-6, file: file, line: line) }
    }
}
