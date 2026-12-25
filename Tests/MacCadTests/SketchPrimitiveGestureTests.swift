import AppKit
import Carbon.HIToolbox
import MacCadSketch
import SwiftUI
import XCTest
@testable import MacCad
@testable import MacCadCore

final class SketchPrimitiveGestureTests: XCTestCase {
    @MainActor func testRectangleAndCirclePrecisionDefaultsUseTheDocumentUnit() throws {
        let defaults: [(SketchInspector.Input, Double)] = [
            (.width, 60), (.height, 40), (.centeredDiameter, 10), (.centerX, 10), (.centerY, 10), (.positionedDiameter, 6)
        ]
        for unit in [LengthUnit.mm, .inch] {
            let inputs = SketchInspector.PrecisionInputs(unit: unit, defaultPlacement: .lowerLeft)
            for (field, expected) in defaults {
                XCTAssertEqual(try Dimensions.length(inputs[field], unit: unit), expected, accuracy: 0.0001, "\(field) in \(unit)")
            }
        }
    }

    @MainActor func testNativeRectangleAndCircleDragsFormAnExactXZPlateAndRoundTripThroughSTL() async throws {
        let history = makeHistory()
        try await setParameters([.init(name: "bore", kind: .length, formula: try .init("10 mm", unit: .mm))], in: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        document.beginSketch(plane: .xz)
        let id = try XCTUnwrap(document.sketch?.id), tools = document.sketchTools
        let fixture = NativeCanvas(document)
        defer { fixture.window.close() }
        let surface = try await fixture.surface(), paper = Paper.Framing.initial.paper(in: surface.bounds.size)

        tools.choose(.rectangle)
        tools.snapsToGrid = true
        await fixture.settle()
        let corner = paper.screen(.zero), opposite = paper.screen(Point2(60, 40))
        try fixture.press(corner, in: surface)
        try fixture.drag(opposite, in: surface)
        XCTAssertTrue(tools.primitivePress?.didDrag == true); XCTAssertEqual(document.sketch?.draft.entities.count, 0)
        XCTAssertFalse(document.canUndo)
        try fixture.escape(in: surface)
        try fixture.release(opposite, in: surface)
        XCTAssertEqual(document.sketch?.draft.entities.count, 0); XCTAssertTrue(tools.guides.isEmpty)
        XCTAssertFalse(document.canUndo)

        try fixture.press(corner, in: surface)
        try fixture.drag(opposite, in: surface)
        try fixture.release(opposite, in: surface)
        try await waitForSketchSolve(in: document)
        let rectangle = try XCTUnwrap(document.sketch?.draft)
        XCTAssertEqual(rectangle.entities.count, 4)
        XCTAssertEqual(rectangle.constraints.filter { $0.kind == .horizontal }.count, 2)
        XCTAssertEqual(rectangle.constraints.filter { $0.kind == .vertical }.count, 2)
        XCTAssertTrue(rectangle.constraints.contains { $0.refs.contains(.origin) })
        document.undo()
        XCTAssertEqual(document.sketch?.draft.entities.count, 0); XCTAssertFalse(document.canUndo)
        document.redo()
        XCTAssertEqual(document.sketch?.draft, rectangle)

        tools.choose(.circle)
        tools.snapsToGrid = false
        await fixture.settle()
        let center = paper.screen(Point2(30, 20)), perimeter = paper.screen(Point2(35, 20))
        try fixture.press(center, in: surface)
        try fixture.drag(perimeter, in: surface)
        XCTAssertEqual(document.sketch?.draft, rectangle)
        try fixture.release(perimeter, in: surface)
        try await waitForSketchSolve(in: document)
        let dragged = try XCTUnwrap(document.sketch?.draft.entities.last)
        guard case .circle(_, let draggedRadius) = dragged.curve else { return XCTFail("Expected the dragged circle.") }
        XCTAssertEqual(draggedRadius, 5, accuracy: 1e-7)
        document.undo()
        XCTAssertEqual(document.sketch?.draft, rectangle)

        await fixture.settle()
        try fixture.click(center, in: surface)
        XCTAssertTrue(tools.canEnterPrimitiveSize)
        tools.primitiveWidth = "bore"
        tools.placeExactPrimitive(toward: nil, in: document)
        try await waitForSketchSolve(in: document)
        let plate = try XCTUnwrap(document.sketch?.draft)
        XCTAssertEqual(plate.entities.count, 5)
        let dimension = try XCTUnwrap(plate.constraints.last { $0.kind == .radius })
        XCTAssertEqual(dimension.value, .scalar(5))
        XCTAssertEqual(document.sketch?.dimensionFormulas[.scalar(dimension.id)]?.text, "(bore) / 2")
        await document.finishSketchAndWait()
        XCTAssertNil(document.error)
        document.beginCommand(.extrude)
        await document.applyCommand { $0.amount = "8 mm" }
        let body = try document.firstBody(), volume = 8 * (2400 - 25 * Double.pi)
        assertSolid(body.scene.properties, volume: volume, min: SIMD3(0, -8, 0), max: SIMD3(60, 0, 40))
        let reopened = try await saveAndReopenDocument(document, named: "Dragged XZ Plate.maccad").document
        defer { reopened.cancelOperations() }
        XCTAssertEqual(reopened.part.sketches[id]?.solution.sketch, plate)
        let replay = try reopened.firstBody()
        XCTAssertEqual(replay.version, body.version)
        assertSolid(replay.scene.properties, volume: volume, min: SIMD3(0, -8, 0), max: SIMD3(60, 0, 40))

        let stl = try temporaryFolder().appendingPathComponent("Dragged XZ Plate.stl")
        try await geometry.writeSTL([.init(solid: replay.scene.solid, name: "Dragged XZ Plate")], to: stl)
        XCTAssertEqual(try BinarySTL(contentsOf: stl).signedVolume, volume, accuracy: 2)
    }

    @MainActor func testNativeClickSizingSlotAndLineChainKeepIndependentUndoEdits() async throws {
        let document = try makeDocument()
        defer { document.cancelOperations() }
        document.beginSketch()
        let tools = document.sketchTools, fixture = NativeCanvas(document)
        defer { fixture.window.close() }
        let surface = try await fixture.surface(), paper = Paper.Framing.initial.paper(in: surface.bounds.size)

        tools.choose(.rectangle)
        await fixture.settle()
        let anchor = Point2(52, 37)
        try fixture.click(paper.screen(anchor), in: surface)
        XCTAssertTrue(tools.canEnterPrimitiveSize)
        tools.primitiveWidth = "-1 mm"
        tools.primitiveHeight = "1 in"
        tools.placeExactPrimitive(toward: .zero, in: document)
        XCTAssertTrue(tools.canEnterPrimitiveSize); XCTAssertFalse(document.canUndo)
        tools.primitiveWidth = "12 mm"
        try fixture.panAndCancel(at: paper.screen(Point2(38, 34)), in: surface)
        XCTAssertEqual(tools.guides.count, 1)
        assertXY(try XCTUnwrap(tools.guides.first), anchor.x, anchor.y, accuracy: 1e-10)
        XCTAssertEqual(tools.primitiveWidth, "12 mm"); XCTAssertEqual(tools.primitiveHeight, "1 in")
        tools.placeExactPrimitive(toward: .zero, in: document)
        try await waitForSketchSolve(in: document)
        let rectangle = try XCTUnwrap(document.sketch?.draft), bounds = try XCTUnwrap(Paper.Bounds(draft: rectangle))
        assertXY(bounds.minimum, 40, 11.6)
        assertXY(bounds.maximum, 52, 37)
        XCTAssertEqual(rectangle.constraints.compactMap { $0.kind == .length ? $0.value : nil }, [.scalar(12), .scalar(25.4)])
        document.undo()
        XCTAssertFalse(document.canUndo)

        tools.choose(.slot)
        await fixture.settle()
        let first = paper.screen(Point2(13, 20)), second = paper.screen(Point2(43, 20))
        try fixture.press(first, in: surface)
        try fixture.drag(second, in: surface)
        try fixture.release(second, in: surface)
        XCTAssertTrue(tools.canEnterPrimitiveSize); XCTAssertFalse(document.canUndo)
        try fixture.press(second, in: surface)
        let width = paper.screen(Point2(36, 24))
        try fixture.drag(width, in: surface)
        try fixture.release(width, in: surface)
        try await waitForSketchSolve(in: document)
        let slot = try XCTUnwrap(document.sketch?.draft)
        XCTAssertEqual(slot.entities.filter(\.contributesToProfile).count, 4)
        XCTAssertEqual(slot.entities.filter { $0.curve.kind == .arc }.count, 2)
        XCTAssertEqual(try XCTUnwrap(SketchRegions.find(in: slot).first).area, 240 + 16 * .pi, accuracy: 1e-6)
        document.undo()
        XCTAssertFalse(document.canUndo)

        tools.choose(.line)
        await fixture.settle()
        let points = [Point2.zero, Point2(32, 0), Point2(32, 16), Point2(53, 16)]
        for point in points {
            try fixture.click(paper.screen(point), in: surface)
            try await waitForSketchSolve(in: document)
            await fixture.settle()
        }
        let chain = try XCTUnwrap(document.sketch?.draft)
        XCTAssertEqual(chain.entities.count, 3)
        for (previous, next) in zip(chain.entities, chain.entities.dropFirst()) {
            let join: Set<SketchRef> = [.init(previous.id, .end), .init(next.id, .start)]
            XCTAssertTrue(chain.constraints.contains { $0.kind == .coincident && Set($0.refs) == join })
        }
        XCTAssertEqual(tools.guides.count, 1)
        document.cancelCommand()
        XCTAssertEqual(tools.tool, .line); XCTAssertTrue(tools.guides.isEmpty)
        try fixture.click(paper.screen(Point2(59, 30)), in: surface)
        XCTAssertEqual(document.sketch?.draft, chain)
        try fixture.click(paper.screen(Point2(69, 36)), in: surface)
        try await waitForSketchSolve(in: document)
        XCTAssertEqual(document.sketch?.draft.entities.count, 4)
        document.undo()
        XCTAssertEqual(document.sketch?.draft, chain)
        document.undo()
        XCTAssertEqual(document.sketch?.draft.entities.count, 2)
    }

    @MainActor private func waitForSketchSolve(in document: SceneDocument, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await waitUntil { !document.isSolvingSketchDraft }
        XCTAssertNil(document.error, file: file, line: line)
    }

    @MainActor private final class NativeCanvas {
        private final class TestWindow: NSWindow {
            override var isKeyWindow: Bool { true }
        }

        let window: NSWindow
        let host: NSHostingView<WorkspaceView>

        init(_ document: SceneDocument) {
            window = TestWindow(contentRect: NSRect(x: 80, y: 100, width: 1140, height: 690),
                                styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            window.title = "Direct Sketch Tools — MacCad"
            host = NSHostingView(rootView: WorkspaceView(document: document, openSTEP: {}, exportToFile: { _ in }, openShopDrawing: {},
                openExplodedDrawing: {}, openPartsList: {}, openModelingWorkflows: {}, chooseImageExport: { _ in },
                completeSaveOrExport: { _, _ in }, openReusablePart: {}, openPartLibrary: { _ in }, dropLibraryPart: { _, _ in false },
                chooseConfigurationSTLArchive: { _ in }, chooseConfigurationFabricationPackage: { _ in }))
            window.contentView = host
            window.orderFrontRegardless()
        }

        func settle() async {
            try? await Task.sleep(for: .milliseconds(100))
            host.layoutSubtreeIfNeeded()
        }

        func surface() async throws -> SketchNavigationInput.EventSurface {
            await settle()
            return try XCTUnwrap(Self.surface(in: host))
        }

        private static func surface(in view: NSView) -> SketchNavigationInput.EventSurface? {
            if let surface = view as? SketchNavigationInput.EventSurface { return surface }
            return view.subviews.lazy.compactMap { surface(in: $0) }.first
        }

        func click(_ point: CGPoint, in surface: SketchNavigationInput.EventSurface) throws {
            try press(point, in: surface)
            try release(point, in: surface)
        }

        func press(_ point: CGPoint, in surface: SketchNavigationInput.EventSurface) throws {
            XCTAssertTrue(try pointer(.leftMouseDown, at: point, in: surface), "Canvas press at \(point)")
        }

        func drag(_ point: CGPoint, in surface: SketchNavigationInput.EventSurface) throws {
            XCTAssertTrue(try pointer(.leftMouseDragged, at: point, in: surface), "Canvas drag at \(point)")
        }

        func release(_ point: CGPoint, in surface: SketchNavigationInput.EventSurface) throws {
            XCTAssertTrue(try pointer(.leftMouseUp, at: point, in: surface), "Canvas release at \(point)")
        }

        private func pointer(_ type: NSEvent.EventType, at point: CGPoint, in surface: SketchNavigationInput.EventSurface) throws -> Bool {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: surface.convert(point, to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
            return surface.handleNavigation(event) == nil
        }

        func escape(in surface: SketchNavigationInput.EventSurface) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: UInt16(kVK_Escape)))
            XCTAssertNil(surface.handleNavigation(event))
        }

        func panAndCancel(at point: CGPoint, in surface: SketchNavigationInput.EventSurface) throws {
            XCTAssertTrue(try pointer(.rightMouseDown, at: point, in: surface))
            let target = CGPoint(x: point.x + 43, y: point.y + 37)
            XCTAssertTrue(try pointer(.rightMouseDragged, at: target, in: surface))
            try escape(in: surface)
            XCTAssertTrue(try pointer(.rightMouseUp, at: target, in: surface))
        }

    }
}
