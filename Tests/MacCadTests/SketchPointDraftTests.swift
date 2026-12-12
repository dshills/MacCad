import MacCadSketch
import XCTest
@testable import MacCad

final class SketchPointDraftTests: XCTestCase {
    @MainActor func testPointToolCreatesOneEntityAndReusesAnExistingPoint() throws {
        let id = CADID(), unused = CADID(), position = Point2(12, -4)
        var draft = SketchDraft()
        try SketchTools.draw(.point, guides: [position], snaps: [nil], in: &draft, curveID: id)
        let point = try XCTUnwrap(draft.entities.first)
        XCTAssertEqual(point.curve, .point(position))
        XCTAssertEqual(point.wholeReference, SketchRef(id, .point))
        XCTAssertEqual(point.pointHandles.map(\.reference), [point.wholeReference])
        XCTAssertFalse(point.contributesToProfile)

        try SketchTools.draw(.point, guides: [position], snaps: [.point(point.wholeReference)], in: &draft, curveID: unused)
        try SketchTools.draw(.point, guides: [position], snaps: [nil], in: &draft, curveID: unused)
        XCTAssertEqual(draft.entities, [point])
        XCTAssertTrue(draft.constraints.isEmpty)
    }

    @MainActor func testSnappedCurveEndpointProducesAStandalonePointWithItsOwnReference() throws {
        let line = SketchEntity(.line(Point2(3, 8), Point2(21, 4)))
        let id = CADID(), endpoint = SketchRef(line.id, .end), reference = SketchRef(id, .point)
        var draft = SketchDraft(entities: [line])
        try SketchTools.draw(.point, guides: [Point2(21.1, 4.1)], snaps: [.point(endpoint)], in: &draft, curveID: id)
        XCTAssertEqual(draft.entities.first, line)
        XCTAssertEqual(draft.point(reference), Point2(21, 4))
        let relation = try XCTUnwrap(draft.constraints.first)
        XCTAssertEqual(relation.kind, .coincident)
        XCTAssertEqual(Set(relation.refs), Set([reference, endpoint]))
        let choices = draft.constraintChoices(for: [reference, .origin]).map(\.kind)
        XCTAssertTrue(choices.contains(.horizontalDistance))
        XCTAssertTrue(choices.contains(.verticalDistance))
        XCTAssertFalse(choices.contains(.radius))
    }

    @MainActor func testPaperHitsStandaloneMarkerAndWindowSelectsItsWholeReference() throws {
        let point = SketchEntity(.point(.zero)), line = SketchEntity(.line(.zero, Point2(25, 0)))
        let paper = Paper(size: CGSize(width: 640, height: 440), center: .zero, zoom: 1)
        let cursor = paper.screen(.zero)
        let handles = [(.origin, Point2.zero)] + (point.pointHandles + line.pointHandles).map { ($0.reference, $0.position) }
        let entities = [line, point]
        XCTAssertEqual(paper.selectionHit(at: cursor, handles: handles, entities: entities)?.reference, point.wholeReference)
        XCTAssertEqual(paper.drawingSnap(at: cursor, handles: handles, entities: entities, preferExistingPoint: true)?.anchor,
                       .point(point.wholeReference))
        let drag = try XCTUnwrap(paper.pointDrag(at: cursor, handles: handles, entities: entities))
        XCTAssertEqual(drag.reference, point.wholeReference)
        XCTAssertNil(paper.closestCurve(at: cursor, entities: [point]))
        XCTAssertTrue(paper.path(for: point.curve).isEmpty)
        let box = SketchSelectionBox(minimum: Point2(-1, -1), maximum: Point2(1, 1))
        XCTAssertEqual(box.hits(in: entities, mode: .window), [point.wholeReference])
        XCTAssertEqual(box.hits(in: entities, mode: .crossing), [line.wholeReference, point.wholeReference])
    }
}
