import AppKit
import MacCadCore
import MacCadSketch
import PDFKit
import simd
import XCTest
@testable import MacCad

final class FeatureRepeatViewportTests: XCTestCase {
    @MainActor func testArrangementSpacingDragProtectsFormulaAndKeepsPreviousNativePreview() async throws {
        let (document, source, body) = try await openArrangementFixture()
        defer { document.cancelOperations() }
        document.beginFeatureRepeat(from: source)
        document.changeCommand { $0.patternColumns = "copy_count"; $0.columnSpacing = "30 mm / 2" }
        await document.previewAndAssert()
        let ready = try XCTUnwrap(document.preview?.result.evaluationID)
        let initial = try XCTUnwrap(document.command)
        let canvas = RepeatArrangementCanvas()
        let window = arrangementWindow(canvas)
        defer { window.close() }
        let plan = try updateArrangementCanvas(canvas, in: document)
        let start = try XCTUnwrap(canvas.location(of: .spacing))
        let scale = plan.projection(in: canvas.bounds.size).scale
        let negative = CGPoint(x: start.x - 31 * scale, y: start.y)

        try sendDrag(.leftMouseDown, at: start, window: window, canvas: canvas)
        XCTAssertNil(document.repeatArrangementDrag)
        XCTAssertEqual(document.command, initial)
        document.setRepeatPlacementConsent(true)
        XCTAssertTrue(document.canApplyPreview)
        try sendDrag(.leftMouseDown, at: start, window: window, canvas: canvas)
        try sendDrag(.leftMouseDragged, at: negative, window: window, canvas: canvas)
        XCTAssertNotNil(document.repeatArrangementDrag)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertFalse(document.isPreviewing)
        XCTAssertEqual(document.preview?.result.evaluationID, ready)
        XCTAssertEqual(document.command?.columnSpacing, initial.columnSpacing)
        document.cancelCommand()
        try sendDrag(.leftMouseUp, at: negative, window: window, canvas: canvas)
        XCTAssertTrue(document.canApplyPreview)
        XCTAssertEqual(document.command?.columnSpacing, initial.columnSpacing)

        let overlapping = CGPoint(x: start.x - 14 * scale, y: start.y)
        try sendDrag(.leftMouseDown, at: start, window: window, canvas: canvas)
        try sendDrag(.leftMouseDragged, at: overlapping, window: window, canvas: canvas)
        try sendDrag(.leftMouseUp, at: overlapping, window: window, canvas: canvas)
        await document.waitUntilIdle()
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.preview?.result.evaluationID, ready)
        XCTAssertNotNil(document.inputIssue)

        let retry = try updateArrangementCanvas(canvas, in: document)
        let retryStart = try XCTUnwrap(canvas.location(of: .spacing))
        let step = retry.projection(in: canvas.bounds.size).scale
        let retryEnd = CGPoint(x: retryStart.x - 17 * step, y: retryStart.y)
        try sendDrag(.leftMouseDown, at: retryStart, window: window, canvas: canvas)
        try sendDrag(.leftMouseDragged, at: retryEnd, window: window, canvas: canvas)
        try sendDrag(.leftMouseUp, at: retryEnd, window: window, canvas: canvas)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let command = try XCTUnwrap(document.command)
        XCTAssertEqual(try command.featureRepeatParameters(unit: .inch).spacing, -16, accuracy: 1e-7)
        XCTAssertTrue(command.columnSpacing.hasSuffix(" mm"))
        XCTAssertEqual(try command.feature(unit: .inch).expressions.map(\.field), [.columns])
        XCTAssertEqual(try XCTUnwrap(document.previewRemovedVolume), 64 * .pi, accuracy: 1e-6)
        let sourceFrame = try XCTUnwrap(document.repeatSourceFrame(for: command))
        document.applyPreview()
        let output = BodyVersion(body.bodyId, command.id)
        XCTAssertEqual(document.part.active[body.bodyId], output)
        try assertRims(in: document, version: output, expected: [0.0, -16, -32].map { sourceFrame.world(plan.anchor + Point2($0, 0)) })
        document.undo()
        XCTAssertEqual(document.part.active[body.bodyId], body)
        document.redo()
        XCTAssertEqual(document.part.active[body.bodyId], output)

