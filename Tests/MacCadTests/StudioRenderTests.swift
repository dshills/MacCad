import CoreGraphics
import Metal
import Foundation
import ImageIO
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

private typealias Raster = TestRaster

final class StudioRenderTests: XCTestCase {
    // MOD-74/77. A pen-up traverse must stay clear, even in reverse. Sample the
    // shader's address for physical points on the sheet to catch inverted UVs.
    @MainActor func testWritingBankRegistrationAndProgressiveInk() async throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        let paths: PenArtwork.Lines = [[[-24,8],[24,8]],[[24,-8],[-24,-8]]]
        let design = try XCTUnwrap(WritingMachine.solve(.init(lines: paths, samples: 120)).first)
        try await WritingMachine.install(design, in: doc, revision: doc.part.package.manifest.revision, preview: false)
        let bank = try XCTUnwrap(doc.part.package.manifest.compoundMotion?.writingBank)
        let bodies = doc.part.assembledBodies
        XCTAssertNil(StudioDecal.writingInk(bank, through: 0, on: bodies))
        XCTAssertNil(StudioDecal.writingInk(bank, through: 360, on: []))
        for angle in [180.0, -180, 720] {
            let decal = try XCTUnwrap(StudioDecal.writingInk(bank, through: angle, on: bodies))
            let mesh = try XCTUnwrap(bodies.first(where: { $0.id == decal.body })?.scene.mesh)
            let placement = try XCTUnwrap(StudioDecalPlacement(decal, mesh: mesh))
            func printed(_ x: Double, _ y: Double) -> Bool {
                let world = SIMD3<Double>(x, y - 102, WritingBank.paperZ)
                let p = SIMD4<Float>(SIMD3<Float>(world - mesh.origin), 1)
                let i = Int(dot(placement.u, p) * Float(decal.width))
                let j = Int(dot(placement.v, p) * Float(decal.height))
                guard (0..<decal.width).contains(i), (0..<decal.height).contains(j) else { return false }
                return decal.pixels[(j * decal.width + i) * 4 + 3] > 128
            }
            XCTAssertEqual(printed(0, 8), angle > 0)
            XCTAssertEqual(printed(0, -8), angle != 180)
            XCTAssertFalse(printed(24, 0))
        }
    }

    // UI-34. Exercise the actual live drawable pipeline, including a new first pass after an orbit.
    @MainActor func testLiveRefinementAveragesLinearLightAndRestartsOnPassOne() throws {
        try XCTSkipUnless(StudioSettings.rayTracingSupported)
        let renderer = try ViewportRenderer()
        let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 9, height: 7, mipmapped: false)
        spec.storageMode = .shared
        spec.usage = .renderTarget
        let drawable = try XCTUnwrap(renderer.device.makeTexture(descriptor: spec))
        func sample(_ index: Int, _ color: MTLClearColor) throws -> [UInt8] {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = drawable
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = color
            pass.colorAttachments[0].storeAction = .store
            let target = try XCTUnwrap(renderer.beginRefining(pass))
            let command = try XCTUnwrap(renderer.queue.makeCommandBuffer())
            let encoder = try XCTUnwrap(command.makeRenderCommandEncoder(descriptor: pass))
            encoder.endEncoding()
            XCTAssertTrue(renderer.refine(index, on: command, into: target))
            command.commit()
            command.waitUntilCompleted()
            XCTAssertEqual(command.status, .completed)
            var pixel = [UInt8](repeating: 0, count: 4)
            drawable.getBytes(&pixel, bytesPerRow: 4, from: MTLRegionMake2D(8, 6, 1, 1), mipmapLevel: 0)
            return pixel
        }
        XCTAssertEqual(try sample(1, MTLClearColorMake(1, 0, 0, 1)), [0, 0, 255, 255])
        let mixed = try sample(2, MTLClearColorMake(0, 0, 1, 1))
        for channel in [0, 2] { XCTAssertEqual(Int(mixed[channel]), 188, accuracy: 1) }
        XCTAssertEqual(try sample(1, MTLClearColorMake(0, 1, 0, 1)), [0, 255, 0, 255])
    }

    @MainActor func testInteractivePreviewKeepsDirectRaysWithoutChangingSavedQuality() throws {
        var studio = StudioSettings.Preset.interactive.settings
        XCTAssertEqual(studio.rayTracing, StudioSettings.rayTracingSupported)
        studio.rayTracing = true
        let saved = try studio.snapshot(), quick = studio.movingPreview(visibleBodies: 1)
        XCTAssertTrue(quick.rayTracing); XCTAssertEqual(quick.lighting.shadowSamples, 1)
        XCTAssertEqual(quick.lighting.reflectionSamples, 1); XCTAssertEqual(quick.reflectionDepth, 1)
        XCTAssertFalse(quick.reflectionShadows); XCTAssertFalse(quick.showsAmbientOcclusion)
        let dense = studio.movingPreview(visibleBodies: 1_749)
        XCTAssertFalse(dense.rayTracing || dense.showsAmbientOcclusion)
        XCTAssertEqual(dense.focalLengthMM, studio.focalLengthMM)
        XCTAssertEqual(dense.lightRig, studio.lightRig)
        XCTAssertEqual(dense.environment, studio.environment)
        XCTAssertEqual(studio, StudioSettings(saved: saved)); XCTAssertEqual(studio.reflectionDepth, 2)
        XCTAssertGreaterThan(studio.lighting.reflectionSamples, 1)
        let real = try XCTUnwrap(ModelLighting.realism.settings(light: false, edges: false))
        XCTAssertEqual(real.pathSamples, StudioSettings.rayTracingSupported ? 12 : 0)
        XCTAssertFalse(real.movingPreview(visibleBodies: 1).rayTracing)
        XCTAssertEqual(real.rayTracing, StudioSettings.rayTracingSupported)
        let plate = StudioSettings.Preset.illustration.settings
        XCTAssertEqual(try StudioSettings(saved: plate.snapshot()), plate); XCTAssertTrue(plate.showsModelEdges)
    }

    @MainActor func testProgressivePathExportUsesSavedSampleBudgetAndResetsBetweenShots() async throws {
        var studio = StudioSettings.Preset.pathTrace.settings
        let saved = try studio.snapshot()
        XCTAssertEqual(saved.pathSamples, 16); XCTAssertEqual(StudioSettings(saved: saved), studio)
        studio.pathSamples = 65
        XCTAssertThrowsError(try studio.snapshot())
        studio.pathSamples = 0
        XCTAssertNil(try studio.snapshot().pathSamples)
        try XCTSkipUnless(StudioSettings.rayTracingSupported)
        let scene = try await box(), renderer = try ViewportRenderer()
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        try renderer.setMeshes([scene.mesh, scene.mesh])
        renderer.setBodyOffsets([.zero, SIMD3(14, 0, 9)])
        studio.transparentPNG = true
        var progress: [Int] = []
        var firstProof: CGImage?
        func render(_ count: Int, preview: ViewportRenderer.PathPreview? = nil) async throws -> Raster {
            studio.pathSamples = count
            let clear = StudioSettings.clearColor(studio, light: false, increasedContrast: false, forPNG: true)
            return try await Raster(renderer.captureViewport(width: 160, height: 128, camera: camera, framing: nil,
                blueprintSplit: nil, section: nil, clearColor: clear, contourWidth: 1, studio: studio, preview: preview))
        }
        let preview = try await render(0), first = try await render(1)
        let progressive = try await render(8) { index, frame in
            progress.append(index)
            if index == 1 { firstProof = frame }
        }
        let repeatShot = try await render(8)
        XCTAssertEqual(progress, [1, 4]); XCTAssertTrue(try Raster(XCTUnwrap(firstProof)).bytes == first.bytes)
        XCTAssertNotEqual(first.bytes, preview.bytes); XCTAssertNotEqual(progressive.bytes, first.bytes)
        XCTAssertTrue(progressive.bytes == repeatShot.bytes); XCTAssertEqual(progressive.pixel(atX: 0, y: 0).w, 0)
        XCTAssertEqual(progressive.center.w, 255); XCTAssertEqual(renderer.traceBuildCount, 1)
    }

    @MainActor func testShowreelRunsCompoundDriveThroughCameraHoldsWithoutChangingDocument() async throws {
        let (history, _, _) = try await makeStockHistory(thickness: 7)
        var package = history.current.package
        let id = try XCTUnwrap(history.current.assembledBodies.first?.id)
        package.manifest.compoundMotion = CompoundMotion(joints: [
            .init(name: "Wheel", axis: [0,0,1], pivot: .zero, ratios: [1,0,0], linear: false, bodies: [id])
        ])
        let doc = try await openDocument(copyOf: package)
        defer { doc.cancelOperations() }
        doc.toggleStudio()
        for (index, angle) in [0, 1, 2].enumerated() {
            doc.orient(to: .init(Float(angle), 0), animated: false)
            try doc.saveCameraView(named: "Shot \(index)")
        }
        let saved = doc.part.package.manifest, camera = doc.camera
        let movie = try MotionMovie(document: doc, mode: .showreel, seconds: 3, fps: 24,
                                    viewFractions: [0, 0.25, 1], holdPercent: 40, driveTurns: -1)
        XCTAssertEqual(movie.frameCount, 72)
        XCTAssertEqual(movie.pathPose(0.23)?.0, movie.pathPose(0.30)?.0)
        XCTAssertEqual(movie.pathPose(1)?.0, camera)
        let motion = try XCTUnwrap(movie.motions(at: 0.25)[id])
        XCTAssertEqual(motion.angle * motion.axis.z, -.pi / 2, accuracy: 1e-8)
        XCTAssertNotEqual(movie.motions(at: 0.23)[id]?.angle, movie.motions(at: 0.30)[id]?.angle)
        let image = try await movie.image(at: 18)
        XCTAssertEqual(image.width, 1920)
        XCTAssertNil(doc.compoundState)
        XCTAssertEqual(doc.camera, camera)
        XCTAssertEqual(doc.part.package.manifest.revision, saved.revision)
        for fractions in [[0, 0.25], [0, 0, 1], [0, 0.001, 1], [0, 0.8, 0.1]] {
            XCTAssertThrowsError(try MotionMovie(document: doc, mode: .showreel, seconds: 1, fps: 12, viewFractions: fractions))
        }
        XCTAssertThrowsError(try MotionMovie(document: doc, mode: .compound, seconds: 1, fps: 12, holdPercent: 15))
        XCTAssertThrowsError(try MotionMovie(document: doc, mode: .storyboard, seconds: 1, fps: 12, driveTurns: 1))
    }

    @MainActor func testStudioPathInterpolatesCameraLensAndExplosionWithoutChangingDocument() async throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        await doc.openTemplate(.parametricBox).value
        doc.toggleStudio()
        doc.studioSettings.focalLengthMM = 40
        doc.studioSettings.depthOfField = true
        doc.studioSettings.focusOffsetMM = -5
        doc.studioSettings.lightRotation = 170
        doc.orient(to: .init(3, 0), animated: false)
        try doc.saveCameraView(named: "Start")
        XCTAssertThrowsError(try MotionMovie(document: doc, mode: .storyboard, seconds: 1, fps: 12))
        doc.orient(to: .init(-3, 0.5), animated: false)
        doc.setProjection(.perspective, animated: false)
        doc.studioSettings.focalLengthMM = 100
        doc.studioSettings.focusOffsetMM = 3
        doc.studioSettings.lightRotation = -170
        try doc.saveCameraView(named: "Finish")
        let camera = doc.camera, manifest = doc.part.package.manifest, ids = manifest.savedCameraViews.map(\.id)
        let movie = try MotionMovie(document: doc, mode: .storyboard, seconds: 1, fps: 12, viewIDs: ids.reversed())
        XCTAssertThrowsError(try MotionMovie(document: doc, mode: .cinematic, seconds: 1, fps: 12, viewIDs: ids))
        XCTAssertThrowsError(try MotionMovie(document: doc, mode: .storyboard, seconds: 1, fps: 12, viewIDs: [ids[0], CADID()]))
        XCTAssertEqual(try XCTUnwrap(movie.pathPose(0)).0, camera)
        let (mid, rig) = try XCTUnwrap(movie.pathPose(0.5))
        XCTAssertEqual(abs(mid.angles.x), .pi, accuracy: 0.0001); XCTAssertEqual(mid.perspectiveAmount, 0.5)
        XCTAssertEqual(rig.focalLengthMM, 70); XCTAssertEqual(rig.focusOffsetMM, -1)
        XCTAssertEqual(abs(rig.lightRotation), 180)
        let frame = try await movie.image(at: 6)
        XCTAssertEqual(frame.height, 1080); XCTAssertEqual(doc.camera, camera)
        XCTAssertEqual(doc.part.package.manifest, manifest)
        XCTAssertEqual(MotionMovie.separation(at: 0.5, index: 2, count: 3), 1)
        XCTAssertGreaterThan(MotionMovie.separation(at: 0.2, index: 0, count: 3), 0)
        XCTAssertEqual(MotionMovie.separation(at: 0.2, index: 2, count: 3), 0)
        XCTAssertEqual(MotionMovie.separation(at: 0.2, index: 0, count: 3),
                       MotionMovie.separation(at: 0.8, index: 0, count: 3), accuracy: 1e-7)
        XCTAssertEqual(MotionMovie.separation(at: 1, index: 1, count: 3), 0)
        await assertDiscardRecovery(doc)
    }


    @MainActor func testDecalStaysOnOneFaceAndMetersTheSameAfterReopening() async throws {
        let history = makeHistory()
        let sketch = try await add(Feature.sketch(.circle(center: .zero, radius: 12)), to: history)
        let (body, _) = try await addBody(.extrude(.init(distance: 9)), inputs: [.profile(sketch.id)], to: history)
        let scene = body.scene, id = body.id, mesh = scene.mesh
        let top = try XCTUnwrap(mesh.faceKeys.enumerated().first {
            mesh.vertices[Int(mesh.indices[3 * $0.offset])].normal.z > 0.99
        }?.element)
        let key = try XCTUnwrap(mesh.faceReferences[top])
        var pixels = Data(count: 6 * 6 * 4)
        for y in 1...4 {
            for x in 1...4 {
                pixels[(y * 6 + x) * 4] = 255
                pixels[(y * 6 + x) * 4 + 3] = 255
            }
        }
        var studio = StudioSettings()
        studio.decal = try StudioDecal(body: id, reference: key, width: 6, height: 6, pixels: pixels, widthMM: 8)
        studio.matchEnvironment = true
        studio.environment = .imported
        let light = [Float16](repeating: 4, count: 128 * 64 * 4)
        studio.environmentMap = light.withUnsafeBytes { Data($0) }
        let data = try JSONEncoder().encode(studio.snapshot())
        let reopened = try StudioSettings(saved: JSONDecoder().decode(SavedCameraView.Studio.self, from: data))
        XCTAssertEqual(reopened, studio); XCTAssertEqual(reopened.exposureGain, 0.25, accuracy: 1e-6)
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        func render(_ settings: StudioSettings, body: CADID) async throws -> Raster {
            let shot = ViewportPNG.Snapshot(bodies: [.init(mesh: mesh, preset: .plastic, id: body)], camera: camera,
                                            viewportSize: CGSize(width: 240, height: 180), studio: settings)
            return try await Raster(ViewportPNG.image(shot, resolution: .viewport))
        }
        let marked = try await render(reopened, body: id), other = try await render(reopened, body: CADID())
        XCTAssertGreaterThan(marked.center.x, other.center.x)
        var printed = reopened
        printed.decal?.finish = .matte
        let matte = try await render(printed, body: id)
        printed.decal?.finish = .foil
        let foil = try await render(printed, body: id)
        XCTAssertNotEqual(foil.center, matte.center)
        printed.decal?.opacity = 0
        let hidden = try await render(printed, body: id)
        XCTAssertEqual(hidden.bytes, other.bytes)
        printed.decal?.opacity = 45
        let faded = try await render(printed, body: id)
        XCTAssertNotEqual(faded.center, foil.center); XCTAssertNotEqual(faded.center, other.center)
        let fadedData = try JSONEncoder().encode(printed.snapshot())
        XCTAssertEqual(try JSONDecoder().decode(SavedCameraView.Studio.self, from: fadedData).decal, printed.decal)
        printed.decal?.opacity = -1
        XCTAssertThrowsError(try printed.snapshot())
        studio.decal?.offsetX = 9
        let shifted = try await render(studio, body: id)
        XCTAssertEqual(shifted.center, other.center); XCTAssertNotEqual(shifted.bytes, other.bytes)
        let document = try await saveAndOpenDocument(history)
        document.toggleStudio()
        document.studioSettings = reopened
        let export = try ReviewExport(document, bodies: document.exportScope().visibleBodies)
        let folder = try temporaryFolder(), glb = folder.appendingPathComponent("Shot.glb")
        try export.write(to: glb, format: "glb")
        let file = try Data(contentsOf: glb)
        XCTAssertEqual(String(decoding: file.prefix(4), as: UTF8.self), "glTF")
        let count = file.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: 12, as: UInt32.self)) }
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: file[20..<(20+count)]) as? [String: Any])
        let accessors = try XCTUnwrap(root["accessors"] as? [[String: Any]])
        let bounds = try XCTUnwrap(accessors.first?["max"] as? [Double])
        XCTAssertEqual(bounds[0], 0.012, accuracy: 0.0001); XCTAssertEqual(bounds[1], 0.009, accuracy: 0.0001)
        XCTAssertEqual((root["images"] as? [Any])?.count, 1)
        let html = folder.appendingPathComponent("Review.html")
        let title = "Café </script><script>bad()</script>"
        try export.write(to: html, format: "html", title: title)
        let page = try String(contentsOf: html, encoding: .utf8)
        XCTAssertFalse(page.contains(title))
        XCTAssertTrue(page.contains("default-src 'none'"))
        XCTAssertFalse(page.contains("__NONCE__"))
        let start = try XCTUnwrap(page.range(of: #"id="model">"#)).upperBound
        let end = try XCTUnwrap(page[start...].range(of: "</script>")).lowerBound
        let embedded = try XCTUnwrap(Data(base64Encoded: String(page[start..<end])))
        let length = embedded.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: 12, as: UInt32.self)) }
        let sceneData = try XCTUnwrap(JSONSerialization.jsonObject(with: embedded[20..<(20+length)]) as? [String: Any])
        XCTAssertEqual((sceneData["extras"] as? [String: String])?["title"], title)
        let nodes = try XCTUnwrap(sceneData["nodes"] as? [[String: Any]])
        XCTAssertEqual(nodes.count, 2)
        XCTAssertEqual(nodes.compactMap { ($0["extras"] as? [String: Any])?["part"] as? Int }, [0, 0])
        XCTAssertEqual(embedded[(20+length)...], file[(20+count)...], "Geometry, material UVs and decal bytes must match GLB.")
        XCTAssertThrowsError(try export.write(to: html, format: "html"))
        let usdz = folder.appendingPathComponent("Shot.usdz")
        try export.write(to: usdz, format: "usdz")
        let archive = try Data(contentsOf: usdz)
        for signature in [Data("#usda 1.0".utf8), Data([137,80,78,71,13,10,26,10])] {
            let start = try XCTUnwrap(archive.range(of: signature)?.lowerBound)
            XCTAssertEqual(start % 64, 0)
        }
        studio.decal?.widthMM = 0
        XCTAssertThrowsError(try studio.snapshot())
    }

    @MainActor func testCinemaFilmAndDomeControlIndependentSurfaceResponses() async throws {
        let scene = try await box()
        var camera = Camera()
        camera.angles = Camera.Orientation.isometric.angles
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        var photo = StudioSettings.Preset.cinema.settings
        XCTAssertEqual(photo.environment, .atelier)
        let data = try JSONEncoder().encode(photo.snapshot())
        XCTAssertEqual(try StudioSettings(saved: JSONDecoder().decode(SavedCameraView.Studio.self, from: data)), photo)
        func capture(_ settings: StudioSettings) async throws -> Raster {
            let shot = ViewportPNG.Snapshot(bodies: [.init(mesh: scene.mesh, preset: .polishedSteel)], camera: camera,
                                            viewportSize: CGSize(width: 192, height: 144), studio: settings)
            return try await Raster(ViewportPNG.image(shot, resolution: .viewport))
        }
        let original = try await capture(photo)
        photo.filmStrength = 0
        let neutral = try await capture(photo)
        XCTAssertNotEqual(neutral.center, original.center)
        photo.environmentRotation = -85
        let rotated = try await capture(photo)
        XCTAssertNotEqual(neutral.bytes, rotated.bytes)
        photo.environmentIntensity = 0
        let disabled = try await capture(photo)
        photo.environment = .off
        let off = try await capture(photo)
        XCTAssertEqual(disabled.bytes, off.bytes)
        photo.filmStrength = 101
        XCTAssertThrowsError(try photo.snapshot())
    }

    @MainActor func testMotorRotationKeepsStudioShadowsOcclusionAndTracingInSync() async throws {
        let scene = try await box(), renderer = try ViewportRenderer()
        try renderer.setMeshes([scene.mesh, scene.mesh])
        renderer.bodyAppearance.presets = [0: .polishedSteel, 1: .brass]
        var camera = Camera()
        camera.angles = Camera.Orientation.isometric.angles
        camera.fit(minimum: SIMD3(-18, -4, 0), maximum: SIMD3(51, 26, 14))
        var studio = StudioSettings.Preset.gallery.settings
        studio.rayTracing = StudioSettings.rayTracingSupported
        studio.reflectionQuality = .mirror
        func frame(_ angle: Double) async throws -> Raster {
            renderer.setBodyTransforms(offsets: [.zero, SIMD3(26, 0, 0)],
                                      rotations: [0: .init(pivot: .zero, axis: SIMD3(0, 0, 1), angle: angle)])
            return try await Raster(renderer.captureViewport(width: 320, height: 216, camera: camera,
                framing: nil, blueprintSplit: nil, section: nil, clearColor: MTLClearColorMake(0, 0, 0, 0),
                contourWidth: 1, studio: studio))
        }
        let first = try await frame(.pi / 6), repeated = try await frame(.pi / 6)
        XCTAssertEqual(first.bytes, repeated.bytes); XCTAssertEqual(renderer.studioGroundShadowMaskPassCount, 1)
        XCTAssertEqual(renderer.studioAmbientOcclusionPassCount, 1)
        let moved = try await frame(.pi / 2)
        XCTAssertNotEqual(first.bytes, moved.bytes); XCTAssertEqual(renderer.studioGroundShadowMaskPassCount, 2)
        XCTAssertEqual(renderer.studioAmbientOcclusionPassCount, 2)
        XCTAssertEqual(renderer.traceBuildCount, studio.rayTracing ? 2 : 0)
        XCTAssertEqual(renderer.meshBuildCount, 1)
    }

    @MainActor func testBlueprintStrokesFollowRotatedBodies() async throws {
        let scene = try await box(), service = geometry
        let turned = try await service.scene(for: service.box(width: 14, depth: 24, height: 9))
        let low = SIMD3(-scene.properties.maximum.y, scene.properties.minimum.x, scene.properties.minimum.z)
        var camera = Camera()
        camera.angles = Camera.Orientation.isometric.angles
        camera.fit(minimum: low, maximum: low + SIMD3(14, 24, 9))
        func strokes(_ mesh: DisplayMesh, offset: SIMD3<Double>, rotations: [Int: ViewportRenderer.BodyRotation]) async throws -> Raster {
            let renderer = try ViewportRenderer()
            try renderer.setMeshes([mesh])
            renderer.setBodyTransforms(offsets: [offset], rotations: rotations)
            return try await Raster(renderer.captureViewport(width: 320, height: 216, camera: camera,
                framing: nil, blueprintSplit: 0.05, section: nil, clearColor: ViewportRenderer.background, contourWidth: 1))
        }
        func differences(_ a: Raster, _ b: Raster) -> Int {
            stride(from: 0, to: a.bytes.count, by: 4).filter { i in
                (0..<3).contains { abs(Int(a.bytes[i + $0]) - Int(b.bytes[i + $0])) > 40 }
            }.count
        }
        let expected = try await strokes(turned.mesh, offset: low - turned.properties.minimum, rotations: [:])
        let rotated = try await strokes(scene.mesh, offset: .zero,
                                        rotations: [0: .init(pivot: .zero, axis: SIMD3(0, 0, 1), angle: .pi / 2)])
        let original = try await strokes(scene.mesh, offset: .zero, rotations: [:])
        XCTAssertGreaterThan(differences(expected, original), 400)
        XCTAssertLessThan(differences(expected, rotated), 60)
    }

    @MainActor func testPanoramaPreservesHDRLightAndLensSettingsWithoutOriginalFile() async throws {
        let source = try temporaryFolder().appendingPathComponent("Red lamp.hdr")
        var hdr = Data("#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y 64 +X 128\n".utf8)
        // Flat RGBE signal with a linear red channel of four stops above 1.0.
        for _ in 0..<64 {
            hdr.append(contentsOf: [2, 2, 0, 128])
            for level: UInt8 in [128, 2, 1, 133] { hdr.append(contentsOf: [192, level, 192, level]) }
        }
        try hdr.write(to: source)
        var studio = StudioSettings()
        try studio.importEnvironment(source)
        try FileManager.default.removeItem(at: source)
        studio.focalLengthMM = 82
        studio.depthOfField = true
        studio.focusOffsetMM = -4
        studio.aperture = 2.4
        studio.explodedPercent = 71
        let encoded = try JSONEncoder().encode(studio.snapshot())
        let reopened = try StudioSettings(saved: JSONDecoder().decode(SavedCameraView.Studio.self, from: encoded))
        XCTAssertEqual(reopened, studio)
        let map = try XCTUnwrap(reopened.environmentMap)
        XCTAssertGreaterThan(map.withUnsafeBytes { $0.loadUnaligned(as: Float16.self) }, 1)
        let scene = try await box()
        var camera = Camera()
        camera.angles = Camera.Orientation.front.angles
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        let snapshot = ViewportPNG.Snapshot(bodies: [.init(mesh: scene.mesh, preset: .polishedSteel)],
                                             camera: camera, viewportSize: CGSize(width: 256, height: 160), studio: reopened)
        let pixel = try await Raster(ViewportPNG.image(snapshot, resolution: .viewport)).center
        XCTAssertGreaterThan(Int(pixel.x), Int(pixel.y) + 35)
        studio.environmentMap = Data(count: 17)
        XCTAssertThrowsError(try studio.snapshot())
        studio.environmentMap = nil
        XCTAssertThrowsError(try studio.snapshot())
    }

    @MainActor func testFaceCoatingFollowsReferenceAndLeavesBodyFinishIntact() async throws {
        let history = makeHistory()
        let sketch = try await add(Feature.sketch(.circle(center: .zero, radius: 12)), to: history)
        let (stock, _) = try await addBody(.extrude(.init(distance: 9)), inputs: [.profile(sketch.id)], to: history)
        let scene = stock.scene, mesh = scene.mesh
        let top = try XCTUnwrap(mesh.faceKeys.enumerated().first {
            mesh.vertices[Int(mesh.indices[3 * $0.offset])].normal.z > 0.99
        }?.element)
        let reference = try XCTUnwrap(mesh.faceReferences[top])
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        let body = CADID()
        func render(_ finishes: [String: BodyAppearancePreset]) async throws -> SIMD4<UInt8> {
            let snapshot = ViewportPNG.Snapshot(bodies: [.init(mesh: mesh, preset: .anodizedBlue, id: body, coatings: finishes)],
                camera: camera, viewportSize: CGSize(width: 180, height: 120), studio: StudioSettings.Preset.gallery.settings)
            return try await Raster(ViewportPNG.image(snapshot, resolution: .viewport)).center
        }
        let plain = try await render([:]), missing = try await render(["obsolete": .anodizedRed])
        XCTAssertEqual(plain, missing)
        let red = try await render([reference: .anodizedRed])
        XCTAssertGreaterThan(red.x, red.z)
        XCTAssertGreaterThan(plain.z, plain.x)
    }

    @MainActor func testTransparentSurfacesRevealRearBodiesInEitherDocumentOrder() async throws {
        let scene = try await box()
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        var studio = StudioSettings(transparentPNG: true)
        studio.environment = .atrium
        let window = ViewportPNG.Body(mesh: scene.mesh, preset: .glass)
        let acrylic = ViewportPNG.Body(mesh: scene.mesh, preset: .acrylic)
        let red = ViewportPNG.Body(mesh: scene.mesh, preset: .anodizedRed, offset: SIMD3(0, 0, -10))
        func render(_ bodies: [ViewportPNG.Body]) async throws -> SIMD4<UInt8> {
            let snapshot = ViewportPNG.Snapshot(bodies: bodies, camera: camera, viewportSize: CGSize(width: 180, height: 120), studio: studio)
            return try await Raster(ViewportPNG.image(snapshot, resolution: .viewport)).center
        }
        let glassPixel = try await render([window]), acrylicPixel = try await render([acrylic])
        XCTAssertGreaterThan(glassPixel.w, 0); XCTAssertLessThan(glassPixel.w, acrylicPixel.w)
        XCTAssertLessThan(acrylicPixel.w, 255)
        let frost = ViewportPNG.Body(mesh: scene.mesh, preset: .frostedGlass)
        let grease = ViewportPNG.Body(mesh: scene.mesh, preset: .amberGrease)
        let frosted = try await render([frost]), amber = try await render([grease])
        XCTAssertGreaterThan(frosted.w, acrylicPixel.w); XCTAssertLessThan(frosted.w, 255)
        XCTAssertGreaterThan(amber.x, amber.z)
        let near = try await render([grease, red]), far = try await render([red, grease])
        XCTAssertEqual(near, far)
        let front = try await render([window, red]), back = try await render([red, window])
        XCTAssertEqual(front, back); XCTAssertEqual(front.w, 255)
        XCTAssertGreaterThan(front.x, front.z)
        // ARCH-01 · Closed glass traces the exit boundary before shading the red stock.
        if StudioSettings.rayTracingSupported {
            studio.rayTracing = true
            let traced = try await render([window, red])
            let reversed = try await render([red, window])
            XCTAssertEqual(traced, reversed)
            XCTAssertGreaterThan(traced.x, traced.z)
            XCTAssertNotEqual(traced, front)
            let clear = try await render([window])
            XCTAssertLessThan(clear.w, 255)
        }
    }

    @MainActor func testStudioLensChangesPerspectiveAndFocusTracksDepth() async throws {
        let scene = try await box()
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        var studio = StudioSettings(transparentPNG: true)
        studio.focalLengthMM = 110
        XCTAssertEqual(camera.matrix(aspect: 1).columns.2, camera.studioLens(studio).matrix(aspect: 1).columns.2)
        camera.projection = .perspective
        XCTAssertNotEqual(camera.matrix(aspect: 1).columns.2, camera.studioLens(studio).matrix(aspect: 1).columns.2)
        studio.depthOfField = true
        studio.aperture = 1.4
        func sample(_ focus: Double) async throws -> Int {
            studio.focusOffsetMM = focus
            let snapshot = ViewportPNG.Snapshot(bodies: [.init(mesh: scene.mesh, preset: .knurledBrass)],
                                                  camera: camera, viewportSize: CGSize(width: 384, height: 256), studio: studio)
            let raster = try await Raster(ViewportPNG.image(snapshot, resolution: .viewport))
            return stride(from: 3, to: raster.bytes.count, by: 4).filter { (1...254).contains(raster.bytes[$0]) }.count
        }
        let sharp = try await sample(4.5), soft = try await sample(-20)
        XCTAssertGreaterThan(soft, sharp + 250)
    }

    @MainActor func testDraftAnalysisTracksSignedWorldSlopeThroughOrbitAndPullReversal() async throws {
        let scene = try await box(), renderer = try ViewportRenderer()
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        try renderer.setMeshes([scene.mesh])
        renderer.bodyAppearance.presets = [0: .anodizedRed]
        // A preview rotation tilts the top face toward +X without altering the mesh.
        renderer.setBodyRotation(.init(pivot: camera.center, axis: SIMD3(0, 1, 0), angle: 7.5 * .pi / 180), for: 0)
        func sample(_ pull: StudioSettings.PullDirection, _ angle: Double) async throws -> SIMD4<UInt8> {
            var studio = StudioSettings.Preset.showcase.settings
            studio.draftAnalysis = true
            studio.draftDirection = pull
            studio.draftAngle = angle
            studio.rayTracing = true
            let clear = StudioSettings.clearColor(studio, light: false, increasedContrast: false)
            return try await Raster(renderer.captureViewport(width: 160, height: 120, camera: camera, framing: nil,
                                                            blueprintSplit: nil, section: nil, clearColor: clear,
                                                            contourWidth: 1, studio: studio)).center
        }
        let positive = try await sample(.positiveX, 7.4), negative = try await sample(.negativeX, 7.4)
        let low = try await sample(.positiveX, 7.6)
        XCTAssertLessThan(positive.x, positive.z); XCTAssertGreaterThan(positive.y, positive.z)
        XCTAssertGreaterThan(negative.x, 210); XCTAssertLessThan(negative.y, 130)
        XCTAssertGreaterThan(low.x, 210); XCTAssertGreaterThan(low.y, 155)
        let perpendicular = try await sample(.positiveY, 0.1)
        XCTAssertEqual(perpendicular, low)
        camera.angles = SIMD2(-.pi / 4, 1.1)
        camera.projection = .perspective
        let orbited = try await sample(.positiveX, 7.4)
        XCTAssertEqual(orbited, positive); XCTAssertEqual(renderer.traceBuildCount, 0)
        XCTAssertEqual(renderer.studioGroundShadowMaskPassCount, 0)
        XCTAssertEqual(renderer.studioAmbientOcclusionPassCount, 0)
    }

    @MainActor func testDraftAnalysisPNGIncludesBothThresholdsAndPreservesTransparency() async throws {
        let service = geometry, stock = try await service.box(width: 24, depth: 14, height: 9)
        let tilted = try await service.transform(stock, by: .init(rotation: SIMD3(0, .pi / 6, 0)))
        let scene = try await service.scene(for: tilted)
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        var studio = StudioSettings(transparentPNG: true)
        studio.draftAnalysis = true
        studio.draftAngle = 30
        let body = ViewportPNG.Body(mesh: scene.mesh, preset: .brushedTitanium)
        for direction in [StudioSettings.PullDirection.positiveX, .negativeX] {
            studio.draftDirection = direction
            let snapshot = ViewportPNG.Snapshot(bodies: [body], camera: camera, viewportSize: CGSize(width: 160, height: 120),
                                                 studio: studio)
            let png = try await Raster(ViewportPNG.image(snapshot, resolution: .viewport))
            XCTAssertEqual(png.pixel(atX: 0, y: 0).w, 0); XCTAssertEqual(png.center.w, 255)
            if direction == .positiveX {
                XCTAssertLessThan(png.center.x, 50); XCTAssertGreaterThan(png.center.y, 155)
            } else {
                XCTAssertGreaterThan(png.center.x, 210); XCTAssertLessThan(png.center.y, 130)
            }
        }
    }

    @MainActor func testZebraStripesFollowReflectedNormalsAndCameraAxes() async throws {
        let a = Point2(0, -10), b = Point2(0, 10), axis = SketchEntity(.line(a, b), construction: true)
        let arc = SketchEntity(.arc(center: .zero, radius: 10, startAngle: -.pi / 2, sweep: .pi))
        let profile = SketchDraft(entities: [axis, arc, SketchEntity(.line(b, a))]), service = geometry
        let result = try await service.revolve(profile, frame: SketchFrame(.xy), axis: axis.id, angle: 2 * .pi)
        let scene = try await service.scene(for: XCTUnwrap(result.first?.solid))
        var camera = Camera()
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        let size = CGSize(width: 320, height: 240)
        func render(angle: Double, count: Int) async throws -> Raster {
            var studio = StudioSettings(transparentPNG: true)
            studio.zebraStripes = true
            studio.zebraAngle = angle
            studio.zebraCount = count
            let body = ViewportPNG.Body(mesh: scene.mesh, preset: .anodizedRed)
            let snapshot = ViewportPNG.Snapshot(bodies: [body], camera: camera, viewportSize: size, studio: studio)
            return try await Raster(ViewportPNG.image(snapshot, resolution: .viewport))
        }
        // On a sphere the reflected direction sweeps almost its full range
        // across the central 80 pixels. A projected screen mask would also
        // stripe a flat end face, which the planar test below rules out.
        func transitions(_ raster: Raster, across: Bool) -> Int {
            let samples = (-40...40).map { i in
                raster.pixel(atX: 160 + (across ? i : 0), y: 120 + (across ? 0 : i)).y
            }
            XCTAssertGreaterThan(samples.max() ?? 0, 225)
            return zip(samples, samples.dropFirst()).filter { ($0 < 128) != ($1 < 128) }.count
        }
        let horizontal = try await render(angle: 0, count: 8)
        XCTAssertEqual(horizontal.pixel(atX: 0, y: 0).w, 0); XCTAssertEqual(horizontal.center.w, 255)
        XCTAssertEqual(transitions(horizontal, across: true), 0)
        XCTAssertEqual(transitions(horizontal, across: false), 8)
        camera.angles = Camera.Orientation.top.angles
        let vertical = try await render(angle: 90, count: 16)
        XCTAssertEqual(transitions(vertical, across: true), 16)
        XCTAssertEqual(transitions(vertical, across: false), 0)
    }

}

