import Foundation
import MacCadSketch
import simd
import XCTest

final class ArcSlotTests: XCTestCase {
    func testArcSlotKeepsFourAnalyticJoinsAcrossReflexAndBearingEdits() throws {
        var draft = SketchDraft()
        let ids = try draft.positionedArcSlot(center: Point2(2, 6), pathRadius: 18, radius: 4,
                                               startAngle: .pi / 3, sweep: .pi / 2)
        let solver = SketchSolver()
        let first = try solver.solve(draft)
        try assertSlot(first, center: Point2(2, 6), path: 18, radius: 4, start: .pi / 3, sweep: .pi / 2)
        var edited = first.sketch
        let entityIDs = edited.entities.map(\.id)
        // Reordering the ledger must not change which four arcs the dimensions drive.
        edited.constraints.reverse()
        let cases: [(Point2, Double, Double, Double, Double)] = [
            (Point2(-33, 7), 27, 3, 315, 320),
            (Point2(7, -15), 10, 6, 180, 180),
            (Point2(7, 18), 15, 9, 215, 12)
        ]
        for (center, path, radius, bearing, turn) in cases {
            let start = bearing * .pi / 180, sweep = turn * .pi / 180
            let edits: [CADID: SketchConstraint.Value] = [
                ids.anchor: .point(center), ids.pathRadius: .scalar(path), ids.radius: .scalar(radius),
                ids.startAngle: .scalar(start), ids.sweep: .scalar(sweep)
            ]
            for i in edited.constraints.indices {
                if let value = edits[edited.constraints[i].id] { edited.constraints[i].value = value }
            }
            let next = try solver.solve(edited)
            XCTAssertEqual(next.sketch.entities.map(\.id), entityIDs)
            try assertSlot(next, center: center, path: path, radius: radius, start: start, sweep: sweep)
            edited = next.sketch
        }
    }

    func testArcSlotMirrorRetainsClockwiseTravelWhenItsSweepChanges() throws {
        var source = SketchDraft()
        let ids = try source.positionedArcSlot(center: Point2(-18, 36), pathRadius: 10, radius: 3,
                                               startAngle: .pi / 6, sweep: .pi / 2)
        let selected = Set(source.entities.map(\.id))
        for end in [Point2(10, 0), Point2(10, 10), Point2(0, 10)] {
            let axis = SketchEntity(.line(.zero, end), construction: true)
            var draft = source
            draft.entities.append(axis)
            let copy = try draft.mirror(selected, across: axis.id)
            let id = try XCTUnwrap(copy.constraintIDs[ids.sweep])
            let index = try XCTUnwrap(copy.draft.constraints.firstIndex { $0.id == id })
            var edited = copy.draft
            edited.constraints[index].value = .scalar(.pi / 3)
            let solved = try SketchSolver().solve(edited)
            XCTAssertTrue(solved.status.accepted)
            let mirroredIDs = Set(copy.entityIDs.values)
            let arcs = solved.sketch.entities.filter { $0.contributesToProfile && mirroredIDs.contains($0.id) }
            let turns: [Double] = [-5 * .pi / 3, -.pi, 5 * .pi / 3, -.pi]
            XCTAssertEqual(arcs.count, 4)
            for (arc, expected) in zip(arcs, turns) {
                guard case .arc(_, _, _, let turn) = arc.curve else { return XCTFail("Expected mirrored arcs.") }
                XCTAssertEqual(turn, expected, accuracy: 1e-8)
            }
            let originalStart = try XCTUnwrap(source.entities.first?.curve.point(.start))
            let mirroredStart = try XCTUnwrap(arcs.first?.curve.point(.start))
            let reflected = originalStart.x * copy.reflectionX + originalStart.y * copy.reflectionY + copy.translation
            XCTAssertLessThan(simd_distance(mirroredStart, reflected), 1e-8)
        }
    }

