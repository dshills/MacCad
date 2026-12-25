import Foundation
import MacCadSketch
import SwiftUI
import XCTest
@testable import MacCad

final class SketchDrawingInferenceTests: XCTestCase {
    func testIntersectionUsesEightScreenPointsAtTwoZoomsAndOptionBypassesIt() {
        let line = SketchEntity(.line(Point2(-12, 0), Point2(16, 0)))
        let circle = SketchEntity(.circle(center: .zero, radius: 5)), target = Point2(5, 0)

        for zoom in [1.0, 2.7] {
            let paper = makePaper(zoom: zoom), near = offset(paper.screen(target), x: 3, y: -4)
            let inference = paper.inferDrawingSnap(at: near, handles: [], entities: [line, circle])
            XCTAssertEqual(inference.target, .intersection)
            assertXY(inference.point, 5, 0)
            let reversed = paper.inferDrawingSnap(at: near, handles: [], entities: [circle, line])
            XCTAssertEqual(reversed.target, inference.target); XCTAssertEqual(reversed.point, inference.point)

            let outside = offset(paper.screen(target), x: 9, y: 0)
            XCTAssertNil(paper.inferDrawingSnap(at: outside, handles: [], entities: [line, circle]).target)
            let bypass = paper.inferDrawingSnap(at: near, handles: [], entities: [line, circle], bypassing: true)
            XCTAssertNil(bypass.target); XCTAssertEqual(bypass.point, paper.world(near))
        }
    }

    func testLineFromAnOutsideAnchorFindsAnExactTangent() {
        let paper = makePaper(), circle = SketchEntity(.circle(center: .zero, radius: 5))
        let anchor = Point2(10, 0), expected = Point2(2.5, sqrt(18.75))
        let near = offset(paper.screen(expected), x: -3, y: 2)
        let tangent = paper.inferDrawingSnap(at: near, handles: [], entities: [circle], lineStart: anchor)
        XCTAssertEqual(tangent.target, .tangent)
        assertXY(tangent.point, expected.x, expected.y)
        XCTAssertEqual(tangent.point.x * (anchor.x - tangent.point.x) - tangent.point.y * tangent.point.y, 0, accuracy: 1e-10)

        for invalidAnchor in [Point2(0, -1), Point2(5, 0)] {
            let inference = paper.inferDrawingSnap(at: near, handles: [], entities: [circle], lineStart: invalidAnchor)
            XCTAssertNil(inference.target); XCTAssertEqual(inference.point, paper.world(near))
        }
    }

    func testExistingPointsWinAndDenseGeometryKeepsBasicInference() {
        let paper = makePaper()
        let entities = (0..<64).map { index -> SketchEntity in
            let angle = Double(index) * .pi / 64, direction = Point2(cos(angle), sin(angle))
            return SketchEntity(.line(-15 * direction, 27 * direction), construction: true)
        }
        let cursor = paper.screen(.zero)
        let ordinary = paper.inferDrawingSnap(at: cursor, handles: [], entities: entities)
        XCTAssertEqual(ordinary.target, .intersection); XCTAssertFalse(ordinary.skippedDenseCurves)
        assertXY(ordinary.point, 0, 0)

        let reusable = SketchEntity(.point(Point2(1.1, 0)))
        let existing = paper.inferDrawingSnap(at: cursor, handles: reusable.pointHandles, entities: entities)
        XCTAssertEqual(existing.target, .point(reusable.wholeReference))
        XCTAssertEqual(existing.point, Point2(1.1, 0))

        let midway = SketchEntity(.line(Point2(0, -20), Point2(0, 20)), construction: true)
        for dense in [entities + [midway], [midway] + Array(entities.reversed())] {
            let fallback = paper.inferDrawingSnap(at: cursor, handles: [], entities: dense)
            XCTAssertEqual(fallback.target, .midpoint(midway.id)); XCTAssertTrue(fallback.skippedDenseCurves)
            XCTAssertEqual(fallback.point, .zero)
        }
    }

