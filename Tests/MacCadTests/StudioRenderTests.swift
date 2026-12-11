import CoreGraphics
import Foundation
import ImageIO
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class StudioRenderTests: XCTestCase {
    @MainActor func testStudioLiveRenderPathMatchesPNGAndRestoresLegacyPixels() async throws {
        let scene = try await box()
        var camera = Camera()
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        let size = CGSize(width: 220, height: 164)
        let body = ViewportPNG.Body(mesh: scene.mesh, color: SIMD3(0.25, 0.62, 0.83))
        let renderer = try ViewportRenderer()
        try renderer.setMeshes([scene.mesh], colors: [body.color])

        func capture(_ studio: StudioSettings?) async throws -> Raster {
            let background = StudioSettings.clearColor(studio, light: false, increasedContrast: false)
            let image = try await renderer.captureViewport(width: Int(size.width), height: Int(size.height), camera: camera,
                                                           framing: nil, blueprintSplit: nil, section: nil,
                                                           clearColor: background, contourWidth: 1, studio: studio)
            return try Raster(image)
        }
        let legacy = try await capture(nil)
        let studio = StudioSettings(lightRig: .rim, lightRotation: 40, exposure: 0.6, finish: .powder, backdrop: .paper)
        let preview = try await capture(studio)
        let snapshot = ViewportPNG.Snapshot(bodies: [body], camera: camera, viewportSize: size, studio: studio)
        let png = try await Raster(ViewportPNG.image(snapshot, resolution: .viewport))
        XCTAssertEqual(preview.bytes, png.bytes)
        XCTAssertEqual(preview.pixel(atX: 0, y: 0), SIMD4(231, 233, 237, 255))
        XCTAssertNotEqual(preview.center, legacy.center)
        let returned = try await capture(nil)
        XCTAssertEqual(returned.bytes, legacy.bytes)
    }

    @MainActor func testStudioExposureWorldRotationAndPresetChangeNativeSurfacePixels() async throws {
        let scene = try await box()
        var camera = Camera()
        camera.angles = Camera.Orientation.front.angles
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        let size = CGSize(width: 218, height: 152)
        let body = ViewportPNG.Body(mesh: scene.mesh, color: SIMD3(repeating: 0.55))
        func surface(_ studio: StudioSettings) async throws -> SIMD4<UInt8> {
            let input = ViewportPNG.Snapshot(bodies: [body], camera: camera, viewportSize: size, studio: studio)
            return try await Raster(ViewportPNG.image(input, resolution: .viewport)).center
        }
        let dark = try await surface(.init(exposure: -1.5))
        let bright = try await surface(.init(exposure: 1.5))
        XCTAssertGreaterThan(Int(bright.y) - Int(dark.y), 50)
        let facing = try await surface(.init())
        let rotated = try await surface(.init(lightRotation: 180))
        XCTAssertGreaterThan(Int(facing.y) - Int(rotated.y), 12)
        let rim = try await surface(.init(lightRig: .rim))
        let warm = try await surface(.init(lightRig: .warm))
        XCTAssertNotEqual(rim, facing)
        XCTAssertNotEqual(warm, rim)
        XCTAssertGreaterThan(Int(warm.x) - Int(warm.z), Int(facing.x) - Int(facing.z))
    }

    @MainActor func testStudioFinishUsesImportedColorOrNeutralAndRespectsExplicitPreset() async throws {
        let scene = try await box()
        let left = SIMD3<Double>(-18, 0, 0), right = SIMD3<Double>(18, 0, 0)
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: scene.properties.minimum + left, maximum: scene.properties.maximum + right)
        let size = CGSize(width: 260, height: 184)
        let red = SIMD3<Float>(0.86, 0.11, 0.15)
        let bodies: [ViewportPNG.Body] = [
            .init(mesh: scene.mesh, color: red, offset: left), .init(mesh: scene.mesh, color: red, preset: .steel, offset: right)
        ]
        let center = (scene.properties.minimum + scene.properties.maximum) / 2
        let projection = camera.matrix(aspect: Float(size.width / size.height), relativeTo: camera.center)
        let defaultBody = try XCTUnwrap(camera.screenPoint(center + left, matrix: projection, size: size))
        let steelBody = try XCTUnwrap(camera.screenPoint(center + right, matrix: projection, size: size))
        func render(_ finish: StudioSettings.Finish) async throws -> Raster {
            let input = ViewportPNG.Snapshot(bodies: bodies, camera: camera, viewportSize: size, studio: .init(finish: finish))
            return try await Raster(ViewportPNG.image(input, resolution: .viewport))
        }
        let original = try await render(.original)
        let metallic = try await render(.metallic)
        let powder = try await render(.powder)
        let middle = Int(size.height) / 2
        let redOriginal = original.pixel(atX: Int(defaultBody.x), y: middle)
        let neutral = metallic.pixel(atX: Int(defaultBody.x), y: middle)
        let redPowder = powder.pixel(atX: Int(defaultBody.x), y: middle)
        XCTAssertGreaterThan(Int(redOriginal.x) - Int(redOriginal.z), 90)
        XCTAssertGreaterThan(Int(redPowder.x) - Int(redPowder.z), 90)
        XCTAssertLessThan(abs(Int(neutral.x) - Int(neutral.z)), 35)
        let steelX = Int(steelBody.x)
        XCTAssertEqual(original.pixel(atX: steelX, y: middle), metallic.pixel(atX: steelX, y: middle))
        XCTAssertEqual(original.pixel(atX: steelX, y: middle), powder.pixel(atX: steelX, y: middle))
    }

    @MainActor func testStudioTransparentExportPreservesOpaqueBodiesAndVisibleBackdrop() async throws {
        let scene = try await box()
        var camera = Camera()
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        let size = CGSize(width: 176, height: 128)
        let studio = StudioSettings(backdrop: .sand, transparentPNG: true)
        let liveBackdrop = StudioSettings.clearColor(studio, light: false, increasedContrast: false)
        XCTAssertEqual(liveBackdrop.alpha, 1)
        XCTAssertEqual(liveBackdrop.red, 232.0 / 255, accuracy: 1e-8)
        let snapshot = ViewportPNG.Snapshot(bodies: [.init(mesh: scene.mesh)], camera: camera, viewportSize: size, studio: studio)
        let path = try temporaryFolder().appendingPathComponent("Transparent.png")
        try await ViewportPNG.write(snapshot, resolution: .viewport, to: path)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(path as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let raster = try Raster(image)
        XCTAssertEqual(raster.pixel(atX: 0, y: 0), SIMD4(repeating: 0))
        XCTAssertEqual(raster.center.w, 255)
    }

    private func box() async throws -> SolidScene {
        let service = geometry
        return try await service.scene(for: service.box(width: 24, depth: 14, height: 9))
    }

    private struct Raster {
        let bytes: [UInt8]
        let width: Int
        let height: Int

        init(_ image: CGImage) throws {
            width = image.width; height = image.height
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let info = CGBitmapInfo.byteOrder32Big.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue))
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            try pixels.withUnsafeMutableBytes { data in
                let context = try XCTUnwrap(CGContext(data: data.baseAddress, width: image.width, height: image.height,
                                                      bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
                                                      bitmapInfo: info.rawValue))
                context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
            bytes = pixels
        }

        var center: SIMD4<UInt8> { pixel(atX: width / 2, y: height / 2) }

        func pixel(atX x: Int, y: Int) -> SIMD4<UInt8> {
            let index = (y * width + x) * 4
            return SIMD4(bytes[index], bytes[index + 1], bytes[index + 2], bytes[index + 3])
        }
    }
}
