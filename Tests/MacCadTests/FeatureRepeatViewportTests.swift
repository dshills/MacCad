import AppKit
import MacCadCore
import MacCadSketch
import PDFKit
import simd
import XCTest
@testable import MacCad

final class FeatureRepeatViewportTests: XCTestCase {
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

        document.changeCommand { $0.columnSpacing = "15" }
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
        XCTAssertTrue(copies.centers.allSatisfy { sheet.visibleEntries[.top]?[$0.id] != nil })
        let pdf = try ShopDrawingPDF.render(sheet)
        let page = try XCTUnwrap(PDFDocument(data: pdf.data)?.page(at: 0)?.string)
        XCTAssertTrue(page.contains("2× Ø6 mm"))
        XCTAssertTrue(page.contains("1 existing source"))

        reopened.editFeature(draft.id)
        XCTAssertEqual(reopened.command?.repeatSource, source.id)
        XCTAssertEqual(reopened.command?.repeatTargets, [sourceVersion])
        XCTAssertEqual(reopened.command?.repeatArrangement, .linearX)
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
