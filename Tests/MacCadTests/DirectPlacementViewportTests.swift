import AppKit
import MacCadCore
import MacCadSketch
import simd
import XCTest
@testable import MacCad

final class DirectPlacementViewportTests: XCTestCase {
    @MainActor func testMetalRotationMatchesExactSolidWithSharedMeshAndLargeWorldCoordinates() async throws {
        let service = geometry, stock = try await service.box(width: 76, depth: 22, height: 14)
        let origin = SIMD3<Double>(96_000, -94_000, 81_000)
        let translated = try await service.transform(stock, by: .init(rotation: .zero, translation: origin))
        let initial = try await service.scene(for: translated), pivot = origin + SIMD3(15, 4, 3)
        let angle = Double.pi / 2
        let turned = try await service.transform(translated, by: .init(rotation: SIMD3(0, 0, angle), translation: .zero,
                                                                      pivot: .custom(pivot)))
        let exact = try await service.scene(for: turned), otherOffset = SIMD3<Double>(15, 80, 0)
        let colors: [SIMD3<Float>?] = [SIMD3(0.93, 0.26, 0.1), SIMD3(0.1, 0.4, 0.92)]
        var camera = Camera()
        camera.fit(minimum: origin - SIMD3(12, 20, 0), maximum: origin + SIMD3(100, 125, 16))
        let renderer = try ViewportRenderer()
        func pixels() async throws -> [UInt8] {
            let image = try await renderer.captureViewport(width: 640, height: 420, camera: camera, framing: nil,
                                                           blueprintSplit: nil, section: nil,
                                                           clearColor: ViewportRenderer.background, contourWidth: 1)
            return Array(try XCTUnwrap(image.dataProvider?.data) as Data)
        }
        func changedPixels(_ a: [UInt8], _ b: [UInt8]) -> Int {
            stride(from: 0, to: a.count, by: 4).count { index in
                (0..<3).contains { abs(Int(a[index + $0]) - Int(b[index + $0])) > 4 }
            }
        }

        try renderer.setMeshes([initial.mesh, initial.mesh], colors: colors)
        renderer.setBodyOffsets([.zero, otherOffset])
        let before = try await pixels()
        renderer.setBodyRotation(.init(pivot: pivot, axis: SIMD3(0, 0, 1), angle: angle), for: 0)
        let ghost = try await pixels()
        renderer.setBodyRotation(nil, for: nil)
        let restored = try await pixels()
        XCTAssertEqual(restored, before)
        try renderer.setMeshes([exact.mesh, initial.mesh], colors: colors)
        renderer.setBodyOffsets([.zero, otherOffset])
        let native = try await pixels()
        XCTAssertGreaterThan(changedPixels(before, native), 3_000)
        XCTAssertLessThan(changedPixels(ghost, native), 250)
    }

    @MainActor func testPointerRoutesThroughTransientBodyOffsetThenNativePreview() async throws {
        let service = geometry
        let (history, body, _) = try await makeStockHistory(size: Point2(20, 12), thickness: 4, geometry: service)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        let frame = NSRect(x: 0, y: 0, width: 640, height: 420)
        let (window, viewport) = try hostViewport(document, size: frame.size)
        defer { window.close(); document.cancelOperations() }
        let baseline = document.part.package.manifest
        document.beginCommand(.transform)
        document.orient(.top, animated: false)
        viewport.update(increasedContrast: false, light: false)

        let guide = try XCTUnwrap(document.directBodyPlacementGuide), camera = document.camera
        let layout = try XCTUnwrap(viewport.placementHandles(camera: camera, size: frame.size))
        let handle = try XCTUnwrap(layout.handles.first { $0.axis == .x })
        let matrix = camera.matrix(aspect: Float(frame.width / frame.height), relativeTo: camera.center)
        let start = try XCTUnwrap(camera.screenPoint(guide.origin, matrix: matrix, size: frame.size))
        let end = try XCTUnwrap(camera.screenPoint(guide.origin + SIMD3(15, 0, 0), matrix: matrix, size: frame.size))
        let target = CGPoint(x: handle.tip.x + end.x - start.x, y: handle.tip.y + end.y - start.y)
        let startPt = viewport.localPoint(forScreen: handle.tip), endPt = viewport.localPoint(forScreen: target)

        try viewport.sendMouse(.leftMouseDown, at: startPt, in: window)
        XCTAssertEqual(document.directBodyPlacementActiveAxis, 0)
        try viewport.sendMouse(.leftMouseDragged, at: endPt, in: window)
        XCTAssertEqual(document.directBodyPlacementDelta.x, 15, accuracy: 1e-6)
        XCTAssertEqual(document.directBodyPlacementDelta.y, 0)
        XCTAssertEqual(document.part.package.manifest, baseline); XCTAssertFalse(document.isWorking)
        let uploadCount = viewport.meshUploadCount
        viewport.update(increasedContrast: false, light: false)
        XCTAssertEqual(viewport.meshUploadCount, uploadCount)
        document.cancelCommand()
        XCTAssertNotNil(document.command); XCTAssertEqual(document.directBodyPlacementDelta, .zero)
        try viewport.sendMouse(.leftMouseUp, at: endPt, in: window)
        XCTAssertEqual(document.part.package.manifest, baseline)

        try viewport.drag(from: startPt, to: endPt, in: window)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertEqual(try document.firstPreviewBody().scene.properties.minimum.x, 15, accuracy: 1e-6)
        document.applyPreview()
        XCTAssertEqual(try document.firstBody().id, body.id)
        XCTAssertEqual(try document.firstBody().scene.properties.volume, 960, accuracy: 1e-7)
        document.undo()
        XCTAssertEqual(try document.firstBody().version, body.version)
    }