final class StudioRenderPartBTests: XCTestCase {
    @MainActor func testZebraBypassesStudioPassesAndMatchesPNGWithoutChangingBackdrop() async throws {
        let scene = try await box(), renderer = try ViewportRenderer(), size = CGSize(width: 240, height: 180)
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        try renderer.setMeshes([scene.mesh])
        renderer.bodyAppearance.presets = [0: .texturedNylon]
        func capture(_ studio: StudioSettings, section: ViewportSection? = nil) async throws -> Raster {
            let clear = StudioSettings.clearColor(studio, light: false, increasedContrast: false)
            return try await Raster(renderer.captureViewport(width: 240, height: 180, camera: camera, framing: nil,
                                                            blueprintSplit: nil, section: section, clearColor: clear,
                                                            contourWidth: 1, studio: studio))
        }
        let original = StudioSettings(backdrop: .slateGradient), normal = try await capture(original)
        var zebra = StudioSettings.Preset.showcase.settings
        zebra.zebraStripes = true
        let inspection = try await capture(zebra)
        XCTAssertEqual(inspection.pixel(atX: 0, y: 0), normal.pixel(atX: 0, y: 0))
        XCTAssertNotEqual(inspection.center, normal.center); XCTAssertGreaterThan(inspection.center.y, 225)
        for y in 65...115 { XCTAssertEqual(inspection.pixel(atX: 120, y: y), inspection.center) }
        zebra.rayTracing = true
        zebra.exposure = -2
        let traced = try await capture(zebra)
        XCTAssertEqual(inspection.bytes, traced.bytes); XCTAssertEqual(renderer.traceBuildCount, 0)
        XCTAssertEqual(renderer.studioGroundShadowMaskPassCount, 0)
        XCTAssertEqual(renderer.studioAmbientOcclusionPassCount, 0)
        let body = ViewportPNG.Body(mesh: scene.mesh, preset: .polishedGold)
        let snapshot = ViewportPNG.Snapshot(bodies: [body], camera: camera, viewportSize: size, studio: zebra)
        let png = try await Raster(ViewportPNG.image(snapshot, resolution: .viewport))
        XCTAssertEqual(png.bytes, inspection.bytes)
        zebra.showsModelEdges = true
        let outlined = try await capture(zebra)
        XCTAssertNotEqual(outlined.bytes, inspection.bytes)
        let cut = try await capture(zebra, section: .init(axis: .x, offset: scene.properties.maximum.x + 1, keepPositive: true))
        XCTAssertNotEqual(cut.center, inspection.center)
        let restored = try await capture(original)
        XCTAssertEqual(restored.bytes, normal.bytes)
    }

