import CoreGraphics
import MacCadCore
import simd
import XCTest
@testable import MacCad

final class BodyRotationHandleTests: XCTestCase {
    private let size = CGSize(width: 800, height: 600)
    private let worldAxes = BodyPlacementHandles.Axis.allCases.map(\.vector)

    func testOrthographicPositiveAndNegativeAnglesUnwrapAcrossWholeTurns() throws {
        let camera = try makeCamera(projection: .orthographic, yaw: -.pi / 2, pitch: .pi / 2)
        let pivot = SIMD3<Double>(5, -6, 2)
        let handles = BodyRotationHandles(camera: camera, viewportSize: size, pivot: pivot, axes: worldAxes)
        XCTAssertEqual(handles.rings.map(\.axis), [.z])
        let ring = try XCTUnwrap(handles.rings.first)
        XCTAssertEqual(handles.hitTest(ring.labelPoint), .z)
        XCTAssertNil(handles.hitTest(try project(pivot, in: camera)))

        func point(_ degrees: Double) throws -> CGPoint {
            let radians = degrees * .pi / 180
            return try project(pivot + 24 * SIMD3(cos(radians), sin(radians), 0), in: camera)
        }
        let start = try point(170)
        var drag = try XCTUnwrap(handles.beginDrag(on: .z, at: start))
        XCTAssertEqual(try XCTUnwrap(drag.angle(to: start)), 0, accuracy: 1e-12)
        for degrees in [190.0, 250, 330, 430, 510, 530] {
            XCTAssertEqual(try XCTUnwrap(drag.angle(to: point(degrees))), (degrees - 170) * .pi / 180, accuracy: 1e-10)
        }
        XCTAssertNil(drag.angle(to: try project(pivot, in: camera)))
        XCTAssertEqual(try XCTUnwrap(drag.angle(to: point(505))), 335 * .pi / 180, accuracy: 1e-10)

        var clockwise = try XCTUnwrap(handles.beginDrag(on: .z, at: point(-170)))
        XCTAssertEqual(try XCTUnwrap(clockwise.angle(to: point(-200))), -.pi / 6, accuracy: 1e-10)
    }

    func testPerspectiveTiltedRingAtLargeWorldOriginUsesExactPlaneAngles() throws {
        let center = SIMD3<Double>(850_000_000.125, -830_000_000.75, 905_000_000.5)
        let camera = try makeCamera(projection: .perspective, yaw: -0.75, pitch: 0.53, center: center)
        let pivot = center + SIMD3(22, -9, 13)
        let normal = simd_normalize(SIMD3<Double>(0.6, -0.35, 0.72))
        let u = simd_normalize(simd_cross(SIMD3(0, 0, 1), normal)), v = simd_cross(normal, u)
        let axes = [2 * normal, worldAxes[1], worldAxes[2]]
        let handles = BodyRotationHandles(camera: camera, viewportSize: size, pivot: pivot, axes: axes)
        let ring = try XCTUnwrap(handles.rings.first { $0.axis == .x })
        XCTAssertEqual(handles.hitTest(ring.labelPoint), .x)

        func point(_ radians: Double, radius: Double = 28) throws -> CGPoint {
            try project(pivot + radius * (cos(radians) * u + sin(radians) * v), in: camera)
        }
        var drag = try XCTUnwrap(handles.beginDrag(on: .x, at: point(0.31)))
        XCTAssertEqual(try XCTUnwrap(drag.angle(to: point(1.82))), 1.51, accuracy: 1e-8)
        XCTAssertNil(drag.angle(to: CGPoint(x: CGFloat.nan, y: 0)))
        XCTAssertNil(drag.angle(to: try point(2.17, radius: 0.01)))
        XCTAssertEqual(try XCTUnwrap(drag.angle(to: point(1.18, radius: 40))), 0.87, accuracy: 1e-8)
    }

    func testEdgeOnAndCoincidentAxesAndClippedSegments() throws {
        let camera = try makeCamera(projection: .orthographic, yaw: -.pi / 2, pitch: .pi / 2)
        let aligned = BodyRotationHandles(camera: camera, viewportSize: size, pivot: .zero, axes: worldAxes)
        XCTAssertEqual(aligned.rings.map(\.axis), [.z])
        XCTAssertNil(aligned.beginDrag(on: .x, at: CGPoint(x: 449, y: 300)))

        let coincident = BodyRotationHandles(camera: camera, viewportSize: size, pivot: .zero,
                                             axes: [worldAxes[2], worldAxes[1], worldAxes[2]])
        XCTAssertEqual(coincident.rings.map(\.axis), [.x, .z])
        for ring in coincident.rings { XCTAssertEqual(coincident.hitTest(ring.labelPoint), ring.axis) }

        let nearEdge = BodyRotationHandles(camera: camera, viewportSize: size, pivot: SIMD3(-95, 58, 0), axes: worldAxes)
        let ring = try XCTUnwrap(nearEdge.rings.first)
        XCTAssertTrue((1..<64).contains(ring.segments.count))
        for point in ring.segments.flatMap({ [$0.start, $0.end] }) {
            XCTAssertTrue((-1e-8...size.width + 1e-8).contains(point.x))
            XCTAssertTrue((-1e-8...size.height + 1e-8).contains(point.y))
        }
        XCTAssertEqual(nearEdge.hitTest(ring.labelPoint), .z)
        XCTAssertTrue(BodyRotationHandles(camera: camera, viewportSize: .zero, pivot: .zero, axes: worldAxes).rings.isEmpty)
    }

    private func project(_ world: SIMD3<Double>, in camera: Camera) throws -> CGPoint {
        let matrix = ViewportClip.preciseTransform(camera.matrix(aspect: Float(size.width / size.height), relativeTo: camera.center))
        return try XCTUnwrap(ViewportClip.screenPoint(matrix * SIMD4(world - camera.center, 1), size: size, clipDepth: true))
    }

    private func makeCamera(projection: SavedCameraView.Pose.Projection, yaw: Float, pitch: Float,
                            center: SIMD3<Double> = .zero) throws -> Camera {
        try Camera(savedPose: .init(yaw: yaw, pitch: pitch, center: center, radius: 75, scale: 0.9, projection: projection))
    }
}
