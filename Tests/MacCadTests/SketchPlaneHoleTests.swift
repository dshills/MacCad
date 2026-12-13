import Foundation
import MacCadSketch
import XCTest
@testable import MacCadCore

final class SketchPlaneHoleTests: XCTestCase {
    @MainActor func testSketchPlaneCountersinkLosesAirGapOnlyOnceAndReplays() async throws {
        let history = makeHistory()
        let near = try await plate(x: 0, at: 1, thickness: 4, in: history)
        let rear = try await plate(x: 0, at: 7, thickness: 3, in: history)
        let point = center(10)
        let layout = try await add(Feature.sketch(SketchDraft(entities: [point])), to: history)
        let parameters = try HoleParameters(frame: SketchFrame(.xy), center: .zero, diameter: 4, depth: .throughAll,
                                            entrance: .countersink(diameter: 8, angle: .pi / 2),
                                            sketchCenters: [point.id], multipleTargets: true, sketchDirection: .normal)
        XCTAssertEqual(try XCTUnwrap(parameters.seatDepth), 2, accuracy: 1e-10)
        let feature = Feature(.hole(parameters), inputs: [.target(near.version), .target(rear.version), .profile(layout.id)],
                              expressions: [.init(field: .entranceDiameter, formula: try ParameterFormula("seat_size", unit: .mm))])
        func dimension(_ diameter: Int) throws -> DocumentParameter {
            .init(name: "seat_size", kind: .length, formula: try ParameterFormula("\(diameter) mm", unit: .mm))
        }
        try await setParameters([dimension(8)], in: history)
        try await append(feature, to: history)
        func verify(_ part: PartEvaluation, rim: Double, frontVolume: Double) throws {
            try assertRemovals(part, feature: feature.id, expected: [frontVolume, 12 * .pi])
            let front = try XCTUnwrap(part.versions[BodyVersion(near.id, feature.id)]).scene.mesh
            let back = try XCTUnwrap(part.versions[BodyVersion(rear.id, feature.id)]).scene.mesh
            let opening = try XCTUnwrap(front.circularEdges.first { abs(front.origin.z + $0.center.z - 1) < 1e-7 })
            XCTAssertEqual(2 * opening.radius, rim, accuracy: 1e-7)
            XCTAssertFalse(front.conicalFaceKeys.isEmpty)
            XCTAssertTrue(back.conicalFaceKeys.isEmpty)
            XCTAssertFalse(back.circularEdges.isEmpty)
            for circle in back.circularEdges { XCTAssertEqual(2 * circle.radius, 4, accuracy: 1e-7) }
        }
        // One millimeter of the taper lies in air. Only the front plate contains a frustum.
        try verify(history.current, rim: 6, frontVolume: 55 * .pi / 3)
        try await setParameters([dimension(10)], in: history, checkDownstream: true)
        let replay = try await roundTrip(history, named: "Countersunk Plate Stack.maccad")
        try verify(replay, rim: 8, frontVolume: 80 * .pi / 3)
    }

    @MainActor func testSketchPlaneCounterboreCapturesSeatOnlyStock() async throws {
        let service = geometry, point = center(10)
        let history = makeHistory(geometry: service)
        // The shaft misses both plates by 1 mm. The wider seat clips only the front plate.
        let front = try await plate(x: 13, at: 1, thickness: 3, in: history)
        let rear = try await plate(x: 13, at: 5, thickness: 2, in: history)
        let layout = try await add(Feature.sketch(SketchDraft(entities: [point])), to: history)
        let parameters = try HoleParameters(frame: SketchFrame(.xy), center: .zero, diameter: 4, depth: .throughAll,
                                            entrance: .counterbore(diameter: 8, depth: 1),
                                            sketchCenters: [point.id], sketchDirection: .normal)
        var recipe = Feature(.hole(parameters), inputs: [.profile(layout.id)],
                             expressions: [.init(field: .entranceDepth, formula: try ParameterFormula("seat_depth", unit: .mm))])
        try await setParameters([.init(name: "seat_depth", kind: .length, formula: ParameterFormula("3 mm", unit: .mm))],
                                in: history)
        let targets = try await PartEvaluator(geometry: service).captureIntersectedProfileTargets(recipe, in: history.current)
        XCTAssertEqual(targets, [front.version])
        recipe.inputs = targets.map(FeatureInput.target) + [.profile(layout.id)]
        try await append(recipe, to: history)
        let segment = 16 * acos(3.0 / 4) - 3 * sqrt(7.0)
        try assertRemovals(history.current, feature: recipe.id, expected: [2 * segment])
        XCTAssertEqual(history.current.active[rear.id], rear.version)
        XCTAssertEqual(history.current.holeCutPositionOffsets[BodyVersion(front.id, recipe.id)], [0])
    }