    @MainActor func testStudioRaysSeeOffscreenCastersAndRespectCutsAndMovement() async throws {
        try XCTSkipUnless(StudioSettings.rayTracingSupported)
        let scene = try await box(), renderer = try ViewportRenderer(), size = CGSize(width: 200, height: 160)
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        // The raised copy is outside the top view, on the line to the softbox key.
        let blocker = SIMD3<Double>(-22, -35.2, 44)
        try renderer.setMeshes([scene.mesh, scene.mesh])
        renderer.setBodyOffsets([.zero, blocker])
        var studio = StudioSettings(exposure: -1.5, transparentPNG: true, reflections: 0)
        func image(section: ViewportSection? = nil) async throws -> Raster {
            let clear = StudioSettings.clearColor(studio, light: false, increasedContrast: false, forPNG: true)
            return try await Raster(renderer.captureViewport(width: 200, height: 160, camera: camera, framing: nil,
                                                            blueprintSplit: nil, section: section, clearColor: clear,
                                                            contourWidth: 1, studio: studio))
        }
        let standard = try await image()
        XCTAssertEqual(renderer.traceBuildCount, 0)
        studio.rayTracing = true
        let shadow = try await image()
        XCTAssertGreaterThan(Int(standard.center.y) - Int(shadow.center.y), 20)
        studio.zebraStripes = true
        _ = try await image()
        studio.zebraStripes = false
        let restored = try await image()
        XCTAssertEqual(restored.bytes, shadow.bytes)
        XCTAssertEqual(renderer.traceBuildCount, 1, "Inspection should reuse the scene when traced lighting resumes.")
        let snapshot = ViewportPNG.Snapshot(bodies: [.init(mesh: scene.mesh), .init(mesh: scene.mesh, offset: blocker)],
                                            camera: camera, viewportSize: size, studio: studio)
        let png = try await Raster(ViewportPNG.image(snapshot, resolution: .viewport))
        XCTAssertEqual(png.bytes, shadow.bytes); XCTAssertEqual(png.pixel(atX: 0, y: 0).w, 0)
        studio.shadowSoftness = 0
        let hard = try await image()
        studio.shadowQuality = .fine
        let hardFine = try await image()
        XCTAssertEqual(hard.bytes, hardFine.bytes, "Point lighting needs just one shadow ray per light.")
        studio.shadowSoftness = 200
        let soft = try await image()
        XCTAssertGreaterThan(Int(soft.center.y) - Int(hard.center.y), 8, "The blocker should cover less of the wider light.")
        XCTAssertLessThan(soft.center.y, standard.center.y)
        studio.shadowQuality = .fast
        let quick = try await image()
        XCTAssertNotEqual(quick.bytes, soft.bytes); XCTAssertEqual(renderer.traceBuildCount, 1)
        let cut = try await image(section: .init(axis: .z, offset: scene.properties.maximum.z + 2, keepPositive: false))
        XCTAssertEqual(cut.center, standard.center)
        camera.projection = .perspective
        _ = try await image()
        XCTAssertEqual(renderer.traceBuildCount, 1, "Changing a section or the lens should reuse the triangle tree.")
        camera.projection = .orthographic
        renderer.setBodyOffsets([.zero, SIMD3(100, 0, 44)])
        let moved = try await image()
        XCTAssertEqual(renderer.traceBuildCount, 2); XCTAssertEqual(moved.center, standard.center)
    }

