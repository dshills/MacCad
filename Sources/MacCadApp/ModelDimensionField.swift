import AppKit
import SwiftUI

struct ModelDimensionField: NSViewRepresentable {
    let label: String
    @Binding var value: String
    let submit: () -> Void
    let cancel: () -> Void

    func makeNSView(context: Context) -> NSTextField {
        let field = Entry(string: value)
        field.isEditable = true
        field.isSelectable = true
        field.isBezeled = true
        field.drawsBackground = true
        field.setAccessibilityLabel(label)
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.control = self
        field.setAccessibilityLabel(label)
        if field.currentEditor() == nil, field.stringValue != value { field.stringValue = value }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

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
                self.control.cancel()
                return true
            default:
                return false
            }
        }
    }

    private final class Entry: NSTextField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            // Let the hosting view finish attaching the inspector before asking
            // AppKit for its field editor. Do not steal focus from another window.
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window, window.isKeyWindow,
                      window.attachedSheet == nil else { return }
                if window.makeFirstResponder(self) { self.selectText(nil) }
            }
        }
    }
}
