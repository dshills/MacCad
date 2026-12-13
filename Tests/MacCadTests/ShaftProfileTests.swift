import Foundation
import MacCadSketch
import simd
import XCTest

final class ShaftProfileTests: XCTestCase {
    func testShaftFlatAndOpposingFlatsKeepTheirSidesAfterLargeDimensionEdits() throws {
        let solver = SketchSolver()
        for flat in SketchDraft.ShaftFlat.allCases {
            let direction: Point2 = switch flat {
            case .top: Point2(0, 1)
            case .right: Point2(1, 0)
            case .bottom: Point2(0, -1)
            case .left: Point2(-1, 0)
            }
            for doubleFlat in [false, true] {
                var draft = SketchDraft()
                let ids = try draft.positionedShaft(center: .zero, radius: 10, flatOffset: 6,
                                                    flat: flat, doubleFlat: doubleFlat)
                let entityIDs = draft.entities.map(\.id)
                let original = try solver.solve(draft)
                XCTAssertEqual(original.status, .fullyConstrained)
                let encoder = JSONEncoder(), decoder = JSONDecoder()
                var edited = SketchDraft(
                    entities: try decoder.decode([SketchEntity].self, from: encoder.encode(original.sketch.entities)),
                    constraints: try decoder.decode([SketchConstraint].self, from: encoder.encode(original.sketch.constraints))
                )
                let edits: [(Point2, Double, Double)] = [
                    (Point2(12, -5), 4, 3.95), (Point2(-25, 42), 42, 2), (Point2(5, 8), 7, 6.999)
                ]
                for (center, radius, offset) in edits {
                    let changes: [CADID: SketchConstraint.Value] = [
                        ids.anchor: .point(center), ids.radius: .scalar(radius), ids.flatOffset: .scalar(offset)
                    ]
                    for index in edited.constraints.indices {
                        if let value = changes[edited.constraints[index].id] { edited.constraints[index].value = value }
                    }
                    let result = try solver.solve(edited)
                    let context = "\(flat), double \(doubleFlat), radius \(radius), offset \(offset)"
                    guard result.status == .fullyConstrained else { return XCTFail("\(context) produced \(result.status)") }
                    XCTAssertEqual(result.degreesOfFreedom, 0, context)
                    XCTAssertEqual(result.sketch.entities.map(\.id), entityIDs, context)
                    try checkShaft(result.sketch, center: center, radius: radius, offset: offset,
                                   direction: direction, doubleFlat: doubleFlat, context: context)
                    edited = result.sketch
                }
            }
        }
    }

    func testShaftRejectsCollapsedAndDuplicateFlatsWithoutChangingTheSketch() throws {
        var draft = SketchDraft()
        let ids = try draft.positionedShaft(center: .zero, radius: 8, flatOffset: 6, flat: .top)
        let before = draft
        let invalid: [(Point2, Double, Double)] = [
            (.zero, 8, 6), (.zero, 8, 0), (.zero, 8, -2), (.zero, 8, .nan),
            (.zero, 8, 0.0009), (.zero, 8, 7.9991), (.zero, 8, 8), (.zero, 8, 9),
            (.zero, 0.0015, 0.001), (.zero, .infinity, 2), (.zero, 100_001, 2),
            (Point2(99_996, 0), 10, 9), (Point2(.nan, 0), 10, 4)
        ]
        for (center, radius, offset) in invalid {
            XCTAssertThrowsError(try draft.positionedShaft(center: center, radius: radius, flatOffset: offset, flat: .top))
            XCTAssertEqual(draft, before)
        }
        for (id, value) in [(ids.flatOffset, 7.9999), (ids.radius, 6.0001), (ids.radius, 5)] {
            var edited = before
            let index = try XCTUnwrap(edited.constraints.firstIndex { $0.id == id })
            edited.constraints[index].value = .scalar(value)
            XCTAssertThrowsError(try SketchSolver().solve(edited))
        }
        var trimmed = SketchDraft()
        try trimmed.positionedShaft(center: Point2(0, 99_994), radius: 12, flatOffset: 6, flat: .top)
        XCTAssertEqual(try SketchSolver().solve(trimmed).status, .fullyConstrained)
    }