        document.editFeature(command.id)
        await document.previewAndAssert()
        _ = try updateArrangementCanvas(canvas, in: document)
        let stale = try XCTUnwrap(canvas.location(of: .spacing))
        try sendDrag(.leftMouseDown, at: stale, window: window, canvas: canvas)
        XCTAssertNotNil(document.repeatArrangementDrag)
        document.setRepeatSource(nil)
        try sendDrag(.leftMouseUp, at: CGPoint(x: stale.x + 15, y: stale.y), window: window, canvas: canvas)
        XCTAssertNil(document.repeatArrangementDrag)
        XCTAssertNil(document.command?.repeatSource)
        XCTAssertNil(document.preview)
        XCTAssertEqual(try XCTUnwrap(document.command).featureRepeatParameters(unit: .inch).spacing, -16, accuracy: 1e-7)
    }

    @MainActor func testArrangementCenterAndSignedSweepDragOnPlacedPlaneSaveAndReopen() async throws {
        let (document, source, body) = try await openArrangementFixture()
        defer { document.cancelOperations() }
        document.beginFeatureRepeat(from: source)
        let initial = try XCTUnwrap(document.command)
        let seed = try XCTUnwrap(document.repeatArrangementDiagram(for: initial)).anchor
        let x = ModelCommand.numberText(seed.x - 16)
        let y = "\(ModelCommand.numberText(seed.y)) mm + 0 mm"
        document.changeCommand {
            $0.patternColumns = "copy_count"
            $0.setRepeatArrangement(.circular)
            $0.circularCenterX = "(\(x) mm)"
            $0.circularCenterY = y
            $0.circularSweep = "-175 deg"
        }
        await document.previewAndAssert()
        let canvas = RepeatArrangementCanvas()
        let window = arrangementWindow(canvas)
        defer { window.close() }
        let plan = try updateArrangementCanvas(canvas, in: document)
        let start = try XCTUnwrap(canvas.location(of: .center))
        let scale = plan.projection(in: canvas.bounds.size).scale
        let shifted = CGPoint(x: start.x + 3 * scale, y: start.y)
        document.setRepeatPlacementConsent(true)
        try sendDrag(.leftMouseDown, at: start, window: window, canvas: canvas)
        try sendDrag(.leftMouseDragged, at: shifted, window: window, canvas: canvas)
        try sendDrag(.leftMouseUp, at: shifted, window: window, canvas: canvas)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertEqual(document.command?.circularCenterY, y)
        XCTAssertTrue(document.command?.circularCenterX.hasSuffix(" mm") == true)
        let moved = try updateArrangementCanvas(canvas, in: document)
        XCTAssertEqual(moved.values.center.x, plan.values.center.x + 3, accuracy: 1e-7)
        let projection = moved.projection(in: canvas.bounds.size)
        let sweepStart = try XCTUnwrap(canvas.location(of: .sweep))
        let radial = projection.local(sweepStart) - moved.values.center
        let sweepEnd = projection.screen(moved.values.center + rotate(radial, by: -.pi / 6))
        try sendDrag(.leftMouseDown, at: sweepStart, window: window, canvas: canvas)
        try sendDrag(.leftMouseDragged, at: sweepEnd, window: window, canvas: canvas)
        try sendDrag(.leftMouseUp, at: sweepEnd, window: window, canvas: canvas)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let command = try XCTUnwrap(document.command)
        let frame = try XCTUnwrap(document.repeatSourceFrame(for: command))
        XCTAssertLessThan(abs(frame.normal.z), 1e-8)
        let parameters = try command.featureRepeatParameters(unit: .inch)
        XCTAssertEqual(parameters.sweep, -205 / 180 * .pi, accuracy: 1e-7)
        let expected = [0.0, -102.5, -205].map { angle in
            frame.world(parameters.center + rotate(seed - parameters.center, by: angle / 180 * .pi))
        }
        document.applyPreview()
        let output = BodyVersion(body.bodyId, command.id)
        try assertRims(in: document, version: output, expected: expected)
        let destination = try temporaryFolder().appendingPathComponent("Placed Repeat.maccad")
        await document.saveAndAssert(to: destination, asCopy: true)
        let reopened = try await openDocument(at: destination, geometry: geometry)
        defer { reopened.cancelOperations() }
        XCTAssertEqual(reopened.part.active[body.bodyId], output)
        try assertRims(in: reopened, version: output, expected: expected)
        let feature = try XCTUnwrap(reopened.part.package.manifest.features.first { $0.id == command.id })
        XCTAssertEqual(Set(feature.expressions.map(\.field)), [.instances, .patternCenterY])
        reopened.editFeature(command.id)
        XCTAssertEqual(reopened.command?.circularCenterY, y)
        XCTAssertFalse(reopened.canDragRepeatArrangement(.center))
        reopened.setRepeatPlacementConsent(true)
        reopened.togglePatternCenterPicking()
        XCTAssertTrue(reopened.isPickingPatternCenter)
        reopened.setRepeatPlacementConsent(false)
        XCTAssertFalse(reopened.isPickingPatternCenter)
        XCTAssertFalse(reopened.canPickPatternCenter)
        XCTAssertEqual(reopened.command?.circularCenterY, y)
    }

    @MainActor private func openArrangementFixture() async throws -> (SceneDocument, CADID, BodyVersion) {
        let (history, stock, _) = try await makeStockHistory(size: Point2(98, 96), thickness: 8)
        let entry = try await stock.topFace(at: 8, geometry: geometry)
        let world = SIMD3<Double>(46, 44, 8), offset = world - entry.frame.origin
        let local = Point2(simd_dot(offset, entry.frame.xDirection), simd_dot(offset, entry.frame.yDirection))
        try await setParameters([
            .init(name: "copy_count", kind: .number, formula: try ParameterFormula("3", unit: .mm)),
        ], in: history)
        let source = try await add(.hole(.init(frame: entry.frame, center: local, diameter: 4, depth: .throughAll)),
                                   inputs: [.target(stock.version), .face(stock.version, entry.key)], to: history)
        let moved = try await add(.transform(.init(rotation: SIMD3(0, .pi / 2, 0), translation: SIMD3(5, 6, 7))),
                                  inputs: [.target(BodyVersion(stock.id, source.id))], to: history)
        try await edit(history) { $0.manifest.displayLengthUnit = .inch }
        let document = try await openDocument(copyOf: history.current.package, geometry: geometry)
        return (document, source.id, BodyVersion(stock.id, moved.id))
    }

    @MainActor private func arrangementWindow(_ canvas: RepeatArrangementCanvas) -> NSWindow {
        let frame = NSRect(x: 0, y: 0, width: 440, height: 180)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        canvas.frame = frame
        return window
    }

    @MainActor private func updateArrangementCanvas(_ canvas: RepeatArrangementCanvas,
                                                   in document: SceneDocument) throws -> RepeatArrangementDiagram {
        let plan = try XCTUnwrap(document.repeatArrangementDiagram(for: try XCTUnwrap(document.command)))
        canvas.update(document: document, diagram: plan, style: WorkspaceStyle(light: false))
        return plan
    }

    @MainActor private func sendDrag(_ type: NSEvent.EventType, at point: CGPoint,
                                    window: NSWindow, canvas: RepeatArrangementCanvas) throws {
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil),
                                                     modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                     context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        switch type {
        case .leftMouseDown: canvas.mouseDown(with: event)
        case .leftMouseDragged: canvas.mouseDragged(with: event)
        case .leftMouseUp: canvas.mouseUp(with: event)
        default: XCTFail("Unexpected arrangement pointer event")
        }
    }

    private func rotate(_ point: Point2, by angle: Double) -> Point2 {
        Point2(point.x * cos(angle) - point.y * sin(angle), point.x * sin(angle) + point.y * cos(angle))
    }

    @MainActor private func assertRims(in document: SceneDocument, version: BodyVersion, expected: [SIMD3<Double>]) throws {
        let mesh = try XCTUnwrap(document.part.versions[version]).scene.mesh
        for center in expected {
            XCTAssertTrue(mesh.circularEdges.contains { abs($0.radius - 2) < 1e-7 && simd_distance(mesh.worldPoint($0.center), center) < 1e-6 },
                          "Missing Ø4 mm rim at \(center)")
        }
    }

    @MainActor func testRepeatHolePreviewRepairReopenAndVerifiedDrawing() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(70, 48), thickness: 8, geometry: service)
        let entry = try await stock.topFace(at: 8, geometry: service)
        let seed = SIMD3<Double>(12, 24, 8)
        let offset = seed - entry.frame.origin
        let center = Point2(simd_dot(offset, entry.frame.xDirection), simd_dot(offset, entry.frame.yDirection))
        let source = try await add(.hole(.init(frame: entry.frame, center: center, diameter: 4, depth: .throughAll)),
                                   inputs: [.target(stock.version), .face(stock.version, entry.key)], to: history)
        let sourceVersion = BodyVersion(stock.id, source.id)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        let baseline = document.part.package.manifest

        document.selectFeature(source.id)
        XCTAssertTrue(document.canRepeatFeature(source.id))
        document.beginFeatureRepeat(from: source.id)
        let draft = try XCTUnwrap(document.command)
        XCTAssertEqual(draft.repeatSource, source.id)
        XCTAssertEqual(draft.repeatTargets, [sourceVersion])
        XCTAssertEqual(document.repeatSourceChoices(in: draft).map(\.id), [source.id])
        XCTAssertNotNil(document.viewportSketchPatternLayout)
        await document.previewAndAssert()
        let ready = try XCTUnwrap(document.preview?.result.evaluationID)
        XCTAssertEqual(document.previewFeatureRepeats.first?.positions, [1, 2])
        XCTAssertEqual(try XCTUnwrap(document.previewRemovedVolume), 64 * .pi, accuracy: 1e-6)

        document.changeCommand { $0.columnSpacing = "40" }
        await document.waitUntilIdle()
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.preview?.result.evaluationID, ready)
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertTrue(document.inputIssue?.message.contains("3") == true)

        document.changeCommand {
            $0.columnSpacing = "15"
            $0.gridAngle = "20 deg"
        }
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let repeated = BodyVersion(stock.id, draft.id)
        XCTAssertEqual(document.part.active[stock.id], repeated)
        document.undo()
        XCTAssertEqual(document.part.active[stock.id], sourceVersion)
        document.redo()
        XCTAssertEqual(document.part.active[stock.id], repeated)

        document.editFeature(source.id)
        document.changeCommand { $0.hole?.diameter = "6" }
        await document.previewAndAssert()
        document.applyPreview()
        XCTAssertEqual(document.part.active[stock.id], repeated)
        XCTAssertEqual(try XCTUnwrap(document.part.versions[repeated]).scene.properties.volume,
                       70 * 48 * 8 - 216 * .pi, accuracy: 1e-6)

        let file = try temporaryFolder().appendingPathComponent("Drilled Plate.maccad")
        await document.saveAndAssert(to: file, asCopy: true)
        let reopened = try await openDocument(at: file, geometry: service)
        defer { reopened.cancelOperations() }
        let body = try XCTUnwrap(reopened.part.versions[repeated])
        let sheet = try await ShopDrawingSheet.prepare(for: body, named: "Drilled Plate", sectionFraction: 0.5,
                                                        in: reopened.part, geometry: service)
        let original = try XCTUnwrap(sheet.holes.first { $0.id == source.id })
        let copies = try XCTUnwrap(sheet.holes.first { $0.id == draft.id })
        XCTAssertNil(original.issue)
        XCTAssertNil(copies.issue)
        XCTAssertEqual(original.centers.count, 1)
        XCTAssertEqual(copies.centers.count, 2)
        XCTAssertTrue(copies.lines.contains("Grid 3×1 · +20°"), "\(copies.lines)")
        for step in [15.0, 30.0] {
            let world = entry.frame.world(center + rotate(Point2(step, 0), by: .pi / 9))
            XCTAssertTrue(copies.centers.contains { simd_distance($0.world, world) < 1e-6 })
        }
        XCTAssertTrue(copies.centers.allSatisfy { sheet.visibleEntries[.top]?[$0.id] != nil })
        let pdf = try ShopDrawingPDF.render(sheet)
        let page = try XCTUnwrap(PDFDocument(data: pdf.data)?.page(at: 0)?.string)
        XCTAssertTrue(page.contains("2× Ø6 mm"))
        XCTAssertTrue(page.contains("1 existing source"))

        reopened.editFeature(draft.id)
        XCTAssertEqual(reopened.command?.repeatSource, source.id)
        XCTAssertEqual(reopened.command?.repeatTargets, [sourceVersion])
        XCTAssertEqual(reopened.command?.repeatArrangement, .linearX)
        XCTAssertEqual(try XCTUnwrap(reopened.command).featureRepeatParameters(unit: .mm).gridAngle, .pi / 9, accuracy: 1e-8)
        XCTAssertTrue(reopened.canLookAtRepeatSource)
        try await pickCircularCenter(in: reopened, at: SIMD3(30, 24, 8))
    }

    @MainActor private func pickCircularCenter(in document: SceneDocument, at point: SIMD3<Double>) async throws {
        document.changeCommand {
            $0.setRepeatArrangement(.circular)
            $0.circularSweep = "-180"
        }
        let frame = NSRect(x: 0, y: 0, width: 720, height: 420)
        let viewport = try DrawableViewport(document: document)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = viewport
        viewport.frame = frame
        viewport.drawableSize = frame.size
        defer { window.close() }

        document.lookAtRepeatSource(animated: false)
        let command = try XCTUnwrap(document.command)
        let source = try XCTUnwrap(document.repeatSourceFrame(for: command))
        document.togglePatternCenterPicking()
        XCTAssertTrue(document.isPickingPatternCenter)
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
        XCTAssertFalse(document.isPickingPatternCenter)
        let parameters = try XCTUnwrap(document.command).featureRepeatParameters(unit: document.unit)
        assertDistance(source.world(parameters.center), point, accuracy: 1e-4)
        XCTAssertEqual(parameters.sweep, -.pi, accuracy: 1e-8)
        await document.previewAndAssert()
        XCTAssertEqual(document.previewFeatureRepeats.first?.positions, [1, 2])
    }
}
