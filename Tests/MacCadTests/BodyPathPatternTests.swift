import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class BodyPathPatternTests: XCTestCase {
    func testPathPatternRejectsInvalidPositionsAndUnusableCurves() throws {
        let edge = SketchEntity(.line(.zero, Point2(2, 0)))
        let parameters = try BodyPathPatternParameters(entity: edge.id, count: 3, omittedInstances: [2, 100])
        for count in [1, CutPattern.maximumInstances + 1] {
            XCTAssertThrowsError(try BodyPathPatternParameters(entity: edge.id, count: count))
        }
        let invalidOmissions: [Set<Int>] = [[0], [1], [101], [2, 3, 100]]
        for omissions in invalidOmissions {
            XCTAssertThrowsError(try BodyPathPatternParameters(entity: edge.id, count: 3, omittedInstances: omissions))
        }
        let encoded = try JSONEncoder().encode(parameters)
        XCTAssertEqual(try JSONDecoder().decode(BodyPathPatternParameters.self, from: encoded), parameters)
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        for bad in [[2, 2], NSNull()] as [Any] {
            fields["omittedInstances"] = bad
            let bytes = try JSONSerialization.data(withJSONObject: fields)
            XCTAssertThrowsError(try JSONDecoder().decode(BodyPathPatternParameters.self, from: bytes))
        }
        for unsupported in [SketchEntity(.point(.zero), id: edge.id), SketchEntity(edge.curve, construction: true, id: edge.id)] {
            XCTAssertFalse(BodyPathPatternParameters.supports(unsupported))
            XCTAssertThrowsError(try parameters.stationPoints(on: unsupported))
        }
        XCTAssertThrowsError(try parameters.stationPoints(on: SketchEntity(edge.curve)))
        let short = SketchEntity(.line(.zero, Point2(0.001, 0)), id: edge.id)
        XCTAssertThrowsError(try parameters.stationPoints(on: short))
    }

    @MainActor func testClockwiseArcOnXZCarriesSeedOffsetAndOffersFixedOrientation() async throws {
        let (history, source, _) = try await makeStockHistory(size: Point2(4, 2), origin: Point2(10, 0), thickness: 2)
        let edge = SketchEntity(.arc(center: Point2(4, 3), radius: 6, startAngle: 0, sweep: -.pi))
        let sketch = Feature.sketch(SketchDraft(entities: [edge]), on: .xz, offset: 5)
        try await append(sketch, to: history)
        let inputs: [FeatureInput] = [.target(source.version), .profile(sketch.id)]
        let rotating = try await add(.pathPattern(.init(entity: edge.id, count: 3)), inputs: inputs, to: history)
        let parallel = try await add(.pathPattern(.init(entity: edge.id, count: 3, keepOrientation: true)), inputs: inputs, to: history)
        let part = try await roundTrip(history, named: "Arc pattern.maccad")
        XCTAssertEqual(part.active[source.id], source.version)
        let turned = part.bodies.filter { $0.version.featureId == rotating.id }
        let fixed = part.bodies.filter { $0.version.featureId == parallel.id }
        guard turned.count == 2, fixed.count == 2 else { return XCTFail("Expected two copies for each pattern.") }
        // The source center is offset from the first station by (2, −2) in sketch coordinates.
        assertSolid(turned[0].scene.properties, volume: 16, min: SIMD3(1, 0, -7), max: SIMD3(3, 2, -3))
        assertSolid(turned[1].scene.properties, volume: 16, min: SIMD3(-6, 0, 4), max: SIMD3(-2, 2, 6))
        assertSolid(fixed[0].scene.properties, volume: 16, min: SIMD3(4, 0, -6), max: SIMD3(8, 2, -4))
        assertSolid(fixed[1].scene.properties, volume: 16, min: SIMD3(-2, 0, 0), max: SIMD3(2, 2, 2))
    }

    @MainActor func testReversedSplineUsesArcLengthAndTheArrivingTangent() async throws {
        // This cubic is the exact parabola (12t, 6t²), whose speed is 12√(1 + t²).
        let edge = SketchEntity(.spline(start: .zero, control1: Point2(4, 0), control2: Point2(8, 2), end: Point2(12, 6)))
        func length(_ t: Double) -> Double { 6 * (t * sqrt(1 + t * t) + asinh(t)) }
        let parameters = try BodyPathPatternParameters(entity: edge.id, count: 5, reverse: true)
        let (history, source, _) = try await makeStockHistory(size: Point2(2, 2), origin: Point2(11, 5), thickness: 2)
        let sketch = Feature.sketch(SketchDraft(entities: [edge]))
        let pattern = Feature(.pathPattern(parameters), inputs: [.target(source.version), .profile(sketch.id)])
        try await append([sketch, pattern], to: history)
        let copies = history.current.bodies.filter { $0.version.featureId == pattern.id }
        XCTAssertEqual(copies.count, 4)
        for (index, copy) in copies.enumerated() {
            let bounds = copy.scene.properties
            let point = (bounds.minimum + bounds.maximum) / 2
            let t = point.x / 12
            XCTAssertEqual(point.y, 6 * t * t, accuracy: 1e-6)
            XCTAssertEqual(length(t), length(1) * Double(3 - index) / 4, accuracy: 1e-6)
            let info = try XCTUnwrap(history.current.independentBodyCopy(copy.version, producedBy: pattern))
            XCTAssertEqual(info.source, source.version)
            guard case .move(let rotation, let translation) = info.placement else { return XCTFail("Expected a rigid placement.") }
            XCTAssertLessThan(simd_distance(rotation.act(SIMD3(12, 6, 1)) + translation, point), 1e-6)
            let direction = rotation.act(simd_normalize(SIMD3<Double>(-1, -1, 0)))
            XCTAssertLessThan(simd_distance(direction, simd_normalize(SIMD3(-1, -t, 0))), 1e-6)
        }
    }

    @MainActor func testCircularPathOmitsSeamAndRetainsStationIdentitiesAcrossCountEdits() async throws {
        let (history, source, _) = try await makeStockHistory(size: Point2(2, 2), origin: Point2(11, -1), thickness: 2)
        let edge = SketchEntity(.circle(center: Point2(2, 0), radius: 10))
        let sketch = Feature.sketch(SketchDraft(entities: [edge]))
        let parameters = try BodyPathPatternParameters(entity: edge.id, count: 4, reverse: true, omittedInstances: [3, 6])
        XCTAssertEqual(try parameters.stationPoints(on: edge), [Point2(12, 0), Point2(2, -10), Point2(-8, 0), Point2(2, 10)])
        func count(_ value: Int) throws -> DocumentParameter {
            .init(name: "positions", kind: .number, formula: try .init("\(value)", unit: .mm))
        }
        try await setParameters([count(4)], in: history)
        let expression = FeatureExpression(field: .instances, formula: try .init("positions", unit: .mm))
        let pattern = Feature(.pathPattern(parameters), inputs: [.target(source.version), .profile(sketch.id)], expressions: [expression])
        try await append([sketch, pattern], to: history)
        let copies = history.current.bodies.filter { $0.version.featureId == pattern.id }
        XCTAssertEqual(copies.count, 2)
        try await setParameters([count(6)], in: history, checkDownstream: true)
        let expanded = try XCTUnwrap(history.current.package.manifest.features.first { $0.id == pattern.id })
        XCTAssertEqual(Set(expanded.outputs.map(\.provenanceKey)), Set([1, 3, 4].map { "pattern/\(source.id)/path/\($0)" }))
        try await setParameters([count(4)], in: history, checkDownstream: true)
        let part = try await roundTrip(history, named: "Skipped circle positions.maccad")
        XCTAssertEqual(part.bodies.filter { $0.version.featureId == pattern.id }.map(\.id), copies.map(\.id))
        for (copy, y) in zip(copies, [-10.0, 10.0]) {
            let body = try XCTUnwrap(part.versions[copy.version])
            assertSolid(body.scene.properties, volume: 8, min: SIMD3(1, y - 1, 0), max: SIMD3(3, y + 1, 2))
        }
    }

    @MainActor func testLinearPathJoinsOverlappingCopiesAndStopsWhenTheEdgeDisappears() async throws {
        let (history, source, _) = try await makeStockHistory(size: Point2(4, 2), thickness: 3)
        let edge = SketchEntity(.line(Point2(50, 20), Point2(56, 20)))
        let sketch = Feature.sketch(SketchDraft(entities: [edge]))
        let parameters = try BodyPathPatternParameters(entity: edge.id, count: 3, result: .joinSource)
        let pattern = Feature(.pathPattern(parameters), inputs: [.target(source.version), .profile(sketch.id)])
        try await append([sketch, pattern], to: history)
        let body = try bodyFor(pattern.id, in: history)
        XCTAssertEqual(body.id, source.id)
        assertSolid(body.scene.properties, volume: 60, min: .zero, max: SIMD3(10, 2, 3))
        let operands = try XCTUnwrap(history.current.joinedBodyCopies[pattern.id])
        XCTAssertEqual(operands.map(\.label), ["Position 2", "Position 3"])
        try await editFeature(sketch.id, in: history) {
            guard case .sketch(var draft) = $0.parameters else { return XCTFail("Expected the path sketch.") }
            draft.entities = [SketchEntity(edge.curve)]
            $0.parameters = .sketch(draft)
        }
        XCTAssertEqual(history.current.active[source.id], source.version)
        XCTAssertNil(history.current.joinedBodyCopies[pattern.id])
        let reference = try XCTUnwrap(history.current.blockingReference(for: pattern.id))
        XCTAssertEqual(reference.featureID, sketch.id)
        XCTAssertEqual(reference.field, .path)
    }
}
