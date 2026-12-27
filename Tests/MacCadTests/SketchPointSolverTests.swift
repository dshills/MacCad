import Foundation
@_spi(Spatial) import MacCadSketch
import XCTest

final class SketchPointSolverTests: XCTestCase {
    private let solver = SketchSolver()

    // SK-08. Independent least-squares solutions for both thin SVD layouts.
    func testRectangularSolverStepsPreserveDampingAndMinimumNorm() throws {
        // Zero equations and free variables preserve the same solution
        // while exercising the scalar and Accelerate projection paths.
        for padding in [0, 128] {
            let zeros = Array(repeating: 0.0, count: padding)
            let tall = try XCTUnwrap(SketchFactorization(rows: 3 + padding, columns: 2,
                matrix: [1, 0, 1] + zeros + [0, 1, 1] + zeros))
            let damped = tall.step([2, 3, 1] + zeros, damping: 1)
            XCTAssertEqual(damped[0], -5.0 / 8, accuracy: 1e-12)
            XCTAssertEqual(damped[1], -9.0 / 8, accuracy: 1e-12)

            let wide = try XCTUnwrap(SketchFactorization(rows: 2, columns: 3 + padding,
                matrix: [1, 0, 0, 1, 1, 1] + zeros + zeros))
            let solution = wide.step([2, 3], damping: 0)
            XCTAssertEqual(solution[0], -1.0 / 3, accuracy: 1e-12)
            XCTAssertEqual(solution[1], -4.0 / 3, accuracy: 1e-12)
            XCTAssertEqual(solution[2], -5.0 / 3, accuracy: 1e-12)
            XCTAssertTrue(solution.dropFirst(3).allSatisfy { abs($0) < 1e-12 })
        }
        XCTAssertNil(SketchFactorization(rows: 1, columns: 2, matrix: [1, .nan]))
    }

    func testClosingEdgePreservesLineAndArcIntentAndRejectsAStaleProposal() throws {
        let arc = SketchEntity(.arc(center: .zero, radius: 10, startAngle: 0, sweep: .pi / 2))
        let line = SketchEntity(.line(Point2(0, 10), .zero))
        let guide = SketchEntity(.circle(center: Point2(2, 2), radius: 1), construction: true)
        let fixed = SketchConstraint(.fixPoint, [SketchRef(line.id, .end)], .point(.zero))
        let draft = SketchDraft(entities: [line, guide, arc], constraints: [fixed])
        let proposal = try XCTUnwrap(draft.closingEdgeProposal())
        XCTAssertEqual(Set([proposal.first, proposal.second]), [SketchRef(line.id, .end), SketchRef(arc.id, .start)])
        XCTAssertEqual(SketchDraft(entities: [arc, line, guide], constraints: [fixed]).closingEdgeProposal(), proposal)
        let updated = try draft.addingClosingEdge(proposal)
        XCTAssertEqual(Array(updated.entities.dropLast()), draft.entities)
        XCTAssertEqual(updated.constraints.first, fixed)
        XCTAssertEqual(updated.constraints.dropFirst().map(\.kind), [.coincident, .coincident])
        let solved = try solver.solve(updated)
        XCTAssertTrue(solved.status.accepted)
        let region = try XCTUnwrap(SketchRegions.find(in: solved.sketch).first)
        XCTAssertEqual(region.area, 25 * Double.pi, accuracy: 1e-7); XCTAssertNil(solved.sketch.closingEdgeProposal())

        var stale = draft
        stale.entities[0].curve = .line(Point2(0, 10), Point2(-1, 0))
        XCTAssertThrowsError(try stale.addingClosingEdge(proposal))
    }

