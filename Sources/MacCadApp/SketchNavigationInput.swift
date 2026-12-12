import AppKit
import Carbon.HIToolbox
import SwiftUI

extension SketchLabelPlacement.KeyMove {
    init?(keyCode: UInt16) {
        switch Int(keyCode) {
        case kVK_LeftArrow: self = .left
        case kVK_RightArrow: self = .right
        case kVK_UpArrow: self = .up
        case kVK_DownArrow: self = .down
        case kVK_Home: self = .reset
        default: return nil
        }
    }
}

enum ViewportNavigation {
    static var spaceHeld: Bool { CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_Space)) }

    static func dragDelta(for event: NSEvent, from previous: NSPoint) -> CGPoint {
        if event.deltaX != 0 || event.deltaY != 0 { return CGPoint(x: event.deltaX, y: event.deltaY) }
        // Some AppKit drag events carry positions without deltas. Window Y increases upward.
        let location = event.locationInWindow
        return CGPoint(x: location.x - previous.x, y: previous.y - location.y)
    }
}

/// AppKit supplies the cursor location for scroll and pinch events even when the sketch is drawn in a SwiftUI Canvas.
struct SketchNavigationInput: NSViewRepresentable {
    var pan: (CGSize) -> Void
    var magnify: (Double, CGPoint) -> Void
    var deleteSelection: () -> Bool
    var sketchContextMenu: () -> NSMenu?
    var optionChanged: (Bool) -> Void = { _ in }
    var interactionInterrupted: () -> Void = {}
    var annotationPointer: (NSEvent.EventType, CGPoint) -> Bool = { _, _ in false }
    var moveAnnotation: (SketchLabelPlacement.KeyMove, Bool) -> Bool = { _, _ in false }
    var clearAnnotationPointerFocus: () -> Void = {}
    var cancelAnnotationPlacement: () -> Bool = { false }

    func makeNSView(context: Context) -> EventSurface { EventSurface() }

    func updateNSView(_ view: EventSurface, context: Context) {
        view.pan = pan; view.magnify = magnify; view.deleteSelection = deleteSelection
        view.sketchContextMenu = sketchContextMenu
        view.optionChanged = optionChanged
        view.interactionInterrupted = interactionInterrupted
        view.annotationPointer = annotationPointer
        view.moveAnnotation = moveAnnotation
        view.clearAnnotationPointerFocus = clearAnnotationPointerFocus
        view.cancelAnnotationPlacement = cancelAnnotationPlacement
    }

    static func dismantleNSView(_ view: EventSurface, coordinator: ()) { view.stopMonitoring() }

    final class EventSurface: NSView {
        var pan: ((CGSize) -> Void)?
        var magnify: ((Double, CGPoint) -> Void)?
        var deleteSelection: (() -> Bool)?
        var sketchContextMenu: (() -> NSMenu?)?
        var optionChanged: ((Bool) -> Void)?
        var interactionInterrupted: (() -> Void)?
        var annotationPointer: ((NSEvent.EventType, CGPoint) -> Bool)?
        var moveAnnotation: ((SketchLabelPlacement.KeyMove, Bool) -> Bool)?
        var clearAnnotationPointerFocus: (() -> Void)?
        var cancelAnnotationPlacement: (() -> Bool)?
        var presentContextMenu: ((NSMenu, NSPoint) -> Void)?
        private var monitor: Any?
        private var rightPress: (location: NSPoint, didDrag: Bool, allowsMenu: Bool)?
        private var leftPressInCanvas = false
        private var annotationPress = false
        private var keyboardAnchor: NSPoint?

        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            stopMonitoring()
            super.viewWillMove(toWindow: newWindow)
            guard let newWindow else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(windowLostKey),
                                                   name: NSWindow.didResignKeyNotification, object: newWindow)
            monitor = NSEvent.addLocalMonitorForEvents(matching: [
                .scrollWheel, .magnify, .leftMouseDown, .leftMouseDragged, .leftMouseUp,
                .rightMouseDown, .rightMouseDragged, .rightMouseUp, .keyDown, .flagsChanged
            ]) { [weak self] event in
                guard let self else { return event }
                return self.handleNavigation(event)
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
            monitor = nil; rightPress = nil; keyboardAnchor = nil; leftPressInCanvas = false; annotationPress = false
        }

        @objc private func windowLostKey(_ notification: Notification) {
            annotationPress = false
            leftPressInCanvas = false
            interactionInterrupted?()
        }

