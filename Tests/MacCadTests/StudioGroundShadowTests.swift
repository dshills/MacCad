import CoreGraphics
import Foundation
import ImageIO
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class StudioGroundShadowTests: XCTestCase {
    @MainActor func testStudioGroundShadowKeepsTransparentBackgroundAndDoesNotPaintSolids() async throws {
        let scene = try await stockScene()
        var camera = Camera()
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        let size = CGSize(width: 256, height: 220)
        let body = ViewportPNG.Body(mesh: scene.mesh)
        let clean = ViewportPNG.Snapshot(bodies: [body], camera: camera, viewportSize: size,
                                         studio: .init(transparentPNG: true))
        let before = try await Pixels(ViewportPNG.image(clean, resolution: .viewport))
        let snapshot = ViewportPNG.Snapshot(bodies: [body], camera: camera, viewportSize: size,
                                            studio: .init(transparentPNG: true, showsGroundShadow: true))
        let file = try temporaryFolder().appendingPathComponent("Product.png")
        try await ViewportPNG.write(snapshot, resolution: .viewport, to: file)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
        let output = try Pixels(XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil)))
        XCTAssertEqual(output.alpha(x: 0, y: 0), 0)
        XCTAssertGreaterThan(output.partialAlphaCount(), 100)
        var changedSolidPixels = 0
        for pixel in stride(from: 0, to: before.bytes.count, by: 4) where before.bytes[pixel + 3] == 255 {
            let matches = (0..<3).allSatisfy { abs(Int(before.bytes[pixel + $0]) - Int(output.bytes[pixel + $0])) <= 1 }
            if !matches || output.bytes[pixel + 3] != 255 { changedSolidPixels += 1 }
        }
        XCTAssertEqual(changedSolidPixels, 0, "The receiver must stay behind every visible solid pixel.")
    }

    @MainActor func testStudioGroundShadowCachesThroughOrbitAndExposureAndFollowsPlacedScope() async throws {
        let scene = try await stockScene()
        let renderer = try ViewportRenderer()
        try renderer.setMeshes([scene.mesh])
        var camera = Camera()
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        var studio = StudioSettings(transparentPNG: true, showsGroundShadow: true)
        let first = try await render(renderer, camera: camera, studio: studio)
        XCTAssertEqual(renderer.studioGroundShadowMaskPassCount, 1)
        XCTAssertGreaterThan(first.partialAlphaCount(), 100)

        camera.orbit(horizontal: 16, vertical: -9)
        studio.exposure = 1
        let orbited = try await render(renderer, camera: camera, studio: studio)
        XCTAssertGreaterThan(orbited.partialAlphaCount(), 100)
        XCTAssertEqual(renderer.studioGroundShadowMaskPassCount, 1)

        renderer.setBodyOffsets([SIMD3(2, 3, 1)])
        _ = try await render(renderer, camera: camera, studio: studio)
        XCTAssertEqual(renderer.studioGroundShadowMaskPassCount, 2)

        camera.angles = Camera.Orientation.bottom.angles
        let below = try await render(renderer, camera: camera, studio: studio)
        XCTAssertEqual(below.partialAlphaCount(), 0)
        XCTAssertEqual(renderer.studioGroundShadowMaskPassCount, 2)
    }

    @MainActor func testStudioGroundShadowClipsCasterTrianglesAndDoesNotLeaveHiddenGhosts() async throws {
        let service = geometry
        let solid = try await service.box(width: 18, depth: 12, height: 14)
        let scene = try await service.scene(for: solid)
        let offset = SIMD3<Double>(39, 0, 0)
        let second = try await service.transform(solid, by: .init(translation: offset))
        let renderer = try ViewportRenderer()
        try renderer.setMeshes([scene.mesh, scene.mesh])
        renderer.setBodyOffsets([.zero, offset])
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum + offset)
        let studio = StudioSettings(transparentPNG: true, showsGroundShadow: true)
        let all = try await render(renderer, camera: camera, studio: studio)
        let matrix = camera.matrix(aspect: 1, relativeTo: camera.center)
        let probe = scene.properties.maximum + offset - SIMD3<Double>(2, 0, 0)
        let right = try XCTUnwrap(camera.screenPoint(probe, matrix: matrix, size: CGSize(width: all.width, height: all.height)))
        XCTAssertGreaterThan(all.partialAlphaCount(startingAtX: Int(right.x)), 10)

        let section = ViewportSection(axis: .x, offset: scene.properties.minimum.x + offset.x + 4, keepPositive: false)
        let surface = try await service.section(of: second, origin: section.origin, normal: section.normal)
        let cap = try XCTUnwrap(surface)
        try renderer.setSection(.init(surfaces: [.init(body: BodyVersion(CADID(), CADID()), surface: cap)]))
        let cut = try await render(renderer, camera: camera, studio: studio, section: section)
        XCTAssertEqual(renderer.studioGroundShadowMaskPassCount, 2)
        XCTAssertGreaterThan(cut.partialAlphaCount(), 0)
        XCTAssertEqual(cut.partialAlphaCount(startingAtX: Int(right.x)), 0)

        try renderer.setMeshes([scene.mesh])
        try renderer.setSection(nil)
        let hidden = try await render(renderer, camera: camera, studio: studio)
        XCTAssertEqual(renderer.studioGroundShadowMaskPassCount, 3)
        XCTAssertEqual(hidden.partialAlphaCount(startingAtX: Int(right.x)), 0)
    }

    @MainActor private func render(_ renderer: ViewportRenderer, camera: Camera, studio: StudioSettings,
                                   section: ViewportSection? = nil) async throws -> Pixels {
        let background = StudioSettings.clearColor(studio, light: false, increasedContrast: false, forPNG: true)
        let image = try await renderer.captureViewport(width: 256, height: 256, camera: camera, framing: nil,
                                                       blueprintSplit: nil, section: section, clearColor: background,
                                                       contourWidth: 1, studio: studio)
        return try Pixels(image)
    }

    private func stockScene() async throws -> SolidScene {
        let service = geometry
        return try await service.scene(for: service.box(width: 24, depth: 16, height: 18))
    }

    private struct Pixels {
        let bytes: [UInt8]
        let width: Int
        let height: Int

        init(_ image: CGImage) throws {
            width = image.width; height = image.height
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let info = CGBitmapInfo.byteOrder32Big.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue))
            var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
            try pixels.withUnsafeMutableBytes { data in
                let context = try XCTUnwrap(CGContext(data: data.baseAddress, width: image.width, height: image.height,
                                                      bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
                                                      bitmapInfo: info.rawValue))
                context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
            bytes = pixels
        }

        func alpha(x: Int, y: Int) -> UInt8 { bytes[(y * width + x) * 4 + 3] }

        func partialAlphaCount(startingAtX start: Int = 0) -> Int {
            var count = 0
            for y in 0..<height {
                for x in min(width, max(0, start))..<width where (1..<255).contains(alpha(x: x, y: y)) { count += 1 }
            }
            return count
        }
    }
}
