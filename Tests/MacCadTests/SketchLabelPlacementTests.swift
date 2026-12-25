import AppKit
import Carbon.HIToolbox
import MacCadSketch
import SwiftUI
import XCTest
@testable import MacCad
@testable import MacCadCore

final class SketchLabelPlacementTests: XCTestCase {
    @MainActor func testRemovingDrivingDimensionClearsItsFocusAndRetainsTheSelectedCurve() async throws {
        let history = makeHistory(), circle = SketchEntity(.circle(center: .zero, radius: 8))
        let radius = SketchConstraint(.radius, [circle.wholeReference], .scalar(8))
        let feature = try await add(Feature.sketch(SketchDraft(entities: [circle], constraints: [radius])), to: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        document.editFeature(feature.id)
        document.sketchTools.replaceSelection([circle.wholeReference])
        document.sketchTools.focus(radius.id)
        document.sketchTools.highlightedConstraint = radius.id

        document.replaceSketchConstraint(radius.id, with: nil, scrubbing: false)
        try await waitUntil { document.sketch?.draft.constraints.isEmpty == true && !document.isSolvingSketchDraft }
        XCTAssertNil(document.sketchTools.focusedConstraint); XCTAssertNil(document.sketchTools.highlightedConstraint)
        XCTAssertEqual(document.sketchTools.selection, [circle.wholeReference])
        XCTAssertEqual(document.sketch?.draft.entities, [circle])
        document.undo()
        XCTAssertEqual(document.sketch?.draft.constraints, [radius])
    }

    func testManualConstraintReservesSpaceBeforeTheAutomaticDimensionAndKeepsItsLeader() throws {
        let paper = Paper(size: CGSize(width: 560, height: 440), center: .zero, zoom: 1)
        let line = SketchEntity(.line(Point2(-24, -12), Point2(24, -12)))
        let width = SketchConstraint(.length, [line.wholeReference], .scalar(48))
        let horizontal = SketchConstraint(.horizontal, [line.wholeReference])
        let draft = SketchDraft(entities: [line], constraints: [width, horizontal])
        let initial = SketchDimensionMark.layout(for: draft, in: paper, unit: .mm, active: nil)
        let originalWidth = try XCTUnwrap(initial.first { $0.id == width.id })

        let moved = SketchDimensionMark.canvasLayout(for: draft, in: paper, unit: .mm, active: nil,
                                                     manualPositions: [.constraint(horizontal.id): paper.world(originalWidth.labelPosition)]).marks
        let relation = try XCTUnwrap(moved.first { $0.id == horizontal.id })
        let relocatedWidth = try XCTUnwrap(moved.first { $0.id == width.id })
        XCTAssertEqual(relation.labelPosition, originalWidth.labelPosition)
        XCTAssertFalse(relation.labelFrame.intersects(relocatedWidth.labelFrame)); XCTAssertFalse(relation.crowded)
        XCTAssertTrue(relation.path.boundingRect.insetBy(dx: -0.01, dy: -0.01).contains(paper.screen(Point2(0, -12))))
        XCTAssertTrue(relation.path.boundingRect.insetBy(dx: -0.01, dy: -0.01).contains(relation.labelPosition))

        let crowded = SketchDimensionMark.canvasLayout(for: draft, in: paper, unit: .mm, active: nil,
                                                       manualPositions: [.constraint(horizontal.id): .zero, .constraint(width.id): .zero]).marks
        XCTAssertEqual(Set(crowded.filter(\.crowded).map(\.id)), [horizontal.id, width.id])
        let automatic = SketchDimensionMark.layout(for: draft, in: paper, unit: .mm, active: nil)
        XCTAssertEqual(automatic.map(\.labelPosition), initial.map(\.labelPosition))
    }

    func testLabelPlacementClampsCancelsAndCanBeResetByLabelOrFamily() throws {
        let paper = Paper(size: CGSize(width: 430, height: 325), center: .zero, zoom: 1)
        let id = CADID(), relationID = CADID()
        let mark = SketchDimensionMark(id: id, kind: .length, label: "24 mm", labelPosition: CGPoint(x: 200, y: 126), path: Path())
        let relation = SketchDimensionMark(id: relationID, kind: .horizontal, label: "H", labelPosition: CGPoint(x: 165, y: 156), path: Path())
        let overlays = [CGRect(x: 300, y: 26, width: 104, height: 47)]
        var placement = SketchLabelPlacement()
        placement.begin(mark, at: mark.labelPosition)
        XCTAssertEqual(placement.finish(at: CGPoint(x: 201, y: 126), in: paper, avoiding: overlays)?.id, id)
        XCTAssertTrue(placement.positions.isEmpty)

        placement.begin(mark, at: mark.labelPosition)
        placement.update(to: CGPoint(x: 520, y: -100), in: paper, avoiding: overlays)
        let reachable = paper.screen(try XCTUnwrap(placement.displayedPositions[.constraint(id)]))
        let frame = CGRect(x: reachable.x - mark.labelSize.width / 2, y: reachable.y - mark.labelSize.height / 2,
                           width: mark.labelSize.width, height: mark.labelSize.height)
        XCTAssertTrue(CGRect(x: 4, y: 29, width: 422, height: 245).contains(frame))
        XCTAssertFalse(overlays[0].intersects(frame)); XCTAssertTrue(placement.cancel())
        XCTAssertTrue(placement.displayedPositions.isEmpty)
        XCTAssertNil(placement.finish(at: CGPoint(x: 520, y: -100), in: paper, avoiding: overlays))

        placement.move(mark, by: .right, largeStep: true, in: paper, avoiding: overlays)
        let moved = paper.screen(try XCTUnwrap(placement.positions[.constraint(id)]))
        XCTAssertEqual(moved.x, 220, accuracy: 1e-8)
        placement.move(relation, by: .up, largeStep: false, in: paper, avoiding: overlays)
        XCTAssertEqual(paper.screen(try XCTUnwrap(placement.positions[.constraint(relationID)])).y, 154, accuracy: 1e-8)
        placement.reset([.constraint(relationID)])
        XCTAssertNil(placement.positions[.constraint(relationID)])
        XCTAssertNotNil(placement.positions[.constraint(id)])
        placement.move(mark, by: .reset, largeStep: false, in: paper, avoiding: overlays)
        XCTAssertTrue(placement.positions.isEmpty)
    }

    func testDenseCanvasBoundsBothLabelFamiliesAndKeepsAuthoredPlacementsAndControlsClear() throws {
        let paper = Paper(size: CGSize(width: 530, height: 400), center: .zero, zoom: 1)
        let lines = (0..<130).map { _ in SketchEntity(.line(Point2(-16, -3), Point2(16, -3)), construction: true) }
        let dimensions = lines.map { SketchConstraint(.length, [$0.wholeReference], .scalar(32)) }
        let relations = lines.map { SketchConstraint(.horizontal, [$0.wholeReference]) }
        let draft = SketchDraft(entities: lines, constraints: dimensions + relations)
        let overlay = CGRect(x: 340, y: 14, width: 130, height: 60), retained = try XCTUnwrap(relations.last?.id)
        let focus = try XCTUnwrap(dimensions.last?.id), manual = paper.world(CGPoint(x: 420, y: 42))
        let layout = SketchDimensionMark.canvasLayout(for: draft, in: paper, unit: .mm, active: focus,
                                                       avoiding: [overlay], manualPositions: [.constraint(retained): manual])
        XCTAssertEqual(layout.hiddenCount, 4)
        XCTAssertEqual(layout.marks.filter { $0.kind.hasScalar }.count, 128)
        XCTAssertEqual(layout.marks.filter { !$0.kind.hasScalar }.count, 128)
        XCTAssertTrue(layout.hasCrowding)
        XCTAssertTrue(layout.marks.contains { $0.id == focus })
        XCTAssertTrue(layout.marks.contains { $0.id == retained })
        XCTAssertFalse(layout.marks.contains { $0.labelFrame.intersects(overlay) })
    }

    func testCanvasSkipsAnnotationsOutsideTheViewportWithoutCountingThemAsHidden() throws {
        let paper = Paper(size: CGSize(width: 530, height: 400), center: .zero, zoom: 1)
        var near = SketchDraft()
        _ = try near.rectangle(Point2(-16, -10), Point2(16, 10), dimensioned: true)
        var crowded = near
        for index in 0..<300 {
            let y = 5_000 + Double(index) * 4, line = SketchEntity(.line(Point2(5_000, y), Point2(5_030, y)))
            crowded.entities.append(line)
            crowded.constraints.append(.init(.length, [line.wholeReference], .scalar(30)))
            crowded.constraints.append(.init(.horizontal, [line.wholeReference]))
        }
        let expected = SketchDimensionMark.canvasLayout(for: near, in: paper, unit: .mm, active: nil)
        let layout = SketchDimensionMark.canvasLayout(for: crowded, in: paper, unit: .mm, active: nil)
        XCTAssertFalse(expected.marks.isEmpty)
        XCTAssertEqual(layout.hiddenCount, 0); XCTAssertEqual(layout.hasCrowding, expected.hasCrowding)
        XCTAssertEqual(layout.marks.map(\.id), expected.marks.map(\.id))
        XCTAssertEqual(layout.marks.map(\.label), expected.marks.map(\.label))
        XCTAssertEqual(layout.marks.map(\.labelPosition), expected.marks.map(\.labelPosition))
        let far = try XCTUnwrap(crowded.constraints.last { $0.kind == .length }?.id)
        let moved = SketchDimensionMark.canvasLayout(for: crowded, in: paper, unit: .mm, active: nil,
                                                      manualPositions: [.constraint(far): Point2(0, 40)])
        XCTAssertTrue(moved.marks.contains { $0.id == far })
    }

    @MainActor func testNativeAnnotationDragEscapeClickAndWorkspaceSwitchLeaveTheSolidUntouched() async throws {
        let history = makeHistory()
        var draft = try SketchDraft.rectangle(.zero, Point2(84, 44), dimensioned: true)
        let firstHole = try draft.positionedCircle(center: Point2(23, 22), radius: 8)
        _ = try draft.positionedCircle(center: Point2(61, 22), radius: 8)
        let guide = SketchEntity(.line(Point2(8, 34), Point2(40, 34)), construction: true)
        let horizontal = SketchConstraint(.horizontal, [guide.wholeReference])
        draft.entities.append(guide)
        draft.constraints.append(horizontal)
        let radius = try XCTUnwrap(draft.constraints.first { $0.kind == .radius && $0.refs.first?.entityId == firstHole })
        let feature = try await add(Feature.sketch(draft, name: "Fixture Plate"), to: history)
        _ = try await add(Feature.extrude(feature.id, distance: 6), to: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        document.editFeature(feature.id)
        let before = try XCTUnwrap(document.sketch), baseline = document.part.package.manifest
        let solid = try document.firstBody(), volume = solid.scene.properties.volume

        let window = KeyboardWindow(contentRect: NSRect(x: 80, y: 100, width: 1140, height: 690),
                                    styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.title = "Fixture Plate — MacCad"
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
        surface.spaceIsHeld = { false }
        let paper = Paper.Framing.fitted(try XCTUnwrap(Paper.Bounds(draft: before.draft))).paper(in: surface.bounds.size)
        let marks = SketchDimensionMark.canvasLayout(for: before.draft, in: paper, unit: .mm, active: nil).marks
        func pointer(_ type: NSEvent.EventType, at point: CGPoint, in surface: SketchNavigationInput.EventSurface) throws {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: surface.convert(point, to: nil), modifierFlags: [],
                                                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            XCTAssertNil(surface.handleNavigation(event), "Expected the native label surface to capture \(type.rawValue) at \(point)")
        }
        func key(_ code: Int, modifiers: NSEvent.ModifierFlags = [], in surface: SketchNavigationInput.EventSurface) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                                        windowNumber: window.windowNumber, context: nil, characters: "",
                                                        charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code)))
            XCTAssertNil(surface.handleNavigation(event), "Expected the native label surface to capture key \(code)")
        }
        let radiusMark = try XCTUnwrap(marks.first { $0.id == radius.id })
        let newRadiusPosition = CGPoint(x: paper.size.width * 0.49, y: 105)
        try pointer(.leftMouseDown, at: radiusMark.labelPosition, in: surface)
        try pointer(.leftMouseDragged, at: newRadiusPosition, in: surface)
        try pointer(.leftMouseUp, at: newRadiusPosition, in: surface)
        await settle(host)
        XCTAssertNil(document.sketchTools.focusedConstraint)

