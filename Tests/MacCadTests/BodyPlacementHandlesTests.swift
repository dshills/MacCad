import CoreGraphics
import simd
import XCTest
@testable import MacCad
import MacCadCore

final class BodyPlacementHandlesTests: XCTestCase {
    private let size = CGSize(width: 800, height: 600)
    private var aspect: Float { Float(size.width / size.height) }

    func testAllOrthographicArrowsPointToPositiveWorldAxesAndKeepSignedDistance() throws {
        let camera = try makeCamera(projection: .orthographic)
        let anchor = camera.center + SIMD3(8, -2, 1)
        let handles = BodyPlacementHandles(camera: camera, center: anchor, size: size, aspect: aspect)
        XCTAssertEqual(handles.handles.map(\.axis), [.x, .y, .z])
        for handle in handles.handles {
            let axis = handle.axis.vector
            let start = try project(anchor, in: camera)
            let positive = try project(anchor + 10 * axis, in: camera)
            let arrow = SIMD2(Double(handle.tip.x - start.x), Double(handle.tip.y - start.y))
            let expected = SIMD2(Double(positive.x - start.x), Double(positive.y - start.y))
            XCTAssertGreaterThan(simd_dot(arrow, expected), 0)
            XCTAssertEqual(handles.axis(at: handle.tip), handle.axis)

            let down = try project(anchor + 4 * axis, in: camera)
            let drag = try XCTUnwrap(handles.beginDrag(on: handle.axis, at: down))
            XCTAssertEqual(try XCTUnwrap(drag.distance(to: down)), 0, accuracy: 1e-12)
            XCTAssertEqual(try XCTUnwrap(drag.distance(to: positive)), 6, accuracy: 1e-8)
            let negative = try project(anchor - 6 * axis, in: camera)
            XCTAssertEqual(try XCTUnwrap(drag.distance(to: negative)), -10, accuracy: 1e-8)

            let perpendicular = SIMD2(-arrow.y, arrow.x) / simd_length(arrow)
            let drift = CGPoint(x: Double(positive.x) + 7 * perpendicular.x, y: Double(positive.y) + 7 * perpendicular.y)
            XCTAssertEqual(try XCTUnwrap(drag.distance(to: drift)), 6, accuracy: 1e-8)
        }
    }

    func testPerspectiveDragUsesExactNonlinearWorldProjectionAtLargeOrigin() throws {
        let cameraCenter = SIMD3<Double>(900_000_123.25, -880_000_037.125, 750_000_037.75)
        let camera = try makeCamera(projection: .perspective, center: cameraCenter)
        let anchor = cameraCenter + SIMD3(19, -7, 11)
        let handles = BodyPlacementHandles(camera: camera, center: anchor, size: size, aspect: aspect)
        let arrow = try XCTUnwrap(handles.handles.first { $0.axis == .x })
        XCTAssertEqual(handles.axis(at: arrow.tip), .x)

        let down = try project(anchor + SIMD3(31, 0, 0), in: camera)
        let positive = try project(anchor + SIMD3(56, 0, 0), in: camera)
        let negative = try project(anchor + SIMD3(5, 0, 0), in: camera)
        let drag = try XCTUnwrap(handles.beginDrag(on: .x, at: down))
        XCTAssertEqual(try XCTUnwrap(drag.distance(to: positive)), 25, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(drag.distance(to: negative)), -26, accuracy: 1e-8)
        let positivePixels = hypot(positive.x - down.x, positive.y - down.y)
        let negativePixels = hypot(negative.x - down.x, negative.y - down.y)
        XCTAssertGreaterThan(abs(positivePixels / 25 - negativePixels / 26), 0.1,
                             "Perspective must change screen scale across these equal-length steps.")

        let dx = arrow.tip.x - arrow.start.x, dy = arrow.tip.y - arrow.start.y
        let horizon = CGPoint(x: arrow.start.x - dx * 1e6, y: arrow.start.y - dy * 1e6)
        XCTAssertNil(drag.distance(to: horizon))
        XCTAssertNil(drag.distance(to: CGPoint(x: CGFloat.nan, y: 0)))
    }

    func testViewAlignedAxesCannotCaptureAndCollinearArrowsRemainSeparate() throws {
        var camera = try makeCamera(projection: .orthographic)
        camera.angles = Camera.Orientation.right.angles
        let aligned = BodyPlacementHandles(camera: camera, center: camera.center, size: size)
        XCTAssertEqual(aligned.handles.map(\.axis), [.y, .z])
        XCTAssertNil(aligned.beginDrag(on: .x, at: CGPoint(x: 400, y: 300)))
        XCTAssertNil(aligned.axis(at: CGPoint(x: 400, y: 300)))

        camera.angles = SIMD2(-.pi / 4, 0)
        let collinear = BodyPlacementHandles(camera: camera, center: camera.center, size: size)
        let x = try XCTUnwrap(collinear.handles.first { $0.axis == .x })
        let y = try XCTUnwrap(collinear.handles.first { $0.axis == .y })
        XCTAssertEqual(x.tip.y, y.tip.y, accuracy: 1e-10)
        XCTAssertGreaterThan(abs(x.tip.x - y.tip.x), 20)
        XCTAssertEqual(collinear.axis(at: x.tip), .x)
        XCTAssertEqual(collinear.axis(at: y.tip), .y)
        XCTAssertTrue(BodyPlacementHandles(camera: camera, center: camera.center, size: .zero).handles.isEmpty)
    }

    private func project(_ world: SIMD3<Double>, in camera: Camera) throws -> CGPoint {
        let matrix = ViewportClip.preciseTransform(camera.matrix(aspect: aspect, relativeTo: camera.center))
        return try XCTUnwrap(ViewportClip.screenPoint(matrix * SIMD4(world - camera.center, 1), size: size, clipDepth: true))
    }

    private func makeCamera(projection: SavedCameraView.Pose.Projection, center: SIMD3<Double> = .zero) throws -> Camera {
        try Camera(savedPose: .init(yaw: -.pi / 4, pitch: 0.62, center: center, radius: 96, scale: 0.8,
                                    projection: projection))
    }
}