    func testClosingEdgeBoundsAndRejectsAmbiguousOrCrossingPaths() {
        func path(_ points: [Point2]) -> [SketchEntity] {
            zip(points, points.dropFirst()).map { SketchEntity(.line($0, $1)) }
        }
        let open = path([.zero, Point2(10, 0), Point2(10, 10)]), branch = path([Point2(10, 0), Point2(20, 0)])
        let detached = path([Point2(30, 20), Point2(40, 20)])
        let circle = SketchEntity(.circle(center: Point2(30, 30), radius: 4))
        XCTAssertNotNil(SketchDraft(entities: open).closingEdgeProposal())
        for excluded in [open + branch, open + detached, open + [circle],
                         path([.zero, Point2(6, 5), Point2(12, -5), Point2(18, 0)])] {
            XCTAssertNil(SketchDraft(entities: excluded).closingEdgeProposal())
        }
        func arcChain(count: Int) -> [SketchEntity] {
            path((0...count).map { index in
                let angle = 2 * Double.pi * Double(index) / Double(count + 1)
                return Point2(100 * cos(angle), 100 * sin(angle))
            })
        }
        XCTAssertNotNil(SketchDraft(entities: arcChain(count: 256)).closingEdgeProposal())
        XCTAssertNil(SketchDraft(entities: arcChain(count: 257)).closingEdgeProposal())
    }

