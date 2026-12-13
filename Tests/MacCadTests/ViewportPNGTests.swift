import CoreGraphics
import Foundation
import ImageIO
import MacCadSketch
import UniformTypeIdentifiers
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class ViewportPNGTests: XCTestCase {
    @MainActor func testViewportPNGPreservesOffsetsBodyColorsAndPresetPrecedence() async throws {
        let service = geometry
        let scene = try await service.scene(for: service.box(width: 12, depth: 8, height: 4))
        let left = SIMD3<Double>(-14, 0, 0), right = SIMD3<Double>(14, 0, 0)
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: scene.properties.minimum + left, maximum: scene.properties.maximum + right)
        let viewport = CGSize(width: 245, height: 155)
        let red = SIMD3<Float>(0.9, 0.15, 0.11)
        let snapshot = ViewportPNG.Snapshot(bodies: [
            .init(mesh: scene.mesh, color: red, offset: left),
            .init(mesh: scene.mesh, color: red, preset: .steel, offset: right)
        ], camera: camera, viewportSize: viewport, light: true)
        let destination = try temporaryFolder().appendingPathComponent("Solid View.png")
        try await ViewportPNG.write(snapshot, resolution: .viewport, to: destination)

        let source = try XCTUnwrap(CGImageSourceCreateWithURL(destination as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.png.identifier)
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(image.width, Int(viewport.width))
        XCTAssertEqual(image.height, Int(viewport.height))
        let pixels = try rgba(image)
        let corner = sample(pixels, image: image, x: 0, y: 0)
        XCTAssertGreaterThan(corner.x, 230)
        XCTAssertEqual(corner.w, 255)
        let midBody = (scene.properties.minimum + scene.properties.maximum) / 2
        let matrix = camera.matrix(aspect: Float(viewport.width / viewport.height), relativeTo: camera.center)
        let redPoint = try XCTUnwrap(camera.screenPoint(midBody + left, matrix: matrix, size: viewport))
        let steelPoint = try XCTUnwrap(camera.screenPoint(midBody + right, matrix: matrix, size: viewport))
        let redPixel = sample(pixels, image: image, x: Int(redPoint.x), y: image.height / 2)
        let steel = sample(pixels, image: image, x: Int(steelPoint.x), y: image.height / 2)
        XCTAssertGreaterThan(Int(redPixel.x) - Int(redPixel.z), 90)
        XCTAssertGreaterThan(Int(steel.z) - Int(steel.x), 12)
        XCTAssertEqual(steel.w, 255)
    }

    @MainActor func testViewportPNGPreservesBlueprintSplitAndNativeSectionCap() async throws {
        let service = geometry
        let solid = try await service.box(width: 22, depth: 15, height: 10)
        let scene = try await service.scene(for: solid)
        let height = (scene.properties.minimum.z + scene.properties.maximum.z) / 2
        let section = ViewportSection(axis: .z, offset: height, keepPositive: false)
        let surface = try await service.section(of: solid, origin: section.origin, normal: section.normal)
        let cap = try XCTUnwrap(surface)
        let body = BodyVersion(CADID(), CADID())
        let capGeometry = ViewportSectionGeometry(surfaces: [.init(body: body, surface: cap)])
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        let bodies: [ViewportPNG.Body] = [.init(mesh: scene.mesh, color: SIMD3(0.92, 0.11, 0.13))]
        let viewport = CGSize(width: 256, height: 256)
        let snapshot = ViewportPNG.Snapshot(bodies: bodies, camera: camera, viewportSize: viewport, blueprintSplit: 0.5,
                                            section: section, sectionGeometry: capGeometry)
        let image = try await ViewportPNG.image(snapshot, resolution: .viewport)
        let pixels = try rgba(image)
        let left = sample(pixels, image: image, x: 104, y: 128)
        let right = sample(pixels, image: image, x: 152, y: 128)
        XCTAssertGreaterThan(Int(left.x) - Int(left.y), 100, "The left pane keeps the shaded solid.")
        XCTAssertGreaterThan(Int(right.y) - Int(right.z), 35, "The right pane shows the hatched native cap.")

        // The mark crosses the divider. Keep every pixel of the shaded pane intact.
        let marked = ViewportPNG.Snapshot(bodies: bodies, camera: camera, viewportSize: viewport, blueprintSplit: 0.5,
                                          section: section, sectionGeometry: capGeometry, centroidMarker: cap.centroid)
        let output = try await ViewportPNG.image(marked, resolution: .viewport)
        let markedPixels = try rgba(output)
        for y in 0..<output.height {
            let start = y * output.width * 4
            XCTAssertTrue(markedPixels[start..<(start + 128 * 4)].elementsEqual(pixels[start..<(start + 128 * 4)]))
        }
        let arm = sample(markedPixels, image: output, x: 135, y: 128)
        XCTAssertGreaterThan(Int(arm.z) - Int(arm.x), 80, "The cyan reticle should cross the section centroid.")

        let axes = try XCTUnwrap(capGeometry.principalMarker(focusing: body.bodyId))
        let withAxes = ViewportPNG.Snapshot(bodies: bodies, camera: camera, viewportSize: viewport, blueprintSplit: 0.5,
                                           section: section, sectionGeometry: capGeometry, principalMarker: axes)
        let plotted = try await ViewportPNG.image(withAxes, resolution: .viewport)
        let plottedPixels = try rgba(plotted)
        for y in 0..<plotted.height {
            let start = y * plotted.width * 4
            XCTAssertTrue(plottedPixels[start..<(start + 128 * 4)].elementsEqual(pixels[start..<(start + 128 * 4)]))
        }
        let cyan = sample(plottedPixels, image: plotted, x: 167, y: 128)
        XCTAssertGreaterThan(Int(cyan.z) - Int(cyan.x), 80)
        let gold = (133...174).map { sample(plottedPixels, image: plotted, x: 128, y: $0) }
        let dashes = gold.filter { Int($0.x) - Int($0.z) > 100 }
        XCTAssertGreaterThan(dashes.count, 6)
        XCTAssertLessThan(dashes.count, gold.count - 3)

        let uncapped = ViewportPNG.Snapshot(bodies: bodies, camera: camera, viewportSize: viewport, blueprintSplit: 0.5,
                                            section: section)
        let reference = try await ViewportPNG.image(uncapped, resolution: .viewport)
        let exposedFloor = try sample(rgba(reference), image: reference, x: 152, y: 128)
        XCTAssertGreaterThan(Int(exposedFloor.z), Int(exposedFloor.y))
    }

    @MainActor func testFixedSizePNGAddsFrameWithoutChangingPerspectiveDepth() async throws {
        let service = geometry
        let scene = try await service.scene(for: service.box(width: 12, depth: 9, height: 5))
        var camera = Camera()
        camera.projection = .perspective
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        let size = CGSize(width: 270, height: 270)
        camera.pan(horizontal: 21, vertical: -13, viewport: size)
        let framing = ViewportRenderer.CaptureFraming(sourceAspect: 1, outputAspect: 1920.0 / 1080.0)
        let projection = camera.matrix(aspect: 1, relativeTo: camera.center)
        let point = SIMD4(SIMD3<Float>(scene.properties.maximum - camera.center), 1)
        let originalClip = projection * point
        let expandedClip = framing.transform(projection) * point
        XCTAssertEqual(expandedClip.z, originalClip.z)
        XCTAssertEqual(expandedClip.w, originalClip.w)
        XCTAssertEqual(expandedClip.y, originalClip.y)
        XCTAssertEqual(expandedClip.x, originalClip.x * (1080.0 / 1920.0), accuracy: 1e-6)

        let snapshot = ViewportPNG.Snapshot(bodies: [.init(mesh: scene.mesh)], camera: camera, viewportSize: size)
        let hd = try await ViewportPNG.image(snapshot, resolution: .hd)
        let uhd = try await ViewportPNG.image(snapshot, resolution: .uhd)
        XCTAssertEqual(hd.width, 1920)
        XCTAssertEqual(hd.height, 1080)
        XCTAssertEqual(uhd.width, 3840)
        XCTAssertEqual(uhd.height, 2160)
    }

    @MainActor func testCanceledPNGInstallationPreservesExistingDestinationAndCleansStage() async throws {
        let service = geometry
        let scene = try await service.scene(for: service.box(width: 12, depth: 9, height: 5))
        var camera = Camera()
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        let snapshot = ViewportPNG.Snapshot(bodies: [.init(mesh: scene.mesh)], camera: camera,
                                            viewportSize: CGSize(width: 152, height: 120))
        let folder = try temporaryFolder()
        let destination = folder.appendingPathComponent("Existing.png")
        let existing = Data("previous destination".utf8)
        try existing.write(to: destination)
        do {
            try await ViewportPNG.write(snapshot, resolution: .viewport, to: destination, beforeReplacement: { throw CancellationError() })
            XCTFail("A canceled export must not replace an existing PNG.")
        } catch is CancellationError {}
        XCTAssertEqual(try Data(contentsOf: destination), existing)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["Existing.png"])
    }

    private func rgba(_ image: CGImage) throws -> [UInt8] {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let info = CGBitmapInfo.byteOrder32Big.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue))
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try pixels.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: image.width, height: image.height,
                                                  bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
                                                  bitmapInfo: info.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return pixels
    }

    private func sample(_ pixels: [UInt8], image: CGImage, x: Int, y: Int) -> SIMD4<UInt8> {
        let index = (y * image.width + x) * 4
        return SIMD4(pixels[index], pixels[index + 1], pixels[index + 2], pixels[index + 3])
    }
}
