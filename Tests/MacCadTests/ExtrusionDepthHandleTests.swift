import AppKit
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class ExtrusionDepthHandleTests: XCTestCase {
    // HIST-07. A retained preview must never advertise an invalid new depth.
    @MainActor func testDepthHandleTracksOnlyTheValidatedDraftAndReturnsAfterCorrection() async throws {
        let (history, _, extrusion) = try await makeStockHistory(thickness: 8)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let baseline = document.part.package.manifest
        await document.editFeatureAndPreview(extrusion.id) { $0.amount = "14 mm" }
        XCTAssertEqual(document.extrusionDepthGuides.first?.value, 14)
        document.changeCommand { $0.amount = "-2" }
        XCTAssertNotNil(document.preview)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.extrusionDepthGuides.isEmpty)
        await document.previewCommand { $0.amount = "12 mm" }
        XCTAssertTrue(document.canApplyPreview)
        XCTAssertEqual(document.extrusionDepthGuides.first?.value, 12)
        document.cancelCommand()
        XCTAssertEqual(document.part.package.manifest, baseline)
    }

    @MainActor func testNativePointerAndArrowKeysEditAnXZExtrusionBeforeOneApply() async throws {
        let history = makeHistory()
        let profile = try await add(Feature.rectSketch(Point2(-15, -10), Point2(15, 10), on: .xz), to: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let baseline = document.part.package.manifest
        document.selectFeature(profile.id)
        document.beginCommand(.extrude) { $0.amount = "8 mm" }
        await document.previewAndAssert()
        let guide = try XCTUnwrap(document.extrusionDepthGuides.first)
        XCTAssertEqual(guide.field, .amount); XCTAssertEqual(guide.end.y, -8, accuracy: 1e-8)
        XCTAssertEqual(guide.direction, SIMD3(0, -1, 0)); XCTAssertEqual(guide.depthScale, 1)
        assertPlate(try document.firstPreviewBody(), minimumY: -8, maximumY: 0)

        let viewport = try DrawableViewport(document: document)
        let window = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 900, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = viewport
        defer { window.close() }
        window.orderFrontRegardless()
        document.orient(.isometric, animated: false)
        viewport.update(increasedContrast: false, light: false)
        let camera = document.camera
        let handles = try XCTUnwrap(viewport.extrusionDepthHandles(camera: camera, size: viewport.bounds.size))
        let handle = try XCTUnwrap(handles.handles.first { $0.guide.field == .amount })
        let size = viewport.bounds.size, aspect = Float(viewport.drawableSize.width / viewport.drawableSize.height)
        let projection = camera.matrix(aspect: aspect, relativeTo: camera.center)
        let cap = try XCTUnwrap(camera.screenPoint(guide.end, matrix: projection, size: size))
        let capAt12 = try XCTUnwrap(camera.screenPoint(guide.end + 4 * guide.direction, matrix: projection, size: size))
        let anchor = handle.tip
        let destination = CGPoint(x: anchor.x + capAt12.x - cap.x, y: anchor.y + capAt12.y - cap.y)

        func mouse(_ type: NSEvent.EventType, at canvas: CGPoint) throws -> NSEvent {
            let local = CGPoint(x: canvas.x, y: viewport.isFlipped ? canvas.y : viewport.bounds.height - canvas.y)
            return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: viewport.convert(local, to: nil), modifierFlags: [],
                                                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                    context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
        }

        viewport.mouseDown(with: try mouse(.leftMouseDown, at: anchor))
        viewport.mouseDragged(with: try mouse(.leftMouseDragged, at: destination))
        XCTAssertEqual(document.activeExtrusionDepthField, .amount)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        XCTAssertNil(document.activeExtrusionDepthField); XCTAssertTrue(document.canApplyPreview)
        assertPlate(try document.firstPreviewBody(), minimumY: -8, maximumY: 0)
        viewport.update(increasedContrast: false, light: false)

        viewport.mouseDown(with: try mouse(.leftMouseDown, at: anchor))
        viewport.mouseDragged(with: try mouse(.leftMouseDragged, at: destination))
        XCTAssertEqual(document.activeExtrusionDepthField, .amount)
        viewport.mtkView(viewport, drawableSizeWillChange: CGSize(width: size.width + 1, height: size.height))
        XCTAssertNil(document.activeExtrusionDepthField); XCTAssertTrue(document.canApplyPreview)
        assertPlate(try document.firstPreviewBody(), minimumY: -8, maximumY: 0)
        viewport.update(increasedContrast: false, light: false)

        viewport.mouseDown(with: try mouse(.leftMouseDown, at: anchor))
        XCTAssertEqual(document.activeExtrusionDepthField, .amount); XCTAssertFalse(document.canApplyPreview)
        viewport.mouseDragged(with: try mouse(.leftMouseDragged, at: destination))
        XCTAssertEqual(document.part.package.manifest, baseline); XCTAssertFalse(document.canApplyPreview)
        viewport.mouseUp(with: try mouse(.leftMouseUp, at: destination))
        await document.waitUntilIdle()
        XCTAssertNil(document.activeExtrusionDepthField)
        XCTAssertEqual(document.camera, camera, "A depth drag must not orbit the viewport.")
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        assertPlate(try document.firstPreviewBody(), minimumY: -12, maximumY: 0)

        func key(_ character: String, code: UInt16, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                            windowNumber: window.windowNumber, context: nil, characters: character,
                                            charactersIgnoringModifiers: character, isARepeat: false, keyCode: code))
        }
        viewport.update(increasedContrast: false, light: false)
        viewport.keyDown(with: try key("\u{f700}", code: 126))
        await document.waitUntilIdle()
        assertPlate(try document.firstPreviewBody(), minimumY: -13, maximumY: 0)
        viewport.update(increasedContrast: false, light: false)
        viewport.keyDown(with: try key("\u{f702}", code: 123))
        await document.waitUntilIdle()
        assertPlate(try document.firstPreviewBody(), minimumY: -12, maximumY: 0)
        viewport.update(increasedContrast: false, light: false)
        viewport.keyDown(with: try key("\u{f703}", code: 124, flags: .shift))
        await document.waitUntilIdle()
        assertPlate(try document.firstPreviewBody(), minimumY: -22, maximumY: 0)
        viewport.update(increasedContrast: false, light: false)
        viewport.keyDown(with: try key("\u{f701}", code: 125, flags: .shift))
        await document.waitUntilIdle()
        assertPlate(try document.firstPreviewBody(), minimumY: -12, maximumY: 0)

        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        XCTAssertEqual(document.part.package.manifest.revision, baseline.revision + 1)
        let body = try document.firstBody()
        assertPlate(body, minimumY: -12, maximumY: 0)
        document.undo()
        XCTAssertTrue(document.part.bodies.isEmpty)
        XCTAssertEqual(document.part.package.manifest.features, baseline.features)
        document.redo()
        XCTAssertEqual(try document.firstBody().version, body.version)

        let reopened = try await saveAndReopenDocument(document, named: "Depth Handle XZ.maccad").document
        defer { reopened.cancelOperations() }
        let restored = try reopened.firstBody()
        XCTAssertEqual(restored.version, body.version)
        assertPlate(restored, minimumY: -12, maximumY: 0)
        let stl = try temporaryFolder().appendingPathComponent("Depth Handle XZ.stl")
        try await geometry.writeSTL([.init(solid: restored.scene.solid, name: "Plate")], to: stl)
        XCTAssertEqual(try BinarySTL(contentsOf: stl).signedVolume, 7_200, accuracy: 1e-4)
    }

    @MainActor func testSignedDirectionsAndTwoSidedDepthStayOnTheSketchNormal() async throws {
        let (history, _, extrusion) = try await makeStockHistory(size: Point2(30, 20), origin: Point2(-15, -10),
                                                                  thickness: 8, plane: .xz)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        document.editFeature(extrusion.id)
        await document.previewCommand { $0.direction = .reverse; $0.usesStartOffset = true; $0.startOffset = "2 mm" }
        let reverse = try XCTUnwrap(document.extrusionDepthGuides.first)
        XCTAssertEqual(reverse.direction, SIMD3(0, 1, 0)); XCTAssertEqual(reverse.end.y, 6, accuracy: 1e-8)
        XCTAssertEqual(reverse.depthScale, 1)
        try await drag(.amount, to: 12, in: document)
        assertPlate(try document.firstPreviewBody(), minimumY: -2, maximumY: 10)

        await document.previewCommand { $0.direction = .symmetric; $0.usesStartOffset = false; $0.amount = "8 mm" }
        let symmetric = try XCTUnwrap(document.extrusionDepthGuides.first)
        XCTAssertEqual(symmetric.depthScale, 2); XCTAssertEqual(abs(symmetric.end.y), 4, accuracy: 1e-8)
        try await drag(.amount, to: 12, in: document)
        assertPlate(try document.firstPreviewBody(), minimumY: -6, maximumY: 6)

        await document.previewCommand { $0.direction = .twoSides; $0.amount = "8 mm"; $0.reverseDistance = "4 mm" }
        let guides = document.extrusionDepthGuides
        XCTAssertEqual(Set(guides.map(\.field)), [.amount, .reverseDistance])
        let forward = try XCTUnwrap(guides.first { $0.field == .amount })
        let backward = try XCTUnwrap(guides.first { $0.field == .reverseDistance })
        XCTAssertEqual(forward.direction, SIMD3(0, -1, 0)); XCTAssertEqual(backward.direction, SIMD3(0, 1, 0))
        XCTAssertEqual(backward.end.y, 4, accuracy: 1e-8)
        try await drag(.reverseDistance, to: 6, in: document)
        XCTAssertEqual(try document.command?.dimensionValue(.amount, unit: document.unit), 8)
        assertPlate(try document.firstPreviewBody(), minimumY: -8, maximumY: 6)
    }

    @MainActor func testEscapeRestoresOriginalPreviewAndRetiresPendingSamples() async throws {
        let gate = QualificationGate(resources: testResources, holdTimeout: .seconds(10))
        let (history, _, extrusion) = try await makeStockHistory(size: Point2(30, 20), origin: Point2(-15, -10),
                                                                  thickness: 8, plane: .xz, geometry: gate.geometry)
        let document = try await openDocument(copyOf: history.current.package, geometry: gate.geometry)
        defer { gate.signal(); document.cancelOperations() }
        document.editFeature(extrusion.id)
        await document.previewAndAssert()
        let baseline = document.part.package.manifest, originalCommand = document.command
        let token = try XCTUnwrap(document.beginExtrusionDepthDrag(.amount))
        gate.arm()
        XCTAssertTrue(document.updateExtrusionDepthDrag(token, to: 11))
        _ = try await waitForObservation("the depth drag reaches native extrusion evaluation", timeout: .seconds(5)) {
            gate.isEntered ? true : nil
        }
        XCTAssertTrue(document.updateExtrusionDepthDrag(token, to: 17)); XCTAssertFalse(document.canApplyPreview)
        document.applyPreview()
        XCTAssertEqual(document.part.package.manifest, baseline)

        document.cancelCommand()
        XCTAssertNil(document.activeExtrusionDepthField); XCTAssertEqual(document.command, originalCommand)
        XCTAssertFalse(document.updateExtrusionDepthDrag(token, to: 20))
        gate.signal()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        assertPlate(try document.firstPreviewBody(), minimumY: -8, maximumY: 0)
        let current = try XCTUnwrap(document.beginExtrusionDepthDrag(.amount))
        document.finishExtrusionDepthDrag(token)
        XCTAssertEqual(document.activeExtrusionDepthField, .amount)
        XCTAssertTrue(document.updateExtrusionDepthDrag(current, to: 10))
        document.finishExtrusionDepthDrag(current)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        assertPlate(try document.firstPreviewBody(), minimumY: -10, maximumY: 0)
        XCTAssertEqual(document.part.package.manifest, baseline)
    }

    @MainActor func testNamedDepthCannotDragOrNudgeAndThroughAllHasNoGuide() async throws {
        let history = makeHistory()
        try await setParameters([.init(name: "plate_depth", kind: .length, formula: try .init("8 mm", unit: .mm))], in: history)
        let profile = try await add(Feature.rectSketch(Point2(-15, -10), Point2(15, 10)), to: history)
        let depth = try ParameterFormula("plate_depth", unit: .mm)
        let feature = try await add(Feature.extrude(profile.id, distance: 8, expressions: [.init(field: .amount, formula: depth)]), to: history)
        let hole = try await add(Feature.sketch(try .circle(center: .zero, radius: 3)), to: history)
        let stock = try bodyFor(feature.id, in: history)
        let cut = try await add(Feature.extrude(hole.id, distance: 8, mode: .cut, extent: .throughAll,
                                                extraInputs: [.target(stock.version)]), to: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let baseline = document.part.package.manifest
        document.editFeature(feature.id)
        await document.previewAndAssert()
        let guide = try XCTUnwrap(document.extrusionDepthGuides.first)
        XCTAssertTrue(guide.isLinked); XCTAssertNil(document.beginExtrusionDepthDrag(.amount))
        XCTAssertFalse(document.nudgeExtrusionDepth(.amount, by: 1))
        XCTAssertEqual(try document.command?.feature(unit: document.unit).expressions,
                       baseline.features.first { $0.id == feature.id }?.expressions)
        XCTAssertEqual(document.part.package.manifest, baseline)
        document.cancelCommand()

        document.editFeature(cut.id)
        await document.previewAndAssert()
        XCTAssertTrue(document.extrusionDepthGuides.isEmpty); XCTAssertNil(document.beginExtrusionDepthDrag(.amount))
        XCTAssertFalse(document.nudgeExtrusionDepth(.amount, by: 1))
        XCTAssertEqual(try document.firstPreviewBody().scene.properties.volume, (600 - 9 * .pi) * 8, accuracy: 1e-5)
    }

    func testPerspectiveDragInterpretsSymmetricDepthAsTotalSpan() throws {
        var camera = Camera()
        camera.projection = .perspective
        camera.fit(minimum: SIMD3(-15, -4, -10), maximum: SIMD3(15, 4, 10))
        let guide = ExtrusionDepthGuide(field: .amount, end: SIMD3(0, -4, 0), direction: SIMD3(0, -1, 0),
                                        value: 8, depthScale: 2, isLinked: false)
        let size = CGSize(width: 900, height: 700), aspect = Float(size.width / size.height)
        let handles = ExtrusionDepthHandles(camera: camera, guides: [guide], size: size, aspect: aspect)
        let handle = try XCTUnwrap(handles.handles.first)
        let lens = camera.matrix(aspect: aspect, relativeTo: camera.center)
        func screen(_ mm: Double) -> CGPoint? { camera.screenPoint(guide.end + mm * guide.direction, matrix: lens, size: size) }
        let samples = stride(from: 0.0, through: 18.0, by: 0.1).compactMap { mm in screen(mm).map { (mm, $0) } }
        let anchor = try XCTUnwrap(samples.min { first, second in
            hypot(first.1.x - handle.tip.x, first.1.y - handle.tip.y) < hypot(second.1.x - handle.tip.x, second.1.y - handle.tip.y)
        })
        let drag = try XCTUnwrap(handles.beginDrag(on: .amount, at: anchor.1))
        let next = try XCTUnwrap(screen(anchor.0 + 2))
        XCTAssertEqual(try XCTUnwrap(drag.depth(at: next)), 12, accuracy: 1e-5)
    }

    @MainActor private func drag(_ field: ModelInputError.Field, to value: Double, in document: SceneDocument,
                                 file: StaticString = #filePath, line: UInt = #line) async throws {
        let token = try XCTUnwrap(document.beginExtrusionDepthDrag(field), document.error ?? "", file: file, line: line)
        XCTAssertTrue(document.updateExtrusionDepthDrag(token, to: value), file: file, line: line)
        document.finishExtrusionDepthDrag(token)
        await document.waitUntilIdle(file: file, line: line)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "", file: file, line: line)
    }

    private func assertPlate(_ body: EvaluatedBody, minimumY: Double, maximumY: Double,
                             file: StaticString = #filePath, line: UInt = #line) {
        let properties = body.scene.properties
        XCTAssertEqual(properties.volume, 600 * (maximumY - minimumY), accuracy: 1e-5, file: file, line: line)
        XCTAssertEqual(properties.minimum.y, minimumY, accuracy: 1e-8, file: file, line: line)
        XCTAssertEqual(properties.maximum.y, maximumY, accuracy: 1e-8, file: file, line: line)
        XCTAssertEqual(properties.minimum.x, -15, accuracy: 1e-8, file: file, line: line)
        XCTAssertEqual(properties.maximum.x, 15, accuracy: 1e-8, file: file, line: line)
        XCTAssertEqual(properties.minimum.z, -10, accuracy: 1e-8, file: file, line: line)
        XCTAssertEqual(properties.maximum.z, 10, accuracy: 1e-8, file: file, line: line)
    }
}
