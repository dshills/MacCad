import AppKit
import Carbon.HIToolbox
import XCTest
@testable import MacCad

final class SketchNavigationGestureTests: XCTestCase {
    @MainActor func testSpaceDragPansThroughTheCanvasEdgeAndCommitsOnRelease() {
        let fixture = Fixture()
        defer { fixture.close() }
        let surface = fixture.surface
        surface.spaceIsHeld = { true }
        surface.primitivePointer = { _, _, _ in XCTFail("A Space drag must not reach the drawing tool."); return false }

        XCTAssertNil(fixture.mouse(.leftMouseDown, x: 60, y: 70))
        XCTAssertNil(fixture.mouse(.leftMouseDragged, x: 92, y: 60))
        XCTAssertNil(fixture.mouse(.leftMouseDragged, x: 250, y: 81))
        XCTAssertNil(fixture.mouse(.leftMouseUp, x: 250, y: 81))
        XCTAssertEqual(fixture.updates, [CGSize(width: 32, height: 10), CGSize(width: 190, height: -11)])
        XCTAssertEqual(fixture.framing, CGSize(width: 190, height: -11))
        XCTAssertEqual(fixture.endings, [false])
        XCTAssertNotNil(fixture.mouse(.leftMouseDragged, x: 275, y: 80))
        XCTAssertEqual(fixture.updates.count, 2)
    }

    @MainActor func testMiddleDragInterruptsPrimitiveCaptureAndEscapeRestoresFraming() {
        let fixture = Fixture()
        defer { fixture.close() }
        var primitiveEvents: [NSEvent.EventType] = []
        fixture.surface.primitivePointer = { kind, _, _ in primitiveEvents.append(kind); return true }

        XCTAssertNil(fixture.mouse(.leftMouseDown, x: 60, y: 70))
        XCTAssertNil(fixture.mouse(.leftMouseDragged, x: 70, y: 80))
        XCTAssertNil(fixture.mouse(.otherMouseDown, button: 2, x: 75, y: 80))
        XCTAssertEqual(fixture.interruptions, 1)
        XCTAssertNil(fixture.mouse(.otherMouseDragged, button: 2, x: 95, y: 90))
        XCTAssertEqual(fixture.framing, CGSize(width: 20, height: -10))
        XCTAssertNil(fixture.key(UInt16(kVK_Escape)))
        XCTAssertEqual(fixture.framing, .zero)
        XCTAssertEqual(fixture.endings, [true])

        XCTAssertNil(fixture.mouse(.leftMouseUp, x: 70, y: 80))
        XCTAssertNil(fixture.mouse(.otherMouseDragged, button: 2, x: 120, y: 100))
        XCTAssertNil(fixture.mouse(.otherMouseUp, button: 2, x: 120, y: 100))
        XCTAssertEqual(primitiveEvents, [.leftMouseDown, .leftMouseDragged])
        XCTAssertEqual(fixture.updates.count, 1)

        XCTAssertNil(fixture.mouse(.leftMouseDown, x: 60, y: 70))
        XCTAssertNil(fixture.mouse(.leftMouseUp, x: 60, y: 70))
        XCTAssertEqual(primitiveEvents, [.leftMouseDown, .leftMouseDragged, .leftMouseDown, .leftMouseUp])
    }

    @MainActor func testLostCaptureWindowResignAndStaleViewEachCancelHeldPan() {
        let fixture = Fixture()
        defer { fixture.close() }

        func beginMoving() {
            XCTAssertNil(fixture.mouse(.otherMouseDown, button: 2, x: 65, y: 65))
            XCTAssertNil(fixture.mouse(.otherMouseDragged, button: 2, x: 85, y: 80))
            XCTAssertEqual(fixture.framing, CGSize(width: 20, height: -15))
        }

        beginMoving()
        let lostRelease = WindowEvent(kind: .otherMouseUp, window: nil, point: CGPoint(x: 85, y: 80), mouseButton: 2)
        XCTAssertTrue(fixture.surface.handleNavigation(lostRelease) === lostRelease)
        XCTAssertEqual(fixture.framing, .zero)

        beginMoving()
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: fixture.window)
        XCTAssertEqual(fixture.framing, .zero)
        XCTAssertNil(fixture.mouse(.otherMouseUp, button: 2, x: 85, y: 80))
        XCTAssertEqual(fixture.endings, [true, true])

        beginMoving()
        // The workspace rolls back before publishing a stale-view token.
        fixture.framing = .zero
        fixture.surface.setPanInvalidation(UUID())
        XCTAssertNil(fixture.mouse(.otherMouseDragged, button: 2, x: 110, y: 100))
        XCTAssertNil(fixture.mouse(.otherMouseUp, button: 2, x: 110, y: 100))
        XCTAssertEqual(fixture.framing, .zero)
        XCTAssertEqual(fixture.updates.count, 3)
        XCTAssertEqual(fixture.endings, [true, true])

