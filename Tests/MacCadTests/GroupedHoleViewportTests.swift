import AppKit
import MacCadCore
import MacCadSketch
import PDFKit
import simd
import XCTest
@testable import MacCad

final class GroupedHoleViewportTests: XCTestCase {
    @MainActor func testNativeStockPickingPreviewsAtomicallyAndReopensWithBothBodyIDs() async throws {
        let application = try XCTUnwrap(NSApp.delegate as? Application)
        XCTAssertFalse(application.applicationShouldTerminateAfterLastWindowClosed(NSApp))
        let service = geometry
        let history = makeHistory(geometry: service)
        let entry = try await stock("Entry Plate", x: 0, z: 8, width: 20, in: history)
        let lower = try await stock("Lower Plate", x: 0, z: 1, width: 24, in: history)
        let distant = try await stock("Distant Plate", x: 33, z: 1, width: 10, in: history)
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

        document.orient(.top, animated: false)
        try click(SIMD3(10, 10, 12), in: viewport, document: document, window: window)
        XCTAssertTrue(document.canBegin(.hole))
        document.beginCommand(.hole)
        await document.waitUntilIdle()
        let support = try XCTUnwrap(document.command?.hole?.support)
        XCTAssertEqual(document.command?.target, entry)
        document.changeCommand {
            $0.hole?.depthKind = .throughAll
            $0.hole?.diameter = "4"
            $0.hole?.entrance = .counterbore
            $0.hole?.entranceDiameter = "8"
            $0.hole?.entranceDepth = "2"
        }
        document.setHoleScope(true)
        document.toggleHoleStockPicking()
        XCTAssertTrue(document.isPickingHoleStock)
        try click(SIMD3(10, 10, 12), in: viewport, document: document, window: window)
        XCTAssertEqual(document.command?.additionalHoleTargets, [])
        try click(SIMD3(22, 10, 5), in: viewport, document: document, window: window)
        XCTAssertEqual(document.command?.additionalHoleTargets, [lower])
        document.toggleHoleStockPicking()
        XCTAssertEqual(document.command?.hole?.support, support)
        await document.previewAndAssert()
        let settled = try XCTUnwrap(document.preview?.result.evaluationID)
        let volumes = document.previewScopedCutRemovals
        XCTAssertEqual(volumes.map(\.target), [entry, lower])
        XCTAssertEqual(try XCTUnwrap(volumes.first?.removedVolume), 40 * .pi, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(volumes.last?.removedVolume), 16 * .pi, accuracy: 1e-6)

        document.toggleHoleStockPicking()
        try click(SIMD3(38, 10, 5), in: viewport, document: document, window: window)
        XCTAssertEqual(document.command?.additionalHoleTargets, [lower, distant])
        document.cancelCommand()
        XCTAssertEqual(document.command?.additionalHoleTargets, [lower])
        XCTAssertEqual(document.preview?.result.evaluationID, settled)
        XCTAssertTrue(document.canApplyPreview)

        document.setHoleStock(distant)
        await document.waitUntilIdle()
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.preview?.result.evaluationID, settled)
        XCTAssertEqual(document.inputIssue?.subshapeKey, distant.bodyId.description)
        XCTAssertEqual(document.part.package.manifest, baseline)
        document.setHoleStock(nil, at: 1)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let feature = try XCTUnwrap(document.command?.id)
        let entryDrilled = BodyVersion(entry.bodyId, feature), lowerDrilled = BodyVersion(lower.bodyId, feature)
        document.applyPreview()
        XCTAssertEqual(document.part.active[entry.bodyId], entryDrilled)
        XCTAssertEqual(document.part.active[lower.bodyId], lowerDrilled)
        XCTAssertEqual(document.part.active[distant.bodyId], distant)
        document.undo()
        XCTAssertEqual(document.part.active[entry.bodyId], entry)
        XCTAssertEqual(document.part.active[lower.bodyId], lower)
        document.redo()
        XCTAssertEqual(document.part.active[entry.bodyId], entryDrilled)
        XCTAssertEqual(document.part.active[lower.bodyId], lowerDrilled)