    func testAxisGuidePrecedesGridAndOptionDisablesBoth() {
        let paper = makePaper(), raw = Point2(6.2, 10.45)
        let cursor = paper.screen(raw)
        let gridOnly = paper.inferDrawingSnap(at: cursor, handles: [], entities: [], gridStep: 5)
        XCTAssertEqual(gridOnly.target, .grid); XCTAssertEqual(gridOnly.point, Point2(5, 10))
        let horizontal = paper.inferDrawingSnap(at: cursor, handles: [], entities: [], lineStart: Point2(0, 9), gridStep: 5)
        XCTAssertEqual(horizontal.target, .alignment(.horizontal))
        assertXY(horizontal.point, 6.2, 9)

        let vertical = paper.inferDrawingSnap(at: cursor, handles: [], entities: [], lineStart: Point2(5.5, 0), gridStep: 5)
        XCTAssertEqual(vertical.target, .alignment(.vertical))
        assertXY(vertical.point, 5.5, 10.45)
        let bypass = paper.inferDrawingSnap(at: cursor, handles: [], entities: [], lineStart: Point2(0, 9), gridStep: 5, bypassing: true)
        XCTAssertNil(bypass.target); XCTAssertEqual(bypass.point, paper.world(cursor))
    }

    @MainActor func testLineSnapRetainsCoincidenceAndAxisInOneEditAndNativeReplay() async throws {
        let document = try makeDocument()
        defer { document.cancelOperations() }
        let anchor = SketchEntity(.point(.zero), construction: true)
        let fixed = SketchConstraint(.fixPoint, [anchor.wholeReference], .point(.zero))
        let original = SketchDraft(entities: [anchor], constraints: [fixed])
        let session = document.showSketch(draft: original), tools = document.sketchTools
        XCTAssertTrue(tools.keepsLineSnapConstraints)
        tools.choose(.line)
        let paper = makePaper()
        let start = paper.inferDrawingSnap(at: paper.screen(.zero), handles: anchor.pointHandles, entities: [anchor])
        let end = paper.inferDrawingSnap(at: paper.screen(Point2(30, 0.7)), handles: anchor.pointHandles,
                                         entities: [anchor], lineStart: start.point)
        XCTAssertEqual(start.target, .point(anchor.wholeReference))
        XCTAssertEqual(end.target, .alignment(.horizontal))
        tools.placeLinePoint(start, in: document)
        tools.placeLinePoint(end, in: document)
        let drawn = try await sketchWithEntities(2, in: document), bottom = try XCTUnwrap(drawn.entities.last)
        let beginning = SketchRef(bottom.id, .start)
        let axis = try XCTUnwrap(drawn.constraints.first { $0.kind == .horizontal })
        XCTAssertEqual(axis.refs, [bottom.wholeReference])
        XCTAssertTrue(drawn.constraints.contains { $0.kind == .coincident && Set($0.refs) == [anchor.wholeReference, beginning] })
        assertXY(try XCTUnwrap(drawn.point(.init(bottom.id, .end))), 30, 0)
        XCTAssertTrue(document.canUndo)
        document.undo()
        XCTAssertEqual(document.sketch?.draft, original); XCTAssertFalse(document.canUndo)
        document.redo()
        XCTAssertEqual(document.sketch?.draft, drawn)

        let right = SketchEntity(.line(Point2(30, 0), Point2(30, 14)))
        let top = SketchEntity(.line(Point2(30, 14), Point2(0, 14))), left = SketchEntity(.line(Point2(0, 14), .zero))
        let width = SketchConstraint(.length, [bottom.wholeReference], .scalar(30))
        let height = SketchConstraint(.length, [right.wholeReference], .scalar(14))
        let edges = [bottom, right, top, left]
        document.editSketch { draft in
            draft.entities += [right, top, left]
            draft.constraints += edges.indices.map { index in
                SketchConstraint(.coincident, [.init(edges[index].id, .end), .init(edges[(index + 1) % edges.count].id, .start)])
            }
            draft.constraints += [width, height, .init(.vertical, [right.wholeReference]),
                                  .init(.horizontal, [top.wholeReference]), .init(.vertical, [left.wholeReference])]
        }
        _ = try await sketchWithEntities(5, in: document)
        await document.finishSketchAndWait()
        XCTAssertNil(document.error)
        document.beginCommand(.extrude)
        await document.applyCommand { $0.amount = "6 mm" }
        let body = try document.firstBody()
        XCTAssertEqual(body.scene.properties.volume, 2_520, accuracy: 1e-5)

        document.editFeature(session.id)
        await document.finishSketchAndWait(applying: [width.id: .scalar(36)])
        XCTAssertNil(document.error); XCTAssertEqual(try document.firstBody().version, body.version)
        XCTAssertEqual(try document.firstBody().scene.properties.volume, 3_024, accuracy: 1e-5)
        let reopened = try await saveAndReopenDocument(document, named: "Snap Plate.maccad").document
        defer { reopened.cancelOperations() }
        let sketch = try XCTUnwrap(reopened.part.sketches[session.id]?.solution.sketch)
        XCTAssertTrue(sketch.constraints.contains(axis))
        assertXY(try XCTUnwrap(sketch.point(.init(bottom.id, .end))), 36, 0)
        XCTAssertEqual(try reopened.firstBody().version, body.version)
        XCTAssertEqual(try reopened.firstBody().scene.properties.volume, 3_024, accuracy: 1e-5)
    }