    @MainActor func testDiffuseBouncePicksUpOnlyNearbyVisibleWallColor() async throws {
        try XCTSkipUnless(StudioSettings.rayTracingSupported)
        let scene = try await box()
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        var studio = StudioSettings(exposure: -1, transparentPNG: true, reflections: 0)
        studio.rayTracing = true
        studio.showsAmbientOcclusion = true
        studio.occlusionRadiusMM = 30
        func sample(_ tint: SIMD3<Float>) async throws -> SIMD4<UInt8> {
            let bodies = [ViewportPNG.Body(mesh: scene.mesh, color: SIMD3(repeating: 0.85)),
                          .init(mesh: scene.mesh, color: tint, offset: SIMD3(14, 0, 9))]
            let snapshot = ViewportPNG.Snapshot(bodies: bodies, camera: camera,
                                                viewportSize: CGSize(width: 200, height: 160), studio: studio)
            return try await Raster(ViewportPNG.image(snapshot, resolution: .viewport)).center
        }
        let red = SIMD3<Float>(1, 0, 0), blue = SIMD3<Float>(0, 0, 1)
        let off = try await sample(red), offBlue = try await sample(blue)
        XCTAssertEqual(off, offBlue)
        studio.colorBounce = 100
        let warm = try await sample(red), cool = try await sample(blue)
        XCTAssertGreaterThan(warm.x, cool.x); XCTAssertGreaterThan(cool.z, warm.z)
        XCTAssertEqual(warm.y, cool.y)
        studio.occlusionRadiusMM = 1
        let near = try await sample(red), nearBlue = try await sample(blue)
        XCTAssertEqual(near, nearBlue)
    }

