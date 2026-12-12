import AppKit
import MacCadCore
import MacCadSketch
import simd
import XCTest
@testable import MacCad

final class GroupedProfileJoinViewportTests: XCTestCase {
    @MainActor func testCapturePreservesThePrimaryAndApplyAbsorbsTheOtherStock() async throws {
        let service = geometry
        let history = makeHistory(geometry: service)
        let left = try await stock("Left Block", x: 0, side: 10, in: history, using: service)
        let middle = try await stock("Middle Block", x: 18, side: 10, in: history, using: service)
        let rightColor = [0.16, 0.43, 0.72, 1.0]
        let right = try await stock("Right Block", x: 36, side: 10, rgba: rightColor, in: history, using: service)
        let far = try await stock("Distant Block", x: 65, side: 10, in: history, using: service)
        let sketch = try await add(Feature.rectSketch(Point2(5, 2), Point2(41, 8)), to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        let baseline = document.part.package.manifest
        let frame = NSRect(x: 0, y: 0, width: 720, height: 420)
        let viewport = try DrawableViewport(document: document)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = viewport
        viewport.frame = frame
        viewport.drawableSize = frame.size
        defer { window.close(); document.cancelOperations() }

        document.selectFeature(sketch.id)
        document.beginCommand(.extrude)
        document.changeCommand {
            $0.mode = .join
            $0.amount = "10"
            $0.target = right
        }
        let capture = try XCTUnwrap(document.captureIntersectingProfileTargets())
        await capture.value
        XCTAssertEqual(document.command?.profileJoinTargets, [right, left, middle])
        XCTAssertTrue(document.intersectingProfileTargetCaptureFeedback?.contains("Right Block") == true)
        XCTAssertEqual(document.part.package.manifest, baseline)

        await document.previewAndAssert()
        let ready = try XCTUnwrap(document.preview?.result.evaluationID)
        let feedback = try XCTUnwrap(document.previewScopedProfileJoin)
        XCTAssertEqual(feedback.primary, right)
        XCTAssertEqual(feedback.absorbed, [left, middle])
        XCTAssertEqual(feedback.addedVolume, 960, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(document.previewAddedVolume), 960, accuracy: 1e-7)
        XCTAssertEqual(try document.firstPreviewBody().scene.properties.volume, 3960, accuracy: 1e-7)
        XCTAssertEqual(try document.firstPreviewBody().rgba, rightColor)

        document.orient(.top, animated: false)
        document.toggleProfileJoinTargetPicking()
        XCTAssertTrue(document.isPickingProfileJoinTargets)
        try click(SIMD3(70, 5, 10), in: viewport, camera: document.camera, frame: frame, window: window)
        XCTAssertEqual(document.command?.profileJoinTargets, [right, left, middle, far])
        document.toggleProfileJoinTargetPicking()
        await document.waitUntilIdle()
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.preview?.result.evaluationID, ready)
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertNotNil(document.inputIssue)

        document.setProfileJoinTarget(nil, at: 3)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let feature = try XCTUnwrap(document.command?.id)
        document.applyPreview()
        XCTAssertEqual(document.part.active[right.bodyId], BodyVersion(right.bodyId, feature))
        XCTAssertNil(document.part.active[left.bodyId])
        XCTAssertNil(document.part.active[middle.bodyId])
        XCTAssertEqual(document.part.active[far.bodyId], far)
        XCTAssertEqual(document.part.package.manifest.bodies.first { $0.id == right.bodyId }?.name, "Right Block")
        document.undo()
        XCTAssertEqual(document.part.active[right.bodyId], right)
        XCTAssertEqual(document.part.active[left.bodyId], left)
        XCTAssertEqual(document.part.active[middle.bodyId], middle)
        document.redo()
        XCTAssertEqual(document.part.active[right.bodyId], BodyVersion(right.bodyId, feature))

        let file = try temporaryFolder().appendingPathComponent("Connected Stock.maccad")
        await document.saveAndAssert(to: file, asCopy: true)
        let reopened = try await openDocument(at: file, geometry: service)
        defer { reopened.cancelOperations() }
        reopened.editFeature(feature)
        XCTAssertEqual(reopened.command?.profileJoinTargets, [right, left, middle])
        reopened.makeProfileJoinPrimary(left)
        XCTAssertEqual(reopened.command?.profileJoinTargets, [left, right, middle])
        await reopened.previewAndAssert()
        XCTAssertEqual(reopened.previewScopedProfileJoin?.primary, left)
        XCTAssertEqual(reopened.part.active[right.bodyId], BodyVersion(right.bodyId, feature))
    }

