import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class BodyPathPatternTests: XCTestCase {
    func testPointPatternRejectsUnavailableOrCoincidentCenters() throws {
        let first = SketchEntity(.point(.zero)), copy = SketchEntity(.circle(center: .zero, radius: 2))
        let maximum = (0..<100).map { _ in CADID() }
        for centers in [[], [first.id], [first.id, first.id], maximum + [CADID()]] {
            XCTAssertThrowsError(try BodyPointPatternParameters(centers: centers))
        }
        let limit = try BodyPointPatternParameters(centers: maximum)
        XCTAssertEqual(try JSONDecoder().decode(BodyPointPatternParameters.self, from: JSONEncoder().encode(limit)), limit)
        let pattern = try BodyPointPatternParameters(centers: [first.id, copy.id])
        let line = SketchEntity(.line(.zero, Point2(2, 0)), id: copy.id)
        XCTAssertFalse(BodyPointPatternParameters.supports(line))
        for draft in [SketchDraft(entities: [first]), SketchDraft(entities: [first, line]), SketchDraft(entities: [first, copy])] {
            XCTAssertThrowsError(try pattern.stationPoints(in: draft)) { error in
                let issue = error as? GeometryFailure
                XCTAssertEqual(issue?.kind, draft.entities.last == copy ? .invalidInput : .reference)
                XCTAssertEqual(issue?.inputIndex, 1)
                XCTAssertEqual(issue?.affectedSketchEntities, [copy.id.description])
            }
        }
    }

    @MainActor func testPointPatternTracksSketchEditsAndReservesCopiesAcrossReorder() async throws {
        let (history, source, _) = try await makeStockHistory(size: Point2(4, 2), origin: Point2(10, 0), thickness: 3)
        let seed = SketchEntity(.point(Point2(3, 7)))
        let circle = SketchEntity(.circle(center: Point2(13, 9), radius: 1), construction: true)
        let arc = SketchEntity(.arc(center: Point2(-4, 18), radius: 2, startAngle: 0, sweep: .pi))
        let layout = try await add(Feature.sketch(SketchDraft(entities: [arc, seed, circle]), on: .xz, offset: 25), to: history)
        func pattern(_ destinations: [CADID]) throws -> Feature.Parameters {
            .pointPattern(try .init(centers: [seed.id] + destinations))
        }
        let feature = try await add(pattern([circle.id, arc.id]), inputs: [.target(source.version), .profile(layout.id)], to: history)
        let row = try XCTUnwrap(history.current.package.manifest.features.last)
        func copy(_ id: CADID) throws -> BodyVersion {
            let key = BodyPointPatternParameters.outputKey(source: source.id, center: id)
            return BodyVersion(try XCTUnwrap(row.outputs.first { $0.provenanceKey == key }).bodyId, feature.id)
        }
        let a = try copy(circle.id), b = try copy(arc.id)
        let first = try XCTUnwrap(history.current.versions[a])
        assertSolid(first.scene.properties, volume: 24, min: SIMD3(20, 0, 2), max: SIMD3(24, 2, 5))
        try await editFeature(feature.id, in: history) { $0.parameters = try pattern([arc.id]) }
        XCTAssertNil(history.current.active[a.bodyId])
        XCTAssertEqual(history.current.active[b.bodyId], b)
        try await editFeature(layout.id, in: history) {
            guard case .sketch(var sketch) = $0.parameters else { return XCTFail("Expected the layout.") }
            sketch.entities = [seed, SketchEntity(.point(Point2(16, 4)), id: circle.id), arc]
            $0.parameters = .sketch(sketch)
        }
        try await editFeature(feature.id, in: history) { $0.parameters = try pattern([arc.id, circle.id]) }
        let part = try await roundTrip(history, named: "Bracket point pattern.maccad")
        XCTAssertEqual(part.active[source.id], source.version)
        XCTAssertEqual(part.active[a.bodyId], a)
        XCTAssertEqual(part.active[b.bodyId], b)
        let moved = try XCTUnwrap(part.versions[a]), unchanged = try XCTUnwrap(part.versions[b])
        assertSolid(moved.scene.properties, volume: 24, min: SIMD3(23, 0, -3), max: SIMD3(27, 2, 0))
        assertSolid(unchanged.scene.properties, volume: 24, min: SIMD3(3, 0, 11), max: SIMD3(7, 2, 14))
        let copyInfo = try XCTUnwrap(part.independentBodyCopy(a, producedBy: feature))
        XCTAssertEqual(copyInfo.source, source.version)
        guard case .move(let rotation, let delta) = copyInfo.placement else { return XCTFail("Expected a rigid copy.") }
        assertDistance(delta, SIMD3(13, 0, -3))
        assertDistance(rotation.act(SIMD3(0, 0, 1)), SIMD3(0, 0, 1))
        XCTAssertEqual(PartsList.build(from: part).rows.map(\.quantity), [3])
    }

    @MainActor func testPointPatternPartsListSeparatesGeometryEditsAndSumsMixedDensities() async throws {
        let (history, source, _) = try await makeStockHistory(size: Point2(4, 2), thickness: 3)
        let points = [0.0, 10, 20].map { SketchEntity(.point(Point2($0, 0))) }
        let layout = try await add(Feature.sketch(SketchDraft(entities: points)), to: history)
        let pattern = try await add(.pointPattern(.init(centers: points.map(\.id))),
                                    inputs: [.target(source.version), .profile(layout.id)], to: history)
        let copies = history.current.bodies.filter { $0.version.featureId == pattern.id }
        let altered = try XCTUnwrap(copies.last)
        _ = try history.setBodyDensity(1_000, for: Set(history.current.active.keys))
        _ = try history.setBodyDensity(2_000, for: [altered.id])
        let mixed = PartsList.build(from: history.current)
        XCTAssertEqual(mixed.rows.map(\.quantity), [3])
        let row = try XCTUnwrap(mixed.rows.first)
        XCTAssertTrue(row.hasMixedDensities)
        XCTAssertNil(row.unitMassKg)
        XCTAssertEqual(try XCTUnwrap(mixed.totalMassKg), 24 * 4_000e-9, accuracy: 1e-12)

        let scale = try await add(.bodyScale(.init(factor: 2)), inputs: [.target(altered.version)], to: history)
        let list = PartsList.build(from: history.current)
        XCTAssertEqual(list.rows.map(\.quantity), [2, 1])
        XCTAssertEqual(list.rows.map(\.design), [source.version, BodyVersion(altered.id, scale.id)])
        XCTAssertEqual(try XCTUnwrap(list.totalMassKg), 24 * (2_000e-9 + 8 * 2_000e-9), accuracy: 1e-12)
    }

    @MainActor func testPointPatternRemapsDormantCentersOnNativeInsertion() async throws {
        let (history, source, _) = try await makeStockHistory(size: Point2(4, 2), thickness: 3)
        let points = [Point2.zero, Point2(12, 2), Point2(24, 7)].map { SketchEntity(.point($0)) }
        let layout = try await add(Feature.sketch(SketchDraft(entities: points)), to: history)
        let ids = points.map(\.id)
        let pattern = try await add(.pointPattern(.init(centers: ids)), inputs: [.target(source.version), .profile(layout.id)], to: history)
        try await editFeature(pattern.id, in: history) { $0.parameters = .pointPattern(try .init(centers: Array(ids.prefix(2)))) }
        let destination = makeHistory()
        try destination.commit(await destination.prepareNativeInsertion(history.current, selection: .all))
        let copied = try XCTUnwrap(destination.current.package.manifest.features.last)
        guard case .pointPattern(let parameters) = copied.parameters,
              case .target(let base) = copied.inputs[0], case .profile(let sketch) = copied.inputs[1] else {
            return XCTFail("Missing inserted point pattern.")
        }
        let fresh = try XCTUnwrap(destination.current.sketches[sketch]).solution.sketch.entities.map(\.id)
        XCTAssertTrue(Set(ids).isDisjoint(with: fresh))
        XCTAssertEqual(parameters.centers, Array(fresh.prefix(2)))
        XCTAssertEqual(copied.outputs.count, 2)
        let key = BodyPointPatternParameters.outputKey(source: base.bodyId, center: try XCTUnwrap(fresh.last))
        let dormant = try XCTUnwrap(copied.outputs.first { $0.provenanceKey == key })
        XCTAssertNil(destination.current.active[dormant.bodyId])
        try await editFeature(copied.id, in: destination) { $0.parameters = .pointPattern(try .init(centers: fresh)) }
        let revived = try XCTUnwrap(destination.current.versions[BodyVersion(dormant.bodyId, copied.id)])
        assertSolid(revived.scene.properties, volume: 24, min: SIMD3(24, 7, 0), max: SIMD3(28, 9, 3))
    }

    @MainActor func testPointPatternJoinAndBrokenLayout() async throws {
        let (history, source, _) = try await makeStockHistory(size: Point2(4, 2), thickness: 3)
        let points = [0.0, 3, 5].map { SketchEntity(.point(Point2($0, 0))) }
        let layout = try await add(Feature.sketch(SketchDraft(entities: points)), to: history)
        let pattern = try BodyPointPatternParameters(centers: points.map(\.id), result: .joinSource)
        let join = try await add(.pointPattern(pattern), inputs: [.target(source.version), .profile(layout.id)], to: history)
        let body = try bodyFor(join.id, in: history)
        XCTAssertEqual(body.id, source.id)
        assertSolid(body.scene.properties, volume: 54, min: .zero, max: SIMD3(9, 2, 3))
        XCTAssertEqual(PartsList.build(from: history.current).rows.map(\.design), [body.version])
        XCTAssertEqual(history.current.joinedBodyCopies[join.id]?.count, 2)
        try await editFeature(layout.id, in: history) {
            guard case .sketch(var sketch) = $0.parameters else { return XCTFail("Expected the layout.") }
            sketch.entities[1] = SketchEntity(points[1].curve)
            $0.parameters = .sketch(sketch)
        }
        XCTAssertEqual(history.current.active[source.id], source.version)
        XCTAssertNil(history.current.joinedBodyCopies[join.id])
        let issue = try XCTUnwrap(history.current.blockingReference(for: join.id))
        XCTAssertEqual(issue, BlockingReference(featureID: layout.id, field: .profile, reason: .missingReference))
    }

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
        XCTAssertNil(fields["continuation"])
        XCTAssertNil(fields["pitch"])
        XCTAssertNil(fields["endPitch"])
        XCTAssertNil(parameters.travel)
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

extension BodyPathPatternTests {
    func testMixedPathUsesOneArcLengthScaleAcrossReversedCurves() throws {
        // Every curve was authored backwards. The spline is straight with nonuniform speed.
        let line = SketchEntity(.line(Point2(5, 0), .zero))
        let arc = SketchEntity(.arc(center: Point2(5, 2), radius: 2, startAngle: 0, sweep: -.pi / 2))
        let cubic = SketchEntity(.spline(start: Point2(7, 12), control1: Point2(7, 11),
                                         control2: Point2(7, 8), end: Point2(7, 2)))
        let draft = SketchDraft(entities: [cubic, line, arc])
        let rest = try BodyPathPatternParameters.connectedContinuation(in: draft, startingAt: line.id)
        XCTAssertEqual(rest, [arc.id, cubic.id])
        XCTAssertThrowsError(try BodyPathPatternParameters.connectedContinuation(in: draft, startingAt: arc.id))
        let length = 15 + Double.pi
        for reverse in [false, true] {
            let pattern = try BodyPathPatternParameters(entity: line.id, count: 7, reverse: reverse, continuation: rest)
            XCTAssertFalse(try pattern.isClosed(in: draft))
            XCTAssertEqual(try pattern.pathLength(in: draft), length, accuracy: 1e-8)
            XCTAssertThrowsError(try pattern.stationPoints(on: line))
            let points = try pattern.stationPoints(in: draft)
            XCTAssertEqual(points.count, 7)
            for (position, point) in points.enumerated() {
                let distance = length * Double(reverse ? 6 - position : position) / 6
                let expected: Point2
                if distance <= 5 {
                    expected = Point2(distance, 0)
                } else if distance <= 5 + .pi {
                    let angle = (distance - 5) / 2
                    expected = Point2(5 + 2 * sin(angle), 2 - 2 * cos(angle))
                } else {
                    expected = Point2(7, 2 + distance - 5 - .pi)
                }
                XCTAssertLessThan(simd_distance(point, expected), 1e-7)
            }
        }
    }

    func testSavedPathRequiresItsExactOrderedEdgesAndIgnoresLaterBranches() throws {
        let first = SketchEntity(.line(.zero, Point2(4, 0)))
        let second = SketchEntity(.line(Point2(4, 0), Point2(4, 4)))
        let third = SketchEntity(.line(Point2(4, 4), Point2(8, 4)))
        let branch = SketchEntity(.line(Point2(4, 0), Point2(5, 0)))
        let draft = SketchDraft(entities: [first, second, third, branch])
        XCTAssertThrowsError(try BodyPathPatternParameters.connectedContinuation(in: draft, startingAt: first.id))
        let saved = try BodyPathPatternParameters(entity: first.id, count: 4, continuation: [second.id, third.id])
        XCTAssertEqual(try saved.stationPoints(in: draft), [.zero, Point2(4, 0), Point2(4, 4), Point2(8, 4)])
        let reordered = try BodyPathPatternParameters(entity: first.id, count: 4, continuation: [third.id, second.id])
        XCTAssertThrowsError(try reordered.stationPoints(in: draft))
        let broken = SketchEntity(.line(Point2(4, 1), Point2(4, 4)), id: second.id)
        for replacement in [broken, SketchEntity(second.curve), SketchEntity(second.curve, construction: true, id: second.id)] {
            XCTAssertThrowsError(try saved.stationPoints(in: SketchDraft(entities: [first, replacement, third])))
        }
        let oversized = (0..<16).map { _ in CADID() }
        for invalid in [[first.id], [second.id, second.id], oversized] {
            XCTAssertThrowsError(try BodyPathPatternParameters(entity: first.id, count: 4, continuation: invalid))
        }
    }

    @MainActor func testClosedLoopKeepsSeamAndUsesOutgoingCornerTangentsAfterReverseAndSkip() async throws {
        let a = SketchEntity(.line(.zero, Point2(10, 0)))
        let b = SketchEntity(.line(Point2(10, 10), Point2(10, 0)))
        let c = SketchEntity(.line(Point2(10, 10), Point2(0, 10)))
        let d = SketchEntity(.line(Point2(0, 10), .zero))
        let draft = SketchDraft(entities: [d, c, b, a])
        let rest = try BodyPathPatternParameters.connectedContinuation(in: draft, startingAt: a.id)
        XCTAssertEqual(rest, [b.id, c.id, d.id])
        let reversed = try BodyPathPatternParameters(entity: a.id, count: 4, reverse: true, omittedInstances: [3], continuation: rest)
        XCTAssertTrue(try reversed.isClosed(in: draft))
        XCTAssertEqual(try reversed.stationPoints(in: draft), [.zero, Point2(0, 10), Point2(10, 10), Point2(10, 0)])
        var almostClosed = draft
        almostClosed.entities[0].curve = .line(Point2(0, 10), Point2(0, SketchSolver.linearTolerance / 2))
        XCTAssertEqual(try reversed.stationPoints(in: almostClosed).first, Point2.zero)
        let (history, seed, _) = try await makeStockHistory(size: Point2(4, 2), thickness: 1)
        let sketch = Feature.sketch(draft)
        let pattern = Feature(.pathPattern(reversed), inputs: [.target(seed.version), .profile(sketch.id)])
        try await append([sketch, pattern], to: history)
        let part = try await roundTrip(history, named: "Closed corner pattern.maccad")
        let copies = part.bodies.filter { $0.version.featureId == pattern.id }
        guard copies.count == 2 else { return XCTFail("Expected the two unskipped corner copies.") }
        assertSolid(copies[0].scene.properties, volume: 8, min: SIMD3(0, 6, 0), max: SIMD3(2, 10, 1))
        assertSolid(copies[1].scene.properties, volume: 8, min: SIMD3(8, 0, 0), max: SIMD3(10, 4, 1))
    }
}

extension BodyPathPatternTests {
    func testFixedPitchChecksFullTravelEvenWhenTheLastStationIsOmitted() throws {
        let edge = SketchEntity(.line(.zero, Point2(0.3, 0)))
        let draft = SketchDraft(entities: [edge])
        func pattern(_ pitch: Double?) throws -> BodyPathPatternParameters {
            try BodyPathPatternParameters(entity: edge.id, count: 4, reverse: true, omittedInstances: [4], pitch: pitch)
        }
        for invalid in [Double.nan, .infinity, -.infinity, -2, 0, 0.00099] {
            XCTAssertThrowsError(try pattern(invalid)) { error in
                XCTAssertEqual((error as? ModelInputError)?.fields, [.pathDistance])
            }
        }
        XCTAssertEqual(try pattern(nil).spacing(in: draft), 0.1, accuracy: 1e-14)
        // 3 × 0.1 rounds slightly above 0.3. The endpoint still belongs to the pattern.
        XCTAssertEqual(try pattern(0.1).stationPoints(in: draft).last, Point2.zero)
        let partial = try pattern(0.0999)
        XCTAssertEqual(try partial.spacing(in: draft), 0.0999)
        XCTAssertEqual(try XCTUnwrap(partial.travel), 0.2997, accuracy: 1e-14)
        let last = try XCTUnwrap(partial.stationPoints(in: draft).last)
        XCTAssertEqual(last.x, 0.0003, accuracy: 1e-12)
        let overrun = try pattern(0.10001)
        XCTAssertThrowsError(try overrun.spacing(in: draft)) { error in
            XCTAssertEqual((error as? ModelInputError)?.fields, [.pathDistance, .instances])
        }
        XCTAssertThrowsError(try overrun.stationPoints(in: draft))
        let encoded = try JSONEncoder().encode(partial)
        XCTAssertEqual(try JSONDecoder().decode(BodyPathPatternParameters.self, from: encoded), partial)
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNil(fields["endPitch"])
        fields["pitch"] = NSNull()
        let malformed = try JSONSerialization.data(withJSONObject: fields)
        XCTAssertThrowsError(try JSONDecoder().decode(BodyPathPatternParameters.self, from: malformed))
    }

    func testFixedPitchUsesArcLengthOnCirclesAndReservesTheSeamGapOnAllLoops() throws {
        let circle = SketchEntity(.circle(center: Point2(2, 0), radius: 10))
        let arc = SketchEntity(.arc(center: .zero, radius: 10, startAngle: 0, sweep: .pi))
        let chord = SketchEntity(.line(Point2(-10, 0), Point2(10, 0)))
        let clockwise = try BodyPathPatternParameters(entity: circle.id, count: 3, reverse: true, pitch: 5 * .pi)
        XCTAssertEqual(try clockwise.stationPoints(on: circle), [Point2(12, 0), Point2(2, -10), Point2(-8, 0)])
        for curves in [[circle], [arc, chord]] {
            let draft = SketchDraft(entities: curves)
            func pattern(_ pitch: Double?) throws -> BodyPathPatternParameters {
                try BodyPathPatternParameters(entity: curves[0].id, count: 3,
                                              continuation: curves.dropFirst().map(\.id), pitch: pitch)
            }
            let length = try pattern(nil).pathLength(in: draft)
            XCTAssertEqual(try pattern(nil).spacing(in: draft), length / 3)
            let limit = (length - 0.001) / 2
            XCTAssertEqual(try pattern(limit).stationPoints(in: draft).count, 3)
            XCTAssertThrowsError(try pattern(limit + 0.00001).spacing(in: draft))
            XCTAssertThrowsError(try pattern(length / 2).stationPoints(in: draft))
        }
    }

    @MainActor func testFixedPitchAtCornerUsesOutgoingTangentAndKeepsExistingCopiesWhenCountGrows() async throws {
        let first = SketchEntity(.line(.zero, Point2(8, 0)))
        let second = SketchEntity(.line(Point2(8, 12), Point2(8, 0)))
        let sketch = Feature.sketch(SketchDraft(entities: [first, second]))
        let (history, seed, _) = try await makeStockHistory(size: Point2(4, 2), thickness: 1)
        func layout(_ count: Int) throws -> BodyPathPatternParameters {
            try BodyPathPatternParameters(entity: first.id, count: count, omittedInstances: [2],
                                          continuation: [second.id], pitch: 4)
        }
        let pattern = Feature(.pathPattern(try layout(3)), inputs: [.target(seed.version), .profile(sketch.id)])
        try await append([sketch, pattern], to: history)
        let corner = try bodyFor(pattern.id, in: history)
        assertSolid(corner.scene.properties, volume: 8, min: SIMD3(6, 0, 0), max: SIMD3(8, 4, 1))
        try await editFeature(pattern.id, in: history, checkDownstream: true) {
            $0.parameters = .pathPattern(try layout(4))
        }
        let replay = try await roundTrip(history, named: "Fixed pitch elbow.maccad")
        let copies = replay.bodies.filter { $0.version.featureId == pattern.id }
        guard copies.count == 2 else { return XCTFail("Expected two active copies after extending the pattern.") }
        XCTAssertEqual(copies[0].version, corner.version)
        assertSolid(copies[0].scene.properties, volume: 8, min: SIMD3(6, 0, 0), max: SIMD3(8, 4, 1))
        assertSolid(copies[1].scene.properties, volume: 8, min: SIMD3(6, 4, 0), max: SIMD3(8, 8, 1))
    }
}

extension BodyPathPatternTests {
    func testVariablePitchValidatesIntervalsFormulasAndSkippedTravel() throws {
        let edge = SketchEntity(.line(.zero, Point2(20, 0)))
        let draft = SketchDraft(entities: [edge])
        func layout(_ end: Double, first: Double? = 2, count: Int = 5) throws -> BodyPathPatternParameters {
            try .init(entity: edge.id, count: count, omittedInstances: [5], pitch: first, endPitch: end)
        }
        XCTAssertThrowsError(try layout(8, first: nil))
        XCTAssertThrowsError(try layout(8, count: 2))
        XCTAssertThrowsError(try layout(.greatestFiniteMagnitude))
        for pitch in [Double.nan, .infinity, -.infinity, -1, 0, 0.001.nextDown] {
            XCTAssertThrowsError(try layout(pitch)) { error in
                XCTAssertEqual((error as? ModelInputError)?.fields, [.pathEndPitch])
            }
        }
        let layoutAtLimit = try layout(8)
        XCTAssertEqual(layoutAtLimit.travel, 20)
        XCTAssertEqual(try layoutAtLimit.spacing(in: draft), 2)
        XCTAssertEqual(try layoutAtLimit.stationPoints(in: draft).map(\.x), [0, 2, 6, 12, 20])
        XCTAssertThrowsError(try layout(8.001).stationPoints(in: draft)) { error in
            XCTAssertEqual((error as? ModelInputError)?.fields, [.pathDistance, .pathEndPitch, .instances])
        }
        let formula = FeatureExpression(field: .pathEndPitch, formula: try .init("last_pitch", unit: .inch))
        let variable = Feature.Parameters.pathPattern(layoutAtLimit)
        XCTAssertThrowsError(try variable.resolving([formula], parameters: ["last_pitch": .init(kind: .number, value: 8)]))
        let fixed = Feature.Parameters.pathPattern(try .init(entity: edge.id, count: 5, pitch: 2))
        XCTAssertThrowsError(try fixed.resolving([formula], parameters: ["last_pitch": .init(kind: .length, value: 8)]))
        let data = try JSONEncoder().encode(layoutAtLimit)
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        fields["pitch"] = nil
        let missingStart = try JSONSerialization.data(withJSONObject: fields)
        XCTAssertThrowsError(try JSONDecoder().decode(BodyPathPatternParameters.self, from: missingStart))
        fields["pitch"] = 2
        fields["endPitch"] = NSNull()
        let nullEnd = try JSONSerialization.data(withJSONObject: fields)
        XCTAssertThrowsError(try JSONDecoder().decode(BodyPathPatternParameters.self, from: nullEnd))
    }

    func testVariablePitchCircleMeasuresArcLengthAndLeavesTheRemainingSeamGap() throws {
        let circle = SketchEntity(.circle(center: .zero, radius: 10))
        func layout(_ end: Double) throws -> BodyPathPatternParameters {
            try .init(entity: circle.id, count: 4, reverse: true, pitch: 2 * .pi, endPitch: end)
        }
        let points = try layout(8 * .pi).stationPoints(on: circle)
        for (point, angle) in zip(points, [0.0, -0.2, -0.7, -1.5]) {
            let expected = 10 * Point2(cos(angle * .pi), sin(angle * .pi))
            XCTAssertLessThan(simd_distance(point, expected), 1e-9)
        }
        let limit = (20 * Double.pi - 0.001) * 2 / 3 - 2 * Double.pi
        XCTAssertNoThrow(try layout(limit).stationPoints(on: circle))
        XCTAssertThrowsError(try layout(limit + 0.0001).stationPoints(on: circle))
    }

    @MainActor func testVariablePitchReversesConnectedPathAndPreservesCopyIDsAfterFormulaEdits() async throws {
        let a = SketchEntity(.line(.zero, Point2(8, 0)))
        let b = SketchEntity(.line(Point2(8, 12), Point2(8, 0)))
        let sketch = Feature.sketch(SketchDraft(entities: [a, b]))
        let layout = try BodyPathPatternParameters(entity: a.id, count: 5, reverse: true, keepOrientation: true,
                                                    omittedInstances: [2, 5], continuation: [b.id], pitch: 2, endPitch: 8)
        let (history, seed, _) = try await makeStockHistory(size: Point2(1, 1), origin: Point2(8, 12), thickness: 1)
        func pitches(_ first: Int, _ last: Int) throws -> [DocumentParameter] {
            [try .init(name: "first_pitch", kind: .length, formula: .init(String(first), unit: .mm)),
             try .init(name: "last_pitch", kind: .length, formula: .init(String(last), unit: .mm))]
        }
        try await setParameters(pitches(2, 8), in: history)
        let expressions = [FeatureExpression(field: .pathDistance, formula: try .init("first_pitch", unit: .mm)),
                           FeatureExpression(field: .pathEndPitch, formula: try .init("last_pitch", unit: .mm))]
        let pattern = Feature(.pathPattern(layout), inputs: [.target(seed.version), .profile(sketch.id)], expressions: expressions)
        try await append([sketch, pattern], to: history)
        let before = history.current.bodies.filter { $0.version.featureId == pattern.id }
        guard before.count == 2 else { return XCTFail("Expected positions 3 and 4.") }
        assertSolid(before[0].scene.properties, volume: 1, min: SIMD3(8, 6, 0), max: SIMD3(9, 7, 1))
        assertSolid(before[1].scene.properties, volume: 1, min: SIMD3(8, 0, 0), max: SIMD3(9, 1, 1))
        try await setParameters(pitches(8, 2), in: history, checkDownstream: true)
        let reopened = try await roundTrip(history, named: "Variable pitch elbow.maccad")
        let after = reopened.bodies.filter { $0.version.featureId == pattern.id }
        XCTAssertEqual(after.map(\.version), before.map(\.version))
        guard after.count == 2 else { return }
        assertSolid(after[0].scene.properties, volume: 1, min: SIMD3(6, 0, 0), max: SIMD3(7, 1, 1))
        assertSolid(after[1].scene.properties, volume: 1, min: SIMD3(2, 0, 0), max: SIMD3(3, 1, 1))
    }
}
