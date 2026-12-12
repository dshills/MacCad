import Foundation
import MacCadSketch
import XCTest

final class SketchPointSolverTests: XCTestCase {
    private let solver = SketchSolver()

    func testPointCarriesTwoIndependentCoordinatesAndAStableRole() throws {
        var draft = SketchDraft()
        let id = try draft.addPoint(Point2(3, 5))
        let entity = try XCTUnwrap(draft.entities.first), point = entity.wholeReference
        XCTAssertEqual(point, SketchRef(id, .point))
        XCTAssertFalse(entity.contributesToProfile)
        XCTAssertFalse(entity.curve.isProfileEdge)
        XCTAssertNil(entity.curve.point(.entity))
        XCTAssertNil(entity.curve.point(.center))
        XCTAssertEqual(try solver.solve(draft).degreesOfFreedom, 2)
        let dragged = try solver.solve(draft, drag: .init(point, to: Point2(7, -2)))
        assertPoint(try XCTUnwrap(dragged.sketch.point(point)), Point2(7, -2))
        XCTAssertEqual(dragged.sketch.entities.first?.id, id)
        XCTAssertEqual(dragged.degreesOfFreedom, 2)
        let selected = SketchSelectionBox(minimum: Point2(2, 4), maximum: Point2(4, 6))
        XCTAssertEqual(selected.hits(in: draft.entities, mode: .window), [point])

        let codec = JSONEncoder(), decoder = JSONDecoder()
        let data = try codec.encode(entity)
        XCTAssertEqual(try decoder.decode(SketchEntity.self, from: data), entity)
        XCTAssertEqual(try decoder.decode(SketchRef.self, from: codec.encode(point)), point)
        var wire = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        wire["radius"] = 1
        XCTAssertThrowsError(try decoder.decode(SketchEntity.self, from: JSONSerialization.data(withJSONObject: wire)))
        XCTAssertThrowsError(try draft.addPoint(Point2(1, 2), id: id))
    }

    func testSignedPointDimensionsAndMidpointFollowTheirExistingReferences() throws {
        let axis = SketchEntity(.line(Point2(24, 16), Point2(36, 16)), construction: true)
        var draft = SketchDraft(entities: [axis])
        let first = SketchRef(try draft.addPoint(Point2(9, 7)), .point)
        let second = SketchRef(try draft.addPoint(Point2(28, 15)), .point)
        let x = SketchConstraint(.horizontalDistance, [.origin, first], .scalar(10))
        let y = SketchConstraint(.verticalDistance, [.origin, first], .scalar(8))
        let start = SketchConstraint(.fixPoint, [.init(axis.id, .start)], .point(Point2(24, 16)))
        let end = SketchConstraint(.fixPoint, [.init(axis.id, .end)], .point(Point2(36, 16)))
        draft.constraints = [x, y, start, end, SketchSnap.midpoint(axis.id).constraint(for: second)]
        let solved = try solver.solve(draft)
        XCTAssertEqual(solved.status, .fullyConstrained)
        assertPoint(try XCTUnwrap(solved.sketch.point(first)), Point2(10, 8))
        assertPoint(try XCTUnwrap(solved.sketch.point(second)), Point2(30, 16))
        var updated = solved.sketch
        updated.constraints[0].value = .scalar(14)
        updated.constraints[3].value = .point(Point2(40, 16))
        let result = try solver.solve(updated)
        XCTAssertEqual(result.status, .fullyConstrained)
        assertPoint(try XCTUnwrap(result.sketch.point(first)), Point2(14, 8))
        assertPoint(try XCTUnwrap(result.sketch.point(second)), Point2(32, 16))
        XCTAssertEqual(result.sketch.constraints[0].id, x.id)
        XCTAssertEqual(result.sketch.constraints[0].refs, [.origin, first])
        XCTAssertEqual(result.sketch.constraints[3].id, end.id)
    }