        let relation = try XCTUnwrap(marks.first { $0.id == horizontal.id })
        let newRelationPosition = CGPoint(x: paper.size.width * 0.20, y: 100)
        try pointer(.leftMouseDown, at: relation.labelPosition, in: surface)
        try pointer(.leftMouseDragged, at: newRelationPosition, in: surface)
        try pointer(.leftMouseUp, at: newRelationPosition, in: surface)
        await settle(host)

        try pointer(.leftMouseDown, at: newRadiusPosition, in: surface)
        try pointer(.leftMouseDragged, at: CGPoint(x: 30, y: 40), in: surface)
        try key(kVK_Escape, in: surface)
        try pointer(.leftMouseUp, at: CGPoint(x: 30, y: 40), in: surface)
        XCTAssertNil(document.sketchTools.focusedConstraint)

        document.switchWorkspace(to: .solid)
        XCTAssertFalse(document.showsSketchCanvas)
        // A workspace change replaces the AppKit event surface. SwiftUI can
        // temporarily size the new one for the solid workspace's navigator.
        _ = try await waitForObservation("solid workspace without sketch input", timeout: .seconds(10)) {
            host.layoutSubtreeIfNeeded()
            return self.eventSurface(in: host) == nil ? true : nil
        }
        document.switchWorkspace(to: .sketch)
        XCTAssertTrue(document.showsSketchCanvas)
        let returned = try await waitForObservation("sketch label canvas at its original size", timeout: .seconds(10)) {
            host.layoutSubtreeIfNeeded()
            guard let view = self.eventSurface(in: host), view.window === window,
                  view.bounds.size == paper.size, document.canChooseSketchTool, !document.isSolvingSketchDraft
            else { return nil as SketchNavigationInput.EventSurface? }
            return view
        }
        returned.spaceIsHeld = { false }
        await settle(host)
        try pointer(.leftMouseDown, at: newRadiusPosition, in: returned)
        try pointer(.leftMouseUp, at: newRadiusPosition, in: returned)
        XCTAssertEqual(document.sketchTools.focusedConstraint, radius.id)
        try pointer(.leftMouseDown, at: newRelationPosition, in: returned)
        try pointer(.leftMouseUp, at: newRelationPosition, in: returned)
        XCTAssertEqual(document.sketchTools.focusedConstraint, horizontal.id)
        await settle(host)