    @MainActor func testLineCanUseGuideCoordinatesWithoutRetainingSnapConstraints() async throws {
        let document = try makeDocument()
        defer { document.cancelOperations() }
        let anchor = SketchEntity(.point(Point2(2, 1))), draft = SketchDraft(entities: [anchor])
        document.showSketch(draft: draft)
        let tools = document.sketchTools
        tools.choose(.line)
        tools.keepsLineSnapConstraints = false
        let paper = makePaper()
        let start = paper.inferDrawingSnap(at: paper.screen(Point2(2, 1)), handles: anchor.pointHandles, entities: [anchor])
        let end = paper.inferDrawingSnap(at: paper.screen(Point2(2.7, 18)), handles: anchor.pointHandles,
                                         entities: [anchor], lineStart: start.point)
        XCTAssertEqual(end.target, .alignment(.vertical))
        tools.placeLinePoint(start, in: document)
        tools.placeLinePoint(end, in: document)
        let drawn = try await sketchWithEntities(2, in: document)
        XCTAssertTrue(drawn.constraints.isEmpty)
        let line = try XCTUnwrap(drawn.entities.last)
        assertXY(try XCTUnwrap(drawn.point(.init(line.id, .start))), 2, 1)
        assertXY(try XCTUnwrap(drawn.point(.init(line.id, .end))), 2, 18)
        document.undo()
        XCTAssertEqual(document.sketch?.draft, draft); XCTAssertFalse(document.canUndo)
    }

    private func makePaper(zoom: Double = 1) -> Paper {
        Paper(size: CGSize(width: 600, height: 450), center: .zero, zoom: zoom)
    }

    private func offset(_ point: CGPoint, x: CGFloat, y: CGFloat) -> CGPoint {
        CGPoint(x: point.x + x, y: point.y + y)
    }

    @MainActor private func sketchWithEntities(_ count: Int, in document: SceneDocument) async throws -> SketchDraft {
        try await waitForObservation("the sketch solve publishes \(count) entities", timeout: .seconds(5)) {
            guard !document.isSolvingSketchDraft, let sketch = document.sketch?.draft, sketch.entities.count == count else { return nil }
            return sketch
        }
    }
}

extension SketchDrawingInferenceTests {
    func testDefinePreservesIndependentDimensionsAndDoesNotLockCurves() throws {
        var source = try SketchDraft.rectangle(.init(-5, -3), .init(7, 8), dimensioned: false)
        source.constraints = []
        let plan = try SketchSolver().definition(source)
        XCTAssertEqual(plan.degreesOfFreedom, 16)
        XCTAssertEqual(plan.additions.filter { $0.kind == .coincident }.count, 4)
        XCTAssertEqual(plan.additions.filter { $0.kind == .length }.count, 2)
        XCTAssertFalse(plan.additions.contains { [.fixPoint, .lockCurve].contains($0.kind) })
        source.constraints = plan.additions
        let result = try solveConstrained(roundTripDraft(source))
        XCTAssertEqual(result.sketch, source)
        XCTAssertTrue(try SketchSolver().definition(source).additions.isEmpty)
        let i = try XCTUnwrap(source.constraints.firstIndex { $0.kind == .length })
        source.constraints[i].value = .scalar(16)
        let changed = try solveConstrained(source)
        XCTAssertNotEqual(changed.sketch.entities, source.entities)
    }

    func testDefineAcceptsRectanglesWhoseCoordinatesRoundDuringRescaling() throws {
        let solver = SketchSolver()
        for index in 0..<60 {
            let low = Point2(Double((index * 37) % 400 + 3) / 10, Double((index * 91) % 700 + 1) / 10)
            let high = low + Point2(Double((index * 53) % 600 + 11) / 10, Double((index * 29) % 500 + 17) / 10)
            var source = try SketchDraft.rectangle(low, high, dimensioned: false)
            source.constraints = []
            let plan = try solver.definition(source)
            XCTAssertEqual(plan.degreesOfFreedom, 16)
            source.constraints = plan.additions
            XCTAssertEqual(try solver.solve(source).status, .fullyConstrained, "\(low) to \(high)")
        }
    }

