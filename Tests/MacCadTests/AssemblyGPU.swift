import CoreGraphics
import CryptoKit
import Foundation
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class AssemblyGPU: XCTestCase {
    // Opt in with TEST_RUNNER_MACCAD_GPU_REPORT set to an absolute output file.
    // Timings include Metal completion and image readback. No displays or PNG encoding.
    @MainActor func testAssemblyRenderBenchmark() async throws {
        guard let path = ProcessInfo.processInfo.environment["MACCAD_GPU_REPORT"] else {
            throw XCTSkip("Set MACCAD_GPU_REPORT to benchmark the two complete assemblies.")
        }
        var results = [[String: Any]]()
        for name in ["204 Monarch Toolroom Lathe", "218 Aurelia Chronograph"] {
            let file = name + ".maccad"
            let url = try temporaryFolder().appendingPathComponent(file)
            try FileManager.default.copyItem(at: fixtures.deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Examples").appendingPathComponent(file), to: url)
            let doc = try await openDocument(at: url)
            let bodies = doc.part.visibleBodies
            XCTAssertFalse(bodies.isEmpty)
            let meshes = bodies.map(\.scene.mesh)
            let renderer = try ViewportRenderer()
            let clock = ContinuousClock()
            var report: [String: Any] = ["assembly": name, "bodies": bodies.count,
                                        "vertices": meshes.reduce(0) { $0 + $1.vertices.count }]
            let start = clock.now
            try renderer.setMeshes(meshes)
            report["uploadMS"] = milliseconds(start.duration(to: clock.now))
            let lo = bodies.reduce(SIMD3<Double>(repeating: .infinity)) { simd_min($0, $1.scene.properties.minimum) }
            let hi = bodies.reduce(SIMD3<Double>(repeating: -.infinity)) { simd_max($0, $1.scene.properties.maximum) }
            let center = (lo + hi) / 2, side = simd_length(hi - lo) * 1.02
            var camera = Camera()
            camera.fit(minimum: lo, maximum: hi)
            let parts = meshes.map { ViewportRenderer.PresentationBody(mesh: $0, offset: .zero, color: SIMD3(0.3, 0.6, 0.9)) }
            let view = ViewportRenderer.PresentationView(origin: center, right: simd_normalize(SIMD3(1, 1, 0)),
                towardViewer: simd_normalize(SIMD3(1, -1, 1)),
                bounds: CGRect(x: -side/2, y: -side/2, width: side, height: side),
                depth: (-side)...side, width: 2200, height: 2200)
            var signatures = [String]()
            for mode in ["presentation", "shaded", "studio"] {
                var times = [Double]()
                for i in 0..<13 {
                    var anchors: [SIMD2<Double>?] = []
                    let start = clock.now
                    let image: CGImage
                    if mode == "presentation" {
                        let frame = try await renderer.capturePresentation(parts, view: view)
                        anchors = frame.visibleAnchors
                        image = frame.image
                    } else {
                        let studio = mode == "studio" ? StudioSettings(lightRig: .gallery, showsGroundShadow: true) : nil
                        if studio != nil {
                            let spin = ViewportRenderer.BodyRotation(pivot: center, axis: SIMD3(0,0,1), angle: 0.02 * Double(i + 1))
                            renderer.setBodyTransforms(offsets: [], rotations: Dictionary(uniqueKeysWithValues: meshes.indices.map { ($0, spin) }))
                        } else {
                            camera.angles.x += 0.02
                        }
                        image = try await renderer.captureViewport(width: 1920, height: 1080, camera: camera,
                            framing: nil, blueprintSplit: nil, section: nil, clearColor: .init(red: 0, green: 0, blue: 0, alpha: 1),
                            contourWidth: 1, studio: studio)
                    }
                    let elapsed = milliseconds(start.duration(to: clock.now))
                    if i == 0 { report[mode + "FirstMS"] = elapsed }
                    if i >= 2 { times.append(elapsed) }
                    if i == 12 {
                        var digest = SHA256()
                        digest.update(data: try XCTUnwrap(image.dataProvider?.data) as Data)
                        if !anchors.isEmpty {
                            let count = anchors.compactMap { $0 }.count
                            XCTAssertGreaterThan(count, 0)
                            report["anchors"] = count
                            digest.update(data: try JSONEncoder().encode(anchors))
                        }
                        signatures.append(Data(digest.finalize()).base64EncodedString())
                    }
                }
                report[mode] = times
            }
            report["batchFrames"] = renderer.batchDrawCount
            report["gpuAnchors"] = renderer.gpuAnchorPassCount
            report["signatures"] = signatures
            results.append(report)
            try JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys])
                .write(to: URL(fileURLWithPath: path), options: .atomic)
        }
    }

    private func milliseconds(_ time: Duration) -> Double {
        Double(time.components.seconds) * 1000 + Double(time.components.attoseconds) / 1e15
    }

    @MainActor func testCapturedImagesOwnTheirPixelsAcrossFramesAndRendererTeardown() async throws {
        func capture(width: Int) async throws -> [CGImage] {
            let renderer = try ViewportRenderer()
            var frames = [CGImage]()
            for red in [0.0, 1.0] {
                frames.append(try await renderer.captureViewport(width: width, height: 128, camera: Camera(),
                    framing: nil, blueprintSplit: nil, section: nil,
                    clearColor: .init(red: red, green: 0, blue: 0, alpha: 1), contourWidth: 1))
            }
            return frames
        }
        // Exercise the shared buffer and the unaligned texture fallback.
        for width in [256, 257] {
            let frames = try await capture(width: width)
            for (i, image) in frames.enumerated() {
                let data = try XCTUnwrap(image.dataProvider?.data) as Data
                XCTAssertEqual(image.bytesPerRow, width * 4)
                XCTAssertEqual(data.count, width * 128 * 4)
                XCTAssertEqual(Array(data.prefix(4)), [0, 0, i == 0 ? 0 : 255, 255])
            }
        }
    }

    @MainActor func testVisibleLeadersAgreeWithReferenceScan() async throws {
        let service = geometry
        let mesh = try await service.scene(for: service.box(width: 1, depth: 1, height: 1)).mesh
        let renderer = try ViewportRenderer()
        // High-byte IDs, one-pixel edges, equal distances above and below center,
        // partially clipped bodies, and a completely occluded occurrence.
        let parts = (0..<258).map { i in
            ViewportRenderer.PresentationBody(mesh: mesh,
                offset: SIMD3(Double(i % 16) * 2, Double(i / 16) * 2, 0), color: SIMD3(0.1, 0.3, 0.6))
        }
        let items = parts + [.init(mesh: mesh, offset: SIMD3(0, 0, -2), color: .zero)]
        for (w, h) in [(33, 34), (194, 191), (4096, 11), (29, 4096)] {
            let view = ViewportRenderer.PresentationView(origin: .zero, right: SIMD3(1,0,0), towardViewer: SIMD3(0,0,1),
                bounds: CGRect(x: 0, y: 0, width: 32, height: 34), depth: -5...5, width: w, height: h)
            renderer.allowsGPUAnchors = false
            let cpu = try await renderer.capturePresentation(items, view: view)
            renderer.allowsGPUAnchors = true
            let gpu = try await renderer.capturePresentation(items, view: view)
            XCTAssertEqual(gpu.visibleAnchors, cpu.visibleAnchors)
            XCTAssertNil(gpu.visibleAnchors.last!)
            if w == 194 { XCTAssertNotNil(gpu.visibleAnchors[256]) }
        }
        XCTAssertEqual(renderer.gpuAnchorPassCount, 4)
        _ = try await renderer.capturePresentation(items, view: .init(origin: .zero, right: SIMD3(1,0,0),
            towardViewer: SIMD3(0,0,1), bounds: CGRect(x: 0, y: 0, width: 32, height: 34), depth: -5...5,
            width: 256, height: 256), includesAnchors: false)
        XCTAssertEqual(renderer.gpuAnchorPassCount, 4)
    }

    @MainActor func testAssemblyBatchPreservesMaterialsMotionAndFallbacks() async throws {
        let service = geometry
        let mesh = try await service.scene(for: service.box(width: 72, depth: 48, height: 12)).mesh
        let renderer = try ViewportRenderer()
        let meshes = Array(repeating: mesh, count: 80)
        try renderer.setMeshes(meshes)
        var camera = Camera()
        camera.fit(minimum: .zero, maximum: SIMD3(880, 608, 20))
        let offsets = meshes.indices.map { SIMD3(Double($0 % 10) * 88, Double($0 / 10) * 76, 0) }
        renderer.bodyAppearance.presets = [0: .brass, 20: .anodizedBlue, 46: .knurledSteel, 77: .cobaltMetallic]
        let spin = ViewportRenderer.BodyRotation(pivot: SIMD3(36, 24, 6), axis: SIMD3(0, 0, 1), angle: 0.25)
        renderer.setBodyTransforms(offsets: offsets, rotations: [12: spin, 77: spin])
        func frame(_ studio: StudioSettings?) async throws -> Data {
            let image = try await renderer.captureViewport(width: 640, height: 480, camera: camera, framing: nil,
                blueprintSplit: nil, section: nil, clearColor: ViewportRenderer.background, contourWidth: 1, studio: studio)
            return try XCTUnwrap(image.dataProvider?.data) as Data
        }
        let studio = StudioSettings(lightRig: .gallery, showsGroundShadow: true)
        // The first frame also submits the packing pass. Once its queue
        // drains, subsequent frames must draw from the finished batch.
        _ = try await frame(nil)
        let initialDraws = renderer.batchDrawCount
        for settings in [nil, studio] {
            renderer.allowsAssemblyBatch = false
            let reference = try await frame(settings)
            renderer.allowsAssemblyBatch = true
            let batched = try await frame(settings)
            XCTAssertTrue(reference == batched)
        }
        XCTAssertEqual(renderer.batchDrawCount, initialDraws + 2)
        renderer.bodyAppearance.presets[0] = .glass
        _ = try await frame(studio)
        XCTAssertEqual(renderer.batchDrawCount, initialDraws + 2)
        renderer.bodyAppearance.presets = [:]
        try renderer.setMesh(mesh)
        _ = try await frame(nil)
        XCTAssertEqual(renderer.batchDrawCount, initialDraws + 2)
    }
}