    @MainActor func testTracedAmbientRadiusUsesModelUnitsAndIgnoresClippedWalls() async throws {
        try XCTSkipUnless(StudioSettings.rayTracingSupported)
        let scene = try await box(), renderer = try ViewportRenderer()
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        // The wall starts 2 mm to the right of the floor center.
        let offset = SIMD3<Double>(14, 0, 9)
        try renderer.setMeshes([scene.mesh, scene.mesh])
        renderer.setBodyOffsets([.zero, offset])
        var studio = StudioSettings(exposure: -1.0, transparentPNG: true, reflections: 0)
        studio.rayTracing = true
        func image(_ section: ViewportSection? = nil) async throws -> Raster {
            let clear = StudioSettings.clearColor(studio, light: false, increasedContrast: false, forPNG: true)
            return try await Raster(renderer.captureViewport(width: 200, height: 160, camera: camera, framing: nil,
                                                            blueprintSplit: nil, section: section, clearColor: clear,
                                                            contourWidth: 1, studio: studio))
        }
        let baseline = try await image()
        studio.showsAmbientOcclusion = true
        studio.occlusionRadiusMM = 1
        let near = try await image()
        XCTAssertEqual(near.center, baseline.center)
        studio.occlusionRadiusMM = 30
        let far = try await image()
        XCTAssertLessThan(far.center.y, near.center.y)
        XCTAssertEqual(renderer.studioAmbientOcclusionPassCount, 0, "Use only one occlusion method.")
        let snapshot = ViewportPNG.Snapshot(bodies: [.init(mesh: scene.mesh), .init(mesh: scene.mesh, offset: offset)],
                                            camera: camera, viewportSize: CGSize(width: 200, height: 160), studio: studio)
        let png = try await Raster(ViewportPNG.image(snapshot, resolution: .viewport))
        XCTAssertEqual(png.bytes, far.bytes)
        studio.colorBounce = 100
        let section = ViewportSection(axis: .x, offset: scene.properties.minimum.x + 13, keepPositive: false)
        let clipped = try await image(section)
        studio.showsAmbientOcclusion = false
        let unshaded = try await image(section)
        XCTAssertEqual(clipped.center, unshaded.center); XCTAssertEqual(renderer.traceBuildCount, 1)
        studio.showsAmbientOcclusion = true
        studio.occlusionRadiusMM = 0
        _ = try await image()
        XCTAssertEqual(renderer.studioAmbientOcclusionPassCount, 1)
    }

    @MainActor func testStudioMirrorReflectsColorOfOffscreenSolid() async throws {
        try XCTSkipUnless(StudioSettings.rayTracingSupported)
        let scene = try await box()
        var camera = Camera()
        camera.angles = SIMD2(-.pi / 2, .pi / 4)
        let lift = SIMD3<Double>(0, 0, 4.5)
        camera.fit(minimum: scene.properties.minimum + lift, maximum: scene.properties.maximum + lift)
        var studio = StudioSettings(reflections: 100)
        studio.rayTracing = true
        func mirror(_ color: SIMD3<Float>) async throws -> SIMD4<UInt8> {
            let mirror = ViewportPNG.Body(mesh: scene.mesh, preset: .polishedSteel)
            let reflected = ViewportPNG.Body(mesh: scene.mesh, color: color, offset: SIMD3(0, 42, 46.5))
            let snapshot = ViewportPNG.Snapshot(bodies: [mirror, reflected], camera: camera,
                                                viewportSize: CGSize(width: 200, height: 160), studio: studio)
            return try await Raster(ViewportPNG.image(snapshot, resolution: .viewport)).center
        }
        let red = try await mirror(SIMD3(1, 0, 0)), green = try await mirror(SIMD3(0, 1, 0))
        XCTAssertGreaterThan(Int(red.x) - Int(green.x), 20)
        XCTAssertGreaterThan(Int(green.y) - Int(red.y), 20)
        // An opaque mirror hit hides the dome. Light from the dome must
        // still reach the offscreen solid before returning to the camera.
        studio.environment = .atelier
        studio.environmentIntensity = 280
        let litRed = try await mirror(SIMD3(1, 0, 0))
        XCTAssertGreaterThan(litRed.x, red.x)
        studio.reflections = 0
        let noRed = try await mirror(SIMD3(1, 0, 0)), noGreen = try await mirror(SIMD3(0, 1, 0))
        XCTAssertEqual(noRed, noGreen)
    }

    @MainActor func testRoughMetalReflectsColorOutsideTheMirrorRay() async throws {
        try XCTSkipUnless(StudioSettings.rayTracingSupported)
        let scene = try await box()
        var camera = Camera()
        camera.angles = SIMD2(-.pi / 2, .pi / 4)
        let lift = SIMD3<Double>(0, 0, 4.5)
        camera.fit(minimum: scene.properties.minimum + lift, maximum: scene.properties.maximum + lift)
        var studio = StudioSettings(reflections: 100)
        studio.rayTracing = true
        func sample(_ finish: BodyAppearancePreset, _ color: SIMD3<Float>) async throws -> SIMD4<UInt8> {
            // The near edge is 2.5 mm to the right of the central mirror ray.
            let bodies = [ViewportPNG.Body(mesh: scene.mesh, preset: finish),
                          .init(mesh: scene.mesh, color: color, offset: SIMD3(14.5, 42, 46.5))]
            let snapshot = ViewportPNG.Snapshot(bodies: bodies, camera: camera,
                                                viewportSize: CGSize(width: 200, height: 160), studio: studio)
            return try await Raster(ViewportPNG.image(snapshot, resolution: .viewport)).center
        }
        let red = SIMD3<Float>(1, 0, 0), green = SIMD3<Float>(0, 1, 0)
        let sharp = try await sample(.brushedAluminum, red), sharpGreen = try await sample(.brushedAluminum, green)
        XCTAssertEqual(sharp, sharpGreen)
        studio.reflectionQuality = .fine
        let brushed = try await sample(.brushedAluminum, red), brushedGreen = try await sample(.brushedAluminum, green)
        XCTAssertGreaterThan(brushed.x, brushedGreen.x); XCTAssertGreaterThan(brushedGreen.y, brushed.y)
        let polished = try await sample(.polishedSteel, red), polishedGreen = try await sample(.polishedSteel, green)
        XCTAssertEqual(polished, polishedGreen)
        let repeatRed = try await sample(.brushedAluminum, red)
        XCTAssertEqual(repeatRed, brushed)
    }

    @MainActor func testReflectionShadowsTraceFromTheReflectedFaceAndRespectSection() async throws {
        try XCTSkipUnless(StudioSettings.rayTracingSupported)
        let scene = try await box()
        var camera = Camera()
        camera.angles = SIMD2(-.pi / 2, .pi / 4)
        let lift = SIMD3<Double>(0, 0, 4.5)
        camera.fit(minimum: scene.properties.minimum + lift, maximum: scene.properties.maximum + lift)
        var studio = StudioSettings(reflections: 100)
        studio.rayTracing = true
        studio.shadowSoftness = 0
        studio.fillIntensity = 0
        studio.rimIntensity = 0
        studio.lightRotation = 0
        // The mirror sees the front of the white plate 28 mm away.
        // A third plate blocks its key light above the reflection ray.
        func sample(blocked: Bool, clip: Bool = false) async throws -> SIMD4<UInt8> {
            var bodies = [ViewportPNG.Body(mesh: scene.mesh, preset: .polishedSteel),
                          .init(mesh: scene.mesh, color: .one, offset: SIMD3(0, 35, 32.5))]
            if blocked { bodies.append(.init(mesh: scene.mesh, color: .one, offset: SIMD3(-6, 18, 44.5))) }
            let snapshot = ViewportPNG.Snapshot(bodies: bodies, camera: camera, viewportSize: CGSize(width: 200, height: 160),
                                                section: clip ? .init(axis: .z, offset: 43, keepPositive: false) : nil,
                                                studio: studio)
            return try await Raster(ViewportPNG.image(snapshot, resolution: .viewport)).center
        }
        let untraced = try await sample(blocked: true)
        studio.reflectionShadows = true
        let lit = try await sample(blocked: false), dark = try await sample(blocked: true)
        let clipped = try await sample(blocked: true, clip: true)
        XCTAssertEqual(lit, untraced); XCTAssertEqual(clipped, lit)
        XCTAssertGreaterThan(Int(lit.x) - Int(dark.x), 8)
    }