    func testDefineSplineJoinAndRoundHandles() throws {
        let line = SketchEntity(.line(.init(-6, 0), .zero))
        let spline = SketchEntity(.spline(start: .zero, control1: .init(3, 0), control2: .init(7, 5), end: .init(7, 9)))
        let ring = SketchEntity(.circle(center: .init(10, 9), radius: 1.5))
        let arc = SketchEntity(.arc(center: .init(10, 9), radius: 3, startAngle: 0, sweep: .pi / 2))
        var source = SketchDraft(entities: [line, spline, ring, arc])
        let solver = SketchSolver(), dims = try solver.definition(source, inferRelations: false)
        XCTAssertTrue(dims.additions.allSatisfy(\.kind.hasScalar))
        XCTAssertEqual(dims.movable.first { $0.reference == .init(spline.id, .control1) }?.axes, ["x", "y"])
        XCTAssertEqual(dims.movable.first { $0.reference == ring.wholeReference }?.axes, ["radius"])
        let plan = try solver.definition(source)
        for kind in [SketchConstraint.Kind.tangentAtJoin, .verticalAlignment, .concentric] {
            XCTAssertTrue(plan.additions.contains { $0.kind == kind }, "\(kind)")
        }
        source.constraints = plan.additions
        XCTAssertEqual(try solveConstrained(roundTripDraft(source)).sketch, source)
    }

    func testConflictExcludesUnrelatedAndDependentButUnnecessaryConstraints() throws {
        var draft = try SketchDraft.rectangle(.zero, .init(60, 40), dimensioned: true)
        let parallel = SketchConstraint(.parallel, [draft.entities[0].wholeReference, draft.entities[2].wholeReference])
        let solver = SketchSolver()
        XCTAssertTrue(try solver.conflict(in: draft).isEmpty)
        draft.constraints.append(parallel)
        let core = try solver.conflict(in: draft)
        XCTAssertEqual(core.map(\.kind), [.horizontal, .horizontal, .parallel])
        XCTAssertEqual(core.last?.id, parallel.id)
        for item in core {
            let trial = SketchDraft(entities: draft.entities, constraints: core.filter { $0.id != item.id })
            XCTAssertTrue(try solver.solve(trial).status.accepted)
        }
    }

    @MainActor func testDefineFirstPlateAsOneReversibleEdit() async throws {
        let (document, _) = try await openExampleDocument("01 First Plate")
        defer { document.cancelOperations() }
        document.editFeature(try XCTUnwrap(document.part.package.manifest.features.first?.id))
        let original = try XCTUnwrap(document.sketch?.draft)
        document.editSketch { $0.constraints.removeAll { $0.kind == .length } }
        await document.waitUntilSketchSolved()
        let draft = try XCTUnwrap(document.sketch?.draft)
        let plan = try SketchSolver().definition(draft)
        XCTAssertEqual(plan.degreesOfFreedom, 2)
        XCTAssertEqual(plan.additions.map(\.value), [.scalar(60), .scalar(40)])
        XCTAssertEqual(plan.movable.first { $0.reference == SketchRef(draft.entities[0].id, .end) }?.axes, ["x"])
        if let path = ProcessInfo.processInfo.environment["MACCAD_SKETCH_SCREENSHOT"] {
            let panel = SketchDefinitionSheet(source: draft, unit: .mm) { _, _ in }
            let view = NSHostingView(rootView: panel)
            let window = hostView(view, size: view.fittingSize, styleMask: [.borderless], hidden: true)
            defer { window.contentView = nil; window.close() }
            try await Task.sleep(for: .milliseconds(400))
            try view.capturePNGData().write(to: URL(fileURLWithPath: path))
        }
        document.editSketch { $0.constraints += plan.additions }
        await document.waitUntilSketchSolved()
        XCTAssertEqual(document.sketch?.degreesOfFreedom, 0)
        XCTAssertEqual(document.sketch?.draft.entities, original.entities)
        document.undo()
        await document.waitUntilSketchSolved()
        XCTAssertEqual(document.sketch?.draft, draft)
    }
}
