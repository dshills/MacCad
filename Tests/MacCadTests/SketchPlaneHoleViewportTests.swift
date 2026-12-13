import AppKit
import MacCadCore
import MacCadSketch
import PDFKit
import simd
import XCTest
@testable import MacCad

final class SketchPlaneHoleViewportTests: XCTestCase {
    @MainActor func testSketchPointPatternUsesPointOnlyLayoutAndRetainsSelectedOrder() async throws {
        let service = geometry
        let (history, seed, _) = try await makeStockHistory(size: Point2(4, 2), thickness: 3, geometry: service)
        let points = [Point2(11, 7), Point2(20, 12), Point2(14, 7)].map { SketchEntity(.point($0), construction: true) }
        let layout = try await add(Feature.sketch(SketchDraft(entities: points), offset: 8), to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        document.selectFeature(layout.id)
        let action = try XCTUnwrap(CommandSearch.Command.search("Sketch Point Pattern", in: document).defaultCommand)
        XCTAssertEqual(action, .modeling(.pointPattern))
        action.run(in: document)
        XCTAssertEqual(document.command?.pointPatternCenters, points.map(\.id))
        let reference = try XCTUnwrap(document.viewportSketches.first { $0.reference.entity == points[2].id }?.reference)
        document.selectSketchPath(reference, additive: false, generation: document.viewportGeneration)
        XCTAssertEqual(document.command?.pointPatternCenters, [points[2].id, points[0].id, points[1].id])
        let selected = [points[2].id, points[0].id]
        document.setPointPatternCenters(selected)
        let guide = try XCTUnwrap(document.viewportPointPatternGuide)
        assertDistance(guide.seed, SIMD3(14, 7, 8))
        XCTAssertEqual(guide.copies, [SIMD3(11, 7, 8)])
        await document.applyAndWait()
        let feature = try XCTUnwrap(document.selectedRecord)
        XCTAssertEqual(feature.inputs, [.target(seed.version), .profile(layout.id)])
        let copy = try bodyFor(feature.id, in: document.part)
        assertSolid(copy.scene.properties, volume: 24, min: SIMD3(-3, 0, 0), max: SIMD3(1, 2, 3))
        document.editFeature(feature.id)
        XCTAssertEqual(document.command?.profile, layout.id)
        XCTAssertEqual(document.command?.pointPatternCenters, selected)
        await document.applyCommand { $0.patternResult = .joinSource }
        let joined = try bodyFor(feature.id, in: document.part)
        XCTAssertEqual(joined.id, seed.id)
        assertSolid(joined.scene.properties, volume: 42, min: SIMD3(-3, 0, 0), max: SIMD3(4, 2, 3))
    }

    @MainActor func testFastenerBlankSeatsOnPreselectedRimAndCanReplaceFlipOrDetach() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        try await setParameters([.init(name: "seat_lift", kind: .length, formula: .init("1 mm", unit: .mm)),
                                 .init(name: "clock_angle", kind: .angle, formula: .init("15 deg", unit: .mm))], in: history)
        let center = Point2(11, 7)
        let profile = try await add(Feature.sketch(SketchDraft(entities: [
            SketchEntity(.circle(center: center, radius: 6)), SketchEntity(.circle(center: center, radius: 1.7))
        ])), to: history)
        try await add(Feature.extrude(profile.id, distance: 6), to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        let stock = try document.firstBody(), mesh = stock.scene.mesh
        func rim(at z: Double) throws -> SceneDocument.Pick {
            let edge = try XCTUnwrap(mesh.circularEdges.first {
                abs($0.radius - 1.7) < 1e-7 && abs(mesh.worldPoint($0.center).z - z) < 1e-7
            })
            return .init(kind: .edge, version: stock.version, key: try XCTUnwrap(mesh.edgeReferences[edge.key]))
        }
        let top = try rim(at: 6), bottom = try rim(at: 0)
        document.picks = [top]
        let command = try XCTUnwrap(CommandSearch.Command.search("socket rim", in: document).defaultCommand)
        XCTAssertEqual(command, .modeling(.fastenerBlank))
        command.run(in: document)
        let attached = try XCTUnwrap(document.command)
        XCTAssertEqual(attached.alignmentFixedReference, .edge(stock.version, top.key))
        let offset = try XCTUnwrap(document.numericInput(.alignmentGap, for: attached))
        let rotation = try XCTUnwrap(document.numericInput(.alignmentTwist, for: attached))
        await document.applyCommand {
            offset.setText("seat_lift", in: &$0)
            rotation.setText("clock_angle", in: &$0)
        }
        let fastener = try XCTUnwrap(document.selectedRecord)
        let blank = try bodyFor(fastener.id, in: document.part)
        let initial = document.part.authoredPlacement(for: blank.version)
        assertDistance(initial.translation, SIMD3(11, 7, 7))
        XCTAssertEqual(fastener.expressions.map(\.formula.text), ["seat_lift", "clock_angle"])
        document.editFeature(fastener.id)
        XCTAssertEqual(document.command?.alignmentFixedReference, .edge(stock.version, top.key))
        document.toggleAlignmentReferencePicking(.fixed)
        XCTAssertTrue(document.isPickingAlignmentReference(.fixed))
        document.select(bottom, additive: false, generation: document.viewportGeneration)
        await document.waitUntilIdle()
        XCTAssertEqual(document.command?.alignmentFixedReference, .edge(stock.version, bottom.key))
        await document.applyCommand { $0.alignmentNormalRelation = .same }
        let edited = document.part.authoredPlacement(for: blank.version)
        assertDistance(edited.translation, SIMD3(11, 7, -1))
        assertDistance(edited.rotation.act(SIMD3(0, 0, 1)), SIMD3(0, 0, 1))
        XCTAssertEqual(document.selectedRecord?.expressions, fastener.expressions)
        document.editFeature(fastener.id)
        document.placeFastenerAtOrigin()
        let detached = try XCTUnwrap(document.command)
        XCTAssertNil(document.numericInput(.alignmentGap, for: detached))
        XCTAssertNil(document.numericInput(.alignmentTwist, for: detached))
        let free = try detached.feature(unit: document.unit)
        XCTAssertTrue(free.inputs.isEmpty)
        XCTAssertTrue(free.expressions.isEmpty)
        guard case .socketHeadFastener(let parameters) = free.parameters else { return XCTFail("Expected fastener.") }
        XCTAssertNil(parameters.seatAlignment)
    }

    @MainActor func testSocketHeadDrawingFindsBothRearEntriesOnSplitClampLedges() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        func half(startingAt z: Double) async throws -> BodyVersion {
            let blank = try await add(Feature.rectSketch(.zero, Point2(18, 36), offset: z), to: history)
            let extrude = try await add(Feature.extrude(blank.id, distance: 8), to: history)
            return try bodyFor(extrude.id, in: history).version
        }
        let base = try await half(startingAt: -8)
        let cap = try await half(startingAt: 0)
        // Cutting both native extrusions splits the base's original top face into two ledges.
        let bore = try await add(Feature.sketch(.circleDraft(Point2(18, 0), radius: 6), on: .yz), to: history)
        let split = try await add(.extrude(.init(distance: 1, mode: .cut, extent: .throughAll, multipleTargets: true)),
                                  inputs: [.profile(bore.id), .target(base), .target(cap)], to: history)
        let points = [Point2(9, 6), Point2(9, 30)]
        let centers = points.map { SketchEntity(.point($0)) }
        let layout = try await add(Feature.sketch(SketchDraft(entities: centers), offset: 8), to: history)
        let preset = HolePreset(size: .m4, kind: .socketHeadClearance)
        let drill = try HoleParameters(frame: SketchFrame(.xy).offsetAlongNormal(by: 8), center: .zero,
                                       diameter: preset.diameter, depth: .throughAll, entrance: XCTUnwrap(preset.socketHeadEntrance),
                                       sketchCenters: centers.map(\.id), preset: preset, multipleTargets: true, sketchDirection: .reverse)
        let holes = try await add(.hole(drill), inputs: [.target(BodyVersion(cap.bodyId, split.id)),
                                                        .target(BodyVersion(base.bodyId, split.id)), .profile(layout.id)], to: history)
        let rear = try XCTUnwrap(history.current.versions[BodyVersion(base.bodyId, holes.id)])
        let sheet = try await ShopDrawingSheet.prepare(for: rear, named: "Clamp Base", sectionFraction: 0.5,
                                                        in: history.current, geometry: service)
        let entries = sheet.holes.filter { $0.id == holes.id }
        XCTAssertEqual(entries.count, 1)
        let pair = try XCTUnwrap(entries.first)
        XCTAssertNil(pair.issue, pair.issue ?? "")
        XCTAssertEqual(pair.lines, ["2× Entry Ø4.5 mm", "Sketch Plane Hole"])
        XCTAssertEqual(pair.entranceRadius, 2.25, accuracy: 1e-6)
        XCTAssertEqual(pair.centers.count, 2)
        for (center, point) in zip(pair.centers.sorted { $0.world.y < $1.world.y }, points) {
            assertDistance(center.world, SIMD3(point.x, point.y, 0), accuracy: 1e-6)
            XCTAssertNotNil(sheet.visibleEntries[.top]?[center.id])
        }
    }