    func testPointCanSlideOrSnapButCannotStandInForAnEdge() throws {
        let guide = SketchEntity(.line(Point2(0, 5), Point2(20, 5)), construction: true)
        var draft = SketchDraft(entities: [guide])
        let id = try draft.addPoint(Point2(9, 5)), point = SketchRef(id, .point), edge = guide.wholeReference
        XCTAssertTrue(draft.constraintChoices(for: [point, edge]).contains { $0.kind == .pointOnCurve })
        XCTAssertFalse(draft.constraintChoices(for: [point]).contains { $0.kind == .radius || $0.kind == .length })
        draft.constraints = [
            SketchConstraint(.fixPoint, [SketchRef(guide.id, .start)], .point(Point2(0, 5))),
            SketchConstraint(.fixPoint, [SketchRef(guide.id, .end)], .point(Point2(20, 5))),
            SketchConstraint(.pointOnCurve, [point, edge])
        ]
        XCTAssertEqual(try solver.solve(draft).degreesOfFreedom, 1)
        let dragged = try solver.solve(draft, drag: .init(point, to: Point2(14, 5)))
        assertPoint(try XCTUnwrap(dragged.sketch.point(point)), Point2(14, 5))
        draft.constraints[2] = SketchSnap.point(.init(guide.id, .end)).constraint(for: point)
        let snapped = try solver.solve(draft)
        XCTAssertEqual(snapped.status, .fullyConstrained)
        assertPoint(try XCTUnwrap(snapped.sketch.point(point)), Point2(20, 5))
        draft.constraints[2] = SketchConstraint(.pointOnCurve, [.init(guide.id, .start), SketchRef(id, .entity)])
        XCTAssertThrowsError(try solver.solve(draft))
        draft.constraints[2] = SketchConstraint(.lockCurve, [point])
        XCTAssertThrowsError(try solver.solve(draft))
        XCTAssertThrowsError(try draft.previewTrim(id, near: Point2(9, 5)))
        XCTAssertThrowsError(try draft.offsetOutline(from: id, distance: 1, outward: true))
    }

    func testPointMovePastePatternAndDeletionPreserveIndependentIdentities() throws {
        var draft = SketchDraft()
        let id = try draft.addPoint(Point2(2, 3)), ref = SketchRef(id, .point)
        let fixed = SketchConstraint(.fixPoint, [ref], .point(Point2(2, 3)))
        draft.constraints = [fixed]
        let moved = try draft.translating([id], by: Point2(5, -2)).draft
        assertPoint(try XCTUnwrap(moved.point(ref)), Point2(7, 1))
        XCTAssertEqual(moved.constraints.first?.value, .point(Point2(7, 1)))
        XCTAssertEqual(moved.constraints.first?.id, fixed.id)
        let paste = try moved.pasting(moved.clipboardGeometry(for: [id]), at: Point2(11, 4))
        let pastedID = try XCTUnwrap(paste.entityIDs[id])
        XCTAssertNotEqual(pastedID, id)
        XCTAssertNotEqual(paste.constraintIDs[fixed.id], fixed.id)
        assertPoint(try XCTUnwrap(paste.draft.point(.init(pastedID, .point))), Point2(11, 4))
        XCTAssertEqual(try solver.solve(paste.draft).status, .fullyConstrained)

        let pattern = try SketchRectangularPattern(sourceIDs: [id], columns: 2, rows: 1, columnSpacing: -4, rowSpacing: 0)
        var patterned = try moved.settingRectangularPattern(pattern)
        let copy = try XCTUnwrap(pattern.outputID(sourceID: id, row: 0, column: 1))
        assertPoint(try XCTUnwrap(patterned.point(.init(copy, .point))), Point2(3, 1))
        patterned.constraints[0].value = .point(Point2(8, 2))
        var replay = try solver.solve(patterned).sketch
        assertPoint(try XCTUnwrap(replay.point(.init(copy, .point))), Point2(4, 2))
        let deletion = replay.delete([id])
        XCTAssertEqual(deletion.entityIDs, [id, copy])
        XCTAssertEqual(deletion.constraintIDs, [fixed.id])
    }

    func testPointsAreAbsentFromProfileDXFAndThinWalls() throws {
        let square = [Curve.line(.zero, Point2(10, 0)), .line(Point2(10, 0), Point2(10, 10)),
                      .line(Point2(10, 10), Point2(0, 10)), .line(Point2(0, 10), .zero)]
        let point = Curve.point(Point2(5, 5))
        XCTAssertEqual(try SketchDXF.encode(square + [point], unit: .mm), try SketchDXF.encode(square, unit: .mm))
        XCTAssertThrowsError(try SketchDXF.encode([point], unit: .mm))
        let untyped = SketchDraft(entities: [.init(.line(.zero, Point2(10, 0)))])
        var mixed = untyped
        try mixed.addPoint(Point2(5, 0))
        XCTAssertEqual(try mixed.thinWallProfile(thickness: 1), try untyped.thinWallProfile(thickness: 1))
    }

    private func assertPoint(_ actual: Point2, _ expected: Point2, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual.x, expected.x, accuracy: 1e-7, file: file, line: line)
        XCTAssertEqual(actual.y, expected.y, accuracy: 1e-7, file: file, line: line)
    }
}
