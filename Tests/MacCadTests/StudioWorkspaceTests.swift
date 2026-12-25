import AppKit
import SwiftUI
import ImageIO
import simd
import MacCadSketch
@testable import MacCadCore
import XCTest
@testable import MacCad

final class StudioWorkspaceTests: XCTestCase {
    // UI-35. Capture the real sheets with the example rather than a mocked catalog.
    @MainActor func testMaterialSphereLibraryUsesNativeRenderer() async throws {
        let palette = try await ViewportRenderer().materialSwatches([.turnedBrass, .glass, .blackLeather])
        XCTAssertEqual(palette.count, 3)
        XCTAssertEqual(palette[.blackLeather]?.width, 128)
        if ProcessInfo.processInfo.environment["MACCAD_ARGENTO_CAPTURE"] != nil {
            let destination = repoRoot.appendingPathComponent(".build/v033")
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            let (doc, _) = try await openExampleDocument("296 Argento Rangefinder")
            defer { doc.cancelOperations() }
            let views: [(String, AnyView, CGSize)] = [
                ("library", AnyView(MaterialLibrary(current: .brushedTitanium, face: false) { _ in }), CGSize(width: 628, height: 556)),
                ("options", AnyView(CompareFinishesSheet(document: doc, close: {})), CGSize(width: 1060, height: 840))
            ]
            for (name, view, size) in views {
                let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).environment(\.colorScheme, .dark))
                let panel = NSPanel(contentRect: CGRect(origin: CGPoint(x: -23000, y: -23000), size: size),
                                    styleMask: [.titled], backing: .buffered, defer: false)
                panel.contentView = host
                panel.appearance = NSAppearance(named: .darkAqua)
                panel.setFrameOrigin(NSPoint(x: -23000, y: -23000))
                panel.orderBack(nil)
                defer { panel.close() }
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .seconds(name == "library" ? 1 : 6))
                host.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try data.write(to: destination.appendingPathComponent("\(name).png"))
            }
        }
    }

    // UI-34. Drive a real Metal drawable manually so this also runs on an occluded screen.
    @MainActor func testRealismRestartsAfterOrbitAndAStoppedMotorPose() async throws {
        try XCTSkipUnless(StudioSettings.rayTracingSupported)
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        await doc.openTemplate(.parametricBox).value
        let view = try DrawableViewport(document: doc)
        let rect = NSRect(x: -23000, y: -23000, width: 160, height: 100)
        let panel = NSPanel(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = view
        panel.setFrameOrigin(rect.origin)
        panel.orderBack(nil)
        defer { panel.close() }
        view.drawableSize = rect.size
        doc.modelLighting = .realism
        func change() {
            view.update(increasedContrast: false, light: false)
            view.draw()
        }
        func resume() async throws {
            try await waitUntil(iterations: 100, interval: .milliseconds(20)) {
                if view.completedSamples < 2 { view.draw() }
                return view.completedSamples >= 2
            }
            XCTAssertGreaterThanOrEqual(view.completedSamples, 2)
        }
        change()
        try await resume()
        doc.camera.orbit(horizontal: 12, vertical: 5)
        change()
        XCTAssertEqual(view.completedSamples, 0)
        try await resume()
        let id = try XCTUnwrap(doc.visibleGeometry.first?.id)
        doc.motorPose[id] = .init(pivot: .zero, axis: SIMD3(0, 0, 1), angle: 0.4,
                                  translation: SIMD3(2, 0, 0), carrierPivot: nil)
        change()
        XCTAssertEqual(view.completedSamples, 0)
        try await resume()
    }

    @MainActor func testRealismContinuesAfterItsWindowBecomesVisibleAgain() async throws {
        final class CoveredPanel: NSPanel {
            var uncovered = false
            override var occlusionState: NSWindow.OcclusionState { uncovered ? .visible : [] }
        }
        try XCTSkipUnless(StudioSettings.rayTracingSupported)
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        await doc.openTemplate(.parametricBox).value
        let view = try DrawableViewport(document: doc)
        let rect = NSRect(x: -23000, y: -23000, width: 160, height: 100)
        let panel = CoveredPanel(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = view
        panel.setFrameOrigin(rect.origin)
        panel.orderBack(nil)
        defer { panel.close() }
        view.drawableSize = rect.size
        doc.modelLighting = .realism
        view.update(increasedContrast: false, light: false)
        try await waitUntil(iterations: 100, interval: .milliseconds(20)) {
            if view.completedSamples < 2 { view.draw() }
            return view.completedSamples >= 2
        }
        try await waitUntil(iterations: 100, interval: .milliseconds(20)) { view.refinementPaused }
        XCTAssertTrue(view.refinementPaused)
        panel.uncovered = true
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: panel)
        // MTKView does not report a pending draw through needsDisplay. Resuming clears the pause and requests one.
        XCTAssertFalse(view.refinementPaused)
    }

    @MainActor func testModelLightingKeepsModelEditingAndStudioIndependent() async throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        await doc.openTemplate(.parametricBox).value
        let viewport = try DrawableViewport(document: doc)
        viewport.frame.size = CGSize(width: 320, height: 180)
        viewport.drawableSize = viewport.frame.size
        let camera = doc.camera, original = doc.studioSettings, revision = doc.part.package.manifest.revision
        let dark = try XCTUnwrap(doc.viewportLighting(light: false, increasedContrast: false))
        XCTAssertEqual(dark, ModelLighting.midnight.settings(light: true, edges: false))
        XCTAssertNil(doc.viewportLighting(light: false, increasedContrast: true))
        XCTAssertTrue(dark.showsAmbientOcclusion && dark.showsGroundShadow)
        let moving = dark.movingPreview(visibleBodies: 1)
        XCTAssertFalse(moving.showsAmbientOcclusion || moving.showsGroundShadow)
        XCTAssertFalse(dark.rayTracing)
        XCTAssertEqual(camera.studioLens(dark), camera)
        doc.modelLighting = .amber
        doc.modelEdges = true
        viewport.update(increasedContrast: false, light: false)
        let snapshot = try viewport.pngSnapshot()
        XCTAssertTrue(snapshot.studio?.forModel == true && snapshot.studio?.showsModelEdges == true)
        XCTAssertNil(doc.effectiveStudioSettings)
        _ = try await ViewportPNG.image(snapshot, resolution: .viewport)
        doc.blueprintSplit = 0.42
        XCTAssertNil(doc.viewportLighting(light: false, increasedContrast: false))
        doc.blueprintSplit = nil
        doc.toggleStudio()
        XCTAssertEqual(doc.viewportLighting(light: true, increasedContrast: false), original)
        doc.toggleStudio()
        XCTAssertEqual(doc.modelLighting, .amber)
        doc.modelLighting = .classic
        XCTAssertNil(doc.viewportLighting(light: true, increasedContrast: false))
        XCTAssertEqual(doc.part.package.manifest.revision, revision)
    }

    @MainActor func testInspectionCommandsRetainStudioSetupAcrossCaptureAndRecall() async throws {
        let (history, _, _) = try await makeStockHistory(thickness: 7)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let viewport = try DrawableViewport(document: document)
        viewport.frame.size = CGSize(width: 480, height: 270)
        viewport.drawableSize = viewport.frame.size
        var photo = StudioSettings.Preset.workshop.settings
        photo.finish = .powder
        photo.showsModelEdges = true
        photo.framesForHD = true
        photo.rayTracing = StudioSettings.rayTracingSupported
        document.studioSettings = photo
        let zebra = try XCTUnwrap(CommandSearch.Command.search("Zebra Stripes", in: document).defaultCommand)
        XCTAssertEqual(zebra, .zebraStripes)
        zebra.run(in: document)
        XCTAssertEqual(document.effectiveStudioSettings?.zebraStripes, true)
        document.studioSettings.zebraCount = 31
        document.studioSettings.zebraAngle = -45
        document.composeStudio(.front)
        func captureAndSave(_ name: String) throws -> CADID {
            viewport.update(increasedContrast: false, light: false)
            let request = try document.imageExportRequest(for: .studio)
            guard case .solid(let snapshot) = request.content else { throw SketchError.invalid("Expected the Studio preview.") }
            XCTAssertEqual(snapshot.studio, document.studioSettings)
            XCTAssertFalse(snapshot.preservesViewportFraming)
            try document.saveCameraView(named: name)
            return try XCTUnwrap(document.part.package.manifest.savedCameraViews.last?.id)
        }
        let stripes = document.studioSettings, zebraView = try captureAndSave("Surface continuity")
        document.toggleStudio()
        zebra.run(in: document)
        XCTAssertEqual(document.effectiveStudioSettings, stripes)
        let draft = try XCTUnwrap(CommandSearch.Command.search("Draft Analysis", in: document).defaultCommand)
        XCTAssertEqual(draft, .draftAnalysis)
        draft.run(in: document)
        XCTAssertTrue(document.studioSettings.draftAnalysis); XCTAssertFalse(document.studioSettings.zebraStripes)
        document.studioSettings.draftDirection = .negativeY
        document.studioSettings.draftAngle = 1.25
        let analysis = document.studioSettings, draftView = try captureAndSave("Side pull")
        draft.run(in: document)
        photo.zebraCount = 31
        photo.zebraAngle = -45
        photo.draftDirection = .negativeY
        photo.draftAngle = 1.25
        XCTAssertEqual(document.effectiveStudioSettings, photo)
        document.studioSettings = StudioSettings.Preset.classic.settings
        document.recallCameraView(draftView)
        XCTAssertEqual(document.effectiveStudioSettings, analysis)
        document.recallCameraView(zebraView)
        XCTAssertEqual(document.effectiveStudioSettings, stripes)
    }

    @MainActor func testHDFramingFitsVisibleMeshAtBothLensesAndRespectsSectionAndPlacement() async throws {
        let source = fixtures.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Examples/01 First Plate.maccad")
        let document = try await openDocument(at: source, geometry: geometry)
        defer { document.cancelOperations() }
        let body = try XCTUnwrap(document.visibleGeometry.first)
        let mesh = body.scene.mesh, bounds = body.scene.properties, shift = SIMD3<Double>(1e7, -5e7, 93)
        let half = ViewportSection(axis: .x, offset: (bounds.minimum.x + bounds.maximum.x) / 2)
        document.toggleStudio()
        for lens in Camera.Projection.allCases {
            for section in [nil, half] {
                let offset = section == nil ? shift : .zero
                var camera = Camera()
                camera.projection = lens
                let frame = try XCTUnwrap(camera.framedForHD([body], offsets: [body.id: offset], section: section, fill: 0.88))
                let matrix = frame.matrix(aspect: 16.0 / 9, relativeTo: frame.center)
                var minP = SIMD2<Float>(repeating: .infinity), maxP = -minP
                func check(_ world: SIMD3<Double>) {
                    let p = matrix * SIMD4(SIMD3<Float>(world + offset - frame.center), 1)
                    XCTAssertGreaterThan(p.w, 0); XCTAssertTrue((0...1).contains(p.z / p.w))
                    let xy = SIMD2(p.x, p.y) / p.w
                    minP = simd_min(minP, xy)
                    maxP = simd_max(maxP, xy)
                }
                if let section { section.includeVisibleExtrema(of: mesh, in: check) }
                else { for vertex in mesh.vertices { check(mesh.worldPoint(vertex.position)) } }
                XCTAssertEqual(max(maxP.x, maxP.y), 0.88, accuracy: 1e-5)
                XCTAssertEqual(min(minP.x, minP.y), -0.88, accuracy: 1e-5)
                XCTAssertEqual(try Camera(savedPose: frame.savedPose()), frame)
            }
        }
        document.viewportSection = .init(axis: .x, offset: bounds.maximum.x + 1)
        XCTAssertNil(document.studioFrame())
        document.viewportSection = half
        let pose = try XCTUnwrap(document.studioFrame(orientation: .top))
        document.applyStudioFrame(pose)
        XCTAssertTrue(document.studioSettings.framesForHD); XCTAssertEqual(document.camera, pose)
        XCTAssertEqual(document.camera.center.x, (half.offset + bounds.maximum.x) / 2, accuracy: 1e-5)
        for (azimuth, elevation) in [(-72.5, 14.25), (37, 90), (-176, -90)] {
            let angles = try XCTUnwrap(Camera.orbitAngles(azimuth: azimuth, elevation: elevation))
            let custom = try XCTUnwrap(document.studioFrame(angles: angles, projection: .perspective, fill: 0.86))
            XCTAssertEqual(custom.orbitDegrees.x, azimuth, accuracy: 0.0001)
            XCTAssertEqual(custom.orbitDegrees.y, elevation, accuracy: 0.0001)
            XCTAssertEqual(custom.eyeDirection.z, Float(sin(elevation * .pi / 180)), accuracy: 1e-6)
            XCTAssertEqual(custom.projection, .perspective)
        }
        XCTAssertNil(Camera.orbitAngles(azimuth: .infinity, elevation: 0))
        XCTAssertNil(Camera.orbitAngles(azimuth: 0, elevation: -91))
    }

    @MainActor func testAsterRimsAndSavedStudioComposition() async throws {
        let service = geometry
        let source = fixtures.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Examples/19 Aster Indexer Housing.maccad")
        let copy = try temporaryFolder().appendingPathComponent(source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: copy)
        let document = try await openDocument(at: copy, geometry: service)
        defer { document.cancelOperations() }
        let part = document.part
        let pattern = try XCTUnwrap(part.package.manifest.features.first { $0.name == "Eight crown fixing counterbores" })
        document.selectFeature(pattern.id)
        XCTAssertTrue(document.showsHoleSelectionGuide)
        let viewport = try DrawableViewport(document: document)
        viewport.update(increasedContrast: false, light: false)
        XCTAssertTrue(viewport.highlightedBodyIndices.isEmpty)
        let hole = try XCTUnwrap(part.drawingHoleParameters(for: pattern))
        let versions = pattern.repeatTargets.map { BodyVersion($0.bodyId, pattern.id) }
        let callout = try XCTUnwrap(BlueprintHoleCallout.Source(hole: hole, from: versions, bodies: document.visibleGeometry,
                                                               in: part, includesExistingSeed: true))
        let verified = try await callout.verify(using: service), rims = try XCTUnwrap(verified?.selectionRims.first)
        XCTAssertEqual(rims.centers.count, 8); XCTAssertEqual(try XCTUnwrap(rims.seed), rims.centers.first)
        let center = try XCTUnwrap(rims.pitchCenter), pitch = simd_distance(center, try XCTUnwrap(rims.seed))
        XCTAssertGreaterThan(pitch, 0)
        for point in rims.centers { XCTAssertEqual(simd_distance(point, center), pitch, accuracy: 1e-6) }

        let split = 0.37
        document.blueprintSplit = split
        CommandSearch.Command.section.run(in: document)
        XCTAssertNotNil(document.viewportSection); XCTAssertEqual(document.blueprintSplit, split)
        XCTAssertEqual(CommandSearch.Command.matching("", in: document).first, .section)
        CommandSearch.Command.section.run(in: document)
        XCTAssertNil(document.viewportSection); XCTAssertEqual(document.recentCommands, [.section])
        CommandSearch.Command.blueprint.run(in: document)
        XCTAssertNil(document.blueprintSplit)
        XCTAssertEqual(CommandSearch.Command.search("Photo Studio", in: document).defaultCommand, .studio)
        document.toggleStudio()
        XCTAssertFalse(document.showsHoleSelectionGuide)
        XCTAssertEqual(document.studioSettings, StudioSettings.Preset.showcase.settings)
        document.studioSettings = StudioSettings.Preset.workshop.settings
        document.studioSettings.lightRotation = -70
        document.studioSettings.keyIntensity = 35
        document.studioSettings.keyFilter = .init(255, 174, 89)
        document.studioSettings.fillFilter = .init(70, 145, 239)
        document.studioSettings.rimFilter = .init(165, 238, 250)
        document.studioSettings.fillIntensity = 0
        document.studioSettings.rimIntensity = 280
        document.studioSettings.backdrop = .customGradient
        document.studioSettings.gradientStart = .init(21, 45, 78)
        document.studioSettings.gradientEnd = .init(235, 164, 75)
        document.studioSettings.gradientAngle = -64
        document.studioSettings.reflectionDepth = 2
        document.studioSettings.shadowSoftness = 165
        document.studioSettings.shadowQuality = .fine
        document.studioSettings.softboxShape = .wide
        document.studioSettings.softboxSize = 145
        document.studioSettings.softboxLift = 65
        document.studioSettings.reflectionShadows = true
        document.studioSettings.reflectionQuality = .standard
        document.studioSettings.occlusionRadiusMM = 25
        document.studioSettings.colorBounce = 72
        document.studioSettings.rayTracing = StudioSettings.rayTracingSupported
        document.studioSettings.framesForHD = true
        document.composeStudio(.front)
        let studio = document.studioSettings, camera = document.camera
        try document.saveCameraView(named: "Workshop")
        let id = try XCTUnwrap(document.part.package.manifest.savedCameraViews.last?.id)
        let (reopened, _) = try await saveAndReopenDocument(document, named: "Lighting.maccad", geometry: service)
        defer { reopened.cancelOperations() }
        XCTAssertFalse(reopened.showsStudio)
        let revision = reopened.part.package.manifest.revision
        reopened.recallCameraView(id)
        XCTAssertEqual(reopened.effectiveStudioSettings, studio); XCTAssertEqual(reopened.camera, camera)
        XCTAssertEqual(reopened.part.package.manifest.revision, revision)
        reopened.toggleStudio()
        try reopened.updateCameraView(id)
        XCTAssertNil(reopened.part.package.manifest.savedCameraViews.last?.pose.studio)
    }

    @MainActor func testStudioRetainsSettingsAcrossModelSwitchesAndResetsOnOpen() async throws {
        let service = geometry, examples = examplesDirectory
        let source = examples.appendingPathComponent("03 Steel Bolt-Circle Flange.maccad")
        let document = try await openDocument(at: source, geometry: service)
        defer { document.cancelOperations() }
        let viewport = try DrawableViewport(document: document)
        viewport.frame.size = CGSize(width: 720, height: 510)
        viewport.drawableSize = viewport.frame.size
        document.blueprintSplit = 0.41
        viewport.update(increasedContrast: false, light: false, blueprintSplit: 0.41)
        let uploads = viewport.meshUploadCount, baseline = document.part.package.manifest
        let geometryID = document.part.evaluationID, hadUndo = document.canUndo

        XCTAssertEqual(CommandSearch.Command.matching("Photo Studio", in: document).first, .studio)
        document.toggleStudio()
        document.studioSettings.lightRig = .warm
        document.studioSettings.exposure = 1.2
        document.studioSettings.backdrop = .sand
        document.studioSettings.showsGroundShadow = true
        document.studioSettings.showsAmbientOcclusion = true
        document.studioSettings.rayTracing = StudioSettings.rayTracingSupported
        document.studioSettings.transparentPNG = true
        document.studioSettings.reflections = 55
        viewport.update(increasedContrast: false, light: false)
        XCTAssertEqual(viewport.meshUploadCount, uploads)
        let request = try document.imageExportRequest(for: .studio)
        guard case .solid(let snapshot) = request.content else { return XCTFail("Expected a native solid image.") }
        XCTAssertNil(snapshot.blueprintSplit); XCTAssertTrue(snapshot.preservesViewportFraming)
        XCTAssertEqual(snapshot.studio, document.studioSettings); XCTAssertEqual(document.blueprintSplit, 0.41)

        let folder = try temporaryFolder(), output = folder.appendingPathComponent("Studio.png")
        await (try XCTUnwrap(document.exportImage(request, resolution: .viewport, to: output, replacingExisting: false))).value
        XCTAssertNil(document.error)
        let bytes = try Data(contentsOf: output)
        let image = try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData, nil))
        XCTAssertEqual(CGImageSourceCreateImageAtIndex(image, 0, nil)?.width, 720)
        document.studioSettings.reflections = 25
        XCTAssertNil(document.exportImage(request, resolution: .viewport, to: output, replacingExisting: true))
        XCTAssertEqual(try Data(contentsOf: output), bytes)

        let configured = document.studioSettings
        document.toggleStudio()
        XCTAssertNil(document.effectiveStudioSettings)
        viewport.update(increasedContrast: false, light: false, blueprintSplit: document.blueprintSplit)
        XCTAssertEqual(viewport.meshUploadCount, uploads)
        document.toggleStudio()
        XCTAssertEqual(document.effectiveStudioSettings, configured)
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertEqual(document.part.evaluationID, geometryID); XCTAssertEqual(document.canUndo, hadUndo)

        document.studioSettings.transparentPNG = false
        document.studioSettings.framesForHD = true
        XCTAssertEqual(StudioSettings.hdFrame(in: viewport.drawableSize), CGSize(width: 720, height: 405))
        XCTAssertEqual(StudioSettings.hdFrame(in: CGSize(width: 900, height: 360)), CGSize(width: 640, height: 360))
        viewport.update(increasedContrast: false, light: false)
        let opaque = try document.imageExportRequest(for: .studio)
        guard case .solid(let framed) = opaque.content else { return XCTFail("Expected the HD composition.") }
        XCTAssertFalse(framed.preservesViewportFraming)
        let photo = folder.appendingPathComponent("Bolt Circle in Studio.png")
        await (try XCTUnwrap(document.exportImage(opaque, resolution: .hd, to: photo, replacingExisting: false))).value
        XCTAssertNil(document.error)
        let attachment = XCTAttachment(contentsOfFile: photo)
        attachment.name = "Warm Workshop bolt circle with ambient occlusion"
        attachment.lifetime = .keepAlways
        add(attachment)

        await document.openCopy(document.part.package).value
        XCTAssertFalse(document.showsStudio)
        XCTAssertEqual(document.studioSettings, StudioSettings.Preset.showcase.settings)
    }
}