    @MainActor func testSketchSeatDrawingsMeasureEachStockAtItsActualEntryPlane() async throws {
        let history = makeHistory(geometry: geometry)
        let flush = try await plate("Flush", x: 0, z: -6, thickness: 6, in: history)
        let gap = try await plate("Gap", x: 24, z: -7, thickness: 6, in: history)
        let shoulder = try await plate("Shoulder", x: 48, z: -8, thickness: 6, in: history)
        let rear = try await plate("Rear", x: 0, z: -16, thickness: 6, in: history)
        var points = SketchDraft()
        for x in [10.0, 34, 58] { _ = try points.positionedCircle(center: Point2(x, 10), radius: 1) }
        let layout = try await add(Feature.sketch(points, name: "Seat layout"), to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: geometry)
        defer { document.cancelOperations() }
        document.selectFeature(layout.id)
        document.beginCommand(.hole)
        for stock in [flush, gap, shoulder, rear] { document.setSketchHoleStock(stock) }
        document.changeCommand {
            $0.hole?.sketchDirection = .reverse
            $0.hole?.depthKind = .throughAll
            $0.hole?.diameter = "4"
            $0.hole?.entrance = .countersink
            $0.hole?.entranceDiameter = "8"
            $0.hole?.entranceAngle = "90"
        }
        await document.previewAndAssert()
        let id = try XCTUnwrap(document.command?.id)
        document.applyPreview()
        let url = try temporaryFolder().appendingPathComponent("Seat clearances.maccad")
        await document.saveAndAssert(to: url, asCopy: true)
        let reopened = try await openDocument(at: url, geometry: geometry)
        defer { reopened.cancelOperations() }

        func verify(_ stock: BodyVersion, at point: SIMD3<Double>, radius: Double, note: String) async throws {
            let body = try XCTUnwrap(reopened.part.versions[BodyVersion(stock.bodyId, id)])
            let sheet = try await ShopDrawingSheet.prepare(for: body, named: "Plate", sectionFraction: 0.5,
                                                            in: reopened.part, geometry: geometry)
            let hole = try XCTUnwrap(sheet.holes.first { $0.id == id })
            XCTAssertNil(hole.issue)
            XCTAssertEqual(hole.entranceRadius, radius, accuracy: 1e-6)
            assertDistance(try XCTUnwrap(hole.centers.first?.world), point, accuracy: 1e-6)
            if stock == flush {
                XCTAssertTrue(hole.lines.contains(note), "\(hole.lines)")
            } else {
                XCTAssertEqual(hole.lines, [note, "Sketch Plane Hole"])
            }
            if stock == gap {
                let pdf = try ShopDrawingPDF.render(sheet)
                let page = try XCTUnwrap(PDFDocument(data: pdf.data)?.page(at: 0)?.string)
                XCTAssertTrue(page.contains(note))
                XCTAssertFalse(page.contains("Countersink") || page.contains("Counterbore"))
            }
        }
        try await verify(flush, at: SIMD3(10, 10, 0), radius: 4, note: "Countersink Ø8 mm · 90°")
        try await verify(gap, at: SIMD3(34, 10, -1), radius: 3, note: "Entry Ø6 mm")
        try await verify(rear, at: SIMD3(10, 10, -10), radius: 2, note: "Entry Ø4 mm")

        reopened.editFeature(id)
        reopened.changeCommand {
            $0.hole?.entrance = .counterbore
            $0.hole?.entranceDepth = "2"
        }
        await reopened.previewAndAssert()
        reopened.applyPreview()
        try await verify(flush, at: SIMD3(10, 10, 0), radius: 4, note: "Counterbore Ø8 mm · 2 mm deep")
        try await verify(gap, at: SIMD3(34, 10, -1), radius: 4, note: "Entry Ø8 mm")
        // The shoulder just touches this plate. Only the through shaft removes material.
        try await verify(shoulder, at: SIMD3(58, 10, -2), radius: 2, note: "Entry Ø4 mm")
    }

