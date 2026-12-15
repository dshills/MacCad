import CoreGraphics
import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class StudioAmbientOcclusionTests: XCTestCase {
    @MainActor func testStudioOcclusionDeepensRecessWithoutShadingBackgroundOrShadow() async throws {
        let fixture = try await recess()
        let size = CGSize(width: 426, height: 360)
        let before = try await render(fixture, size: size, occlusion: false)
        let after = try await render(fixture, size: size, occlusion: true)
        let near = try fixture.pixel(at: fixture.nearWall, size: size)
        let far = try fixture.pixel(at: fixture.openFloor, size: size)
        let recessDrop = before.brightness(near) - after.brightness(near)
        let openDrop = before.brightness(far) - after.brightness(far)
        XCTAssertGreaterThan(recessDrop, 3, "A nearby upright surface should shade the floor of the recess.")
        XCTAssertGreaterThan(recessDrop - openDrop, 2)

        var changedAlpha = 0, changedBackground = 0, shadowPixels = 0
        for offset in stride(from: 0, to: before.bytes.count, by: 4) {
            let alpha = before.bytes[offset + 3]
            if alpha != after.bytes[offset + 3] { changedAlpha += 1 }
            if (1..<255).contains(alpha), before.bytes[offset..<(offset + 3)].allSatisfy({ $0 == 0 }) {
                shadowPixels += 1
            }
            if alpha < 255 && before.bytes[offset..<(offset + 4)] != after.bytes[offset..<(offset + 4)] { changedBackground += 1 }
        }
        XCTAssertGreaterThan(shadowPixels, 100, "The fixture should render a semitransparent ground shadow.")
        XCTAssertEqual(changedAlpha, 0)
        XCTAssertEqual(changedBackground, 0)
    }

    @MainActor func testStudioOcclusionUsesCurrentCutCapAndDiscardsRemovedWall() async throws {
        let fixture = try await recess()
        let size = CGSize(width: 426, height: 360)
        let section = ViewportSection(axis: .y, offset: fixture.wall.properties.minimum.y - 0.1, keepPositive: false)
        let cap = try await geometry.section(of: fixture.base.solid, origin: section.origin, normal: section.normal)
        let capGeometry = ViewportSectionGeometry(surfaces: [.init(body: BodyVersion(CADID(), CADID()), surface: try XCTUnwrap(cap))])
        let before = try await render(fixture, size: size, occlusion: false, section: section, cap: capGeometry)
        let after = try await render(fixture, size: size, occlusion: true, section: section, cap: capGeometry)
        let near = try fixture.pixel(at: fixture.nearWall, size: size)
        XCTAssertEqual(before.brightness(near), after.brightness(near), accuracy: 1,
                       "Geometry removed by the section must leave no occlusion on the retained floor.")
        XCTAssertEqual(before.bytes.count, after.bytes.count)
        XCTAssertGreaterThan(after.bytes.enumerated().filter { $0.offset % 4 == 3 && $0.element == 255 }.count, 5_000)
    }

    @MainActor func testStudioOcclusionCacheRetainsAppearanceChangesAndInvalidatesCameraPanAndPlacement() async throws {
        let fixture = try await recess()
        let renderer = try ViewportRenderer()
        try renderer.setMeshes(fixture.bodies.map(\.mesh))
        let size = CGSize(width: 224, height: 180)
        var camera = fixture.camera
        var studio = StudioSettings(showsAmbientOcclusion: true)
        func capture() async throws -> CGImage {
            let background = StudioSettings.clearColor(studio, light: false, increasedContrast: false)
            return try await renderer.captureViewport(width: Int(size.width), height: Int(size.height), camera: camera,
                                                      framing: nil, blueprintSplit: nil, section: nil,
                                                      clearColor: background, contourWidth: 1, studio: studio)
        }
        _ = try await capture()
        XCTAssertEqual(renderer.studioAmbientOcclusionPassCount, 1)
        studio.exposure = 1
        _ = try await capture()
        XCTAssertEqual(renderer.studioAmbientOcclusionPassCount, 1)

        camera.pan(horizontal: 14, vertical: -7, viewport: size)
        _ = try await capture()
        XCTAssertEqual(renderer.studioAmbientOcclusionPassCount, 2)
        camera.projection = .perspective
        _ = try await capture()
        XCTAssertEqual(renderer.studioAmbientOcclusionPassCount, 3)
        renderer.setBodyOffsets([.zero, SIMD3(0, -2, 0)])
        _ = try await capture()
        XCTAssertEqual(renderer.studioAmbientOcclusionPassCount, 4)
        XCTAssertEqual(StudioAmbientOcclusion.dimensions(width: 3840, height: 2160), SIMD2(720, 405))
        XCTAssertEqual(StudioAmbientOcclusion.dimensions(width: 640, height: 480), SIMD2(320, 240))
    }

    private struct Recess {
        let base: SolidScene
        let wall: SolidScene
        let camera: Camera
        let nearWall: SIMD3<Double>
        let openFloor: SIMD3<Double>

        var bodies: [ViewportPNG.Body] {
            [.init(mesh: base.mesh, color: SIMD3(0.67, 0.72, 0.75)), .init(mesh: wall.mesh, color: SIMD3(0.67, 0.72, 0.75))]
        }

        func pixel(at point: SIMD3<Double>, size: CGSize) throws -> CGPoint {
            let projection = camera.matrix(aspect: Float(size.width / size.height), relativeTo: camera.center)
            return try XCTUnwrap(camera.screenPoint(point, matrix: projection, size: size))
        }
    }

    private func recess(isolation: isolated (any Actor)? = #isolation) async throws -> Recess {
        let service = geometry
        let base = try await service.scene(for: service.box(width: 70, depth: 55, height: 5))
        let upright = try await service.scene(for: service.box(width: 54, depth: 5, height: 26))
        let b = base.properties
        let wallOrigin = SIMD3(b.minimum.x + 8, b.maximum.y - 14, b.maximum.z)
        let placed = try await service.transform(upright.solid, by: .init(translation: wallOrigin - upright.properties.minimum))
        let wall = try await service.scene(for: placed)
        var camera = Camera()
        camera.fit(minimum: b.minimum, maximum: simd_max(b.maximum, wall.properties.maximum))
        let middleX = (b.minimum.x + b.maximum.x) / 2
        return Recess(base: base, wall: wall, camera: camera,
                      nearWall: SIMD3(middleX, wallOrigin.y - 1.0, b.maximum.z),
                      openFloor: SIMD3(middleX, wallOrigin.y - 17, b.maximum.z))
    }

    @MainActor private func render(_ fixture: Recess, size: CGSize, occlusion: Bool, section: ViewportSection? = nil,
                                   cap: ViewportSectionGeometry? = nil) async throws -> Pixels {
        let studio = StudioSettings(transparentPNG: true, showsGroundShadow: true, showsAmbientOcclusion: occlusion)
        let snapshot = ViewportPNG.Snapshot(bodies: fixture.bodies, camera: fixture.camera, viewportSize: size,
                                            section: section, sectionGeometry: cap, studio: studio)
        return try await Pixels(ViewportPNG.image(snapshot, resolution: .viewport))
    }

    private struct Pixels {
        let bytes: Data
        let width: Int
        let height: Int

        init(_ image: CGImage) throws {
            width = image.width; height = image.height
            XCTAssertEqual(image.bytesPerRow, width * 4)
            // ViewportPNG constructs this image directly from top-down Metal BGRA bytes.
            bytes = try XCTUnwrap(image.dataProvider?.data) as Data
        }

        func brightness(_ point: CGPoint) -> Double {
            let x = Int(point.x.rounded()), y = Int(point.y.rounded())
            guard (1..<(width - 1)).contains(x), (1..<(height - 1)).contains(y) else {
                XCTFail("The surface probe is outside the rendered image."); return 0
            }
            var sum = 0.0
            for row in (y - 1)...(y + 1) {
                for column in (x - 1)...(x + 1) {
                    let index = (row * width + column) * 4
                    sum += 0.0722 * Double(bytes[index]) + 0.7152 * Double(bytes[index + 1]) + 0.2126 * Double(bytes[index + 2])
                }
            }
            return sum / 9
        }
    }
}