    @MainActor func testPointerTracksRotatedXAxisAroundWorldPointThenAppliesExactSolid() async throws {
        let service = geometry
        let (history, body, _) = try await makeStockHistory(size: Point2(20, 12), thickness: 4, geometry: service)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        let frame = NSRect(x: 0, y: 0, width: 640, height: 420)
        let (window, viewport) = try hostViewport(document, size: frame.size)
        defer { window.close(); document.cancelOperations() }

        let baseline = document.part.package.manifest
        document.beginCommand(.transform)
        document.changeCommand {
            $0.loadTransformPivot(.custom(SIMD3(3, 4, 1)), unit: document.unit)
            $0.rotation = ["0", "0", "90"]
            $0.translation = ["7", "-5", "2"]
        }
        await document.previewAndAssert()
        document.orient(.front, animated: false)
        viewport.update(increasedContrast: false, light: false)
        let camera = document.camera, guide = try XCTUnwrap(document.directBodyPlacementGuide)
        let rings = try XCTUnwrap(viewport.rotationHandles(camera: camera, size: frame.size))
        let arrows = try XCTUnwrap(viewport.placementHandles(camera: camera, size: frame.size))
        let ring = try XCTUnwrap(rings.rings.first(where: { $0.axis == .x }))
        let start = try XCTUnwrap(([ring.labelPoint] + ring.segments.map(\.start)).first {
            rings.hitTest($0) == .x && arrows.axis(at: $0) == nil
        })
        let pivot = try XCTUnwrap(guide.rotationPivot), axis = guide.rotationAxes[0]
        let matrix = camera.matrix(aspect: Float(frame.width / frame.height), relativeTo: camera.center)
        let point = try XCTUnwrap(camera.point(onPlaneAt: pivot, normal: axis, under: start, size: frame.size, matrix: matrix))
        let rotatedPoint = pivot + simd_quatd(angle: .pi / 2, axis: axis).act(point - pivot)
        let finish = try XCTUnwrap(camera.screenPoint(rotatedPoint, matrix: matrix, size: frame.size))
        let startPt = viewport.localPoint(forScreen: start), finishPt = viewport.localPoint(forScreen: finish)

        let uploadCount = viewport.meshUploadCount
        try viewport.sendMouse(.leftMouseDown, at: startPt, in: window)
        XCTAssertEqual(document.directBodyRotationActiveAxis, 0)
        try viewport.sendMouse(.leftMouseDragged, at: finishPt, in: window)
        XCTAssertEqual(try XCTUnwrap(document.directBodyPlacementWorldRotation?.angle), .pi / 2, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(document.directBodyRotationAngle), .pi / 2, accuracy: 1e-6)
        viewport.update(increasedContrast: false, light: false)
        XCTAssertEqual(viewport.meshUploadCount, uploadCount); XCTAssertFalse(document.isWorking)
        XCTAssertThrowsError(try viewport.pngSnapshot())
        document.cancelCommand()
        try viewport.sendMouse(.leftMouseUp, at: finishPt, in: window)
        XCTAssertNil(document.directBodyPlacementWorldRotation); XCTAssertNil(document.directBodyRotationAngle)
        XCTAssertEqual(document.part.package.manifest, baseline)

        try viewport.drag(from: startPt, to: finishPt, in: window)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let result = try document.firstPreviewBody()
        XCTAssertLessThan(simd_distance(result.scene.properties.minimum, SIMD3(9, -4, -1)), 1e-5)
        XCTAssertLessThan(simd_distance(result.scene.properties.maximum, SIMD3(13, 16, 11)), 1e-5)
        XCTAssertEqual(result.scene.properties.volume, 960, accuracy: 1e-7)
        document.applyPreview()
        XCTAssertEqual(try document.firstBody().id, body.id)
        let file = try temporaryFolder().appendingPathComponent("Rotated Body.maccad")
        let saved = await document.savePart(to: file, asCopy: true).value
        XCTAssertTrue(saved, document.error ?? "")
        let reopened = try await openDocument(at: file, geometry: service)
        defer { reopened.cancelOperations() }
        let restored = try reopened.firstBody()
        XCTAssertEqual(restored.id, body.id)
        XCTAssertLessThan(simd_distance(restored.scene.properties.minimum, result.scene.properties.minimum), 1e-8)
        XCTAssertLessThan(simd_distance(restored.scene.properties.maximum, result.scene.properties.maximum), 1e-8)
        document.undo()
        XCTAssertEqual(try document.firstBody().version, body.version)
    }
}