    @MainActor func testNativePointToolPlacesHoleCentersWithoutCreatingProfileEdges() async throws {
        let history = makeHistory(geometry: geometry)
        let stock = try await plate("Point Drill Stock", x: 0, z: -8, thickness: 6, in: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: geometry)
        defer { document.cancelOperations() }
        document.beginSketch(plane: .xy)
        XCTAssertEqual(CommandSearch.Command.search("Point", in: document).defaultCommand, .sketchTool(.point))
        document.sketchTools.choose(.point)
        for (index, point) in [Point2(5, 7), Point2(15, 12)].enumerated() {
            document.sketchTools.placePoint(at: point, in: document)
            try await waitUntil { document.sketch?.draft.entities.count == index + 1 && !document.isSolvingSketchDraft }
        }

        let sketch = try XCTUnwrap(document.sketch)
        let ids = sketch.draft.entities.map(\.id)
        XCTAssertEqual(sketch.degreesOfFreedom, 4)
        document.sketchTools.choose(.select)
        document.selectAllSketchCurves()
        XCTAssertEqual(document.sketchTools.selection, ids.map { SketchRef($0, .point) })
        XCTAssertTrue(document.canCopySketchCurves)
        XCTAssertTrue(document.canDeleteSketchSelection)
        XCTAssertNil(document.sketchDXFExportName)
        let png = try await SketchPNG.render(.init(session: sketch, unit: document.unit))
        XCTAssertEqual(png.entityCount, 2)
        XCTAssertNotNil(NSImage(data: png.data))
        await document.finishSketchAndWait()
        XCTAssertNil(document.sketch)
        XCTAssertFalse(document.canBegin(.extrude))

        let frame = NSRect(x: 0, y: 0, width: 720, height: 420)
        let viewport = try DrawableViewport(document: document)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = viewport
        viewport.frame = frame
        viewport.drawableSize = frame.size
        defer { window.close() }
        document.selectBody(stock.bodyId)
        document.orient(.top, animated: false)
        try click(SIMD3(5, 7, 0), in: viewport, document: document, window: window)
        XCTAssertEqual(document.selectedFeature, sketch.id)
        document.beginCommand(.hole)
        XCTAssertEqual(document.command?.hole?.sketchCenters, ids)
        document.setSketchHoleStock(stock)
        document.changeCommand {
            $0.hole?.sketchDirection = .reverse
            $0.hole?.depthKind = .throughAll
            $0.hole?.diameter = "4"
        }
        await document.previewAndAssert()
        try assertVolumes(document, stock: [stock], expected: [48 * .pi])
        let hole = try XCTUnwrap(document.command?.id)
        document.applyPreview()
        XCTAssertEqual(document.part.active[stock.bodyId], BodyVersion(stock.bodyId, hole))

        let url = try temporaryFolder().appendingPathComponent("Point Drill Layout.maccad")
        await document.saveAndAssert(to: url, asCopy: true)
        let reopened = try await openDocument(at: url, geometry: geometry)
        defer { reopened.cancelOperations() }
        reopened.editFeature(hole)
        XCTAssertEqual(reopened.command?.hole?.sketchCenters, ids)
        XCTAssertEqual(reopened.part.sketches[sketch.id]?.solution.sketch.entities.map(\.wholeReference),
                       ids.map { SketchRef($0, .point) })
    }

