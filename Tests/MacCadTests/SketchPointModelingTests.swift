import Foundation
import MacCadSketch
import XCTest
@testable import MacCadCore

final class SketchPointModelingTests: XCTestCase {
    @MainActor func testMixedProfileIgnoresPointForNativeExtrudeSTEPAndDXF() async throws {
        let history = makeHistory()
        var draft = try SketchDraft.rectangle(.zero, Point2(30, 20))
        let contour = draft.entities
        let point = SketchEntity(.point(Point2(73, 12)))
        draft.entities.insert(point, at: 0)
        let sketch = try await add(Feature.sketch(draft), to: history)
        let extrude = try await add(Feature.extrude(sketch.id, distance: 6), to: history)
        let stock = try bodyFor(extrude.id, in: history)
        let solved = try XCTUnwrap(history.current.sketches[sketch.id]?.solution.sketch)
        XCTAssertEqual(solved.entities.first(where: { $0.id == point.id })?.curve, point.curve)
        XCTAssertEqual(solved.entities.filter(\.contributesToProfile).map(\.id), contour.map(\.id))
        XCTAssertNotNil(SweepParameters.sectionProfile(in: solved))
        XCTAssertFalse(SweepParameters.isPathSegment(point))
        XCTAssertTrue(SketchPathEndpoint.supportedPositions(for: point.curve).isEmpty)
        let properties = stock.scene.properties
        XCTAssertEqual(properties.solidCount, 1)
        XCTAssertEqual(properties.volume, 3_600, accuracy: 1e-8)
        assertDistance(properties.maximum, SIMD3(30, 20, 6))

        let step = try await roundTripSTEP(stock.scene.solid, named: "Rectangle With Sketch Point.step")
        let exchanged = try await geometry.properties(of: step)
        XCTAssertEqual(exchanged.solidCount, 1)
        XCTAssertEqual(exchanged.volume, properties.volume, accuracy: 1e-8)
        assertDistance(exchanged.maximum, properties.maximum)
        let dxf = try SketchDXF.encode(solved.entities.map(\.curve), unit: .mm)
        XCTAssertEqual(try SketchDXF.decode(dxf).entities.map(\.curve), solved.entities.filter(\.contributesToProfile).map(\.curve))
        XCTAssertThrowsError(try SketchDXF.encode([point.curve], unit: .mm))

        try await editFeature(extrude.id, in: history) {
            $0.parameters = .extrude(.init(distance: 6, profileCurveIDs: contour.map(\.id)))
        }
        let selected = try bodyFor(extrude.id, in: history)
        XCTAssertEqual(selected.version, stock.version)
        XCTAssertEqual(selected.scene.properties.volume, properties.volume, accuracy: 1e-8)
        try await assertGeometryFailure("An explicit contour cannot contain a sketch point.") {
            _ = try await prepareFeatureEdit(extrude.id, in: history) {
                $0.parameters = .extrude(.init(distance: 6, profileCurveIDs: contour.map(\.id) + [point.id]))
            }
        } verify: { failure in
            XCTAssertEqual(failure.kind, .reference)
            XCTAssertEqual(failure.fields, [.profile])
            XCTAssertTrue(failure.affectedSketchEntities.contains(point.id.description))
        }
        XCTAssertEqual(history.current.active[stock.id], stock.version)
    }

