import AppKit
import MacCadSketch
import simd
import XCTest
@testable import MacCad

final class DirectPlacementViewportTests: XCTestCase {
    @MainActor func testPointerRoutesThroughTransientBodyOffsetThenNativePreview() async throws {
        let service = geometry
        let (history, body, _) = try await makeStockHistory(size: Point2(20, 12), thickness: 4, geometry: service)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        let frame = NSRect(x: 0, y: 0, width: 640, height: 420)
        let viewport = try DrawableViewport(document: document)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = viewport
        viewport.frame = frame
        viewport.drawableSize = frame.size
        defer { window.close(); document.cancelOperations() }
        let baseline = document.part.package.manifest
        document.beginCommand(.transform)
        document.orient(.top, animated: false)
        viewport.update(increasedContrast: false, light: false)

        let guide = try XCTUnwrap(document.directBodyPlacementGuide)
        let camera = document.camera
        let layout = try XCTUnwrap(viewport.placementHandles(camera: camera, size: frame.size))
        let handle = try XCTUnwrap(layout.handles.first { $0.axis == .x })
        let matrix = camera.matrix(aspect: Float(frame.width / frame.height), relativeTo: camera.center)
        let start = try XCTUnwrap(camera.screenPoint(guide.origin, matrix: matrix, size: frame.size))
        let end = try XCTUnwrap(camera.screenPoint(guide.origin + SIMD3(15, 0, 0), matrix: matrix, size: frame.size))
        let target = CGPoint(x: handle.tip.x + end.x - start.x, y: handle.tip.y + end.y - start.y)
        func event(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
            let local = CGPoint(x: point.x, y: viewport.isFlipped ? point.y : frame.height - point.y)
            return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: viewport.convert(local, to: nil), modifierFlags: [],
                                                    timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                    clickCount: 1, pressure: 1))
        }

        viewport.mouseDown(with: try event(.leftMouseDown, at: handle.tip))
        XCTAssertEqual(document.directBodyPlacementActiveAxis, 0)
        viewport.mouseDragged(with: try event(.leftMouseDragged, at: target))
        XCTAssertEqual(document.directBodyPlacementDelta.x, 15, accuracy: 1e-6)
        XCTAssertEqual(document.directBodyPlacementDelta.y, 0)
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertFalse(document.isWorking)
        let uploadCount = viewport.meshUploadCount
        viewport.update(increasedContrast: false, light: false)
        XCTAssertEqual(viewport.meshUploadCount, uploadCount)
        document.cancelCommand()
        XCTAssertNotNil(document.command)
        XCTAssertEqual(document.directBodyPlacementDelta, .zero)
        viewport.mouseUp(with: try event(.leftMouseUp, at: target))
        XCTAssertEqual(document.part.package.manifest, baseline)

        viewport.mouseDown(with: try event(.leftMouseDown, at: handle.tip))
        viewport.mouseDragged(with: try event(.leftMouseDragged, at: target))
        viewport.mouseUp(with: try event(.leftMouseUp, at: target))
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertEqual(try document.firstPreviewBody().scene.properties.minimum.x, 15, accuracy: 1e-6)
        document.applyPreview()
        XCTAssertEqual(try document.firstBody().id, body.id)
        XCTAssertEqual(try document.firstBody().scene.properties.volume, 960, accuracy: 1e-7)
        document.undo()
        XCTAssertEqual(try document.firstBody().version, body.version)
    }
}