    @MainActor func testNativeSketchPlaneHoleScopeDirectionPreviewAndLocalDrawing() async throws {
        let service = geometry
        let history = makeHistory(geometry: service)
        let first = try await plate("Front Plate", x: 0, z: -8, thickness: 6, in: history)
        let second = try await plate("Rear Plate", x: 20, z: -14, thickness: 5, in: history)
        let untouched = try await plate("Other Stock", x: 50, z: 2, thickness: 4, in: history)
        var circles = SketchDraft()
        let frontCenter = try circles.positionedCircle(center: Point2(10, 10), radius: 1)
        let rearCenter = try circles.positionedCircle(center: Point2(30, 10), radius: 1)
        let layout = try await add(Feature.sketch(circles, name: "Drill Layout"), to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        let frame = NSRect(x: 0, y: 0, width: 720, height: 420)
        let viewport = try DrawableViewport(document: document)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = viewport
        viewport.frame = frame
        viewport.drawableSize = frame.size
        defer { window.close(); document.cancelOperations() }
        let baseline = document.part.package.manifest

        document.selectFeature(layout.id)
        XCTAssertEqual(CommandSearch.Command.search("Hole from Sketch Plane", in: document).defaultCommand, .sketchPlaneHole)
        XCTAssertTrue(document.canBegin(.hole))
        document.beginCommand(.hole)
        XCTAssertEqual(document.command?.hole?.layoutSketch, layout.id)
        XCTAssertEqual(document.command?.hole?.sketchCenters, [frontCenter, rearCenter])
        XCTAssertEqual(document.command?.sketchHoleTargets, [])
        XCTAssertTrue(document.command?.isSketchPlaneHole == true)

        document.changeCommand {
            $0.hole?.sketchDirection = .reverse
            $0.hole?.depthKind = .throughAll
            $0.hole?.diameter = "4"
        }
        let guide = try XCTUnwrap(document.holeGuide(for: try XCTUnwrap(document.command)))
        XCTAssertFalse(guide.directionLines.isEmpty)
        XCTAssertTrue(guide.directionLines.contains { $0.z < guide.frame.origin.z })
        document.orient(.top, animated: false)
        document.toggleSketchHoleStockPicking()
        XCTAssertTrue(document.isPickingSketchHoleStock)
        try click(SIMD3(10, 10, -2), in: viewport, document: document, window: window)
        try click(SIMD3(30, 10, -9), in: viewport, document: document, window: window)
        XCTAssertEqual(document.command?.sketchHoleTargets, [first, second])
        document.toggleSketchHoleStockPicking()
        await document.previewAndAssert()
        try assertVolumes(document, stock: [first, second], expected: [24 * .pi, 20 * .pi])

        document.changeCommand {
            $0.hole?.depthKind = .blind
            $0.hole?.depth = "11"
        }
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        try assertVolumes(document, stock: [first, second], expected: [24 * .pi, 8 * .pi])
        let ready = try XCTUnwrap(document.preview?.result.evaluationID)
        document.changeCommand { $0.hole?.sketchDirection = .normal }
        await document.waitUntilIdle()
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.preview?.result.evaluationID, ready)
        XCTAssertEqual(document.part.package.manifest, baseline)

        document.changeCommand {
            $0.hole?.sketchDirection = .reverse
            $0.hole?.depthKind = .throughAll
        }
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let id = try XCTUnwrap(document.command?.id)
        document.applyPreview()
        let front = BodyVersion(first.bodyId, id), rear = BodyVersion(second.bodyId, id)
        XCTAssertEqual(document.part.active[first.bodyId], front)
        XCTAssertEqual(document.part.active[second.bodyId], rear)
        XCTAssertEqual(document.part.active[untouched.bodyId], untouched)
        document.undo()
        XCTAssertEqual(document.part.active[first.bodyId], first)
        XCTAssertEqual(document.part.active[second.bodyId], second)
        document.redo()
        XCTAssertEqual(document.part.active[first.bodyId], front)
        XCTAssertEqual(document.part.active[second.bodyId], rear)

        let url = try temporaryFolder().appendingPathComponent("Sketch Plane Drilling.maccad")
        await document.saveAndAssert(to: url, asCopy: true)
        let reopened = try await openDocument(at: url, geometry: service)
        defer { reopened.cancelOperations() }
        let body = try XCTUnwrap(reopened.part.versions[rear])
        let sheet = try await ShopDrawingSheet.prepare(for: body, named: "Rear Plate", sectionFraction: 0.5,
                                                        in: reopened.part, geometry: service)
        let hole = try XCTUnwrap(sheet.holes.first { $0.id == id })
        XCTAssertNil(hole.issue)
        XCTAssertEqual(hole.lines, ["Entry Ø4 mm", "Sketch Plane Hole"])
        let opening = try XCTUnwrap(hole.centers.first)
        assertDistance(opening.world, SIMD3(30, 10, -9), accuracy: 1e-7)
        XCTAssertNotNil(sheet.visibleEntries[.top]?[opening.id])
        let pdf = try ShopDrawingPDF.render(sheet)
        let text = try XCTUnwrap(PDFDocument(data: pdf.data)?.page(at: 0)?.string)
        XCTAssertTrue(text.contains("Entry Ø4 mm"))

        reopened.editFeature(id)
        XCTAssertEqual(reopened.command?.hole?.sketchDirection, .reverse)
        XCTAssertEqual(reopened.command?.hole?.layoutSketch, layout.id)
        XCTAssertEqual(reopened.command?.sketchHoleTargets, [first, second])
    }

