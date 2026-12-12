import AppKit
import MacCadSketch
import SwiftUI
import XCTest
@testable import MacCad
@testable import MacCadCore

final class SketchReferenceDimensionTests: XCTestCase {
    func testSolvedReferencesHonorSelectionDrivingDimensionsConstructionAndDisplayUnits() throws {
        let line = SketchEntity(.line(Point2(-25.4, -15), Point2(25.4, -15)))
        let circle = SketchEntity(.circle(center: Point2(-13, 6), radius: 6.35))
        let arc = SketchEntity(.arc(center: Point2(13, 6), radius: 12.7, startAngle: 0, sweep: .pi))
        let construction = SketchEntity(.line(Point2(0, -20), Point2(0, 20)), construction: true)
        let fixedRadius = SketchConstraint(.radius, [circle.wholeReference], .scalar(6.35))
        let draft = SketchDraft(entities: [line, circle, arc, construction], constraints: [fixedRadius])
        let selected = SketchReferenceDimension.measure(in: draft, visibility: .selected, selection: [arc.id, circle.id, construction.id])
        XCTAssertEqual(selected.map(\.id), [.reference(arc.id, .radius)])
        XCTAssertEqual(selected.first?.value, 12.7)
        XCTAssertTrue(SketchReferenceDimension.measure(in: draft, visibility: .selected, selection: []).isEmpty)
        XCTAssertTrue(SketchReferenceDimension.measure(in: draft, visibility: .hidden, selection: [line.id]).isEmpty)

        let all = SketchReferenceDimension.measure(in: draft, visibility: .all, selection: [])
        XCTAssertEqual(all.map(\.id), [.reference(line.id, .length), .reference(arc.id, .radius)])
        XCTAssertEqual(all.map { $0.label(in: .mm) }, ["L 50.8 mm", "R12.7 mm"])
        XCTAssertEqual(all.map { $0.label(in: .inch) }, ["L 2 in", "R0.5 in"])
        let plane = Paper(size: CGSize(width: 660, height: 510), center: .zero, zoom: 1)
        let canvas = SketchDimensionMark.canvasLayout(for: draft, in: plane, unit: .inch, active: nil, references: all)
        XCTAssertEqual(Set(canvas.marks.filter { $0.reference != nil }.map(\.label)), ["(L 2 in)", "(R0.5 in)"])
        let pngLayout = SketchDimensionMark.layout(for: draft, in: plane, unit: .inch, active: nil)
        XCTAssertEqual(pngLayout.map(\.id), [fixedRadius.id])
        XCTAssertTrue(pngLayout.allSatisfy { $0.reference == nil })

        var edited = draft
        edited.entities[0].curve = .line(Point2(-25.4, -15), Point2(50.8, -15))
        let after = try XCTUnwrap(SketchReferenceDimension.measure(in: edited, visibility: .selected, selection: [line.id]).first)
        XCTAssertEqual(after.id, all.first?.id)
        XCTAssertEqual(after.value, 76.2, accuracy: 1e-7)
    }

    func testReferencePlacementHasIndependentIdentityAndRetainsItsMeasuredLeader() throws {
        let line = SketchEntity(.line(Point2(-14, -5), Point2(14, -5)))
        let relation = SketchConstraint(.horizontal, [line.wholeReference], id: line.id)
        let draft = SketchDraft(entities: [line], constraints: [relation])
        let paper = Paper(size: CGSize(width: 640, height: 520), center: .zero, zoom: 1)
        let measurements = SketchReferenceDimension.measure(in: draft, visibility: .all, selection: [])
        let original = SketchDimensionMark.canvasLayout(for: draft, in: paper, unit: .mm, active: nil, references: measurements)
        let reference = try XCTUnwrap(original.marks.first { $0.annotationID == .reference(line.id, .length) })
        let previousRelation = try XCTUnwrap(original.marks.first { $0.annotationID == .constraint(relation.id) })
        let target = CGPoint(x: 460, y: 105)
        var placement = SketchLabelPlacement()
        placement.begin(reference, at: reference.labelPosition)
        XCTAssertNil(placement.finish(at: target, in: paper, avoiding: []))
        let moved = SketchDimensionMark.canvasLayout(for: draft, in: paper, unit: .mm, active: nil,
                                                      manualPositions: placement.displayedPositions, references: measurements)
        let movedReference = try XCTUnwrap(moved.marks.first { $0.annotationID == .reference(line.id, .length) })
        XCTAssertEqual(movedReference.labelPosition, target)
        XCTAssertEqual(moved.marks.first { $0.annotationID == .constraint(relation.id) }?.labelPosition, previousRelation.labelPosition)
        XCTAssertTrue(movedReference.path.boundingRect.insetBy(dx: -0.01, dy: -0.01).contains(target))
        XCTAssertEqual(reference.label, movedReference.label)
        XCTAssertNil(placement.positions[.constraint(relation.id)])
    }

