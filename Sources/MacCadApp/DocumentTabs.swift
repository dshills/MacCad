import AppKit

/// A single launch frame shared by document windows. AppKit's automatic frame
/// saving would bind the name to one window, even after another becomes active.
@MainActor
struct DocumentWindowPlacement {
    var name: NSWindow.FrameAutosaveName = "MacCadDocument"

    func save(_ window: NSWindow) {
        guard !window.styleMask.contains(.fullScreen) else { return }
        window.saveFrame(usingName: name)
    }

    func restore(_ controller: NSWindowController) {
        guard let window = controller.window, window.setFrameUsingName(name) else { return }
        controller.shouldCascadeWindows = false
        guard let screen = window.screen ?? NSScreen.main else { return }
        let frame = Self.fitted(window.frame, minimum: window.minSize, visible: screen.visibleFrame)
        if frame != window.frame { window.setFrame(frame, display: false) }
    }

    static func fitted(_ frame: NSRect, minimum: NSSize, visible: NSRect) -> NSRect {
        let width = max(minimum.width, min(frame.width, visible.width))
        let height = max(minimum.height, min(frame.height, visible.height))
        let x = max(visible.minX, min(frame.minX, visible.maxX - width))
        let top = min(visible.maxY, max(frame.maxY, visible.minY + height))
        return NSRect(x: x, y: top - height, width: width, height: height)
    }
}

enum DocumentOpeningMode: String, CaseIterable, Identifiable {
    case tabs, windows, system

    static let defaultsKey = "documentOpeningMode"
    var id: Self { self }

    var title: String {
        switch self {
        case .tabs: "Open in a new tab"
        case .windows: "Open in a separate window"
        case .system: "Follow macOS preferences"
        }
    }

    func explanation(for preference: NSWindow.UserTabbingPreference) -> String {
        switch self {
        case .tabs: return "Keep models together in one window."
        case .windows: return "Give each model its own window."
        case .system:
            switch preference {
            case .always: return "Your Mac prefers tabs whenever possible."
            case .inFullScreen: return "Your Mac prefers tabs only in full screen."
            case .manual: return "Your Mac opens separate windows by default."
            @unknown default: return "Use the tab preference in System Settings."
            }
        }
    }

    static var preferred: Self {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(Self.init(rawValue:)) ?? .system
    }
}

extension DocumentWindow {
    /// Each tab keeps its own document, responder chain, undo history and viewport.
    func present(in mode: DocumentOpeningMode, beside anchor: NSWindow?, identifier: String) {
        guard let window else { return }
        window.tabbingIdentifier = identifier
        switch mode {
        case .system:
            window.tabbingMode = .automatic
        case .tabs:
            if let anchor, anchor.attachedSheet == nil, !anchor.isMiniaturized {
                anchor.addTabbedWindow(window, ordered: .above)
            }
        case .windows:
            // Override even an "Always" system preference for this opening only.
            window.tabbingMode = .disallowed
        }
        showWindow(nil)
        focusDocument()
        // Keep manual tabbing (the + button, dragging and Merge All Windows) available.
        window.tabbingMode = .automatic
    }

    func focusDocument() {
        guard let window else { return }
        if let group = window.tabGroup, group.selectedWindow !== window, group.windows.contains(window) {
            group.selectedWindow = window
        }
        window.makeKeyAndOrderFront(nil)
    }
}