    @MainActor func testSketchPlaneCounterboreStartsInsideStockAndStopsAtSurface() async throws {
        let history = makeHistory(), point = center(10)
        let stock = try await plate(x: 0, at: -2, thickness: 8, in: history)
        let layout = try await add(Feature.sketch(SketchDraft(entities: [point])), to: history)
        let seat = HoleParameters.Entrance.counterbore(diameter: 8, depth: 2)
        let inside = try HoleParameters(frame: SketchFrame(.xy), center: .zero, diameter: 4, depth: .throughAll,
                                       entrance: seat, sketchCenters: [point.id], sketchDirection: .normal)
        let feature = Feature(.hole(inside), inputs: [.target(stock.version), .profile(layout.id)])
        let prefix = try await prepare(feature, in: history).result
        // The first 2 mm of the stock, behind the layout, remain intact.
        try assertRemovals(prefix, feature: feature.id, expected: [48 * .pi])

        let second = center(10)
        let above = try await add(Feature.sketch(SketchDraft(entities: [second]), offset: 8), to: history)
        let reverse = try HoleParameters(frame: SketchFrame(.xy), center: .zero, diameter: 4, depth: .blind(9),
                                        entrance: seat, sketchCenters: [second.id], sketchDirection: .reverse)
        let blind = Feature(.hole(reverse), inputs: [.target(stock.version), .profile(above.id)])
        try await append(blind, to: history)
        // The shoulder is flush with the surface, so only 7 mm of shaft cuts.
        try assertRemovals(history.current, feature: blind.id, expected: [28 * .pi])
        let mesh = try bodyFor(blind.id, in: history).scene.mesh
        // Ignore any coplanar split left by the shoulder when measuring the opening.
        let rims = Set(mesh.edges.filter { $0.role == .feature }.map(\.key))
        let entry = mesh.circularEdges.filter { rims.contains($0.key) && abs(mesh.origin.z + $0.center.z - 6) < 1e-7 }
        XCTAssertEqual(entry.count, 1)
        XCTAssertEqual(try XCTUnwrap(entry.first).radius, 2, accuracy: 1e-7)
        XCTAssertThrowsError(try HoleParameters(frame: SketchFrame(.xy), center: .zero, diameter: 4, depth: .blind(2),
                                                 entrance: seat, sketchCenters: [point.id], sketchDirection: .reverse))
        XCTAssertThrowsError(try HoleParameters(frame: SketchFrame(.xy), center: .zero, diameter: 4, depth: .toFace,
                                                 entrance: seat, sketchCenters: [point.id], sketchDirection: .reverse))
    }