    func testShaftSeedingLeavesTheComplementaryCircularSegmentAlone() throws {
        var draft = SketchDraft()
        try draft.positionedShaft(center: .zero, radius: 10, flatOffset: 6, flat: .top)
        guard case .arc(let center, let radius, let start, let turn) = draft.entities[1].curve else {
            return XCTFail("Expected the shaft wall arc.")
        }
        let minor = turn - 2 * Double.pi
        draft.entities[1].curve = .arc(center: center, radius: radius, startAngle: start, sweep: minor)
        let solved = try SketchSolver().solve(draft)
        XCTAssertEqual(solved.status, .fullyConstrained)
        guard case .arc(_, _, _, let sweep) = solved.sketch.entities[1].curve else { return XCTFail("Expected a segment.") }
        XCTAssertEqual(sweep, minor, accuracy: 1e-8)
    }

    func testShaftMirroredFlatsKeepWindingAndIndependentOffset() throws {
        var draft = SketchDraft()
        let ids = try draft.positionedShaft(center: Point2(0, 18), radius: 8, flatOffset: 6, flat: .top, doubleFlat: true)
        let axis = SketchEntity(.line(.zero, Point2(10, 0)), construction: true)
        draft.entities.append(axis)
        let mirrored = try draft.mirror(Set(draft.entities.map(\.id)), across: axis.id)
        var edited = mirrored.draft
        let offset = try XCTUnwrap(mirrored.constraintIDs[ids.flatOffset])
        let index = try XCTUnwrap(edited.constraints.firstIndex { $0.id == offset })
        edited.constraints[index].value = .scalar(1)
        let solved = try SketchSolver().solve(edited)
        XCTAssertTrue(solved.status.accepted)
        let copies = Set(mirrored.entityIDs.values)
        let outline = solved.sketch.entities.filter { $0.contributesToProfile && copies.contains($0.id) }
        guard outline.count == 4, case .line(let a, let b) = outline[0].curve,
              case .arc(_, _, _, let turn) = outline[1].curve else { return XCTFail("Expected the mirrored shaft.") }
        XCTAssertEqual(a.y, -19, accuracy: 1e-8)
        XCTAssertEqual(b.y, -19, accuracy: 1e-8)
        XCTAssertEqual(turn, -2 * asin(1.0 / 8), accuracy: 1e-8)
        let regions = try SketchRegions.find(in: solved.sketch)
        XCTAssertEqual(regions.count, 2)
    }

    private func checkShaft(_ draft: SketchDraft, center: Point2, radius: Double, offset: Double, direction: Point2,
                            doubleFlat: Bool, context: String) throws {
        let count = doubleFlat ? 2 : 1
        let edges = draft.entities.filter(\.contributesToProfile).map(\.curve)
        guard edges.count == count * 2 else { return XCTFail(context) }
        let halfWidth = sqrt((radius - offset) * (radius + offset))
        let cutAngle = 2 * acos(offset / radius)
        let expectedSweep = 2 * Double.pi / Double(count) - cutAngle
        for i in 0..<count {
            guard case .line(let a, let b) = edges[2 * i],
                  case .arc(let c, let r, _, let turn) = edges[2 * i + 1] else { return XCTFail(context) }
            let midpoint = center + (i == 0 ? offset : -offset) * direction
            XCTAssertLessThan(simd_distance((a + b) / 2, midpoint), 1e-6, context)
            XCTAssertEqual(simd_length(b - a), 2 * halfWidth, accuracy: 1e-6, context)
            XCTAssertLessThan(simd_distance(c, center), 1e-6, context)
            XCTAssertEqual(r, radius, accuracy: 1e-6, context)
            XCTAssertEqual(turn, expectedSweep, accuracy: 1e-6, context)
        }
        let regions = try SketchRegions.find(in: draft)
        XCTAssertEqual(regions.count, 1, context)
        let removed = Double(count) * radius * radius * (cutAngle - sin(cutAngle)) / 2
        XCTAssertEqual(try XCTUnwrap(regions.first).area, .pi * radius * radius - removed, accuracy: 1e-5, context)
    }
}