        let file = try temporaryFolder().appendingPathComponent("Stacked Stock.maccad")
        await document.saveAndAssert(to: file, asCopy: true)
        let reopened = try await openDocument(at: file, geometry: service)
        defer { reopened.cancelOperations() }
        let part = reopened.part
        let upper = try XCTUnwrap(part.versions[entryDrilled])
        let back = try XCTUnwrap(part.versions[lowerDrilled])
        let upperNotes = try await ShopDrawingHoles.resolve(for: upper, in: part, using: service)
        let lowerNotes = try await ShopDrawingHoles.resolve(for: back, in: part, using: service)
        let upperNote = try XCTUnwrap(upperNotes.first { $0.id == feature })
        let lowerNote = try XCTUnwrap(lowerNotes.first { $0.id == feature })
        XCTAssertNil(upperNote.issue)
        XCTAssertNil(lowerNote.issue)
        XCTAssertEqual(upperNote.entranceRadius, 4, accuracy: 1e-7)
        XCTAssertTrue(upperNote.lines.contains { $0.hasPrefix("Counterbore Ø8") })
        XCTAssertEqual(lowerNote.entranceRadius, 2, accuracy: 1e-7)
        XCTAssertEqual(lowerNote.lines, ["Entry Ø4 mm", "Stacked Hole"])
        assertDistance(try XCTUnwrap(lowerNote.centers.first?.world), SIMD3(10, 10, 5), accuracy: 1e-6)
        let sheet = try await ShopDrawingSheet.prepare(for: back, named: "Lower Plate", sectionFraction: 0.5, in: part, geometry: service)
        XCTAssertTrue(sheet.holes.contains { $0.id == feature && $0.issue == nil })
        let center = try XCTUnwrap(lowerNote.centers.first)
        XCTAssertNotNil(sheet.visibleEntries[.top]?[center.id])
        let pdf = try ShopDrawingPDF.render(sheet)
        let page = try XCTUnwrap(PDFDocument(data: pdf.data)?.page(at: 0)?.string)
        XCTAssertTrue(page.contains("Entry Ø4 mm"))
        XCTAssertFalse(page.contains("Counterbore"))

        reopened.editFeature(feature)
        XCTAssertEqual(reopened.command?.holeTargetVersions, [entry, lower])
        XCTAssertEqual(reopened.command?.hole?.support, support)
    }

    @MainActor func testConcentricRoundStockLabelsTheRimAndOmitsSharedBlindDepth() async throws {
        let service = geometry
        let history = makeHistory(geometry: service)
        let circle = SketchDraft.circleDraft(radius: 10)
        let upperSketch = try await add(Feature.sketch(circle, offset: 8), to: history)
        let upperPlate = try await add(Feature.extrude(upperSketch.id, distance: 4), to: history)
        let entry = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == upperPlate.id })
        let lower = try await stock("Lower Plate", x: -10, y: -10, z: 1, width: 20, in: history)
        let (key, frame) = try await entry.topFace(at: 12, geometry: service)
        let offset = SIMD3<Double>(0, 0, 12) - frame.origin
        let parameters = try HoleParameters(frame: frame, center: Point2(simd_dot(offset, frame.xDirection), simd_dot(offset, frame.yDirection)),
                                             diameter: 4, depth: .blind(8), entrance: .counterbore(diameter: 8, depth: 2),
                                             drillPointAngle: .pi / 2, multipleTargets: true)
        let drilled = try await add(.hole(parameters), inputs: [.target(entry.version), .face(entry.version, key), .target(lower)], to: history)
        let drilledBody = try XCTUnwrap(history.current.versions[BodyVersion(entry.id, drilled.id)])
        let notes = try await ShopDrawingHoles.resolve(for: drilledBody, in: history.current, using: service)
        let note = try XCTUnwrap(notes.first { $0.id == drilled.id })
        XCTAssertNil(note.issue)
        XCTAssertEqual(note.entranceRadius, 4, accuracy: 1e-7)
        XCTAssertEqual(note.lines, ["Entry Ø8 mm", "Stacked Hole"])
        XCTAssertEqual(note.centers.first?.id.copies.first?.key, "stock/\(entry.id.description)")
    }

    @MainActor private func stock(_ name: String, x: Double, y: Double = 0, z: Double,
                                  width: Double, in history: PartHistory) async throws -> BodyVersion {
        let blank = try await geometry.box(width: width, depth: 20, height: 4)
        let placed = try await geometry.transform(blank, by: .init(translation: SIMD3(x, y, z)))
        return try await addImportedBody(placed, name: name, to: history, geometry: geometry).0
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
