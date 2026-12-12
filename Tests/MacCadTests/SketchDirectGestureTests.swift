import AppKit
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class SketchDirectGestureTests: XCTestCase {
    @MainActor func testTranslateFromConstructionTJunctionMovesMixedProfileRigidly() async throws {
        let history = makeHistory()
        try await setParameters([.init(name: "end_radius", kind: .length, formula: try .init("10 mm", unit: .mm))], in: history)
        let bottom = SketchEntity(.line(Point2(10, 10), Point2(40, 10)))
        let end = SketchEntity(.arc(center: Point2(40, 20), radius: 10, startAngle: -.pi / 2, sweep: .pi))
        let top = SketchEntity(.line(Point2(40, 30), Point2(10, 30)))
        let left = SketchEntity(.line(Point2(10, 30), Point2(10, 10)))
        let guide = SketchEntity(.line(Point2(23, 30), Point2(23, 38)), construction: true)
        let stationary = SketchEntity(.circle(center: Point2(76, 60), radius: 4), construction: true)
        let fixedCenter = SketchRef(stationary.id, .center)
        let radius = SketchConstraint(.radius, [end.wholeReference], .scalar(10))
        let contour = [bottom, end, top, left]
        let joins = contour.indices.map { index in
            SketchConstraint(.coincident, [.init(contour[index].id, .end), .init(contour[(index + 1) % contour.count].id, .start)])
        }
        let draft = SketchDraft(entities: contour + [guide, stationary], constraints: joins + [
            radius, .init(.horizontal, [bottom.wholeReference]), .init(.horizontal, [top.wholeReference]),
            .init(.vertical, [left.wholeReference]), .init(.vertical, [guide.wholeReference]),
            .init(.fixPoint, [fixedCenter], .point(Point2(76, 60)))
        ])
        let sketch = try await add(Feature.sketch(draft, name: "Rounded End Plate", expressions: [
            .init(field: .sketchDimension(.scalar(radius.id)), formula: try .init("end_radius", unit: .mm))
        ]), to: history)
        let extrusion = try await add(Feature.extrude(sketch.id, distance: 6), to: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        document.editFeature(sketch.id)
        document.sketchTools.choose(.translate)
        let before = try XCTUnwrap(document.sketch)
        let baseline = document.part.package.manifest
        let original = try document.firstBody()
        let volume = 6 * (600 + 50 * Double.pi)
        assertSolid(original.scene.properties, volume: volume, min: SIMD3(10, 10, 0), max: SIMD3(50, 30, 6))
        XCTAssertThrowsError(try document.beginSketchDirectGesture(.translate, at: fixedCenter)) {
            XCTAssertTrue($0.localizedDescription.contains("fixed"))
        }

        let anchor = SketchRef(guide.id, .end)
        let originalAnchor = try XCTUnwrap(before.draft.point(anchor))
        let paper = Paper(size: CGSize(width: 920, height: 660), center: Point2(45, 35), zoom: 1)
        let center = paper.screen(originalAnchor)
        let pointer = CGPoint(x: center.x + 2, y: center.y + 1)
        let handles = before.draft.entities.flatMap(\.pointHandles)
        let selected = try XCTUnwrap(paper.directPointDrag(at: pointer, handles: handles, preferred: nil))
        XCTAssertEqual(selected.reference, anchor)
        let gesture = try XCTUnwrap(document.beginSketchDirectGesture(.translate, at: selected.reference))
        XCTAssertEqual(gesture.plan.entityIDs, Set((contour + [guide]).map(\.id)))
        var drag = SketchDirectDrag(gesture: gesture, grabOffset: selected.grabOffset)
        drag.update(at: paper.screen(originalAnchor + Point2(7, -4) - selected.grabOffset), in: paper,
                    stationary: [stationary], snapToGrid: false, bypassSnaps: true)
        let offset = Point2(15, -8)
        drag.update(at: paper.screen(originalAnchor + offset - selected.grabOffset), in: paper,
                    stationary: [stationary], snapToGrid: false, bypassSnaps: true)
        let target = try XCTUnwrap(drag.target)
        let preview = try XCTUnwrap(drag.edit)
        assertXY(target, 38, 30)
        assertXY(try XCTUnwrap(preview.draft.point(.init(guide.id, .start))), 38, 22)
        assertXY(try XCTUnwrap(preview.draft.point(.init(end.id, .center))), 55, 12)
        assertXY(try XCTUnwrap(preview.draft.point(fixedCenter)), 76, 60)
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertEqual(document.sketch?.draft, before.draft)
        XCTAssertFalse(document.canUndo)

        document.finishSketchDirectGesture(gesture, to: target)
        await document.waitUntilIdle()
        XCTAssertNil(document.error)
        let moved = try XCTUnwrap(document.sketch)
        try preview.validate(after: moved.draft)
        XCTAssertEqual(moved.draft.entities.map(\.id), before.draft.entities.map(\.id))
        XCTAssertEqual(moved.draft.constraints, before.draft.constraints)
        XCTAssertEqual(moved.dimensionFormulas, before.dimensionFormulas)
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertTrue(document.canUndo)
        document.undo()
        XCTAssertEqual(document.sketch?.draft, before.draft)
        XCTAssertFalse(document.canUndo)
        document.redo()
        XCTAssertEqual(document.sketch?.draft, moved.draft)

        await document.finishSketchAndWait()
        XCTAssertNil(document.sketch)
        XCTAssertNil(document.error)
        XCTAssertEqual(document.part.states[extrusion.id], .valid)
        let rebuilt = try document.firstBody()
        XCTAssertEqual(rebuilt.version, original.version)
        assertSolid(rebuilt.scene.properties, volume: volume, min: SIMD3(25, 2, 0), max: SIMD3(65, 22, 6))
        let reopened = try await saveAndReopenDocument(document, named: "Translated Rounded Plate.maccad").document
        defer { reopened.cancelOperations() }
        XCTAssertEqual(try reopened.firstBody().version, original.version)
        assertSolid(try reopened.firstBody().scene.properties, volume: volume, min: SIMD3(25, 2, 0), max: SIMD3(65, 22, 6))
        let replay = try XCTUnwrap(reopened.part.sketches[sketch.id]?.solution.sketch)
        try preview.validate(after: replay)
        XCTAssertEqual(reopened.part.package.manifest.features.first { $0.id == sketch.id }?.expressions,
                       baseline.features.first { $0.id == sketch.id }?.expressions)
    }

    @MainActor func testDeformXZPlateRetainsNamedWidthAndRejectsLockedAxisCollapseAndStaleRelease() async throws {
        let fixture = try await makeOrthogonalPlate(plane: .xz)
        let document = try await openDocument(copyOf: fixture.history.current.package)
        defer { document.cancelOperations() }
        document.editFeature(fixture.sketch.id)
        document.sketchTools.choose(.deform)
        let baseline = document.part.package.manifest
        let before = try XCTUnwrap(document.sketch)
        let original = try document.firstBody()
        assertSolid(original.scene.properties, volume: 6_000, min: SIMD3(0, -6, 0), max: SIMD3(40, 0, 25))
        let gesture = try XCTUnwrap(document.beginSketchDirectGesture(.deform, at: fixture.upperRight))
        XCTAssertTrue(gesture.plan.lockedX)
        XCTAssertFalse(gesture.plan.lockedY)

        document.finishSketchDirectGesture(gesture, to: Point2(41, 35))
        await document.waitUntilIdle()
        XCTAssertTrue(document.error?.contains("X movement is fixed") == true)
        XCTAssertEqual(document.sketch?.draft, before.draft)
        XCTAssertFalse(document.canUndo)
        document.finishSketchDirectGesture(gesture, to: Point2(40, 0))
        await document.waitUntilIdle()
        XCTAssertTrue(document.error?.contains("collapse") == true)
        XCTAssertEqual(document.sketch?.draft, before.draft)
        XCTAssertFalse(document.canUndo)

        document.cancelCommand()
        document.sketchTools.choose(.deform)
        XCTAssertFalse(document.sketchDirectGestureIsCurrent(gesture))
        document.finishSketchDirectGesture(gesture, to: Point2(40, 35))
        await document.waitUntilIdle()
        XCTAssertEqual(document.sketch?.draft, before.draft)
        XCTAssertFalse(document.canUndo)

        let fresh = try XCTUnwrap(document.beginSketchDirectGesture(.deform, at: fixture.upperRight))
        let paper = Paper(size: CGSize(width: 840, height: 600), center: Point2(20, 17.5), zoom: 1)
        let nominal = paper.screen(Point2(40, 35))
        let slightlyOffAxis = CGPoint(x: nominal.x + 2, y: nominal.y)
        var drag = SketchDirectDrag(gesture: fresh, grabOffset: .zero)
        drag.update(at: slightlyOffAxis, in: paper, stationary: [], snapToGrid: false, bypassSnaps: true)
        XCTAssertTrue(drag.diagnostic?.contains("X movement is fixed") == true)
        XCTAssertNil(drag.target)
        drag.update(at: slightlyOffAxis, in: paper, stationary: [], snapToGrid: false, bypassSnaps: false)
        let target = try XCTUnwrap(drag.target)
        let preview = try XCTUnwrap(drag.edit)
        assertXY(target, 40, 35)
        assertXY(try XCTUnwrap(preview.draft.point(fixture.upperLeft)), 0, 35)
        assertXY(try XCTUnwrap(preview.draft.point(fixture.lowerLeft)), 0, 0)
        XCTAssertEqual(document.part.package.manifest, baseline)
        document.finishSketchDirectGesture(fresh, to: target)
        await document.waitUntilIdle()
        XCTAssertNil(document.error)
        let deformed = try XCTUnwrap(document.sketch)
        try preview.validate(after: deformed.draft)
        XCTAssertEqual(deformed.draft.constraints, before.draft.constraints)
        XCTAssertEqual(deformed.draft.entities.map(\.id), before.draft.entities.map(\.id))
        XCTAssertEqual(deformed.dimensionFormulas[.scalar(fixture.width.id)]?.text, "plate_width")
        XCTAssertTrue(document.canUndo)
        document.undo()
        XCTAssertEqual(document.sketch?.draft, before.draft)
        XCTAssertFalse(document.canUndo)
        document.redo()
        XCTAssertEqual(document.sketch?.draft, deformed.draft)
        await document.finishSketchAndWait()
        XCTAssertNil(document.error)
        XCTAssertEqual(document.part.states[fixture.extrusion.id], .valid)
        assertSolid(try document.firstBody().scene.properties, volume: 8_400, min: SIMD3(0, -6, 0), max: SIMD3(40, 0, 35))
        document.undo()
        assertSolid(try document.firstBody().scene.properties, volume: 6_000, min: SIMD3(0, -6, 0), max: SIMD3(40, 0, 25))
        document.redo()
        let reopened = try await saveAndReopenDocument(document, named: "Deformed XZ Plate.maccad").document
        defer { reopened.cancelOperations() }
        let body = try reopened.firstBody()
        XCTAssertEqual(body.version, original.version)
        assertSolid(body.scene.properties, volume: 8_400, min: SIMD3(0, -6, 0), max: SIMD3(40, 0, 35))
        XCTAssertEqual(reopened.part.package.manifest.features.first { $0.id == fixture.sketch.id }?.expressions,
                       baseline.features.first { $0.id == fixture.sketch.id }?.expressions)
        let replay = try XCTUnwrap(reopened.part.sketches[fixture.sketch.id]?.solution.sketch)
        XCTAssertEqual(replay.entities.map(\.id), before.draft.entities.map(\.id))
        XCTAssertEqual(replay.constraints, before.draft.constraints)
        let stl = try temporaryFolder().appendingPathComponent("Deformed XZ Plate.stl")
        try await geometry.writeSTL([.init(solid: body.scene.solid, name: "Plate")], to: stl)
        XCTAssertEqual(try BinarySTL(contentsOf: stl).signedVolume, 8_400, accuracy: 1e-4)

        var wider = reopened.part.package.manifest
        wider.setParameters([.init(name: "plate_width", kind: .length, formula: try .init("50 mm", unit: .mm))])
        reopened.beginParameterEditing()
        await reopened.previewParametersAndWait(wider)
        XCTAssertTrue(reopened.canApplyParameterPreview(wider), reopened.error ?? "")
        reopened.applyParameterPreview(wider)
        let widened = try reopened.firstBody()
        XCTAssertEqual(widened.version, original.version)
        assertSolid(widened.scene.properties, volume: 10_500, min: SIMD3(0, -6, 0), max: SIMD3(50, 0, 35))
    }

    @MainActor func testCancellationDuringDownstreamRebuildDoesNotAcceptDeformation() async throws {
        let gate = QualificationGate(resources: testResources, holdTimeout: .seconds(10))
        let fixture = try await makeOrthogonalPlate(plane: .yz, geometry: gate.geometry)
        let document = try await openDocument(copyOf: fixture.history.current.package, geometry: gate.geometry)
        defer { gate.signal(); document.cancelOperations() }
        document.editFeature(fixture.sketch.id)
        document.sketchTools.choose(.deform)
        let before = try XCTUnwrap(document.sketch?.draft), baseline = document.part.package.manifest
        let gesture = try XCTUnwrap(document.beginSketchDirectGesture(.deform, at: fixture.upperRight))
        gate.arm()
        document.finishSketchDirectGesture(gesture, to: Point2(40, 35))
        _ = try await waitForObservation("the deformation reaches native extrusion evaluation", timeout: .seconds(5)) {
            gate.isEntered ? true : nil
        }
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertEqual(document.sketch?.draft, before)
        XCTAssertFalse(document.canUndo)
        document.cancelCommand()
        gate.signal()
        await document.waitUntilIdle()
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertEqual(document.sketch?.draft, before)
        XCTAssertFalse(document.canUndo)

        document.sketchTools.choose(.deform)
        let fresh = try XCTUnwrap(document.beginSketchDirectGesture(.deform, at: fixture.upperRight))
        document.finishSketchDirectGesture(fresh, to: Point2(40, 35))
        await document.waitUntilIdle()
        XCTAssertNil(document.error)
        await document.finishSketchAndWait()
        XCTAssertNil(document.error)
        assertSolid(try document.firstBody().scene.properties, volume: 8_400, min: .zero, max: SIMD3(6, 40, 35))
    }

    @MainActor func testTranslateCannotLeaveDownstreamHoleOutsideStock() async throws {
        let history = makeHistory()
        let draft = try SketchDraft.rectangle(Point2(10, 10), Point2(50, 35))
        let sketch = try await add(Feature.sketch(draft), to: history)
        let extrusion = try await add(Feature.extrude(sketch.id, distance: 6), to: history)
        let stock = try bodyFor(extrusion.id, in: history)
        let entry = try await stock.topFace(at: 6, geometry: geometry)
        let offset = SIMD3<Double>(20, 20, 6) - entry.frame.origin
        let center = Point2(simd_dot(offset, entry.frame.xDirection), simd_dot(offset, entry.frame.yDirection))
        let hole = try HoleParameters(frame: entry.frame, center: center, diameter: 4, depth: .throughAll)
        let drilled = try await add(.hole(hole), inputs: [.target(stock.version), .face(stock.version, entry.key)],
                                    name: "Fixed Workholding Bore", to: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        document.editFeature(sketch.id)
        document.sketchTools.choose(.translate)
        let before = try XCTUnwrap(document.sketch?.draft), baseline = document.part.package.manifest
        let original = try document.firstBody()
        let anchor = try XCTUnwrap(before.entities.first).id
        let gesture = try XCTUnwrap(document.beginSketchDirectGesture(.translate, at: .init(anchor, .start)))
        let target = Point2(100, 10)
        XCTAssertNotNil(try gesture.plan.edit(to: target))
        document.finishSketchDirectGesture(gesture, to: target)
        await document.waitUntilIdle()
        XCTAssertTrue(document.error?.contains(drilled.name) == true, document.error ?? "")
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertEqual(document.sketch?.draft, before)
        XCTAssertFalse(document.canUndo)
        XCTAssertEqual(document.part.states[drilled.id], .valid)
        XCTAssertEqual(try document.firstBody().version, original.version)
        assertSolid(try document.firstBody().scene.properties, volume: 6_000 - 24 * .pi)
    }

    private struct OrthogonalPlate {
        let history: PartHistory
        let sketch: Feature
        let extrusion: Feature
        let width: SketchConstraint
        let upperRight: SketchRef
        let upperLeft: SketchRef
        let lowerLeft: SketchRef
    }

    @MainActor private func makeOrthogonalPlate(plane: DatumPlane, geometry: GeometryService? = nil) async throws -> OrthogonalPlate {
        let history = makeHistory(geometry: geometry)
        try await setParameters([.init(name: "plate_width", kind: .length, formula: try .init("40 mm", unit: .mm))], in: history)
        var draft = SketchDraft()
        let edges = try draft.rectangle(.zero, Point2(40, 25))
        let lowerLeft = SketchRef(edges[0], .start)
        let width = SketchConstraint(.length, [.init(edges[0], .entity)], .scalar(40))
        draft.constraints += [width, .init(.fixPoint, [lowerLeft], .point(.zero))]
        let sketch = try await add(Feature.sketch(draft, on: plane, name: "Orthogonal Plate", expressions: [
            .init(field: .sketchDimension(.scalar(width.id)), formula: try .init("plate_width", unit: .mm))
        ]), to: history)
        let extrusion = try await add(Feature.extrude(sketch.id, distance: 6), to: history)
        return OrthogonalPlate(history: history, sketch: sketch, extrusion: extrusion, width: width,
                               upperRight: .init(edges[2], .start), upperLeft: .init(edges[3], .start), lowerLeft: lowerLeft)
    }
}