        let keyboardStart = CGPoint(x: newRadiusPosition.x, y: newRadiusPosition.y + 22)
        try pointer(.leftMouseDown, at: newRadiusPosition, in: returned)
        try pointer(.leftMouseDragged, at: keyboardStart, in: returned)
        try pointer(.leftMouseUp, at: keyboardStart, in: returned)
        await settle(host)
        try key(kVK_UpArrow, modifiers: [.shift], in: returned)
        await settle(host)
        let keyboardPosition = CGPoint(x: keyboardStart.x, y: keyboardStart.y - 20)
        let verifiedPosition = CGPoint(x: keyboardPosition.x + 20, y: keyboardPosition.y)
        try pointer(.leftMouseDown, at: keyboardPosition, in: returned)
        try pointer(.leftMouseDragged, at: verifiedPosition, in: returned)
        try pointer(.leftMouseUp, at: verifiedPosition, in: returned)
        await settle(host)
        try key(kVK_Home, in: returned)
        await settle(host)
        try pointer(.leftMouseDown, at: radiusMark.labelPosition, in: returned)
        try pointer(.leftMouseUp, at: radiusMark.labelPosition, in: returned)
        XCTAssertEqual(document.sketchTools.focusedConstraint, radius.id)
        XCTAssertEqual(document.sketch?.draft, before.draft); XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertFalse(document.canUndo); XCTAssertEqual(try document.firstBody().id, solid.id)
        XCTAssertEqual(try document.firstBody().scene.properties.volume, volume, accuracy: 1e-8)
    }

    private final class KeyboardWindow: NSWindow {
        override var isKeyWindow: Bool { true }
    }

    @MainActor private func eventSurface(in view: NSView) -> SketchNavigationInput.EventSurface? {
        if let surface = view as? SketchNavigationInput.EventSurface { return surface }
        return view.subviews.lazy.compactMap { self.eventSurface(in: $0) }.first
    }

    @MainActor private func settle(_ view: NSView) async {
        try? await Task.sleep(for: .milliseconds(90))
        view.layoutSubtreeIfNeeded()
    }
}