    @MainActor func testSecondReflectionSeesOnlyUnclippedColorBeyondTheUpperMirror() async throws {
        try XCTSkipUnless(StudioSettings.rayTracingSupported)
        let scene = try await box()
        var camera = Camera()
        camera.angles = SIMD2(-.pi / 2, .pi / 4)
        let lift = SIMD3<Double>(0, 0, 4.5)
        camera.fit(minimum: scene.properties.minimum + lift, maximum: scene.properties.maximum + lift)
        var studio = StudioSettings(reflections: 100)
        studio.rayTracing = true
        func sample(_ color: SIMD3<Float>, clip: Bool = false) async throws -> SIMD4<UInt8> {
            // The central ray hits the floor, then the underside of a parallel
            // polished plate 37.5 mm above it, then returns to the floor level.
            let bodies = [ViewportPNG.Body(mesh: scene.mesh, preset: .polishedSteel),
                          .init(mesh: scene.mesh, preset: .polishedSteel, offset: SIMD3(0, 42, 46.5)),
                          .init(mesh: scene.mesh, color: color, offset: SIMD3(0, 75, 0))]
            let snapshot = ViewportPNG.Snapshot(bodies: bodies, camera: camera, viewportSize: CGSize(width: 200, height: 160),
                                                section: clip ? .init(axis: .y, offset: 60, keepPositive: false) : nil, studio: studio)
            return try await Raster(ViewportPNG.image(snapshot, resolution: .viewport)).center
        }
        let red = SIMD3<Float>(1, 0, 0), green = SIMD3<Float>(0, 1, 0)
        let one = try await sample(red), oneGreen = try await sample(green)
        XCTAssertEqual(one, oneGreen)
        studio.reflectionDepth = 2
        let two = try await sample(red), twoGreen = try await sample(green)
        XCTAssertGreaterThan(Int(two.x) - Int(twoGreen.x), 8); XCTAssertGreaterThan(Int(twoGreen.y) - Int(two.y), 8)
        let clipped = try await sample(red, clip: true)
        XCTAssertEqual(clipped, one)
    }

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
        let studio = StudioSettings(lightRig: .rim, lightRotation: 40, exposure: 0.6, finish: .metallic, backdrop: .paper)
        let preview = try await capture(studio)
        let snapshot = ViewportPNG.Snapshot(bodies: [body], camera: camera, viewportSize: size, studio: studio)
        let png = try await Raster(ViewportPNG.image(snapshot, resolution: .viewport))
        XCTAssertEqual(preview.bytes, png.bytes)
        XCTAssertEqual(preview.pixel(atX: 0, y: 0), SIMD4(231, 233, 237, 255))
        XCTAssertNotEqual(preview.center, legacy.center)
        let returned = try await capture(nil)
        XCTAssertEqual(returned.bytes, legacy.bytes)
    }

    @MainActor func testDirectionalFinishRotatesInStudioAndSurvivesCoding() async throws {
        let scene = try await box()
        var camera = Camera()
        camera.angles = Camera.Orientation.front.angles
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        func sample(_ texture: BodyFinish.Texture, _ angle: Double) async throws -> [UInt8] {
            let material = try BodyFinish(hex: "#455469", metallic: 0.47, roughness: 0.35,
                                          texture: texture, grainScale: 1.5, grainAngleDegrees: angle)
            let saved = try JSONEncoder().encode(material)
            let decoded = try JSONDecoder().decode(BodyFinish.self, from: saved)
            XCTAssertEqual(decoded, material)
            let body = ViewportPNG.Body(mesh: scene.mesh, preset: .custom(decoded))
            let shot = ViewportPNG.Snapshot(bodies: [body], camera: camera, viewportSize: CGSize(width: 224, height: 192),
                                            studio: StudioSettings.Preset.showcase.settings)
            return try await Array(Raster(ViewportPNG.image(shot, resolution: .viewport)).bytes)
        }
        // MOD-82. Direction survives every supported custom finish, including the
        // largest representable angle just short of an entire half-turn.
        for detail in BodyFinish.Texture.allCases where detail.directional {
            let atEnd = try BodyFinish(hex: "#224455", metallic: 0.8, roughness: 0.3,
                                        texture: detail, grainAngleDegrees: 179.999999)
            let start = try BodyFinish(hex: "#224455", metallic: 0.8, roughness: 0.3, texture: detail, grainAngleDegrees: 0)
            let code = try XCTUnwrap(BodyAppearancePreset.custom(atEnd).studioMaterial).detail
            let base = try XCTUnwrap(BodyAppearancePreset.custom(start).studioMaterial).detail
            XCTAssertEqual(floor(code), base)
            let along = try await sample(detail, 0), angled = try await sample(detail, 45)
            let opposite = try await sample(detail, -135)
            XCTAssertTrue(angled == opposite)
            XCTAssertGreaterThan(zip(along, angled).filter { $0 != $1 }.count, 100)
        }
        XCTAssertThrowsError(try BodyFinish(hex:"#AAAAAA", metallic:0.2, roughness:0.4, texture:.pearl, grainAngleDegrees:1))
        XCTAssertThrowsError(try BodyFinish(hex:"#AAAAAA", metallic:0.2, roughness:0.4, texture:.twill, grainAngleDegrees:181))
    }

    @MainActor func testMaterialPaletteProducesDistinctStudioFinishes() async throws {
        let scene = try await box()
        var camera = Camera()
        camera.angles = Camera.Orientation.front.angles
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        let size = CGSize(width: 160, height: 128)
        var pixels: [BodyAppearancePreset: SIMD4<UInt8>] = [:]
        let crimson = BodyAppearancePreset.custom(try BodyFinish(hex: "#E01D28", metallic: 0.1, roughness: 0.86))
        let gloss = BodyAppearancePreset.custom(try BodyFinish(hex: "#E01D28", metallic: 0.94, roughness: 0.03))
        let oxide = BodyAppearancePreset.custom(try BodyFinish(hex: "#E01D28", metallic: 0.94, roughness: 0.03,
                                                               texture: .oxidized, grainScale: 3))
        for material in BodyAppearancePreset.allCases + [crimson, gloss, oxide] where material != .default {
            let body = ViewportPNG.Body(mesh: scene.mesh, preset: material)
            let snapshot = ViewportPNG.Snapshot(bodies: [body], camera: camera, viewportSize: size,
                                                 studio: StudioSettings.Preset.showcase.settings)
            let raster = try await Raster(ViewportPNG.image(snapshot, resolution: .viewport))
            pixels[material] = raster.center
        }
        let copper = try XCTUnwrap(pixels[.copper]), brass = try XCTUnwrap(pixels[.brass])
        let blue = try XCTUnwrap(pixels[.anodizedBlue]), rubber = try XCTUnwrap(pixels[.rubber])
        XCTAssertGreaterThan(copper.x, copper.y); XCTAssertGreaterThan(brass.y, copper.y)
        XCTAssertGreaterThan(blue.z, blue.x); XCTAssertLessThan(rubber.y, try XCTUnwrap(pixels[.castIron]).y)
        let red = try XCTUnwrap(pixels[crimson])
        XCTAssertGreaterThan(red.x, red.z); XCTAssertNotEqual(pixels[crimson], pixels[gloss])
        XCTAssertNotEqual(pixels[oxide], pixels[gloss]); XCTAssertNotEqual(pixels[.oilFilm], pixels[.polishedSteel])
        XCTAssertNotEqual(pixels[.wornSteel], pixels[.groundSteel])
        XCTAssertNotEqual(pixels[.flyCutAluminum], pixels[.brushedAluminum])
        XCTAssertNotEqual(pixels[.engravedBrass], pixels[.brass])
        XCTAssertNotEqual(pixels[.steel], pixels[.polishedSteel])
        XCTAssertNotEqual(pixels[.engineTurnedGold], pixels[.polishedGold])
        XCTAssertNotEqual(pixels[.midnightGlaze], pixels[.emeraldGlaze])
        XCTAssertNotEqual(pixels[.pianoWalnut], pixels[.walnut])
        XCTAssertNotEqual(pixels[.aluminum], pixels[.brushedAluminum])
        let gold = try XCTUnwrap(pixels[.polishedGold]), bronze = try XCTUnwrap(pixels[.satinBronze])
        let enamel = try XCTUnwrap(pixels[.racingEnamel]), ruby = try XCTUnwrap(pixels[.anodizedRed])
        let ivory = try XCTUnwrap(pixels[.ceramicIvory]), black = try XCTUnwrap(pixels[.anodizedBlack])
        XCTAssertGreaterThan(gold.y, bronze.y); XCTAssertGreaterThan(bronze.x, bronze.z)
        XCTAssertGreaterThan(enamel.y, max(enamel.x, enamel.z)); XCTAssertGreaterThan(ruby.x, max(ruby.y, ruby.z))
        XCTAssertGreaterThan(ivory.x, ivory.z); XCTAssertLessThan(black.y, try XCTUnwrap(pixels[.brushedTitanium]).y)
    }

    @MainActor func testClearcoatAddsNeutralReflectionOverColoredPaint() async throws {
        let scene = try await box()
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        func sample(_ preset: BodyAppearancePreset, reflections: Double) async throws -> SIMD4<UInt8> {
            let body = ViewportPNG.Body(mesh: scene.mesh, preset: preset)
            let settings = StudioSettings(reflections: reflections)
            let shot = ViewportPNG.Snapshot(bodies: [body], camera: camera, viewportSize: CGSize(width: 96, height: 96),
                                            studio: settings)
            return try await Raster(ViewportPNG.image(shot, resolution: .viewport)).center
        }
        // At this scale individual pigment flakes are filtered out. Compare
        // the clear layer to a plain finish with an identical base response.
        let bare = BodyAppearancePreset.custom(try BodyFinish(hex: "#0E459F", metallic: 0.68, roughness: 0.38))
        let unlit = try await sample(.cobaltMetallic, reflections: 0)
        let control = try await sample(bare, reflections: 0)
        XCTAssertEqual(unlit, control)
        let coated = try await sample(.cobaltMetallic, reflections: 100)
        let substrate = try await sample(bare, reflections: 100)
        XCTAssertGreaterThan(Int(coated.x) - Int(substrate.x), 5); XCTAssertGreaterThan(coated.z, coated.x)
        let red = try await sample(.garnetMetallic, reflections: 100)
        let pearl = try await sample(.pearlWhite, reflections: 100)
        XCTAssertGreaterThan(red.x, red.z); XCTAssertGreaterThan(pearl.y, max(coated.y, red.y))
    }

}

final class StudioRenderPartCTests: XCTestCase {
    func testTurningAxisRecognizesBothShaftAndFlangeWithFacetedRims() {
        XCTAssertEqual(ViewportRenderer.turningAxis(size: SIMD3(361, 147, 146.9)), 0)
        XCTAssertEqual(ViewportRenderer.turningAxis(size: SIMD3(64, 8, 63.95)), 1)
        XCTAssertEqual(ViewportRenderer.turningAxis(size: SIMD3(63.95, 64, 8)), 2)
        XCTAssertEqual(ViewportRenderer.turningAxis(size: SIMD3(30, 30, 30)), 2)
        XCTAssertEqual(ViewportRenderer.turningAxis(size: SIMD3(100, 30, 40)), 2)
    }