    @MainActor func testNativeReferenceIsPassiveUntilEnabledAndMakesAnUndoableDrivingDimension() async throws {
        let history = makeHistory()
        var draft = try SketchDraft.rectangle(.zero, Point2(60, 40), dimensioned: true)
        let passive = try draft.positionedCircle(center: Point2(19, 20), radius: 5)
        let driven = try draft.positionedCircle(center: Point2(42, 20), radius: 5)
        draft.constraints.removeAll { $0.kind == .radius && $0.refs.first?.entityId == passive }
        draft.entities.append(SketchEntity(.line(Point2(7, 33), Point2(24, 33)), construction: true))
        let profile = try await add(Feature.sketch(draft, name: "Mounting Plate Layout"), to: history)
        _ = try await add(Feature.extrude(profile.id, distance: 8), to: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        document.editFeature(profile.id)
        let before = try XCTUnwrap(document.sketch)
        let baseline = document.part.package.manifest
        let solid = try document.firstBody()
        let volume = solid.scene.properties.volume
        let passiveRef = SketchRef(passive, .entity)
        document.sketchTools.replaceSelection([passiveRef])

        let window = KeyboardWindow(contentRect: NSRect(x: 80, y: 100, width: 1140, height: 690),
                                    styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.title = "Mounting Plate Layout — MacCad"
        let workspace = WorkspaceView(document: document, openSTEP: {}, exportToFile: { _ in }, openShopDrawing: {},
                                      openExplodedDrawing: {}, openPartsList: {}, openModelingWorkflows: {},
                                      chooseImageExport: { _ in }, completeSaveOrExport: { _, _ in }, openReusablePart: {},
                                      openPartLibrary: { _ in }, dropLibraryPart: { _, _ in false },
                                      chooseConfigurationSTLArchive: { _ in }, chooseConfigurationFabricationPackage: { _ in })
        let host = NSHostingView(rootView: workspace)
        window.contentView = host
        defer { window.close() }
        window.orderFrontRegardless()
        await settle(host)

        let surface = try XCTUnwrap(eventSurface(in: host))
        let paper = Paper.Framing.fitted(try XCTUnwrap(Paper.Bounds(draft: before.draft))).paper(in: surface.bounds.size)
        let measurements = SketchReferenceDimension.measure(in: before.draft, visibility: .selected, selection: [passive])
        let reference = try XCTUnwrap(measurements.first)
        let markup = SketchDimensionMark.canvasLayout(for: before.draft, in: paper, unit: .mm, active: nil, references: measurements)
        let mark = try XCTUnwrap(markup.marks.first { $0.annotationID == reference.id })
        XCTAssertEqual(mark.label, "(R5 mm)")
        XCTAssertFalse(try pointer(.leftMouseDown, at: mark.labelPosition, surface: surface, window: window))
        XCTAssertFalse(try pointer(.leftMouseUp, at: mark.labelPosition, surface: surface, window: window))

        document.sketchTools.positionsReferenceLabels = true
        await settle(host)
        let target = CGPoint(x: paper.size.width * 0.47, y: 108)
        XCTAssertTrue(try pointer(.leftMouseDown, at: mark.labelPosition, surface: surface, window: window))
        XCTAssertTrue(try pointer(.leftMouseDragged, at: target, surface: surface, window: window))
        XCTAssertTrue(try pointer(.leftMouseUp, at: target, surface: surface, window: window))
        await settle(host)
        document.sketchTools.referenceDimensions = .hidden
        await settle(host)
        XCTAssertFalse(try pointer(.leftMouseDown, at: target, surface: surface, window: window))
        XCTAssertFalse(try pointer(.leftMouseUp, at: target, surface: surface, window: window))
        document.sketchTools.referenceDimensions = .all
        document.sketchTools.replaceSelection([])
        await settle(host)
        XCTAssertTrue(try pointer(.leftMouseDown, at: target, surface: surface, window: window))
        XCTAssertTrue(try pointer(.leftMouseUp, at: target, surface: surface, window: window))
        XCTAssertEqual(document.sketchTools.selection, [passiveRef])
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertEqual(document.sketch?.draft, before.draft)
        XCTAssertFalse(document.canUndo)
        XCTAssertTrue(try document.firstBody().scene.solid === solid.scene.solid)

        let id = try XCTUnwrap(reference.makeDriving(in: document))
        try await waitUntil { !document.isSolvingSketchDraft }
        let converted = try XCTUnwrap(document.sketch?.draft)
        XCTAssertEqual(converted.constraints.first(where: { $0.id == id })?.value, .scalar(5))
        XCTAssertFalse(SketchReferenceDimension.measure(in: converted, visibility: .all, selection: []).contains { $0.entity == passive || $0.entity == driven })
        XCTAssertTrue(document.canUndo)
        document.undo()
        XCTAssertTrue(SketchReferenceDimension.measure(in: try XCTUnwrap(document.sketch?.draft), visibility: .all, selection: []).contains { $0.id == reference.id })
        XCTAssertFalse(document.canUndo)
        document.redo()
        document.finishSketch(applying: [id: .scalar(6)])
        await document.waitUntilIdle()
        XCTAssertNil(document.sketch)
        XCTAssertEqual(try document.firstBody().id, solid.id)
        XCTAssertEqual(try document.firstBody().scene.properties.volume, volume - 88 * .pi, accuracy: 1e-6)
    }

    private final class KeyboardWindow: NSWindow {
        override var isKeyWindow: Bool { true }
    }

    @MainActor private func eventSurface(in view: NSView) -> SketchNavigationInput.EventSurface? {
        if let surface = view as? SketchNavigationInput.EventSurface { return surface }
        return view.subviews.lazy.compactMap { self.eventSurface(in: $0) }.first
    }

    @MainActor private func pointer(_ type: NSEvent.EventType, at point: CGPoint, surface: SketchNavigationInput.EventSurface,
                                    window: NSWindow) throws -> Bool {
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: surface.convert(point, to: nil), modifierFlags: [],
                                                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                    context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
        return surface.handleNavigation(event) == nil
    }

    @MainActor private func settle(_ view: NSView) async {
        try? await Task.sleep(for: .milliseconds(100))
        view.layoutSubtreeIfNeeded()
    }

}
