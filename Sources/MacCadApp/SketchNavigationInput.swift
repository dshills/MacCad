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
    var primitivePointer: (NSEvent.EventType, CGPoint, NSEvent.ModifierFlags) -> Bool = { _, _, _ in false }
    var beginHeldPan: (() -> Bool)? = nil
    var updateHeldPan: (CGSize) -> Void = { _ in }
    var endHeldPan: (Bool) -> Void = { _ in }
    var panInvalidation: UUID? = nil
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
        view.primitivePointer = primitivePointer
        view.beginHeldPan = beginHeldPan
        view.updateHeldPan = updateHeldPan
        view.endHeldPan = endHeldPan
        view.setPanInvalidation(panInvalidation)
        view.moveAnnotation = moveAnnotation
        view.clearAnnotationPointerFocus = clearAnnotationPointerFocus
        view.cancelAnnotationPlacement = cancelAnnotationPlacement
    }

    static func dismantleNSView(_ view: EventSurface, coordinator: ()) { view.stopMonitoring(notify: false) }

    final class EventSurface: NSView {
        private struct HeldPan {
            let button: MouseButton
            var location: NSPoint
            var translation = CGSize.zero
        }

        private enum CanvasPress { case annotation, primitive }
        private enum MouseButton { case left, right, middle }
        private enum PointerPhase { case down, drag, up }

        var pan: ((CGSize) -> Void)?
        var magnify: ((Double, CGPoint) -> Void)?
        var deleteSelection: (() -> Bool)?
        var sketchContextMenu: (() -> NSMenu?)?
        var optionChanged: ((Bool) -> Void)?
        var interactionInterrupted: (() -> Void)?
        var annotationPointer: ((NSEvent.EventType, CGPoint) -> Bool)?
        var primitivePointer: ((NSEvent.EventType, CGPoint, NSEvent.ModifierFlags) -> Bool)?
        var beginHeldPan: (() -> Bool)?
        var updateHeldPan: ((CGSize) -> Void)?
        var endHeldPan: ((Bool) -> Void)?
        var spaceIsHeld: () -> Bool = { ViewportNavigation.spaceHeld }
        var moveAnnotation: ((SketchLabelPlacement.KeyMove, Bool) -> Bool)?
        var clearAnnotationPointerFocus: (() -> Void)?
        var cancelAnnotationPlacement: (() -> Bool)?
        var presentContextMenu: ((NSMenu, NSPoint) -> Void)?
        private var monitor: Any?
        private var rightPress: (location: NSPoint, didDrag: Bool, allowsMenu: Bool)?
        private var heldPan: HeldPan?
        private var panInvalidation: UUID?
        private var cancelledButtons = Set<MouseButton>()
        private var leftPressInCanvas = false
        private var canvasPress: CanvasPress?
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
                .rightMouseDown, .rightMouseDragged, .rightMouseUp,
                .otherMouseDown, .otherMouseDragged, .otherMouseUp, .keyDown, .flagsChanged
            ]) { [weak self] event in
                guard let self else { return event }
                return self.handleNavigation(event)
            }
        }

        func stopMonitoring(notify: Bool = true) {
            if let monitor { NSEvent.removeMonitor(monitor) }
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
            if notify, canvasPress != nil { interactionInterrupted?() }
            if notify { finishHeldPan(cancelled: true) }
            else { heldPan = nil }
            monitor = nil; rightPress = nil; keyboardAnchor = nil; leftPressInCanvas = false; canvasPress = nil
            cancelledButtons.removeAll()
        }

        func setPanInvalidation(_ token: UUID?) {
            guard panInvalidation != token else { return }
            panInvalidation = token
            // The workspace restores its framing before publishing an invalidation.
            if let heldPan { cancelledButtons.insert(heldPan.button) }
            if rightPress != nil { cancelledButtons.insert(.right) }
            if canvasPress != nil { cancelledButtons.insert(.left) }
            heldPan = nil; rightPress = nil; canvasPress = nil; leftPressInCanvas = false
        }

        @objc private func windowLostKey(_ notification: Notification) {
            finishHeldPan(cancelled: true)
            if rightPress != nil { cancelledButtons.insert(.right) }
            rightPress = nil
            interruptCanvasInteraction()
        }

        func handleNavigation(_ event: NSEvent) -> NSEvent? {
            if event.type == .flagsChanged {
                if window?.isKeyWindow == true, event.window == nil || event.window === window {
                    optionChanged?(event.modifierFlags.contains(.option))
                }
                return event
            }
            let pointer = Self.pointer(event)
            guard event.window === window, window?.isKeyWindow == true else {
                if let (button, phase) = pointer { releaseLostCapture(button: button, phase: phase) }
                return event
            }
            if event.type == .keyDown {
                let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
                if event.keyCode == kVK_Tab { clearAnnotationPointerFocus?() }
                if event.keyCode == kVK_Escape, modifiers.isEmpty {
                    if heldPan != nil { finishHeldPan(cancelled: true); return nil }
                    if canvasPress == .primitive { interruptCanvasInteraction(); return nil }
                    if cancelAnnotationPlacement?() == true { return nil }
                }
                if modifiers.isSubset(of: .shift), let move = SketchLabelPlacement.KeyMove(keyCode: event.keyCode),
                   window?.attachedSheet == nil, !(window?.firstResponder is NSText),
                   moveAnnotation?(move, modifiers.contains(.shift)) == true { return nil }
                if event.keyCode == kVK_F10, modifiers == .shift, !event.isARepeat,
                   let keyboardAnchor, rightPress == nil, heldPan == nil {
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
            if let (button, phase) = pointer {
                if phase == .down {
                    if heldPan?.button == button { finishHeldPan(cancelled: true) }
                    if button == .left, canvasPress != nil { interruptCanvasInteraction() }
                    cancelledButtons.remove(button)
                } else if cancelledButtons.contains(button) {
                    if phase == .up { cancelledButtons.remove(button) }
                    return nil
                }
                if heldPan?.button == button {
                    if phase == .drag { dragHeldPan(event) }
                    if phase == .up { finishHeldPan(cancelled: false) }
                    return nil
                }
                if heldPan != nil, phase == .down, bounds.contains(point) {
                    cancelledButtons.insert(button)
                    return nil
                }
            }
            if event.type == .leftMouseDown {
                leftPressInCanvas = bounds.contains(point)
                keyboardAnchor = leftPressInCanvas ? point : nil
                let spaceHeld = spaceIsHeld()
                if leftPressInCanvas, spaceHeld, !(window?.firstResponder is NSText),
                   startHeldPan(.left, at: event.locationInWindow) { return nil }
                let preventsPlacement = spaceHeld || !event.modifierFlags.intersection([.command, .control, .shift]).isEmpty
                if leftPressInCanvas, !preventsPlacement, window?.attachedSheet == nil {
                    if annotationPointer?(.leftMouseDown, point) == true { canvasPress = .annotation }
                    else if primitivePointer?(.leftMouseDown, point, event.modifierFlags) == true { canvasPress = .primitive }
                }
                if canvasPress != nil { window?.makeFirstResponder(self) }
                else { clearAnnotationPointerFocus?() }
                return canvasPress == nil ? event : nil
            }
            if event.type == .leftMouseDragged || event.type == .leftMouseUp {
                if event.type == .leftMouseUp { leftPressInCanvas = false }
                guard let press = canvasPress else { return event }
                if event.type == .leftMouseUp { canvasPress = nil }
                switch press {
                case .annotation: _ = annotationPointer?(event.type, point)
                case .primitive: _ = primitivePointer?(event.type, point, event.modifierFlags)
                }
                return nil
            }
            guard bounds.contains(point) || rightPress != nil else { return event }
            switch event.type {
            case .scrollWheel:
                guard heldPan == nil else { return nil }
                if canvasPress != nil { interruptCanvasInteraction() }
                let trackpad = event.hasPreciseScrollingDeltas && (!event.phase.isEmpty || !event.momentumPhase.isEmpty)
                let x = event.scrollingDeltaX, y = event.scrollingDeltaY
                if (event.modifierFlags.contains(.shift) || trackpad || abs(x) > abs(y)) && !event.modifierFlags.contains(.option) {
                    let distance: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
                    pan?(CGSize(width: x * distance, height: -y * distance))
                } else {
                    magnify?(exp(ViewportScrollMode.zoomAmount(for: y, precise: event.hasPreciseScrollingDeltas)), point)
                }
            case .magnify:
                guard heldPan == nil else { return nil }
                if canvasPress != nil { interruptCanvasInteraction() }
                magnify?(max(0.1, 1 + event.magnification), point)
            case .otherMouseDown:
                guard pointer?.0 == .middle, bounds.contains(point), startHeldPan(.middle, at: event.locationInWindow) else { return event }
            case .rightMouseDown:
                guard bounds.contains(point) else { return event }
                rightPress = (event.locationInWindow, false, canPresentContextMenu)
            case .rightMouseDragged:
                guard var press = rightPress else { return event }
                if !press.didDrag, startHeldPan(.right, at: press.location) {
                    rightPress = nil
                    dragHeldPan(event)
                    break
                }
                let delta = ViewportNavigation.dragDelta(for: event, from: press.location)
                if !press.didDrag, beginHeldPan == nil { interruptCanvasInteraction() }
                press.location = event.locationInWindow
                press.didDrag = true
                rightPress = press
                if beginHeldPan == nil, delta != .zero { pan?(CGSize(width: delta.x, height: delta.y)) }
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

        private static func pointer(_ event: NSEvent) -> (MouseButton, PointerPhase)? {
            switch event.type {
            case .leftMouseDown: (.left, .down)
            case .leftMouseDragged: (.left, .drag)
            case .leftMouseUp: (.left, .up)
            case .rightMouseDown: (.right, .down)
            case .rightMouseDragged: (.right, .drag)
            case .rightMouseUp: (.right, .up)
            case .otherMouseDown where event.buttonNumber == 2: (.middle, .down)
            case .otherMouseDragged where event.buttonNumber == 2: (.middle, .drag)
            case .otherMouseUp where event.buttonNumber == 2: (.middle, .up)
            default: nil
            }
        }

        private func startHeldPan(_ button: MouseButton, at location: NSPoint) -> Bool {
            guard heldPan == nil, window?.attachedSheet == nil, beginHeldPan?() == true else { return false }
            if button != .right, rightPress != nil {
                cancelledButtons.insert(.right)
                rightPress = nil
            }
            interruptCanvasInteraction()
            heldPan = HeldPan(button: button, location: location)
            return true
        }

        private func dragHeldPan(_ event: NSEvent) {
            guard var pan = heldPan else { return }
            let delta = ViewportNavigation.dragDelta(for: event, from: pan.location)
            pan.location = event.locationInWindow
            pan.translation.width += delta.x
            pan.translation.height += delta.y
            heldPan = pan
            if delta != .zero { updateHeldPan?(pan.translation) }
        }

        private func finishHeldPan(cancelled: Bool) {
            guard let pan = heldPan else { return }
            heldPan = nil
            if cancelled { cancelledButtons.insert(pan.button) }
            endHeldPan?(cancelled)
        }

        private func interruptCanvasInteraction() {
            if canvasPress != nil { cancelledButtons.insert(.left) }
            canvasPress = nil
            leftPressInCanvas = false
            interactionInterrupted?()
        }

        private func releaseLostCapture(button: MouseButton, phase: PointerPhase) {
            if heldPan?.button == button { finishHeldPan(cancelled: true) }
            if button == .left, leftPressInCanvas || canvasPress != nil { interruptCanvasInteraction() }
            if button == .right { rightPress = nil }
            if phase == .up { cancelledButtons.remove(button) }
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