    @MainActor func testTurnedHighlightsFollowLightAndStayCenteredOnTranslatedBody() async throws {
        let scene = try await box()
        func render(_ angle: Double, offset: SIMD3<Double> = .zero) async throws -> Raster {
            var camera = Camera()
            camera.angles = Camera.Orientation.top.angles
            camera.fit(minimum: scene.properties.minimum + offset, maximum: scene.properties.maximum + offset)
            let body = ViewportPNG.Body(mesh: scene.mesh, preset: .turnedAluminum, offset: offset)
            var studio = StudioSettings(lightRotation: angle, reflections: 100)
            studio.fillIntensity = 0
            studio.rimIntensity = 0
            let shot = ViewportPNG.Snapshot(bodies: [body], camera: camera, viewportSize: CGSize(width: 320, height: 240),
                                            studio: studio)
            return try await Raster(ViewportPNG.image(shot, resolution: .viewport))
        }
        // The Softbox key starts at -122°. Turn it onto X, then Y.
        let horizontal = try await render(-58), vertical = try await render(32)
        let moved = try await render(-58, offset: SIMD3(1e7, -2e7, 3e7))
        func contrast(_ image: Raster) -> Int {
            Int(image.pixel(atX: 200, y: 120).y) - Int(image.pixel(atX: 160, y: 160).y)
        }
        XCTAssertGreaterThan(contrast(horizontal), 30); XCTAssertLessThan(contrast(vertical), -30)
        XCTAssertEqual(contrast(moved), contrast(horizontal))
    }

    @MainActor func testGalleryLightingGradesAFlatFaceAndFollowsTranslatedModel() async throws {
        let scene = try await box()
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        let photo = StudioSettings.Preset.gallery.settings, saved = try JSONEncoder().encode(photo.snapshot())
        let decoded = try JSONDecoder().decode(SavedCameraView.Studio.self, from: saved)
        XCTAssertEqual(StudioSettings(saved: decoded), photo)
        func render(_ settings: StudioSettings, offset: SIMD3<Double> = .zero) async throws -> Raster {
            var view = camera
            view.fit(minimum: scene.properties.minimum + offset, maximum: scene.properties.maximum + offset)
            let body = ViewportPNG.Body(mesh: scene.mesh, preset: .aluminum, offset: offset)
            let shot = ViewportPNG.Snapshot(bodies: [body], camera: view, viewportSize: CGSize(width: 320, height: 240),
                                            studio: settings)
            return try await Raster(ViewportPNG.image(shot, resolution: .viewport))
        }
        let original = try await render(photo), moved = try await render(photo, offset: SIMD3(1e7, -2e7, 3e7))
        let left = original.pixel(atX: 112, y: 120), right = original.pixel(atX: 208, y: 120)
        XCTAssertGreaterThan(Int(left.x) - Int(right.x), 6); XCTAssertEqual(left, moved.pixel(atX: 112, y: 120))
        XCTAssertEqual(right, moved.pixel(atX: 208, y: 120))
        var rotated = photo
        rotated.lightRotation = 180
        let reversed = try await render(rotated)
        XCTAssertGreaterThan(Int(reversed.pixel(atX: 208, y: 120).x) - Int(reversed.pixel(atX: 112, y: 120).x), 6)
    }

    @MainActor func testMetalRimReflectionFollowsRigAndFinish() async throws {
        let scene = try await box()
        var camera = Camera()
        camera.angles = Camera.Orientation.front.angles
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        var studio = StudioSettings(lightRotation: -70, reflections: 100)
        studio.keyIntensity = 0
        studio.fillIntensity = 0
        func center(_ preset: BodyAppearancePreset, _ settings: StudioSettings) async throws -> SIMD4<UInt8> {
            let body = ViewportPNG.Body(mesh: scene.mesh, preset: preset)
            let shot = ViewportPNG.Snapshot(bodies: [body], camera: camera,
                                            viewportSize: CGSize(width: 128, height: 128), studio: settings)
            return try await Raster(ViewportPNG.image(shot, resolution: .viewport)).center
        }

        let polished = try await center(.polishedSteel, studio)
        var off = studio
        off.reflections = 0
        let direct = try await center(.polishedSteel, off)
        XCTAssertGreaterThan(Int(polished.y) - Int(direct.y), 15)
        let plastic = try await center(.plastic, studio), plain = try await center(.plastic, off)
        XCTAssertEqual(plain, plastic)
        studio.rimFilter = OpaqueSRGB(255, 0, 0)
        let red = try await center(.polishedSteel, studio)
        XCTAssertGreaterThan(Int(red.x) - Int(red.z), 30)
        studio.lightRotation = -35
        let away = try await center(.polishedSteel, studio)
        XCTAssertLessThan(Int(away.x), Int(red.x) - 30)
    }

    @MainActor func testFineFinishesResolveOnlyAtCloseRange() async throws {
        let scene = try await box(), size = CGSize(width: 96, height: 96)
        var fitted = Camera()
        fitted.angles = Camera.Orientation.top.angles
        fitted.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        var close = fitted
        close.zoom(2, anchoredAt: CGPoint(x: 48, y: 48), in: size)
        func capture(_ material: BodyAppearancePreset, _ camera: Camera) async throws -> Raster {
            let body = ViewportPNG.Body(mesh: scene.mesh, preset: material)
            let snapshot = ViewportPNG.Snapshot(bodies: [body], camera: camera, viewportSize: size, studio: StudioSettings())
            return try await Raster(ViewportPNG.image(snapshot, resolution: .viewport))
        }
        // Orthographic lighting is constant across the top face. Compare
        // neighboring pixels inside it, away from silhouettes and shadows.
        func variation(_ image: Raster, range: Range<Int>) -> (horizontal: Int, vertical: Int) {
            var horizontal = 0, vertical = 0
            func value(_ x: Int, _ y: Int) -> Int { Int(image.pixel(atX: x, y: y).y) }
            for y in range {
                for x in range {
                    horizontal += abs(value(x, y) - value(x + 1, y))
                    vertical += abs(value(x, y) - value(x, y + 1))
                }
            }
            return (horizontal, vertical)
        }
        for material in [BodyAppearancePreset.brushedTitanium, .texturedNylon, .cobaltMetallic] {
            let distant = variation(try await capture(material, fitted), range: 40..<56)
            XCTAssertEqual(distant.horizontal + distant.vertical, 0)
            let detail = variation(try await capture(material, close), range: 16..<80)
            XCTAssertGreaterThan(detail.vertical, 500)
            if material == .brushedTitanium {
                XCTAssertGreaterThan(detail.vertical, 5 * detail.horizontal)
            } else {
                XCTAssertGreaterThan(detail.horizontal, 500)
            }
        }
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
        let dark = try await surface(.init(exposure: -1.5)), bright = try await surface(.init(exposure: 1.5))
        XCTAssertGreaterThan(Int(bright.y) - Int(dark.y), 50)
        let facing = try await surface(.init()), rotated = try await surface(.init(lightRotation: 180))
        XCTAssertGreaterThan(Int(facing.y) - Int(rotated.y), 12)
        let rim = try await surface(.init(lightRig: .rim)), warm = try await surface(.init(lightRig: .warm))
        var dimmed = StudioSettings()
        let baseline = dimmed.lighting
        var amber = dimmed
        amber.keyFilter = .init(255, 128, 0)
        let filtered = try await surface(amber)
        XCTAssertEqual(amber.lighting.keyTint.x, baseline.keyTint.x)
        XCTAssertEqual(amber.lighting.keyTint.y, baseline.keyTint.y * 0.21586, accuracy: 1e-5)
        XCTAssertEqual(amber.lighting.keyTint.z, 0); XCTAssertEqual(amber.lighting.fillTint, baseline.fillTint)
        XCTAssertEqual(amber.lighting.rimTint, baseline.rimTint)
        XCTAssertGreaterThan(Int(facing.z) - Int(filtered.z), 12)
        XCTAssertEqual(Float(facing.x), Float(filtered.x), accuracy: 1)
        dimmed.keyIntensity = 0
        let noKey = try await surface(dimmed)
        XCTAssertGreaterThan(Int(facing.y) - Int(noKey.y), 12); XCTAssertEqual(dimmed.lighting.keyTint, .zero)
        XCTAssertEqual(dimmed.lighting.fillTint, baseline.fillTint)
        XCTAssertEqual(dimmed.lighting.rimTint, baseline.rimTint)
        dimmed.fillIntensity = 50
        dimmed.rimIntensity = 200
        XCTAssertEqual(dimmed.lighting.fillTint, baseline.fillTint / 2)
        XCTAssertEqual(dimmed.lighting.rimTint, baseline.rimTint * 2); XCTAssertNotEqual(rim, facing)
        XCTAssertNotEqual(warm, rim); XCTAssertGreaterThan(Int(warm.x) - Int(warm.z), Int(facing.x) - Int(facing.z))
    }

    @MainActor func testStudioFinishUsesImportedColorOrNeutralAndRespectsExplicitPreset() async throws {
        let scene = try await box(), left = SIMD3<Double>(-18, 0, 0), right = SIMD3<Double>(18, 0, 0)
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: scene.properties.minimum + left, maximum: scene.properties.maximum + right)
        let size = CGSize(width: 260, height: 184), red = SIMD3<Float>(0.86, 0.11, 0.15)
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
        let original = try await render(.original), metallic = try await render(.metallic)
        let powder = try await render(.powder), middle = Int(size.height) / 2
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

    @MainActor func testStudioSmoothsSilhouettesWithPremultipliedCoverage() async throws {
        let scene = try await box()
        var camera = Camera()
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        let size = CGSize(width: 320, height: 240), renderer = try ViewportRenderer()
        try renderer.setMeshes([scene.mesh])
        try XCTSkipUnless(renderer.device.supportsFamily(.apple1))
        for traced in [false, true] where !traced || StudioSettings.rayTracingSupported {
            var studio = StudioSettings(transparentPNG: true)
            studio.rayTracing = traced
            let shot = ViewportPNG.Snapshot(bodies: [.init(mesh: scene.mesh)], camera: camera, viewportSize: size, studio: studio)
            let image = try await Raster(ViewportPNG.image(shot, resolution: .viewport))
            let live = try await Raster(renderer.captureViewport(width: 320, height: 240, camera: camera, framing: nil,
                                                                 blueprintSplit: nil, section: nil, clearColor: .init(),
                                                                 contourWidth: 1, studio: studio))
            XCTAssertEqual(image.bytes, live.bytes); XCTAssertEqual(image.center.w, 255)
            XCTAssertEqual(image.pixel(atX: 0, y: 0), .zero)
            var coverage = Set<UInt8>()
            for i in stride(from: 0, to: image.bytes.count, by: 4) {
                let alpha = image.bytes[i + 3]
                guard alpha > 0, alpha < 255 else { continue }
                coverage.insert(alpha)
                XCTAssertLessThanOrEqual(image.bytes[i...i+2].max() ?? 0, alpha)
            }
            XCTAssertGreaterThanOrEqual(coverage.count, 3)
        }
    }