    @MainActor func testReverseThroughAndNamedBlindAcrossExplicitStock() async throws {
        let history = makeHistory()
        let near = try await plate(x: 0, at: -8, thickness: 6, in: history)
        let far = try await plate(x: 20, at: -14, thickness: 5, in: history)
        let guardStock = try await plate(x: 0, at: 3, thickness: 10, width: 40, in: history)
        let centers = [center(10), center(30)]
        let layout = try await add(Feature.sketch(SketchDraft(entities: centers)), to: history)
        let stocks = [far.version, near.version]
        let baseline = history.current
        let wrongSide = try hole(layout: layout.id, centers: centers.map(\.id), direction: .normal, stocks: stocks)
        do {
            _ = try await prepare(wrongSide, in: history)
            XCTFail("Normal cannot drill the two stocks below the plane.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.fields, [.target])
            XCTAssertEqual(failure.inputIndex, 0)
        }
        XCTAssertEqual(history.current.active, baseline.active)

        let through = try hole(layout: layout.id, centers: centers.map(\.id), direction: .reverse, stocks: stocks)
        try await append(through, to: history)
        let result = history.current
        XCTAssertTrue(through.isSketchPlaneHole)
        XCTAssertEqual(result.package.manifest.features.last?.inputs, stocks.map(FeatureInput.target) + [.profile(layout.id)])
        XCTAssertEqual(result.package.manifest.features.last?.holeTargets, stocks)
        assertDistance(try XCTUnwrap(result.holeOutwardNormals[through.id]), SIMD3(0, 0, 1))
        XCTAssertEqual(result.active[guardStock.id], guardStock.version)
        try assertRemovals(result, feature: through.id, expected: [20 * .pi, 24 * .pi])
        XCTAssertEqual(result.holeCutPositionOffsets[BodyVersion(near.id, through.id)], [0])
        XCTAssertEqual(result.holeCutPositionOffsets[BodyVersion(far.id, through.id)], [1])
        XCTAssertEqual(result.patternCutDiagnostics[through.id]?.positionsWithoutMaterial, [])

        try await setParameters([.init(name: "reach", kind: .length, formula: ParameterFormula("11", unit: .mm))], in: history)
        let blind = try hole(layout: layout.id, centers: centers.map(\.id), direction: .reverse, depth: .blind(10), stocks: stocks)
        try await editFeature(through.id, in: history) {
            $0.parameters = blind.parameters
            $0.expressions = [.init(field: .blindDepth, formula: try ParameterFormula("reach", unit: .mm))]
        }
        let edited = history.current
        try assertRemovals(edited, feature: through.id, expected: [8 * .pi, 24 * .pi])
        history.undo()
        try assertRemovals(history.current, feature: through.id, expected: [20 * .pi, 24 * .pi])
        history.redo()
        let replay = try await roundTrip(history, named: "Sketch Plane Hole Stack.maccad")
        XCTAssertEqual(replay.active, edited.active)
        XCTAssertEqual(replay.holeCutPositionOffsets, edited.holeCutPositionOffsets)
        try assertRemovals(replay, feature: through.id, expected: [8 * .pi, 24 * .pi])
    }

    @MainActor func testSingleStockNormalDrillRepairsCenterAndCanBeRepeated() async throws {
        let history = makeHistory()
        let stock = try await plate(x: 0, at: 3, thickness: 10, width: 60, in: history)
        let centers = [center(10), center(15)]
        let layout = try await add(Feature.sketch(SketchDraft(entities: centers), offset: 1), to: history)
        let original = try hole(layout: layout.id, centers: [centers[0].id], direction: .normal, stocks: [stock.version])
        try await append(original, to: history)
        XCTAssertFalse(original.isScopedHole)
        assertDistance(try XCTUnwrap(history.current.holeLayoutFrames[original.id]?.origin), SIMD3(0, 0, 1))
        assertDistance(try XCTUnwrap(history.current.holeOutwardNormals[original.id]), SIMD3(0, 0, -1))
        try assertRemovals(history.current, feature: original.id, expected: [40 * .pi])

        try await editFeature(layout.id, in: history) {
            guard case .sketch(var sketch) = $0.parameters else { return XCTFail("Expected a layout sketch.") }
            sketch.entities.removeAll { $0.id == centers[0].id }
            $0.parameters = .sketch(sketch)
        }
        XCTAssertEqual(history.current.active[stock.id], stock.version)
        XCTAssertEqual(history.current.holeSketchCenterIssue(for: original.id)?.subshapeKey, centers[0].id.description)
        XCTAssertNotNil(history.current.holeLayoutFrames[original.id])
        let repaired = try hole(layout: layout.id, centers: [centers[1].id], direction: .normal, stocks: [stock.version])
        try await editFeature(original.id, in: history) { $0.parameters = repaired.parameters }
        try assertRemovals(history.current, feature: original.id, expected: [40 * .pi])
        let drilled = try bodyFor(original.id, in: history)
        let arrangement = try FeatureRepeatParameters(mode: .cut, arrangement: .linearX, count: 3, spacing: 15)
        let repeatFeature = Feature(.repeatFeature(arrangement), inputs: [.featureSource(original.id), .target(drilled.version)])
        try await append(repeatFeature, to: history)
        XCTAssertEqual(try bodyFor(repeatFeature.id, in: history).scene.properties.volume, 12000 - 120 * .pi, accuracy: 1e-6)
    }

    @MainActor func testXZPointedDrillUsesSignedPlaneAndRejectsFaceReferences() async throws {
        let history = makeHistory()
        let stock = try await plate(x: 0, at: 2, thickness: 6, on: .xz, in: history)
        let entity = center(10)
        let layout = try await add(Feature.sketch(SketchDraft(entities: [entity]), on: .xz), to: history)
        let settings = try HoleParameters(frame: SketchFrame(.xz), center: .zero, diameter: 4, depth: .blind(5.5),
                                          drillPointAngle: .pi / 2, sketchCenters: [entity.id], sketchDirection: .normal)
        let feature = Feature(.hole(settings), inputs: [.target(stock.version), .profile(layout.id)])
        try await append(feature, to: history)
        try assertRemovals(history.current, feature: feature.id, expected: [50 * .pi / 3])
        assertDistance(try XCTUnwrap(history.current.holeOutwardNormals[feature.id]), SIMD3(0, 1, 0))

        let key = try await stock.planarFace(normal: SIMD3(0, 1, 0), offset: -2, geometry: geometry)
        var incompatible = history.current.package
        let invalidFeature = Feature(.hole(settings), inputs: [.target(stock.version), .face(stock.version, key), .profile(layout.id)])
        incompatible.manifest.features.append(invalidFeature)
        XCTAssertThrowsError(try incompatible.manifest.validateResolved())
        XCTAssertThrowsError(try HoleParameters(frame: SketchFrame(.xz), center: .zero, diameter: 4, depth: .toFace,
                                                 sketchCenters: [entity.id], sketchDirection: .normal))
    }

    private func center(_ x: Double) -> SketchEntity {
        SketchEntity(.circle(center: Point2(x, 10), radius: 1), construction: true)
    }

    @MainActor private func plate(x: Double, at offset: Double, thickness: Double, width: Double = 20,
                                  on plane: DatumPlane = .xy, in history: PartHistory) async throws -> EvaluatedBody {
        let profile = try await add(Feature.rectSketch(Point2(x, 0), Point2(x + width, 20), on: plane, offset: offset), to: history)
        let stock = try await add(Feature.extrude(profile.id, distance: thickness), to: history)
        return try bodyFor(stock.id, in: history)
    }

    private func hole(layout: CADID, centers: [CADID], direction: HoleParameters.SketchDirection,
                      depth: HoleParameters.Depth = .throughAll, stocks: [BodyVersion]) throws -> Feature {
        let parameters = try HoleParameters(frame: SketchFrame(.xy), center: .zero, diameter: 4, depth: depth,
                                            sketchCenters: centers, multipleTargets: stocks.count > 1, sketchDirection: direction)
        return Feature(.hole(parameters), inputs: stocks.map(FeatureInput.target) + [.profile(layout)])
    }

    private func assertRemovals(_ result: PartEvaluation, feature: CADID, expected: [Double],
                                file: StaticString = #filePath, line: UInt = #line) throws {
        let actual = try XCTUnwrap(result.scopedCutRemovals[feature], file: file, line: line).map(\.removedVolume)
        XCTAssertEqual(actual.count, expected.count, file: file, line: line)
        for (actual, expected) in zip(actual, expected) { XCTAssertEqual(actual, expected, accuracy: 1e-6, file: file, line: line) }
    }

    @MainActor private func prepare(_ feature: Feature, in history: PartHistory) async throws -> PartHistory.Candidate {
        try await prepareEdit(history, editing: feature.id) { $0.manifest.features.append(feature) }
    }
}
