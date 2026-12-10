import AppKit
import Carbon.HIToolbox
import SwiftUI

enum ViewportNavigation {
    static var spaceHeld: Bool {
        CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_Space))
    }
}

/// AppKit supplies the cursor location for scroll and pinch events even when
/// the sketch itself is drawn in a SwiftUI Canvas.
struct SketchNavigationInput: NSViewRepresentable {
    var pan: (CGSize) -> Void
    var magnify: (Double, CGPoint) -> Void
    var deleteSelection: () -> Bool

    func makeNSView(context: Context) -> EventSurface { EventSurface() }

    func updateNSView(_ view: EventSurface, context: Context) {
        view.pan = pan
        view.magnify = magnify
        view.deleteSelection = deleteSelection
    }

    static func dismantleNSView(_ view: EventSurface, coordinator: ()) {
        view.stopMonitoring()
    }

    final class EventSurface: NSView {
        var pan: ((CGSize) -> Void)?
        var magnify: ((Double, CGPoint) -> Void)?
        var deleteSelection: (() -> Bool)?
        private var monitor: Any?
        private var panning = false

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            stopMonitoring()
            super.viewWillMove(toWindow: newWindow)
            guard newWindow != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [
                .scrollWheel, .magnify, .rightMouseDown, .rightMouseDragged, .rightMouseUp, .keyDown
            ]) { [weak self] event in
                guard let self else { return event }
                return self.handleNavigation(event)
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            panning = false
        }

        private func handleNavigation(_ event: NSEvent) -> NSEvent? {
            guard event.window === window, window?.isKeyWindow == true else { return event }
            if event.type == .keyDown {
                let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
                let deletes = event.keyCode == kVK_Delete || event.keyCode == kVK_ForwardDelete
                    || ["\u{8}", "\u{7f}", "\u{f728}"].contains(event.charactersIgnoringModifiers ?? "")
                guard deletes, modifiers.isEmpty, window?.attachedSheet == nil, !(window?.firstResponder is NSText),
                      deleteSelection?() == true else { return event }
                return nil
            }
            let point = convert(event.locationInWindow, from: nil)
            guard bounds.contains(point) || panning else { return event }
            switch event.type {
            case .scrollWheel:
                let trackpad = event.hasPreciseScrollingDeltas && (!event.phase.isEmpty || !event.momentumPhase.isEmpty)
                let x = event.scrollingDeltaX, y = event.scrollingDeltaY
                let wantsPan = event.modifierFlags.contains(.shift) || trackpad || abs(x) > abs(y)
                if wantsPan && !event.modifierFlags.contains(.option) {
                    let distance: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
                    pan?(CGSize(width: x * distance, height: -y * distance))
                } else {
                    let amount = ViewportScrollMode.zoomAmount(for: y, precise: event.hasPreciseScrollingDeltas)
                    magnify?(exp(amount), point)
                }
            case .magnify:
                magnify?(max(0.1, 1 + event.magnification), point)
            case .rightMouseDown:
                panning = true
            case .rightMouseDragged:
                guard panning else { return event }
                pan?(CGSize(width: event.deltaX, height: event.deltaY))
            case .rightMouseUp:
                guard panning else { return event }
                panning = false
            default:
                return event
            }
            return nil
        }
    }
}