    @MainActor func testStudioTransparentExportPreservesOpaqueBodiesAndVisibleBackdrop() async throws {
        let scene = try await box()
        var camera = Camera()
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        let size = CGSize(width: 176, height: 128), studio = StudioSettings(backdrop: .sand, transparentPNG: true)
        let liveBackdrop = StudioSettings.clearColor(studio, light: false, increasedContrast: false)
        XCTAssertEqual(liveBackdrop.alpha, 1); XCTAssertEqual(liveBackdrop.red, 232.0 / 255, accuracy: 1e-8)
        let snapshot = ViewportPNG.Snapshot(bodies: [.init(mesh: scene.mesh)], camera: camera, viewportSize: size, studio: studio)
        let path = try temporaryFolder().appendingPathComponent("Transparent.png")
        try await ViewportPNG.write(snapshot, resolution: .viewport, to: path)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(path as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil)), raster = try Raster(image)
        XCTAssertEqual(raster.pixel(atX: 0, y: 0), SIMD4(repeating: 0)); XCTAssertEqual(raster.center.w, 255)
    }

    @MainActor func testSlateGradientMatchesStudioPreviewAndPNGAndLeavesTheSolidOpaque() async throws {
        let scene = try await box()
        var camera = Camera()
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        let size = CGSize(width: 220, height: 164), body = ViewportPNG.Body(mesh: scene.mesh)
        let renderer = try ViewportRenderer()
        try renderer.setMeshes([scene.mesh])
        let opaque = StudioSettings(backdrop: .slateGradient)
        var transparent = opaque
        transparent.transparentPNG = true

        func preview(_ studio: StudioSettings?) async throws -> Raster {
            let clear = StudioSettings.clearColor(studio, light: false, increasedContrast: false)
            return try await Raster(renderer.captureViewport(width: Int(size.width), height: Int(size.height), camera: camera,
                                                              framing: nil, blueprintSplit: nil, section: nil, clearColor: clear,
                                                              contourWidth: 1, studio: studio))
        }
        func export(_ studio: StudioSettings) async throws -> Raster {
            let snapshot = ViewportPNG.Snapshot(bodies: [body], camera: camera, viewportSize: size, studio: studio)
            return try await Raster(ViewportPNG.image(snapshot, resolution: .viewport))
        }

        let legacy = try await preview(nil), live = try await preview(transparent)
        let photo = try await export(opaque)
        XCTAssertEqual(live.bytes, photo.bytes)
        let top = live.pixel(atX: 0, y: 0), base = live.pixel(atX: 0, y: live.height - 1)
        XCTAssertEqual(top.w, 255); XCTAssertEqual(base.w, 255)
        XCTAssertGreaterThan(Int(base.y) - Int(top.y), 60); XCTAssertGreaterThan(top.z, top.x)
        XCTAssertGreaterThan(base.z, base.x)

        var custom = opaque
        custom.backdrop = .customGradient
        custom.gradientStart = OpaqueSRGB(255, 0, 0)
        custom.gradientEnd = OpaqueSRGB(0, 0, 255)
        custom.gradientAngle = 90
        let across = try await export(custom), viewport = try await preview(custom)
        XCTAssertEqual(across.bytes, viewport.bytes)
        XCTAssertGreaterThan(across.pixel(atX: 0, y: across.height / 2).x, 250)
        XCTAssertGreaterThan(across.pixel(atX: across.width - 1, y: across.height / 2).z, 250)
        custom.gradientAngle = -90
        let reversed = try await export(custom)
        XCTAssertGreaterThan(reversed.pixel(atX: 0, y: 0).z, 250)
        XCTAssertGreaterThan(reversed.pixel(atX: reversed.width - 1, y: reversed.height - 1).x, 250)
        XCTAssertEqual(reversed.center, live.center)
        custom.transparentPNG = true
        let customCutout = try await export(custom), cutout = try await export(transparent)
        XCTAssertEqual(customCutout.bytes, cutout.bytes); XCTAssertEqual(cutout.pixel(atX: 0, y: 0), .zero)
        XCTAssertEqual(cutout.pixel(atX: 0, y: cutout.height - 1), .zero); XCTAssertEqual(cutout.center, live.center)
        XCTAssertEqual(live.center.w, 255)
        let model = try await preview(nil)
        XCTAssertEqual(model.bytes, legacy.bytes)
    }

    @MainActor func testAsterAluminumSoftboxReflectionsInNativePNG() async throws {
        let (document, viewport, folder) = try await asterStudio(backdrop: .midnight)
        defer { document.cancelOperations() }

        document.studioSettings.reflections = 0
        let before = try await renderAster(document, viewport: viewport, preset: .aluminum,
                                           output: folder.appendingPathComponent("Aster - Reflections Off.png"))
        document.studioSettings.reflections = StudioSettings().reflections
        let after = try await renderAster(document, viewport: viewport, preset: .aluminum,
                                          output: folder.appendingPathComponent("Aster - Softbox Reflections.png"))
        XCTAssertEqual(after.width, 2000); XCTAssertEqual(after.height, 1250)
        XCTAssertEqual(before.pixel(atX: 0, y: 0), after.pixel(atX: 0, y: 0))
        // These points sit inside the two broad highlights on the fixed Aster composition.
        XCTAssertGreaterThan(Int(after.pixel(atX: 825, y: 688).y) - Int(before.pixel(atX: 825, y: 688).y), 30,
                             "The outer shoulder should reflect the key softbox.")
        XCTAssertGreaterThan(Int(after.pixel(atX: 1095, y: 406).y) - Int(before.pixel(atX: 1095, y: 406).y), 30,
                             "The inside bore should reflect the key softbox.")
        XCTAssertLessThan(after.pixel(atX: 1030, y: 688).y, before.pixel(atX: 1030, y: 688).y,
                          "The shoulder between the highlights should keep its contrast.")
        document.studioSettings.softboxShape = .strip
        let strip = try await renderAster(document, viewport: viewport, preset: .aluminum,
                                          output: folder.appendingPathComponent("Aster - Strip.png"))
        // Only the reflection cards change. A narrow strip illuminates
        // fewer pixels on the same curved shoulder.
        func highlightWidth(_ image: Raster) -> Int {
            (720..<950).filter { x in
                Int(image.pixel(atX: x, y: 688).y) - Int(before.pixel(atX: x, y: 688).y) > 20
            }.count
        }
        XCTAssertLessThan(highlightWidth(strip), highlightWidth(after))
        let rig = document.studioSettings.lighting
        document.studioSettings.softboxSize = 200
        let wider = try await renderAster(document, viewport: viewport, preset: .aluminum,
                                     output: folder.appendingPathComponent("Aster - wider.png"))
        XCTAssertGreaterThan(highlightWidth(wider), highlightWidth(strip))
        document.studioSettings.softboxLift = 105
        let lifted = try await renderAster(document, viewport: viewport, preset: .aluminum,
                                     output: folder.appendingPathComponent("Aster - lifted.png"))
        XCTAssertLessThan(highlightWidth(lifted), highlightWidth(wider))
        XCTAssertEqual(document.studioSettings.lighting.keyDirection, rig.keyDirection)
        XCTAssertEqual(document.studioSettings.lighting.fillTint, rig.fillTint)
        XCTAssertEqual(strip.pixel(atX: 0, y: 0), after.pixel(atX: 0, y: 0))
    }

    @MainActor func testAsterSlateGradientWithNativeSteelAndPlastic() async throws {
        let (document, viewport, folder) = try await asterStudio(backdrop: .slateGradient)
        defer { document.cancelOperations() }
        let id = try XCTUnwrap(document.part.bodies.first?.id)

        func capture(_ preset: BodyAppearancePreset, name: String) async throws -> Raster {
            document.setBodyAppearance(preset, for: id)
            let output = folder.appendingPathComponent(name + ".png")
            let raster = try await renderAster(document, viewport: viewport, preset: preset, output: output)
            let attachment = XCTAttachment(contentsOfFile: output)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
            return raster
        }

        let steel = try await capture(.steel, name: "Aster - Steel on Slate Gradient")
        let plastic = try await capture(.plastic, name: "Aster - Plastic on Slate Gradient")
        XCTAssertEqual(steel.pixel(atX: 0, y: 0), plastic.pixel(atX: 0, y: 0))
        XCTAssertEqual(steel.pixel(atX: 0, y: steel.height - 1), plastic.pixel(atX: 0, y: plastic.height - 1))
        XCTAssertGreaterThan(Int(steel.pixel(atX: 0, y: steel.height - 1).y) - Int(steel.pixel(atX: 0, y: 0).y), 60)
        func shoulderContrast(_ raster: Raster) -> Int {
            Int(raster.pixel(atX: 825, y: 688).y) - Int(raster.pixel(atX: 1030, y: 688).y)
        }
        XCTAssertGreaterThan(shoulderContrast(steel), shoulderContrast(plastic) + 20)
    }
}

private extension XCTestCase {
    @MainActor func asterStudio(backdrop: StudioSettings.Backdrop) async throws -> (SceneDocument, DrawableViewport, URL) {
        let folder = try temporaryFolder(), copy = try copyExample("19 Aster Indexer Housing.maccad", to: folder)
        let document = try await openDocument(at: copy), body = try XCTUnwrap(document.part.bodies.first)
        XCTAssertEqual(document.part.bodies.count, 1)
        let viewport = try DrawableViewport(document: document), size = CGSize(width: 2000, height: 1250)
        viewport.frame.size = size
        viewport.drawableSize = size
        document.camera.fit(minimum: body.scene.properties.minimum, maximum: body.scene.properties.maximum)
        document.camera.angles = Camera.angles(facing: SIMD3(2.35, -3.1, 2.65))
        document.camera.zoom(0.45, anchoredAt: CGPoint(x: size.width / 2, y: size.height / 2), in: size)
        document.camera.pan(horizontal: 0, vertical: -3, viewport: size)
        document.toggleStudio()
        document.studioSettings = .init(lightRotation: 10, exposure: 0.15, backdrop: backdrop,
                                        showsGroundShadow: true, showsAmbientOcclusion: true)
        return (document, viewport, folder)
    }

    @MainActor func renderAster(_ document: SceneDocument, viewport: DrawableViewport, preset: BodyAppearancePreset,
                                output: URL) async throws -> Raster {
        viewport.update(increasedContrast: false, light: false)
        let request = try document.imageExportRequest(for: .studio)
        guard case .solid(let snapshot) = request.content else { throw ViewportPNG.Failure.invalidScene }
        XCTAssertEqual(snapshot.bodies.first?.preset, preset)
        await (try XCTUnwrap(document.exportImage(request, resolution: .viewport, to: output, replacingExisting: false))).value
        XCTAssertNil(document.error)
        let imageSource = try XCTUnwrap(CGImageSourceCreateWithURL(output as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(imageSource, 0, nil))
        return try Raster(image)
    }

    @MainActor func box() async throws -> SolidScene {
        let service = geometry
        return try await service.scene(for: service.box(width: 24, depth: 14, height: 9))
    }
}