    @MainActor func testDisplacedPointOnlyLayoutProjectsOntoLegacyEntryFace() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(30, 20), thickness: 10)
        let entry = try await stock.topFace(at: 10, geometry: geometry)
        let position = Point2(10, 8)
        let point = SketchEntity(.point(position))
        let draft = SketchDraft(entities: [point])
        let layout = try await add(Feature.sketch(draft, offset: 17), to: history)
        let placed = try XCTUnwrap(history.current.sketches[layout.id])
        XCTAssertEqual(placed.frame.origin.z, 17, accuracy: 1e-8)
        XCTAssertNil(SweepParameters.sectionProfile(in: placed.solution.sketch))

        let hole = try HoleParameters(frame: entry.frame, center: .zero, diameter: 4, depth: .throughAll,
                                      sketchCenters: [point.id])
        let drilled = try await add(.hole(hole), inputs: [.target(stock.version), .face(stock.version, entry.key),
                                                          .profile(layout.id)], to: history)
        let output = try bodyFor(drilled.id, in: history)
        XCTAssertEqual(output.id, stock.id)
        XCTAssertEqual(output.scene.properties.volume, 6_000 - 40 * .pi, accuracy: 1e-7)
        _ = try output.holeRim(center: position, height: 10)
        let replay = try await roundTrip(history, named: "Legacy Point Layout.maccad")
        _ = try bodyFor(drilled.id, in: replay).holeRim(center: position, height: 10)

        let extrusion = Feature.extrude(layout.id, distance: 3)
        try await assertGeometryFailure("A point-only layout cannot create a profile solid.") {
            _ = try await prepareEdit(history, editing: extrusion.id) { $0.manifest.features.append(extrusion) }
        } verify: { failure in
            XCTAssertEqual(failure.kind, .missingInput)
            XCTAssertEqual(failure.fields, [.profile])
        }
    }

    @MainActor func testNamedPointCoordinatesDriveSignedHoleRepeatAndLostReferenceRepair() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 8)
        func parameter(_ x: Int) throws -> DocumentParameter {
            .init(name: "hole_x", kind: .length, formula: try ParameterFormula("\(x) mm", unit: .mm))
        }
        try await setParameters([parameter(12)], in: history)
        let point = SketchEntity(.point(Point2(12, 14)))
        let fixed = SketchConstraint(.fixPoint, [point.wholeReference], .point(Point2(12, 14)))
        let layout = try await add(Feature(.sketch(.init(frame: SketchFrame(.xy),
                                                        draft: SketchDraft(entities: [point], constraints: [fixed]), planeOffset: 14)),
                                           inputs: [.datum(.xy)], expressions: [
                                               .init(field: .sketchDimension(.coordinate(fixed.id, 0)),
                                                     formula: try ParameterFormula("hole_x", unit: .mm))
                                           ]), to: history)
        func hole(_ id: CADID, direction: HoleParameters.SketchDirection) throws -> HoleParameters {
            try .init(frame: SketchFrame(.xy), center: .zero, diameter: 4, depth: .throughAll,
                      sketchCenters: [id], sketchDirection: direction)
        }
        let wrongSide = try Feature(.hole(hole(point.id, direction: .normal)),
                                    inputs: [.target(stock.version), .profile(layout.id)])
        try await assertGeometryFailure("A point laid out above the stock must drill in Reverse.") {
            _ = try await prepareEdit(history, editing: wrongSide.id) { $0.manifest.features.append(wrongSide) }
        } verify: { failure in
            XCTAssertEqual(failure.kind, .noMaterialEffect)
            XCTAssertEqual(failure.fields, [.target])
        }
        let drilled = try await add(.hole(hole(point.id, direction: .reverse)),
                                    inputs: [.target(stock.version), .profile(layout.id)], to: history)
        let repeatFeature = try await add(.repeatFeature(.init(mode: .cut, arrangement: .linearX, count: 2, spacing: 24)),
                                         inputs: [.featureSource(drilled.id), .target(BodyVersion(stock.id, drilled.id))], to: history)
        try checkRepeatedHole(repeatFeature.id, in: history.current, seedX: 12)

        try await setParameters([parameter(18)], in: history, checkDownstream: true)
        let solved = try XCTUnwrap(history.current.sketches[layout.id]?.solution.sketch.entities.first)
        let moved = try XCTUnwrap(solved.curve.point(.point))
        XCTAssertEqual(moved.x, 18, accuracy: 1e-8)
        XCTAssertEqual(moved.y, 14, accuracy: 1e-8)
        try checkRepeatedHole(repeatFeature.id, in: history.current, seedX: 18)
        let reopened = try await roundTrip(history, named: "Named Point Hole Repeat.maccad")
        try checkRepeatedHole(repeatFeature.id, in: reopened, seedX: 18)

        let replacement = SketchEntity(.point(Point2(20, 14)))
        try await editFeature(layout.id, in: history) {
            guard case .sketch(var parameters) = $0.parameters else { return XCTFail("Expected a layout sketch.") }
            parameters.entities = [replacement]
            parameters.constraints = []
            $0.parameters = .sketch(parameters)
            $0.expressions = []
        }
        XCTAssertEqual(history.current.blockingReference(for: drilled.id)?.featureID, layout.id)
        XCTAssertEqual(history.current.holeSketchCenterIssue(for: drilled.id)?.subshapeKey, point.id.description)
        XCTAssertEqual(history.current.active[stock.id], stock.version)
        try await editFeature(drilled.id, in: history, checkDownstream: true) {
            $0.parameters = .hole(try hole(replacement.id, direction: .reverse))
        }
        XCTAssertNil(history.current.holeSketchCenterIssue(for: drilled.id))
        try checkRepeatedHole(repeatFeature.id, in: history.current, seedX: 20)
    }

    private func checkRepeatedHole(_ feature: CADID, in part: PartEvaluation, seedX: Double,
                                   file: StaticString = #filePath, line: UInt = #line) throws {
        let body = try bodyFor(feature, in: part, file: file, line: line)
        XCTAssertEqual(body.scene.properties.volume, 19_200 - 64 * .pi, accuracy: 1e-7, file: file, line: line)
        XCTAssertEqual(part.repeatResults[feature]?.first?.positions, [1], file: file, line: line)
        _ = try body.holeRim(center: Point2(seedX, 14), height: 8, file: file, line: line)
        _ = try body.holeRim(center: Point2(seedX + 24, 14), height: 8, file: file, line: line)
    }
}