        beginMoving()
        XCTAssertNil(fixture.mouse(.otherMouseUp, button: 2, x: 85, y: 80))
        XCTAssertEqual(fixture.framing, CGSize(width: 20, height: -15))
        XCTAssertEqual(fixture.endings, [true, true, false])
    }

    @MainActor func testSpaceKeyTextEditingAuxiliaryButtonAndRightContextRemainAvailable() {
        let fixture = Fixture()
        defer { fixture.close() }
        fixture.surface.spaceIsHeld = { true }
        let editor = NSTextView(frame: CGRect(x: 220, y: 25, width: 60, height: 32))
        fixture.window.contentView?.addSubview(editor)
        XCTAssertTrue(fixture.window.makeFirstResponder(editor))
        XCTAssertNotNil(fixture.key(UInt16(kVK_Space), characters: " "))
        XCTAssertNotNil(fixture.mouse(.leftMouseDown, x: 60, y: 70))
        XCTAssertNotNil(fixture.mouse(.leftMouseUp, x: 60, y: 70))
        XCTAssertTrue(fixture.window.makeFirstResponder(nil))
        XCTAssertNotNil(fixture.key(UInt16(kVK_Space), characters: " "))
        XCTAssertNotNil(fixture.mouse(.leftMouseDown, x: 245, y: 70))
        XCTAssertNotNil(fixture.mouse(.otherMouseDown, button: 3, x: 60, y: 70))
        XCTAssertTrue(fixture.endings.isEmpty)

        var menus = 0
        fixture.surface.sketchContextMenu = { NSMenu() }
        fixture.surface.presentContextMenu = { _, _ in menus += 1 }
        XCTAssertNil(fixture.mouse(.rightMouseDown, x: 60, y: 70))
        XCTAssertNil(fixture.mouse(.rightMouseUp, x: 60, y: 70))
        XCTAssertEqual(menus, 1)

        XCTAssertNil(fixture.mouse(.rightMouseDown, x: 60, y: 70))
        XCTAssertNil(fixture.mouse(.rightMouseDragged, x: 94, y: 71))
        XCTAssertNil(fixture.mouse(.rightMouseUp, x: 94, y: 71))
        XCTAssertEqual(fixture.framing, CGSize(width: 34, height: -1))
        XCTAssertEqual(fixture.endings, [false])
        XCTAssertEqual(menus, 1)
    }

    private final class InputWindow: NSWindow {
        override var isKeyWindow: Bool { true }
    }

    private final class WindowEvent: NSEvent {
        let kind: EventType
        let target: NSWindow?
        let point: NSPoint
        let mouseButton: Int
        let code: UInt16
        let text: String

        init(kind: EventType, window: NSWindow?, point: NSPoint = .zero, mouseButton: Int = 0, code: UInt16 = 0, text: String = "") {
            self.kind = kind
            target = window
            self.point = point
            self.mouseButton = mouseButton
            self.code = code
            self.text = text
            super.init()
        }

        required init?(coder: NSCoder) { nil }

        override var type: EventType { kind }
        override var window: NSWindow? { target }
        override var locationInWindow: NSPoint { point }
        override var modifierFlags: ModifierFlags { [] }
        override var buttonNumber: Int { mouseButton }
        override var keyCode: UInt16 { code }
        override var charactersIgnoringModifiers: String? { text }
        override var deltaX: CGFloat { 0 }
        override var deltaY: CGFloat { 0 }
    }

    @MainActor private final class Fixture {
        let window = InputWindow(contentRect: CGRect(x: 100, y: 100, width: 360, height: 240), styleMask: .titled,
                                 backing: .buffered, defer: false)
        let surface = SketchNavigationInput.EventSurface(frame: CGRect(x: 20, y: 20, width: 160, height: 120))
        var framing = CGSize.zero
        var updates: [CGSize] = []
        var endings: [Bool] = []
        var interruptions = 0

        init() {
            window.isReleasedWhenClosed = false
            window.contentView?.addSubview(surface)
            surface.spaceIsHeld = { false }
            surface.beginHeldPan = { true }
            surface.updateHeldPan = { [weak self] distance in
                self?.updates.append(distance)
                self?.framing = distance
            }
            surface.endHeldPan = { [weak self] cancelled in
                self?.endings.append(cancelled)
                if cancelled { self?.framing = .zero }
            }
            surface.interactionInterrupted = { [weak self] in self?.interruptions += 1 }
        }

        func mouse(_ kind: NSEvent.EventType, button: Int = 0, x: CGFloat, y: CGFloat) -> NSEvent? {
            surface.handleNavigation(WindowEvent(kind: kind, window: window, point: CGPoint(x: x, y: y), mouseButton: button))
        }

        func key(_ code: UInt16, characters: String = "") -> NSEvent? {
            surface.handleNavigation(WindowEvent(kind: .keyDown, window: window, code: code, text: characters))
        }

        func close() {
            surface.stopMonitoring()
            window.close()
        }
    }
}