        func handleNavigation(_ event: NSEvent) -> NSEvent? {
            if event.type == .flagsChanged {
                if window?.isKeyWindow == true, event.window == nil || event.window === window {
                    optionChanged?(event.modifierFlags.contains(.option))
                }
                return event
            }
            if event.type == .leftMouseUp {
                leftPressInCanvas = false
                if annotationPress, event.window !== window || window?.isKeyWindow != true {
                    annotationPress = false
                    _ = cancelAnnotationPlacement?()
                }
            }
            if event.type == .rightMouseUp, event.window !== window || window?.isKeyWindow != true { rightPress = nil }
            guard event.window === window, window?.isKeyWindow == true else { return event }
            if event.type == .keyDown {
                let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
                if event.keyCode == kVK_Tab { clearAnnotationPointerFocus?() }
                if event.keyCode == kVK_Escape, modifiers.isEmpty, cancelAnnotationPlacement?() == true { return nil }
                if modifiers.isSubset(of: .shift), let move = SketchLabelPlacement.KeyMove(keyCode: event.keyCode),
                   window?.attachedSheet == nil, !(window?.firstResponder is NSText),
                   moveAnnotation?(move, modifiers.contains(.shift)) == true { return nil }
                if event.keyCode == kVK_F10, modifiers == .shift, !event.isARepeat,
                   let keyboardAnchor, rightPress == nil {
                    let anchor = bounds.contains(keyboardAnchor) ? keyboardAnchor : CGPoint(x: bounds.midX, y: bounds.midY)
                    return openContextMenu(at: anchor) ? nil : event
                }
                let deletes = event.keyCode == kVK_Delete || event.keyCode == kVK_ForwardDelete
                    || ["\u{8}", "\u{7f}", "\u{f728}"].contains(event.charactersIgnoringModifiers ?? "")
                guard deletes, modifiers.isEmpty, window?.attachedSheet == nil, !(window?.firstResponder is NSText),
                      deleteSelection?() == true else { return event }
                return nil
            }
            let point = convert(event.locationInWindow, from: nil)
            if event.type == .leftMouseDown {
                leftPressInCanvas = bounds.contains(point)
                keyboardAnchor = leftPressInCanvas ? point : nil
                let preventsPlacement = ViewportNavigation.spaceHeld || !event.modifierFlags.intersection([.command, .control, .shift]).isEmpty
                annotationPress = leftPressInCanvas && !preventsPlacement && window?.attachedSheet == nil
                    && annotationPointer?(.leftMouseDown, point) == true
                if annotationPress { window?.makeFirstResponder(self) }
                else { clearAnnotationPointerFocus?() }
                return annotationPress ? nil : event
            }
            if event.type == .leftMouseDragged || event.type == .leftMouseUp {
                guard annotationPress else { return event }
                _ = annotationPointer?(event.type, point)
                if event.type == .leftMouseUp { annotationPress = false }
                return nil
            }
            guard bounds.contains(point) || rightPress != nil else { return event }
            switch event.type {
            case .scrollWheel:
                let trackpad = event.hasPreciseScrollingDeltas && (!event.phase.isEmpty || !event.momentumPhase.isEmpty)
                let x = event.scrollingDeltaX, y = event.scrollingDeltaY
                if (event.modifierFlags.contains(.shift) || trackpad || abs(x) > abs(y)) && !event.modifierFlags.contains(.option) {
                    let distance: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
                    pan?(CGSize(width: x * distance, height: -y * distance))
                } else {
                    magnify?(exp(ViewportScrollMode.zoomAmount(for: y, precise: event.hasPreciseScrollingDeltas)), point)
                }
            case .magnify: magnify?(max(0.1, 1 + event.magnification), point)
            case .rightMouseDown:
                guard bounds.contains(point) else { return event }
                rightPress = (event.locationInWindow, false, canPresentContextMenu)
            case .rightMouseDragged:
                guard var press = rightPress else { return event }
                let delta = ViewportNavigation.dragDelta(for: event, from: press.location)
                press.location = event.locationInWindow
                press.didDrag = true
                rightPress = press
                if delta != .zero { pan?(CGSize(width: delta.x, height: delta.y)) }
            case .rightMouseUp:
                guard let press = rightPress else { return event }
                rightPress = nil
                let end = event.locationInWindow
                if press.allowsMenu, !press.didDrag, bounds.contains(point), hypot(end.x - press.location.x, end.y - press.location.y) < 3,
                   openContextMenu(at: point) { keyboardAnchor = point }
            default: return event
            }
            return nil
        }

        private var canPresentContextMenu: Bool {
            !leftPressInCanvas && window?.attachedSheet == nil && !(window?.firstResponder is NSText)
        }

        private func openContextMenu(at point: NSPoint) -> Bool {
            guard canPresentContextMenu, let menu = sketchContextMenu?() else { return false }
            if let presentContextMenu { presentContextMenu(menu, point) }
            else { menu.popUp(positioning: nil, at: point, in: self) }
            return true
        }
    }
}
