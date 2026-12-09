import AppKit
import SwiftUI

extension View {
    func inputFeedback(_ message: String?, tint: Color) -> some View {
        overlay {
            if message != nil {
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(tint, lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityHint(message ?? "")
    }
}

struct ModelDimensionField: NSViewRepresentable {
    struct Scrub {
        let value: Double
        let step: Double
        let bounds: ClosedRange<Double>
        var integral = false
        let change: (Double, UUID?) -> Void
    }

    let label: String
    @Binding var value: String
    let submit: () -> Void
    let cancel: () -> Void
    let scrub: Scrub?
    var autofocus = false
    var textColor: Color?
    var focusRequest: UUID?
    var restoredValueOnEscape: String?
    var activate: (() -> Void)?
    var endScrub: (() -> Void)?

    func makeNSView(context: Context) -> NSTextField {
        let field = Entry(string: value)
        field.isEditable = activate == nil
        field.isSelectable = activate == nil
        field.isBezeled = true
        field.drawsBackground = true
        field.setAccessibilityLabel(label)
        field.delegate = context.coordinator
        field.scrub = scrub
        field.autofocus = autofocus
        field.activate = activate
        field.endScrub = endScrub
        if activate != nil { field.setAccessibilityRole(.button) }
        if textColor != nil {
            field.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.control = self
        if let entry = field as? Entry {
            entry.scrub = scrub
            entry.activate = activate
            entry.endScrub = endScrub
        }
        let entryHelp = activate == nil ? "Enter a value or an expression such as (8 + 4) / 2."
            : "Click to enter a value or an expression."
        let dragHelp = scrub.map {
            $0.integral ? "Drag to adjust. Shift makes coarse steps."
                : "Drag to adjust. Option makes fine steps and Shift makes coarse steps."
        }
        field.toolTip = [entryHelp, dragHelp].compactMap { $0 }.joined(separator: " ")
        field.textColor = textColor.map { NSColor($0) } ?? .controlTextColor
        field.setAccessibilityLabel(label)
        if let editor = field.currentEditor(), editor.string != value {
            editor.string = value
        } else if field.currentEditor() == nil, field.stringValue != value {
            field.stringValue = value
        }
        (field as? Entry)?.requestFocus(focusRequest)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    static func dismantleNSView(_ field: NSTextField, coordinator: Coordinator) {
        if let field = field as? Entry { PointerRouter.shared.detach(field) }
    }

    static func cancelFocusedValue(in window: NSWindow) -> Bool {
        PointerRouter.shared.cancelFocusedValue(in: window)
    }

    static func hasFocusedCommittedValue(in window: NSWindow) -> Bool {
        PointerRouter.shared.hasFocusedCommittedValue(in: window)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var control: ModelDimensionField

        init(_ control: ModelDimensionField) { self.control = control }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTextField { control.value = field.stringValue }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            switch commandSelector {
            case #selector(NSResponder.insertNewline(_:)):
                self.control.submit()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                cancelValue(in: control)
                return true
            default:
                return false
            }
        }

        func cancelValue(in field: NSControl) {
            field.abortEditing()
            if let restored = control.restoredValueOnEscape {
                field.stringValue = restored
                control.value = restored
            }
            control.cancel()
        }
    }

    private final class Entry: NSTextField {
        var scrub: Scrub?
        var autofocus = false
        var activate: (() -> Void)?
        var endScrub: (() -> Void)?
        private var focusRequest: UUID?

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard activate != nil else { return super.hitTest(point) }
            return !isHiddenOrHasHiddenAncestor && visibleRect.contains(convert(point, from: superview)) ? self : nil
        }

        override func accessibilityPerformPress() -> Bool {
            guard let activate else { return super.accessibilityPerformPress() }
            activate()
            return true
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            PointerRouter.shared.detach(self)
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            PointerRouter.shared.attach(self)
            if autofocus || focusRequest != nil { focusWhenAttached() }
        }

        func requestFocus(_ request: UUID?) {
            guard focusRequest != request else { return }
            focusRequest = request
            if request != nil { focusWhenAttached() }
        }

        private func focusWhenAttached() {
            guard let window else { return }
            let request = focusRequest
            // Wait until the hosting view has attached the inspector.
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window, window.isKeyWindow,
                      window.attachedSheet == nil, self.focusRequest == request else { return }
                if request != nil { self.scrollToVisible(self.bounds) }
                if window.makeFirstResponder(self) { self.selectText(nil) }
            }
        }
    }

    @MainActor
    private final class PointerRouter: NSObject {
        private struct PointerTracking {
            weak var field: Entry?
            let down: NSEvent
            var pending: [NSEvent] = []
            var drag: DimensionDrag?
            var endScrub: (() -> Void)?
        }

        static let shared = PointerRouter()

        private let fields = NSHashTable<Entry>.weakObjects()
        private var monitor: Any?
        private var pointer: PointerTracking?
        private var replayedDown: NSEvent?

        func attach(_ field: Entry) {
            fields.add(field)
            guard monitor == nil else { return }
            // Intercept the press before AppKit's shared text editor can
            // consume later drag events in its own selection tracking loop.
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .keyDown]) {
                [weak self] event in
                guard let self else { return event }
                return self.handlePointer(event)
            }
            NotificationCenter.default.addObserver(self, selector: #selector(windowInterruptedPointer(_:)),
                                                   name: NSWindow.didResignKeyNotification, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(windowInterruptedPointer(_:)),
                                                   name: NSWindow.willBeginSheetNotification, object: nil)
        }

        func detach(_ field: Entry) {
            fields.remove(field)
            if pointer?.field === field { interruptPointer() }
            guard fields.count == 0 else { return }
            if let monitor { NSEvent.removeMonitor(monitor) }
            NotificationCenter.default.removeObserver(self)
            monitor = nil
            interruptPointer()
            replayedDown = nil
        }

        @objc private func windowInterruptedPointer(_ notification: Notification) {
            guard let window = notification.object as? NSWindow, pointer?.down.window === window else { return }
            interruptPointer()
        }

        @discardableResult private func interruptPointer() -> Bool {
            let finish = pointer?.endScrub
            pointer = nil
            guard let finish else { return false }
            // Detachment can happen during SwiftUI reconciliation.
            DispatchQueue.main.async { finish() }
            return true
        }

        func cancelFocusedValue(in window: NSWindow) -> Bool {
            guard window.attachedSheet == nil, let responder = window.firstResponder,
                  let field = fields.allObjects.first(where: {
                      $0.window === window && ($0 === responder || $0.currentEditor() === responder)
                  }), let coordinator = field.delegate as? Coordinator,
                  coordinator.control.restoredValueOnEscape != nil else { return false }
            coordinator.cancelValue(in: field)
            return true
        }

        func hasFocusedCommittedValue(in window: NSWindow) -> Bool {
            guard let editor = window.firstResponder as? NSTextView,
                  let field = fields.allObjects.first(where: { $0.window === window && $0.currentEditor() === editor }),
                  let coordinator = field.delegate as? Coordinator else { return false }
            return coordinator.control.restoredValueOnEscape == editor.string
        }

        private func handlePointer(_ event: NSEvent) -> NSEvent? {
            if event.type == .keyDown {
                if event.charactersIgnoringModifiers == "\u{1b}" { pointer = nil }
                return event
            }
            if event.type == .leftMouseDown {
                defer { replayedDown = nil }
                if interruptPointer() { return event }
                if let replayedDown, event.eventNumber == replayedDown.eventNumber, event.timestamp == replayedDown.timestamp {
                    return event
                }
                guard event.clickCount == 1, !event.modifierFlags.contains(.control),
                      let field = hitField(event), field.isEnabled, field.scrub != nil else { return event }
                pointer = PointerTracking(field: field, down: event)
                return nil
            }
            guard var tracking = pointer, let field = tracking.field, let window = field.window,
                  window.isKeyWindow, window.attachedSheet == nil else {
                interruptPointer()
                return event
            }
            let released = event.type == .leftMouseUp
            let distance = event.locationInWindow.x - tracking.down.locationInWindow.x
            if tracking.drag == nil {
                let vertical = abs(event.locationInWindow.y - tracking.down.locationInWindow.y)
                let horizontal = abs(distance)
                guard let scrub = field.scrub, horizontal >= DimensionDrag.detent, horizontal > vertical else {
                    if released, horizontal < DimensionDrag.detent, vertical < DimensionDrag.detent,
                       hitField(event) === field, let activate = field.activate {
                        pointer = nil
                        activate()
                        return nil
                    }
                    tracking.pending.append(event)
                    if released || vertical >= DimensionDrag.detent {
                        replay(tracking)
                    } else {
                        pointer = tracking
                    }
                    return nil
                }
                tracking.pending.removeAll()
                tracking.drag = DimensionDrag(value: scrub.value)
                tracking.endScrub = field.endScrub
            }
            let scrub = field.scrub
            let next = scrub.flatMap {
                tracking.drag?.update(distance: distance, step: $0.step, bounds: $0.bounds,
                                      integral: $0.integral, modifiers: event.modifierFlags)
            }
            pointer = released ? nil : tracking
            if let next {
                performDimensionDetentFeedback()
                scrub?.change(next, tracking.drag?.gesture)
            }
            if released { tracking.endScrub?() }
            return nil
        }

        private func hitField(_ event: NSEvent) -> Entry? {
            guard let window = event.window, window.isKeyWindow, window.attachedSheet == nil,
                  let content = window.contentView else { return nil }
            // hitTest expects its argument in the receiver's superview coordinates.
            let location = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
            guard let hit = content.hitTest(location) else { return nil }
            return fields.allObjects.first { field in
                guard field.window === window else { return false }
                if hit === field || hit.isDescendant(of: field) { return true }
                guard let editor = field.currentEditor() else { return false }
                return hit === editor || hit.isDescendant(of: editor)
            }
        }

        private func replay(_ tracking: PointerTracking) {
            pointer = nil
            replayedDown = tracking.down
            // Requeue the original press and following events in their original
            // order so AppKit handles caret placement and native selection.
            for event in tracking.pending.reversed() {
                NSApp.postEvent(event, atStart: true)
            }
            NSApp.postEvent(tracking.down, atStart: true)
        }
    }
}