    func testPointCarriesTwoIndependentCoordinatesAndAStableRole() throws {
        var draft = SketchDraft()
        let id = try draft.addPoint(Point2(3, 5))
        let entity = try XCTUnwrap(draft.entities.first), point = entity.wholeReference
        XCTAssertEqual(point, SketchRef(id, .point)); XCTAssertFalse(entity.contributesToProfile)
        XCTAssertFalse(entity.curve.isProfileEdge); XCTAssertNil(entity.curve.point(.entity))
        XCTAssertNil(entity.curve.point(.center)); XCTAssertEqual(try solver.solve(draft).degreesOfFreedom, 2)
        let dragged = try solver.solve(draft, drag: .init(point, to: Point2(7, -2)))
        assertPoint(try XCTUnwrap(dragged.sketch.point(point)), Point2(7, -2))
        XCTAssertEqual(dragged.sketch.entities.first?.id, id); XCTAssertEqual(dragged.degreesOfFreedom, 2)
        let selected = SketchSelectionBox(minimum: Point2(2, 4), maximum: Point2(4, 6))
        XCTAssertEqual(selected.hits(in: draft.entities, mode: .window), [point])

        let codec = JSONEncoder(), decoder = JSONDecoder(), data = try codec.encode(entity)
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
        XCTAssertNotEqual(pastedID, id); XCTAssertNotEqual(paste.constraintIDs[fixed.id], fixed.id)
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
        XCTAssertEqual(deletion.entityIDs, [id, copy]); XCTAssertEqual(deletion.constraintIDs, [fixed.id])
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

    func testDirectTranslationKeepsMixedProfileAndFollowsConstructionTJunction() throws {
        let bottom = SketchEntity(.line(.zero, Point2(30, 0)))
        let right = SketchEntity(.arc(center: Point2(30, 8), radius: 8, startAngle: 3 * .pi / 2, sweep: .pi))
        let top = SketchEntity(.line(Point2(30, 16), Point2(0, 16)))
        let left = SketchEntity(.arc(center: Point2(0, 8), radius: 8, startAngle: .pi / 2, sweep: .pi))
        let branch = SketchEntity(.line(Point2(15, 0), Point2(15, -10)), construction: true)
        let circle = SketchEntity(.circle(center: Point2(15, -10), radius: 4), construction: true)
        let external = SketchEntity(.point(Point2(70, 80)))
        let length = SketchConstraint(.length, [bottom.wholeReference], .scalar(30))
        let radius = SketchConstraint(.radius, [circle.wholeReference], .scalar(4))
        let draft = SketchDraft(entities: [bottom, right, top, left, branch, circle, external], constraints: [length, radius])
        let source = try solver.solve(draft)
        XCTAssertTrue(source.status.accepted); XCTAssertEqual(try SketchRegions.find(in: source.sketch).count, 1)
        let anchor = SketchRef(branch.id, .end)
        let plan = try source.sketch.planDirectTransform(.translate, from: anchor)
        let included = Set([bottom.id, right.id, top.id, left.id, branch.id, circle.id])
        XCTAssertEqual(plan.entityIDs, included); XCTAssertFalse(plan.lockedX)
        XCTAssertFalse(plan.lockedY); XCTAssertNil(try plan.edit(to: plan.anchorPosition))
        let offset = Point2(15, -6), edit = try XCTUnwrap(plan.edit(to: plan.anchorPosition + offset))
        XCTAssertEqual(edit.entityIDs, included)
        let after = try solver.solve(edit.draft)
        XCTAssertTrue(after.status.accepted)
        try edit.validate(after: after.sketch)
        XCTAssertEqual(after.sketch.entities.map(\.id), draft.entities.map(\.id))
        XCTAssertEqual(after.sketch.constraints, draft.constraints)
        assertPoint(try XCTUnwrap(after.sketch.point(anchor)), plan.anchorPosition + offset)
        assertPoint(try XCTUnwrap(after.sketch.point(.init(circle.id, .center))), Point2(30, -16))
        assertPoint(try XCTUnwrap(after.sketch.point(external.wholeReference)), Point2(70, 80))
        XCTAssertEqual(try SketchRegions.find(in: after.sketch).map(\.id), try SketchRegions.find(in: source.sketch).map(\.id))
    }

    func testDirectTranslationRejectsAnchoredGroupAndStillMovesIndependentGeometry() throws {
        let base = SketchEntity(.line(.zero, Point2(20, 0)))
        let branch = SketchEntity(.line(Point2(10, 0), Point2(10, 10)), construction: true)
        let outside = SketchEntity(.point(Point2(-20, -20)))
        let anchor = SketchRef(branch.id, .end), baseStart = SketchRef(base.id, .start)
        var draft = SketchDraft(entities: [base, branch, outside])
        draft.constraints = [SketchConstraint(.fixPoint, [baseStart], .point(.zero))]
        XCTAssertThrowsError(try draft.planDirectTransform(.translate, from: anchor)) {
            XCTAssertTrue($0.localizedDescription.contains("fixed"))
        }
        XCTAssertEqual(try draft.planDirectTransform(.translate, from: outside.wholeReference).entityIDs, [outside.id])
        draft.constraints = [SketchConstraint(.horizontalDistance, [.origin, baseStart], .scalar(0))]
        XCTAssertThrowsError(try draft.planDirectTransform(.translate, from: anchor))
        draft.constraints = []
        XCTAssertThrowsError(try draft.planDirectTransform(.translate, from: anchor, excludingProjected: [base.id]))
        let copies = try SketchRectangularPattern(sourceIDs: [base.id], columns: 2, rows: 1, columnSpacing: 40, rowSpacing: 0)
        let linked = try draft.settingRectangularPattern(copies)
        XCTAssertThrowsError(try linked.planDirectTransform(.translate, from: anchor)) {
            XCTAssertTrue($0.localizedDescription.contains("linked"))
        }
    }

    func testDirectTransformRejectsNewContactsAndChangesOutsideThePlan() throws {
        let baseline = SketchEntity(.line(Point2(0, 0), Point2(30, 0)), construction: true)
        let moving = SketchEntity(.point(Point2(10, 10))), stationary = SketchEntity(.point(Point2(50, 70)))
        let draft = SketchDraft(entities: [baseline, moving, stationary])
        let plan = try draft.planDirectTransform(.translate, from: moving.wholeReference)
        let contact = try XCTUnwrap(plan.edit(to: Point2(10, 0)))
        XCTAssertThrowsError(try contact.validate(after: contact.draft)) {
            XCTAssertTrue($0.localizedDescription.contains("separate line"))
        }
        let coincidence = try XCTUnwrap(plan.edit(to: Point2(50, 70)))
        XCTAssertThrowsError(try coincidence.validate(after: coincidence.draft)) {
            XCTAssertTrue($0.localizedDescription.contains("coincide"))
        }
        let edit = try XCTUnwrap(plan.edit(to: Point2(10, 20)))
        var solverDrift = edit.draft
        solverDrift.entities[2].curve = .point(Point2(50, 70.05))
        XCTAssertThrowsError(try edit.validate(after: solverDrift)) {
            XCTAssertTrue($0.localizedDescription.contains("beyond the proposed movement"))
        }
    }

    func testDirectTranslationPreservesIndependentProfileTopology() throws {
        let a = SketchEntity(.circle(center: .zero, radius: 12))
        let b = SketchEntity(.circle(center: Point2(40, 0), radius: 9)), draft = SketchDraft(entities: [a, b])
        let plan = try draft.planDirectTransform(.translate, from: .init(b.id, .center))
        let crossing = try XCTUnwrap(plan.edit(to: Point2(17, 0)))
        XCTAssertThrowsError(try crossing.validate(after: crossing.draft)) {
            XCTAssertTrue($0.localizedDescription.contains("profile topology"))
        }
        let separate = try XCTUnwrap(plan.edit(to: Point2(40, 15)))
        try separate.validate(after: separate.draft)
    }

    func testDirectDeformationKeepsFixedAndDimensionedAxesAndRejectsReverseEdge() throws {
        var draft = SketchDraft()
        let ids = try draft.rectangle(.zero, Point2(40, 25))
        let corner = SketchRef(ids[2], .start), base = SketchRef(ids[0], .start)
        let width = SketchConstraint(.length, [SketchRef(ids[0], .entity)], .scalar(40))
        draft.constraints += [width, .init(.fixPoint, [base], .point(.zero))]
        let source = try solver.solve(draft)
        XCTAssertTrue(source.status.accepted)
        let plan = try source.sketch.planDirectTransform(.deform, from: corner)
        XCTAssertTrue(plan.lockedX); XCTAssertFalse(plan.lockedY)
        XCTAssertThrowsError(try plan.edit(to: Point2(45, 35))) {
            XCTAssertTrue($0.localizedDescription.contains("X movement is fixed"))
        }
        for height in [0.0, -5] {
            XCTAssertThrowsError(try plan.edit(to: Point2(40, height))) {
                XCTAssertTrue($0.localizedDescription.contains("collapse or reverse"))
            }
        }
        let edit = try XCTUnwrap(plan.edit(to: Point2(40, 35))), after = try solver.solve(edit.draft)
        XCTAssertTrue(after.status.accepted)
        try edit.validate(after: after.sketch)
        XCTAssertEqual(after.sketch.entities.map(\.id), ids)
        XCTAssertEqual(after.sketch.constraints, draft.constraints)
        XCTAssertEqual(edit.entityIDs, Set(ids.dropFirst()))
        assertPoint(try XCTUnwrap(after.sketch.point(base)), .zero)
        assertPoint(try XCTUnwrap(after.sketch.point(corner)), Point2(40, 35))
        assertPoint(try XCTUnwrap(after.sketch.point(.init(ids[2], .end))), Point2(0, 35))
    }

    func testDirectDeformationPropagatesRelativeDistanceAndDiagnosesUnsupportedRelations() throws {
        let a = SketchEntity(.point(Point2(3, 5))), b = SketchEntity(.point(Point2(14, 15)))
        let c = SketchEntity(.line(Point2(20, 30), Point2(35, 40)))
        let span = SketchConstraint(.horizontalDistance, [a.wholeReference, b.wholeReference], .scalar(11))
        let height = SketchConstraint(.verticalDistance, [.origin, b.wholeReference], .scalar(15))
        var draft = SketchDraft(entities: [a, b, c], constraints: [span, height])
        let plan = try draft.planDirectTransform(.deform, from: b.wholeReference)
        XCTAssertFalse(plan.lockedX); XCTAssertTrue(plan.lockedY)
        let edit = try XCTUnwrap(plan.edit(to: Point2(21, 15))), after = try solver.solve(edit.draft)
        XCTAssertTrue(after.status.accepted)
        try edit.validate(after: after.sketch)
        assertPoint(try XCTUnwrap(after.sketch.point(a.wholeReference)), Point2(10, 5))
        assertPoint(try XCTUnwrap(after.sketch.point(b.wholeReference)), Point2(21, 15))
        XCTAssertEqual(after.sketch.constraints, draft.constraints)

        draft.constraints.append(SketchConstraint(.length, [c.wholeReference], .scalar(325.squareRoot())))
        XCTAssertThrowsError(try draft.planDirectTransform(.deform, from: b.wholeReference)) {
            XCTAssertTrue($0.localizedDescription.contains("Horizontal or Vertical"))
        }
        draft.constraints.removeLast()
        draft.entities.append(.init(.circle(center: Point2(30, 60), radius: 5), construction: true))
        XCTAssertThrowsError(try draft.planDirectTransform(.deform, from: b.wholeReference)) {
            XCTAssertTrue($0.localizedDescription.contains("point-and-line"))
        }
    }

    func testDirectDeformationPreservesAWholeLinesFixedMidpoint() throws {
        let line = SketchEntity(.line(Point2(10, 5), Point2(30, 5)))
        let horizontal = SketchConstraint(.horizontal, [line.wholeReference])
        let fixed = SketchConstraint(.fixPoint, [line.wholeReference], .point(Point2(20, 5)))
        let draft = SketchDraft(entities: [line], constraints: [horizontal, fixed])
        let plan = try draft.planDirectTransform(.deform, from: .init(line.id, .end))
        XCTAssertFalse(plan.lockedX); XCTAssertTrue(plan.lockedY)
        let edit = try XCTUnwrap(plan.edit(to: Point2(36, 5))), solved = try solver.solve(edit.draft)
        XCTAssertTrue(solved.status.accepted)
        try edit.validate(after: solved.sketch)
        assertPoint(try XCTUnwrap(solved.sketch.point(.init(line.id, .start))), Point2(4, 5))
        assertPoint(try XCTUnwrap(solved.sketch.point(.init(line.id, .end))), Point2(36, 5))
        XCTAssertEqual(solved.sketch.constraints, [horizontal, fixed])
    }

    func testRectangleResizeDimensionsImportedEdgesAndKeepsTheirIdentityAndWinding() throws {
        let corners = [Point2(5, 7), Point2(29, 7), Point2(29, 23), Point2(5, 23)]
        let edges = [SketchEntity(.line(corners[1], corners[0])), SketchEntity(.line(corners[1], corners[2])),
                     SketchEntity(.line(corners[3], corners[2])), SketchEntity(.line(corners[3], corners[0]))]
        let draft = SketchDraft(entities: edges)
        let rectangle = try SketchRectangleResize.find(in: draft, selection: [.init(edges[2].id, .end)])
        XCTAssertEqual(rectangle.edgeIDs, Set(edges.map(\.id)))
        assertPoint(rectangle.size, Point2(24, 16))

        let proposed = try rectangle.resized(draft, to: Point2(60, 40), parameterBound: [], unavailable: [])
        XCTAssertEqual(proposed.entities.map(\.id), edges.map(\.id))
        XCTAssertEqual(proposed.constraints.filter { $0.kind == .coincident }.count, 4)
        XCTAssertEqual(proposed.constraints.filter { $0.kind == .length }.count, 2)
        let solved = try solver.solve(proposed)
        XCTAssertTrue(solved.status.accepted, solved.status.rawValue)
        let resized = try SketchRectangleResize.find(in: solved.sketch, selection: [])
        XCTAssertEqual(resized.edgeIDs, rectangle.edgeIDs)
        assertPoint(resized.size, Point2(60, 40))
        assertPoint(try XCTUnwrap(solved.sketch.point(.init(edges[0].id, .end))), corners[0])
        assertPoint(try XCTUnwrap(solved.sketch.point(.init(edges[0].id, .start))), Point2(65, 7))
    }

    func testRectangleResizeRetainsNativeCenterAnchorAndDimensionIDs() throws {
        var draft = SketchDraft()
        let center = Point2(15, 17)
        let dims = try draft.positionedRectangle(anchor: center, placement: .center, width: 24, height: 16)
        let baseline = try solver.solve(draft)
        XCTAssertTrue(baseline.status.accepted)
        let rectangle = try SketchRectangleResize.find(in: baseline.sketch, selection: [])
        let resized = try rectangle.resized(baseline.sketch, to: Point2(60, 40), parameterBound: [], unavailable: [])
        let solved = try solver.solve(resized)
        XCTAssertTrue(solved.status.accepted, solved.status.rawValue)
        XCTAssertEqual(solved.sketch.entities.map(\.id), draft.entities.map(\.id))
        XCTAssertEqual(solved.sketch.constraints.map(\.id), draft.constraints.map(\.id))
        XCTAssertEqual(solved.sketch.constraints.first { $0.id == dims.width }?.value, .scalar(60))
        XCTAssertEqual(solved.sketch.constraints.first { $0.id == dims.height }?.value, .scalar(40))
        XCTAssertEqual(solved.sketch.constraints.first { $0.id == dims.anchor }?.value, .point(center))
        assertPoint(try XCTUnwrap(solved.sketch.point(.init(dims.edgeIDs[0], .start))), center - Point2(30, 20))
        assertPoint(try XCTUnwrap(solved.sketch.point(.init(dims.edgeIDs[2], .start))), center + Point2(30, 20))

        for protected in [dims.width, dims.anchor] {
            XCTAssertThrowsError(try rectangle.resized(draft, to: Point2(60, 40), parameterBound: [protected], unavailable: [])) {
                XCTAssertTrue($0.localizedDescription.contains("parameter-bound"), $0.localizedDescription)
            }
        }
        XCTAssertThrowsError(try rectangle.resized(draft, to: Point2(60, 40), parameterBound: [], unavailable: [dims.edgeIDs[0]]))
    }

    func testRectangleResizeKeepsSidesAlignedThroughPerpendicularAndParallelRelations() throws {
        var source = SketchDraft()
        let ids = try source.rectangle(Point2(5, 7), Point2(29, 23)), sides = ids.map { SketchRef($0, .entity) }
        let joints = source.constraints.filter { $0.kind == .coincident }
        let bottom = SketchConstraint(.horizontal, [sides[0]])
        let chains: [[SketchConstraint]] = [
            [bottom] + (0..<3).map { SketchConstraint(.perpendicular, [sides[$0], sides[$0 + 1]]) },
            [bottom, .init(.parallel, [sides[0], sides[2]]), .init(.parallel, [sides[1], sides[3]])],
            (0..<3).map { SketchConstraint(.perpendicular, [sides[$0], sides[$0 + 1]]) }
        ]
        for (chain, added) in zip(chains, [0, 1, 1]) {
            source.constraints = joints + chain
            XCTAssertTrue(try solver.solve(source).status.accepted)
            let rectangle = try SketchRectangleResize.find(in: source, selection: [])
            let resized = try rectangle.resized(source, to: Point2(60, 40), parameterBound: [], unavailable: [])
            XCTAssertEqual(resized.constraints.count, source.constraints.count + 2 + added)
            let solved = try solver.solve(resized)
            XCTAssertTrue(solved.status.accepted, solved.status.rawValue)
            assertPoint(try SketchRectangleResize.find(in: solved.sketch, selection: []).size, Point2(60, 40))
        }
    }

    func testRectangleResizeRejectsAmbiguityAndNestedOrOtherDrivingGeometry() throws {
        var draft = SketchDraft()
        let first = try draft.rectangle(.zero, Point2(20, 15))
        let second = try draft.rectangle(Point2(30, 3), Point2(50, 12))
        XCTAssertThrowsError(try SketchRectangleResize.find(in: draft, selection: []))
        XCTAssertThrowsError(try SketchRectangleResize.find(in: draft, selection: [.init(first[0], .entity), .init(second[0], .start)]))
        let rectangle = try SketchRectangleResize.find(in: draft, selection: [.init(second[0], .start)])
        XCTAssertEqual(rectangle.edgeIDs, Set(second))

        var dimensioned = draft
        dimensioned.constraints.append(.init(.horizontalDistance, [.origin, .init(second[0], .start)], .scalar(30)))
        XCTAssertThrowsError(try rectangle.resized(dimensioned, to: Point2(19, 8), parameterBound: [], unavailable: [])) {
            XCTAssertTrue($0.localizedDescription.contains("Horizontal Distance"), $0.localizedDescription)
        }
        var nested = draft
        let inner = try nested.rectangle(Point2(5, 3), Point2(12, 9))
        for edge in [first[0], inner[0]] {
            XCTAssertThrowsError(try SketchRectangleResize.find(in: nested, selection: [.init(edge, .entity)]))
        }
        let diamond = SketchDraft.polygon([Point2(0, 6), Point2(6, 0), Point2(12, 6), Point2(6, 12)])
        XCTAssertThrowsError(try SketchRectangleResize.find(in: diamond, selection: []))
    }

    private func assertPoint(_ actual: Point2, _ expected: Point2, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual.x, expected.x, accuracy: 1e-7, file: file, line: line)
        XCTAssertEqual(actual.y, expected.y, accuracy: 1e-7, file: file, line: line)
    }
}
