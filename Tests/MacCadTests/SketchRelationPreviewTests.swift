import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class SketchRelationPreviewTests: XCTestCase {
    @MainActor func testParallelPreviewsNativeVolumeAndPreservesIntentThroughUndoAndReopen() async throws {
        let fixture = try await makeSkewedPlate(geometry: geometry)
        let document = try await openDocument(copyOf: fixture.history.current.package)
        defer { document.cancelOperations() }
        document.editFeature(fixture.sketch.id)
        let baseline = document.part.package.manifest, before = try XCTUnwrap(document.sketch)
        let original = try document.firstBody()
        XCTAssertEqual(original.scene.properties.volume, 2_628, accuracy: 1e-6)
        XCTAssertEqual(before.degreesOfFreedom, 1)
        document.sketchTools.replaceSelection(fixture.parallelSides)
        XCTAssertEqual(Set(document.sketchRelationChoices), [.horizontal, .vertical, .parallel, .perpendicular])

        document.beginSketchRelation(.parallel)
        XCTAssertTrue(document.sketchPreviewIsQueued)
        XCTAssertFalse(document.canApplySketchRelation)
        let ready = try await waitForRelation(in: document)
        let relation = try XCTUnwrap(document.sketchRelation?.constraints.first)
        XCTAssertEqual(relation.kind, .parallel)
        XCTAssertEqual(Set(relation.refs), Set(fixture.parallelSides))
        XCTAssertEqual(ready.session.draft.constraints, before.draft.constraints + [relation])
        XCTAssertEqual(ready.session.draft.entities.map(\.id), before.draft.entities.map(\.id))
        XCTAssertEqual(ready.session.dimensionFormulas, before.dimensionFormulas)
        XCTAssertEqual(ready.session.dimensionFormulas[.scalar(fixture.width.id)]?.text, "upper_width")
        XCTAssertEqual(ready.session.degreesOfFreedom, 0)
        XCTAssertEqual(try XCTUnwrap(ready.session.draft.point(fixture.movingCorner)).y, 14, accuracy: 1e-5)
        XCTAssertEqual(ready.rebuiltBodyCount, 1)
        let body = try XCTUnwrap(ready.rebuiltBodies?.first)
        XCTAssertEqual(body.version, original.version)
        XCTAssertEqual(body.scene.properties.solidCount, 1)
        XCTAssertEqual(body.scene.properties.volume, 2_268, accuracy: 1e-4)
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertEqual(document.sketch?.draft, before.draft)
        XCTAssertEqual(try document.firstBody().scene.properties.volume, 2_628, accuracy: 1e-6)
        XCTAssertFalse(document.canUndo)

        let camera = document.camera
        document.toggleSketchSolidPreview()
        XCTAssertTrue(document.isShowingSketchSolidPreview)
        XCTAssertTrue(document.sketchSolidPreviewIsCurrent)
        XCTAssertEqual(document.visibleGeometry.first?.version, original.version)
        XCTAssertEqual(try XCTUnwrap(document.visibleGeometry.first).scene.properties.volume, 2_268, accuracy: 1e-4)
        document.cancelCommand()
        XCTAssertFalse(document.isShowingSketchSolidPreview)
        XCTAssertEqual(document.camera, camera)
        document.cancelCommand()
        XCTAssertNil(document.sketchRelation)
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertEqual(document.sketch?.draft, before.draft)
        XCTAssertFalse(document.canUndo)

        document.sketchTools.replaceSelection(fixture.parallelSides)
        document.beginSketchRelation(.parallel)
        let proposed = try await waitForRelation(in: document)
        document.applySketchRelation()
        XCTAssertNil(document.sketchRelation)
        XCTAssertEqual(document.sketch?.draft, proposed.session.draft)
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertTrue(document.canUndo)
        document.undo()
        XCTAssertEqual(document.sketch?.draft, before.draft)
        XCTAssertFalse(document.canUndo)
        document.redo()
        XCTAssertEqual(document.sketch?.draft, proposed.session.draft)

        await document.finishSketchAndWait()
        XCTAssertNil(document.sketch)
        XCTAssertNil(document.error)
        XCTAssertEqual(document.part.package.manifest.revision, baseline.revision + 1)
        XCTAssertEqual(document.part.states[fixture.extrusion.id], .valid)
        XCTAssertEqual(try document.firstBody().version, original.version)
        XCTAssertEqual(try document.firstBody().scene.properties.volume, 2_268, accuracy: 1e-4)
        let committed = try XCTUnwrap(document.part.package.manifest.features.first { $0.id == fixture.sketch.id })
        XCTAssertEqual(committed.expressions, baseline.features.first { $0.id == fixture.sketch.id }?.expressions)
        document.undo()
        XCTAssertEqual(try document.firstBody().scene.properties.volume, 2_628, accuracy: 1e-6)
        document.redo()
        XCTAssertEqual(try document.firstBody().scene.properties.volume, 2_268, accuracy: 1e-4)
        let reopened = try await saveAndReopenDocument(document, named: "Parallel Plate.maccad").document
        defer { reopened.cancelOperations() }
        XCTAssertEqual(try reopened.firstBody().version, original.version)
        XCTAssertEqual(try reopened.firstBody().scene.properties.volume, 2_268, accuracy: 1e-4)
        let reopenedDraft = try XCTUnwrap(reopened.part.sketches[fixture.sketch.id]?.solution.sketch)
        XCTAssertEqual(reopenedDraft.entities.map(\.id), before.draft.entities.map(\.id))
        XCTAssertEqual(reopenedDraft.constraints, proposed.session.draft.constraints)
    }

    @MainActor func testRestoringSelectionDoesNotReviveInFlightProof() async throws {
        let gate = QualificationGate(resources: testResources, holdTimeout: .seconds(10))
        let fixture = try await makeSkewedPlate(geometry: gate.geometry)
        let document = try await openDocument(copyOf: fixture.history.current.package, geometry: gate.geometry)
        defer { gate.signal(); document.cancelOperations() }
        document.editFeature(fixture.sketch.id)
        let before = try XCTUnwrap(document.sketch?.draft), baseline = document.part.package.manifest
        document.sketchTools.replaceSelection(fixture.parallelSides)
        gate.arm()
        document.beginSketchRelation(.parallel)
        _ = try await waitForObservation("the relation reaches native extrusion evaluation", timeout: .seconds(5)) {
            gate.isEntered ? true : nil
        }
        document.sketchTools.replaceSelection([fixture.parallelSides[0]])
        document.sketchTools.replaceSelection(fixture.parallelSides)
        XCTAssertFalse(document.sketchRelationIsCurrent)
        XCTAssertFalse(document.canApplySketchRelation)
        document.applySketchRelation()
        gate.signal()
        await document.waitUntilIdle()
        XCTAssertNil(document.sketchRelation?.preview)
        XCTAssertFalse(document.canApplySketchRelation)
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertEqual(document.sketch?.draft, before)
        document.cancelSketchRelation()
        document.beginSketchRelation(.parallel)
        _ = try await waitForRelation(in: document)
        XCTAssertTrue(document.canApplySketchRelation)
        document.cancelSketchRelation()
        XCTAssertEqual(document.sketch?.draft, before)
        XCTAssertFalse(document.canUndo)
    }

    @MainActor func testDownstreamHoleFailureWithholdsRelationApply() async throws {
        let fixture = try await makeSkewedPlate(geometry: geometry)
        let stock = try bodyFor(fixture.extrusion.id, in: fixture.history)
        let support = try await stock.topFace(at: 6, geometry: geometry)
        let offset = SIMD3<Double>(20, 15.5, 6) - support.frame.origin
        let center = Point2(simd_dot(offset, support.frame.xDirection), simd_dot(offset, support.frame.yDirection))
        let hole = try HoleParameters(frame: support.frame, center: center, diameter: 2, depth: .throughAll)
        let cut = try await add(.hole(hole), inputs: [.target(stock.version), .face(stock.version, support.key)],
                                name: "Upper Hole", to: fixture.history)
        let document = try await openDocument(copyOf: fixture.history.current.package)
        defer { document.cancelOperations() }
        document.editFeature(fixture.sketch.id)
        let before = try XCTUnwrap(document.sketch?.draft), baseline = document.part.package.manifest
        document.sketchTools.replaceSelection(fixture.parallelSides)
        document.beginSketchRelation(.parallel)
        let error = try await waitForObservation("the relation reports the downstream bore", timeout: .seconds(5)) {
            document.error
        }
        XCTAssertTrue(error.contains(cut.name), error)
        XCTAssertNil(document.sketchRelation?.preview)
        XCTAssertFalse(document.canApplySketchRelation)
        document.applySketchRelation()
        document.cancelSketchRelation()
        XCTAssertEqual(document.sketch?.draft, before)
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertEqual(document.part.states[cut.id], .valid)
        XCTAssertEqual(try document.firstBody().scene.properties.volume, 2_628 - 6 * .pi, accuracy: 1e-6)
        XCTAssertFalse(document.canUndo)
    }

    @MainActor func testBatchHorizontalKeepsOneSketchUndoAndProducesNoSolid() async throws {
        let lines = [
            SketchEntity(.line(.zero, Point2(30, 6)), construction: true),
            SketchEntity(.line(Point2(3, 14), Point2(24, 18)), construction: true),
            SketchEntity(.line(Point2(4, 30), Point2(24, 37)), construction: true)
        ]
        let circle = SketchEntity(.circle(center: Point2(40, 15), radius: 4))
        let document = try makeDocument()
        defer { document.cancelOperations() }
        let authored = SketchDraft(entities: lines + [circle])
        document.showSketch(draft: authored)
        let baseline = document.part.package.manifest
        document.sketchTools.replaceSelection([SketchRef(lines[0].id, .start), SketchRef(lines[1].id, .end)])
        XCTAssertEqual(document.sketchRelationChoices, [.coincident])
        document.sketchTools.replaceSelection([lines[0].wholeReference, circle.wholeReference])
        XCTAssertEqual(document.sketchRelationChoices, [.tangent])
        document.sketchTools.replaceSelection(lines.map(\.wholeReference) + [circle.wholeReference])
        XCTAssertTrue(document.sketchRelationChoices.isEmpty)
        document.sketchTools.replaceSelection(lines.map(\.wholeReference))
        XCTAssertEqual(Set(document.sketchRelationChoices), [.horizontal, .vertical])
        document.beginSketchRelation(.horizontal)
        let preview = try await waitForRelation(in: document)
        XCTAssertEqual(preview.rebuiltBodyCount, 0)
        XCTAssertFalse(document.canShowSketchSolidPreview)
        XCTAssertEqual(document.sketchRelation?.constraints.map(\.kind), Array(repeating: .horizontal, count: lines.count))
        for line in lines {
            let start = try XCTUnwrap(preview.session.draft.point(.init(line.id, .start)))
            let end = try XCTUnwrap(preview.session.draft.point(.init(line.id, .end)))
            XCTAssertEqual(start.y, end.y, accuracy: 1e-5)
        }
        XCTAssertEqual(document.sketch?.draft, authored)
        document.applySketchRelation()
        XCTAssertEqual(document.sketch?.draft, preview.session.draft)
        XCTAssertEqual(document.part.package.manifest, baseline)
        document.undo()
        XCTAssertEqual(document.sketch?.draft, authored)
        XCTAssertFalse(document.canUndo)
        document.redo()
        XCTAssertEqual(document.sketch?.draft, preview.session.draft)
    }

    @MainActor func testTangentPreviewsAnalyticContactAndConflictingRelationCannotApply() async throws {
        let line = SketchEntity(.line(.zero, Point2(30, 0)), construction: true)
        let circle = SketchEntity(.circle(center: Point2(10, 7), radius: 4))
        let center = SketchRef(circle.id, .center)
        let fixedLine: [SketchConstraint] = [
            .init(.fixPoint, [.init(line.id, .start)], .point(.zero)),
            .init(.fixPoint, [.init(line.id, .end)], .point(Point2(30, 0))),
            .init(.radius, [circle.wholeReference], .scalar(4))
        ]
        let document = try makeDocument()
        defer { document.cancelOperations() }
        let free = SketchDraft(entities: [line, circle], constraints: fixedLine + [
            .init(.horizontalDistance, [.origin, center], .scalar(10))
        ])
        document.showSketch(draft: free)
        document.sketchTools.replaceSelection([line.wholeReference, circle.wholeReference])
        XCTAssertEqual(document.sketchRelationChoices, [.tangent])
        document.beginSketchRelation(.tangent)
        let tangent = try await waitForRelation(in: document)
        let previewCenter = try XCTUnwrap(tangent.session.draft.point(center))
        XCTAssertEqual(previewCenter.x, 10, accuracy: 1e-5)
        XCTAssertEqual(previewCenter.y, 4, accuracy: 1e-5)
        XCTAssertEqual(tangent.rebuiltBodyCount, 0)
        document.cancelSketchRelation()
        XCTAssertEqual(document.sketch?.draft, free)

        let fixed = SketchDraft(entities: [line, circle], constraints: fixedLine + [
            .init(.fixPoint, [center], .point(Point2(10, 7)))
        ])
        document.showSketch(draft: fixed)
        let baseline = document.part.package.manifest
        document.sketchTools.replaceSelection([line.wholeReference, circle.wholeReference])
        document.beginSketchRelation(.tangent)
        _ = try await waitForObservation("a locked circle cannot reach tangent contact", timeout: .seconds(5)) {
            document.error
        }
        XCTAssertFalse(document.canApplySketchRelation)
        XCTAssertNil(document.sketchRelation?.preview)
        document.cancelSketchRelation()
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertEqual(document.sketch?.draft, fixed)
        XCTAssertFalse(document.canUndo)
    }

    @MainActor func testTangentCannotMakePreviouslyClosedRegionsAmbiguous() async throws {
        let first = SketchEntity(.circle(center: .zero, radius: 4))
        let second = SketchEntity(.circle(center: Point2(12, 0), radius: 3))
        let draft = SketchDraft(entities: [first, second], constraints: [
            .init(.fixPoint, [.init(first.id, .center)], .point(.zero)),
            .init(.radius, [first.wholeReference], .scalar(4)),
            .init(.radius, [second.wholeReference], .scalar(3))
        ])
        XCTAssertEqual(try SketchRegions.find(in: draft).count, 2)
        let document = try makeDocument()
        defer { document.cancelOperations() }
        document.showSketch(draft: draft)
        document.sketchTools.replaceSelection([first.wholeReference, second.wholeReference])
        document.beginSketchRelation(.tangent)
        let diagnostic = try await waitForObservation("tangency would make closed regions ambiguous", timeout: .seconds(5)) {
            document.error
        }
        XCTAssertTrue(diagnostic.contains("existing closed region"), diagnostic)
        XCTAssertTrue(diagnostic.contains("touch tangentially"), diagnostic)
        XCTAssertFalse(document.canApplySketchRelation)
        document.cancelCommand()
        XCTAssertEqual(document.sketch?.draft, draft)
        XCTAssertFalse(document.canUndo)
    }

    private struct PlateFixture {
        let history: PartHistory
        let sketch: Feature
        let extrusion: Feature
        let width: SketchConstraint
        let parallelSides: [SketchRef]
        let movingCorner: SketchRef
    }

    @MainActor private func makeSkewedPlate(geometry: GeometryService) async throws -> PlateFixture {
        let history = makeHistory(geometry: geometry)
        let name = "upper_width", formula = try ParameterFormula(name, unit: .mm)
        try await setParameters([.init(name: name, kind: .length, formula: try .init("24 mm", unit: .mm))], in: history)
        let points = [Point2.zero, Point2(30, 0), Point2(24, 18), Point2(0, 14)]
        var draft = SketchDraft.polygon(points)
        let starts = draft.entities.map { SketchRef($0.id, .start) }
        let width = SketchConstraint(.horizontalDistance, [starts[0], starts[2]], .scalar(24))
        let joints = draft.entities.indices.map { index in
            SketchConstraint(.coincident, [.init(draft.entities[index].id, .end), starts[(index + 1) % starts.count]])
        }
        let anchors = [0, 1, 3].map { SketchConstraint(.fixPoint, [starts[$0]], .point(points[$0])) }
        draft.constraints = joints + anchors + [width]
        let sketch = try await add(Feature.sketch(draft, name: "Skewed Plate Profile", expressions: [
            .init(field: .sketchDimension(.scalar(width.id)), formula: formula)
        ]), to: history)
        let extrusion = try await add(Feature.extrude(sketch.id, distance: 6), to: history)
        return PlateFixture(history: history, sketch: sketch, extrusion: extrusion, width: width,
                            parallelSides: [draft.entities[0].wholeReference, draft.entities[2].wholeReference],
                            movingCorner: starts[2])
    }

    @MainActor private func waitForRelation(in document: SceneDocument) async throws -> SketchGeometryPreview {
        try await waitForObservation("the sketch relation preview is ready for Apply", timeout: .seconds(5)) {
            document.canApplySketchRelation ? document.sketchRelation?.preview : nil
        }
    }
}