    func testArcSlotRejectsCollapsedWallAndTouchingCapsOnCreationAndEdit() throws {
        var draft = SketchDraft()
        let ids = try draft.positionedArcSlot(center: .zero, pathRadius: 10, radius: 5,
                                               startAngle: .pi / 2, sweep: .pi)
        let original = draft
        let invalid: [(Point2, Double, Double, Double, Double)] = [
            (.zero, 10, 5, .pi / 2, .pi), // duplicate
            (.zero, 10, 0, 1, 1), (.zero, 10, 10, 1, 1), (.zero, 10, 9.9995, 1, 1),
            (.zero, 10, 5, 1, 5 * .pi / 3), (.zero, 10, 5, 1, 1.8 * .pi),
            (.zero, 10, 5, 1, 0), (.zero, 10, 5, 1, -.pi), (.zero, 10, 5, 1, 2 * .pi),
            (.zero, 10, 5, 0, 1), (.zero, 10, 5, 2 * .pi, 1), (.zero, 10, 5, .nan, 1),
            (.zero, 10, 5, 1, .infinity), (.zero, .nan, 5, 1, 1),
            (.zero, 99_999, 5, 1, 1), (Point2(0, 99_987), 10, 5, .pi / 4, .pi / 2)
        ]
        for (point, path, radius, angle, sweep) in invalid {
            XCTAssertThrowsError(try draft.positionedArcSlot(center: point, pathRadius: path, radius: radius,
                                                             startAngle: angle, sweep: sweep))
            XCTAssertEqual(draft, original)
        }
        for (id, value) in [(ids.pathRadius, 5.0), (ids.radius, 12), (ids.sweep, 5 * .pi / 3)] {
            var edited = original
            let index = try XCTUnwrap(edited.constraints.firstIndex { $0.id == id })
            edited.constraints[index].value = .scalar(value)
            XCTAssertThrowsError(try SketchSolver().solve(edited))
        }
    }

    private func assertSlot(_ solution: SketchSolution, center: Point2, path: Double, radius: Double,
                            start: Double, sweep: Double) throws {
        XCTAssertEqual(solution.status, .fullyConstrained)
        XCTAssertEqual(solution.degreesOfFreedom, 0)
        let draft = solution.sketch
        let arcs = draft.entities.filter(\.contributesToProfile).map(\.curve)
        XCTAssertEqual(draft.entities.filter(\.construction).count, 3)
        guard arcs.count == 4 else { return XCTFail("Expected four arc slot edges.") }
        let centers = [center, center + path * Point2(cos(start + sweep), sin(start + sweep)),
                       center, center + path * Point2(cos(start), sin(start))]
        let radii = [path + radius, radius, path - radius, radius]
        let turns = [sweep, .pi, -sweep, .pi]
        for i in arcs.indices {
            guard case .arc(let c, let r, _, let turn) = arcs[i] else { return XCTFail("Expected an analytic arc.") }
            XCTAssertLessThan(simd_distance(c, centers[i]), 1e-8)
            XCTAssertEqual(r, radii[i], accuracy: 1e-8)
            XCTAssertEqual(turn, turns[i], accuracy: 1e-8)
            let next = arcs[(i + 1) % arcs.count]
            let b = try XCTUnwrap(arcs[i].point(.end))
            let join = try XCTUnwrap(next.point(.start))
            XCTAssertLessThan(simd_distance(b, join), 1e-8)
            let incoming = try XCTUnwrap(arcs[i].tangentAwayFromEndpoint(.end))
            let outgoing = try XCTUnwrap(next.tangentAwayFromEndpoint(.start))
            XCTAssertLessThan(simd_length(incoming + outgoing), 1e-8)
        }
        let regions = try SketchRegions.find(in: draft)
        XCTAssertEqual(regions.count, 1)
        let region = try XCTUnwrap(regions.first)
        XCTAssertEqual(region.reference.spans.count, 4)
        XCTAssertEqual(region.area, 2 * radius * path * sweep + .pi * radius * radius, accuracy: 1e-7)
    }
}