    @MainActor func testJoinKeepsTheAbsorbedStocksVerifiedDrawingHole() async throws {
        let service = geometry
        let history = makeHistory(geometry: service)
        let first = try await stock("Primary Stock", x: 0, side: 4, in: history, using: service)
        let secondary = try await stock("Drilled Stock", x: 8, side: 4, in: history, using: service)
        let body = try XCTUnwrap(history.current.versions[secondary])
        let cap = try await body.planarFace(normal: SIMD3(0, 0, 1), offset: 4, geometry: service)
        let frame = try await service.frame(of: cap, on: body.scene.solid)
        let center = SIMD3<Double>(11, 2, 4)
        let relative = center - frame.origin
        let hole = try HoleParameters(frame: frame, center: Point2(simd_dot(relative, frame.xDirection),
                                                                  simd_dot(relative, frame.yDirection)),
                                      diameter: 1, depth: .throughAll)
        let drilled = try await add(.hole(hole), inputs: [.target(secondary), .face(secondary, cap)], to: history)
        let incoming = BodyVersion(secondary.bodyId, drilled.id)
        let sketch = try await add(Feature.rectSketch(Point2(3, 1), Point2(9, 3), offset: 1), to: history)
        let join = try await add(.extrude(.init(distance: 2, mode: .join, multipleTargets: true)),
                                 inputs: [.profile(sketch.id), .target(first), .target(incoming)], to: history)
        let result = try XCTUnwrap(history.current.versions[BodyVersion(first.bodyId, join.id)])
        XCTAssertTrue(BodyFeatureGraph(of: result, in: history.current).contains(incoming))
        let notes = try await ShopDrawingHoles.resolve(for: result, in: history.current, using: service)
        let note = try XCTUnwrap(notes.first { $0.id == drilled.id })
        XCTAssertNil(note.issue, note.issue ?? "")
        assertDistance(try XCTUnwrap(note.centers.first?.world), center, accuracy: 1e-7)
        XCTAssertNil(history.current.active[secondary.bodyId])
    }

    @MainActor private func stock(_ name: String, x: Double, side: Double, rgba: [Double]? = nil, in history: PartHistory,
                                 using geometry: GeometryService) async throws -> BodyVersion {
        let blank = try await geometry.box(width: side, depth: side, height: side)
        let placed = try await geometry.transform(blank, by: .init(translation: SIMD3(x, 0, 0)))
        return try await addImportedBody(placed, name: name, rgba: rgba, to: history, geometry: geometry).0
    }

    @MainActor private func click(_ point: SIMD3<Double>, in viewport: DrawableViewport, camera: Camera,
                                  frame: CGRect, window: NSWindow) throws {
        viewport.update(increasedContrast: false, light: false)
        let matrix = camera.matrix(aspect: Float(frame.width / frame.height), relativeTo: camera.center)
        let screen = try XCTUnwrap(camera.screenPoint(point, matrix: matrix, size: frame.size))
        let local = CGPoint(x: screen.x, y: viewport.isFlipped ? screen.y : frame.height - screen.y)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: viewport.convert(local, to: nil),
                                            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        viewport.mouseDown(with: try event(.leftMouseDown))
        viewport.mouseUp(with: try event(.leftMouseUp))
    }
}