    @MainActor private func plate(_ name: String, x: Double, z: Double, thickness: Double,
                                  in history: PartHistory) async throws -> BodyVersion {
        let blank = try await geometry.box(width: 20, depth: 20, height: thickness)
        let placed = try await geometry.transform(blank, by: .init(translation: SIMD3(x, 0, z)))
        return try await addImportedBody(placed, name: name, to: history, geometry: geometry).0
    }

    @MainActor private func assertVolumes(_ document: SceneDocument, stock: [BodyVersion], expected: [Double],
                                          file: StaticString = #filePath, line: UInt = #line) throws {
        let removals = document.previewScopedCutRemovals
        XCTAssertEqual(removals.map(\.target), stock, file: file, line: line)
        for (removal, volume) in zip(removals, expected) {
            XCTAssertEqual(removal.removedVolume, volume, accuracy: 1e-6, file: file, line: line)
        }
        XCTAssertEqual(try XCTUnwrap(document.previewRemovedVolume, file: file, line: line), expected.reduce(0, +),
                       accuracy: 1e-6, file: file, line: line)
    }

    @MainActor private func click(_ point: SIMD3<Double>, in viewport: DrawableViewport, document: SceneDocument,
                                  window: NSWindow) throws {
        viewport.update(increasedContrast: false, light: false)
        let size = viewport.bounds.size, camera = document.camera
        let matrix = camera.matrix(aspect: Float(size.width / size.height), relativeTo: camera.center)
        let screen = try XCTUnwrap(camera.screenPoint(point, matrix: matrix, size: size))
        let local = CGPoint(x: screen.x, y: viewport.isFlipped ? screen.y : size.height - screen.y)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: viewport.convert(local, to: nil),
                                            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        viewport.mouseDown(with: try event(.leftMouseDown))
        viewport.mouseUp(with: try event(.leftMouseUp))
    }
}
