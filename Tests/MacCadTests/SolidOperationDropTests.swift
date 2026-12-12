import AppKit
import MacCadSketch
import SwiftUI
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class SolidOperationDropTests: XCTestCase {
    @MainActor func testExtrudeDropTargetsOnlyTheHoveredXZRegionAndAppliesOneEdit() async throws {
        let (document, sketch) = try await twoRegionDocument()
        defer { document.cancelOperations() }
        let (window, viewport) = try await hostWorkspace(document)
        defer { window.close() }
        let baseline = document.part.package.manifest
        let content = try XCTUnwrap(window.contentView)
        let button = try XCTUnwrap(toolButtons(in: content).first { $0.tool == .extrude })
        try click(button, in: window)
        XCTAssertNil(button.operationSource)
        XCTAssertEqual(document.command?.kind, .extrude)
        XCTAssertNil(document.command?.profileRegion)
        document.cancelCommand()
        viewport.update(increasedContrast: false, light: false)
        XCTAssertEqual(document.part.package.manifest, baseline)

        let region = try XCTUnwrap(document.solidOperationProfiles.first?.regions.first { $0.contains(Point2(90, 5)) })
        let cursor = try project(SIMD3(90, 0, 5), in: viewport, document: document)
        let source = try XCTUnwrap(document.solidOperationSource(for: .extrude))

        XCTAssertTrue(viewport.updateSolidOperationDrop(source, at: cursor))
        XCTAssertEqual(document.solidOperationDropIndicator.value?.hit.target, .region(sketch: sketch, boundary: region.reference))
        XCTAssertNil(document.command)
        XCTAssertEqual(document.part.package.manifest, baseline)
        try await captureIfRequested(window, viewport: viewport, document: document,
                                     named: "Drop Extrude on the smaller XZ outline")
        viewport.draggingExited(nil)
        XCTAssertNil(document.solidOperationDropIndicator.value)

        XCTAssertTrue(viewport.performSolidOperationDrop(source, at: cursor))
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertNil(document.solidOperationDropIndicator.value)
        XCTAssertEqual(document.command?.profileRegion, region.reference)
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertTrue(document.part.bodies.isEmpty)
        assertSmallXZPlate(try document.firstPreviewBody())
        try await captureIfRequested(window, viewport: viewport, document: document,
                                     named: "Extrude drop before Apply", showDepth: true)
        document.cancelCommand()
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertTrue(document.part.bodies.isEmpty)

        viewport.update(increasedContrast: false, light: false)
        XCTAssertFalse(viewport.performSolidOperationDrop(source, at: cursor), "A closed draft must retire the original drag source.")
        let fresh = try XCTUnwrap(document.solidOperationSource(for: .extrude))
        XCTAssertTrue(viewport.performSolidOperationDrop(fresh, at: cursor))
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()

        let body = try document.firstBody()
        XCTAssertEqual(document.part.package.manifest.revision, baseline.revision + 1)
        XCTAssertEqual(document.part.package.manifest.features.count, baseline.features.count + 1)
        assertSmallXZPlate(body)
        document.undo()
        XCTAssertTrue(document.part.bodies.isEmpty)
        XCTAssertEqual(document.part.package.manifest.features, baseline.features)
        document.redo()
        XCTAssertEqual(try document.firstBody().version, body.version)

        let reopened = try await saveAndReopenDocument(document, named: "Dropped XZ outline.maccad").document
        defer { reopened.cancelOperations() }
        let restored = try reopened.firstBody()
        XCTAssertEqual(restored.version, body.version)
        assertSmallXZPlate(restored)
    }

    @MainActor func testExtrudeDropRejectsForeignStaleOccludedAndEmptyTargets() async throws {
        let (document, sketch) = try await twoRegionDocument(addingObstruction: true)
        defer { document.cancelOperations() }
        let foreign = try await openDocument(copyOf: document.part.package)
        defer { foreign.cancelOperations() }
        let (window, viewport) = try host(document)
        defer { window.close() }
        let cursor = try project(SIMD3(30, 0, 20), in: viewport, document: document)
        let hidden = try project(SIMD3(90, 0, 5), in: viewport, document: document)
        let empty = try project(SIMD3(70, 0, 5), in: viewport, document: document)
        let source = try XCTUnwrap(document.solidOperationSource(for: .extrude))
        let baseline = document.part.package.manifest

        XCTAssertTrue(viewport.updateSolidOperationDrop(source, at: cursor))
        XCTAssertFalse(viewport.updateSolidOperationDrop(source, at: hidden), "The nearer solid hides the sketch at this point.")
        XCTAssertNil(document.solidOperationDropIndicator.value)
        XCTAssertFalse(viewport.performSolidOperationDrop(source, at: hidden))
        XCTAssertFalse(viewport.performSolidOperationDrop(source, at: empty))
        XCTAssertFalse(viewport.performSolidOperationDrop(try XCTUnwrap(foreign.solidOperationSource(for: .extrude)), at: cursor))
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertNil(document.command)

        document.toggleSketchVisibility(sketch)
        await document.waitUntilIdle()
        viewport.update(increasedContrast: false, light: false)
        XCTAssertFalse(viewport.performSolidOperationDrop(source, at: cursor))
        let fresh = try XCTUnwrap(document.solidOperationSource(for: .extrude))
        XCTAssertFalse(viewport.performSolidOperationDrop(fresh, at: cursor), "A hidden sketch cannot receive a drop.")
        XCTAssertNil(document.command)
    }

    @MainActor func testFilletAndChamferDropUseTheExactVisiblePersistentEdge() async throws {
        let history = makeHistory()
        let sketch = try await add(Feature.rectSketch(Point2(80, 0), Point2(100, 10), on: .xz), to: history)
        _ = try await add(Feature.extrude(sketch.id, distance: 8), to: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let (window, viewport) = try host(document, fitMinimum: SIMD3(80, -8, 0), fitMaximum: SIMD3(100, 0, 10))
        defer { window.close() }
        let baseline = document.part.package.manifest
        let body = try document.firstBody()
        let mesh = body.scene.mesh
        let edge = try XCTUnwrap(mesh.edges.first { edge in
            let points = mesh.edgePoints[edge.points].map(mesh.worldPoint)
            return edge.isStraight && !points.isEmpty && points.allSatisfy { abs($0.y + 8) < 1e-8 && abs($0.z - 10) < 1e-8 }
        })
        let key = try XCTUnwrap(mesh.edgeReferences[edge.key])
        let cursor = try project(SIMD3(90, -8, 10), in: viewport, document: document)
        let corner = try project(SIMD3(100, -8, 10), in: viewport, document: document)
        let interior = try project(SIMD3(90, -8, 5), in: viewport, document: document)
        let fillet = try XCTUnwrap(document.solidOperationSource(for: .fillet))

        XCTAssertFalse(viewport.updateSolidOperationDrop(fillet, at: interior))
        XCTAssertFalse(viewport.updateSolidOperationDrop(fillet, at: corner))
        XCTAssertFalse(viewport.performSolidOperationDrop(fillet, at: corner))
        XCTAssertNil(document.command)
        XCTAssertTrue(viewport.updateSolidOperationDrop(fillet, at: cursor))
        XCTAssertEqual(document.solidOperationDropIndicator.value?.hit.target, .edge(body: body.version, key: key))
        XCTAssertTrue(viewport.performSolidOperationDrop(fillet, at: cursor))
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertEqual(document.command?.edgeSlots, [.init(body: body.version, key: key)])
        XCTAssertEqual(try document.firstPreviewBody().scene.properties.volume, 1_600 - 20 * (1 - Double.pi / 4), accuracy: 1e-5)
        document.cancelCommand()
        XCTAssertEqual(document.part.package.manifest, baseline)

        viewport.update(increasedContrast: false, light: false)
        let chamfer = try XCTUnwrap(document.solidOperationSource(for: .chamfer))
        XCTAssertTrue(viewport.performSolidOperationDrop(chamfer, at: cursor))
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertEqual(document.command?.edgeSlots, [.init(body: body.version, key: key)])
        XCTAssertEqual(try document.firstPreviewBody().scene.properties.volume, 1_590, accuracy: 1e-5)
        XCTAssertEqual(document.part.package.manifest, baseline)
        document.applyPreview()
        XCTAssertEqual(try document.firstBody().id, body.id)
        XCTAssertEqual(document.part.package.manifest.revision, baseline.revision + 1)
    }

    @MainActor private func twoRegionDocument(addingObstruction: Bool = false) async throws -> (SceneDocument, CADID) {
        let history = makeHistory()
        let large = try SketchDraft.rectangle(.zero, Point2(60, 40))
        let small = try SketchDraft.rectangle(Point2(80, 0), Point2(100, 10))
        let draft = SketchDraft(entities: large.entities + small.entities, constraints: large.constraints + small.constraints)
        let sketch = try await add(Feature.sketch(draft, on: .xz, name: "Two plate outlines"), to: history)
        if addingObstruction {
            let blocker = try await add(Feature.rectSketch(Point2(85, 2), Point2(95, 8), on: .xz, offset: 2), to: history)
            _ = try await add(Feature.extrude(blocker.id, distance: 8), to: history)
        }
        return (try await openDocument(copyOf: history.current.package), sketch.id)
    }

    @MainActor private func host(_ document: SceneDocument, fitMinimum: SIMD3<Double> = .zero,
                                 fitMaximum: SIMD3<Double> = SIMD3(100, 0, 40)) throws -> (NSWindow, DrawableViewport) {
        let viewport = try DrawableViewport(document: document)
        let window = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 900, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = viewport
        window.orderFrontRegardless()
        document.camera.fit(minimum: fitMinimum, maximum: fitMaximum)
        document.orient(.front, animated: false)
        viewport.update(increasedContrast: false, light: false)
        return (window, viewport)
    }

    @MainActor private func hostWorkspace(_ document: SceneDocument) async throws -> (NSWindow, DrawableViewport) {
        let window = NSWindow(contentRect: CGRect(x: 80, y: 100, width: 1140, height: 690),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.title = "Direct Modeling — MacCad"
        let view = WorkspaceView(document: document, openSTEP: {}, exportToFile: { _ in }, openShopDrawing: {},
                                 openExplodedDrawing: {}, openPartsList: {}, openModelingWorkflows: {},
                                 chooseImageExport: { _ in }, completeSaveOrExport: { _, _ in }, openReusablePart: {},
                                 openPartLibrary: { _ in }, dropLibraryPart: { _, _ in false },
                                 chooseConfigurationSTLArchive: { _ in }, chooseConfigurationFabricationPackage: { _ in })
        let host = NSHostingView(rootView: view)
        window.contentView = host
        document.camera.fit(minimum: .zero, maximum: SIMD3(100, 0, 40))
        document.orient(.front, animated: false)
        window.orderFrontRegardless()
        try? await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        do {
            let viewport = try XCTUnwrap(document.solidViewport)
            XCTAssertEqual(Set(toolButtons(in: host).map { $0.tool.kind }), Set([.extrude, .fillet, .chamfer]))
            return (window, viewport)
        } catch {
            window.close()
            throw error
        }
    }

    @MainActor private func toolButtons(in view: NSView) -> [SolidOperationDragButton] {
        if let button = view as? SolidOperationDragButton { return [button] }
        return view.subviews.flatMap { toolButtons(in: $0) }
    }

    @MainActor private func click(_ button: SolidOperationDragButton, in window: NSWindow) throws {
        let center = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        let jitter = CGPoint(x: center.x + 2, y: center.y)
        func event(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        button.mouseDown(with: try event(.leftMouseDown, at: center))
        button.mouseDragged(with: try event(.leftMouseDragged, at: jitter))
        button.mouseUp(with: try event(.leftMouseUp, at: jitter))
    }

    @MainActor private func captureIfRequested(_ window: NSWindow, viewport: DrawableViewport, document: SceneDocument,
                                               named name: String, showDepth: Bool = false) async throws {
        guard ProcessInfo.processInfo.environment["MACCAD_OPERATION_DROP_SCREENSHOT"] == "1" else { return }
        let camera = document.camera
        defer { if showDepth { document.camera = camera } }
        if showDepth {
            document.orient(.isometric, animated: false)
            document.fit()
        }
        try await Task.sleep(for: .milliseconds(150))
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        viewport.update(increasedContrast: false, light: false)
        let bodies = document.visibleGeometry
        let renderer = try ViewportRenderer()
        try renderer.setMeshes(bodies.map(\.scene.mesh))
        renderer.bodyAppearance.changedBodies = document.changedBodyIndices(in: bodies)
        try renderer.setSketchPaths(viewport.sketchPaths, profile: document.viewportHighlightedProfile)
        let size = viewport.bounds.size
        let frame = try await renderer.captureViewport(width: Int(size.width.rounded()), height: Int(size.height.rounded()),
                                                       camera: document.camera, framing: nil, blueprintSplit: nil,
                                                       section: nil, clearColor: ViewportRenderer.background, contourWidth: 1)
        // A hosted window may have no screen. Give AppKit's bitmap capture the
        // Metal frame at the viewport's location, underneath the live SwiftUI controls.
        let replacement = NSImageView(frame: viewport.frame)
        replacement.imageScaling = .scaleAxesIndependently
        replacement.image = NSImage(cgImage: frame, size: size)
        let container = try XCTUnwrap(viewport.superview)
        container.addSubview(replacement, positioned: .above, relativeTo: viewport)
        viewport.isHidden = true
        defer { replacement.removeFromSuperview(); viewport.isHidden = false }
        let bitmap = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor private func project(_ point: SIMD3<Double>, in viewport: DrawableViewport, document: SceneDocument) throws -> CGPoint {
        let camera = document.camera
        let matrix = camera.matrix(aspect: Float(viewport.drawableSize.width / viewport.drawableSize.height), relativeTo: camera.center)
        return try XCTUnwrap(camera.screenPoint(point, matrix: matrix, size: viewport.bounds.size))
    }

    private func assertSmallXZPlate(_ body: EvaluatedBody, file: StaticString = #filePath, line: UInt = #line) {
        let properties = body.scene.properties
        XCTAssertEqual(properties.volume, 1_600, accuracy: 1e-6, file: file, line: line)
        XCTAssertLessThan(simd_distance(properties.minimum, SIMD3(80, -8, 0)), 1e-6, file: file, line: line)
        XCTAssertLessThan(simd_distance(properties.maximum, SIMD3(100, 0, 10)), 1e-6, file: file, line: line)
    }
}
