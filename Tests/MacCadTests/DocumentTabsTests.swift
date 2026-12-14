import AppKit
import XCTest
@testable import MacCad

final class DocumentTabsTests: XCTestCase {
    @MainActor func testExpandingTheWindowGivesTheExtraWidthToTheModel() async throws {
        let (history, _, _) = try await makeStockHistory(thickness: 8)
        let document = try await openDocument(copyOf: history.current.package)
        let controller = DocumentWindow(document: document, openSTEP: {}, exportToFile: { _ in },
                                        save: { nil }, attachWorkspace: true)
        defer { controller.close(); document.cancelOperations() }
        let window = try XCTUnwrap(controller.window)
        let content = try XCTUnwrap(window.contentView)
        func viewport(in view: NSView) -> DrawableViewport? {
            if let viewport = view as? DrawableViewport { return viewport }
            for child in view.subviews {
                if let viewport = viewport(in: child) { return viewport }
            }
            return nil
        }
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        var modelWidths = [CGFloat]()
        for width: CGFloat in [1280, 1920] {
            window.setContentSize(NSSize(width: width, height: 700))
            content.layoutSubtreeIfNeeded()
            try await waitUntil { (viewport(in: content)?.bounds.width ?? 0) >= width - 262 }
            let model = try XCTUnwrap(viewport(in: content))
            let leftInset = model.convert(model.bounds, to: content).minX
            XCTAssertTrue((228...262).contains(leftInset), "Unexpected navigator and divider width: \(leftInset)")
            modelWidths.append(model.bounds.width)
        }
        XCTAssertGreaterThanOrEqual(modelWidths[1] - modelWidths[0], 606)
        document.selectBody(try XCTUnwrap(document.part.bodies.first?.id))
        try await waitUntil {
            guard let model = viewport(in: content) else { return false }
            let frame = model.convert(model.bounds, to: content)
            return (228...262).contains(frame.minX) && (300...362).contains(content.bounds.maxX - frame.maxX)
        }
    }

    @MainActor func testLaunchFrameRestoresSizeAndPositionAcrossWindowControllers() throws {
        let placement = DocumentWindowPlacement(name: "MacCadTest-\(UUID().uuidString)")
        defer { NSWindow.removeFrame(usingName: placement.name) }
        func makeWindow() -> NSWindow {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 850, height: 490),
                                  styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            return window
        }
        let first = makeWindow(), next = makeWindow()
        defer { first.close(); next.close() }
        let screen = try XCTUnwrap(NSScreen.main).visibleFrame
        let frame = NSRect(x: screen.minX + 37, y: screen.minY + 28,
                           width: min(1000, screen.width - 80), height: min(610, screen.height - 65))
        first.setFrame(frame, display: false)
        let controller = NSWindowController(window: next)
        let initial = next.frame
        placement.restore(controller)
        XCTAssertEqual(next.frame, initial)
        placement.save(first)
        placement.restore(controller)
        XCTAssertEqual(next.frame, first.frame)
        XCTAssertFalse(controller.shouldCascadeWindows)
    }

    @MainActor func testLaunchFrameFitsAfterDisplayChangeAndKeepsTitleBarReachable() {
        let minimum = NSSize(width: 790, height: 460)
        let visible = NSRect(x: -1440, y: 42, width: 1440, height: 830)
        let valid = NSRect(x: -1220, y: 103, width: 940, height: 620)
        XCTAssertEqual(DocumentWindowPlacement.fitted(valid, minimum: minimum, visible: visible), valid)
        let old = NSRect(x: 1650, y: -300, width: 2100, height: 1100)
        XCTAssertEqual(DocumentWindowPlacement.fitted(old, minimum: minimum, visible: visible), visible)
        let small = NSRect(x: 200, y: 1300, width: 250, height: 100)
        XCTAssertEqual(DocumentWindowPlacement.fitted(small, minimum: minimum, visible: visible),
                       NSRect(x: -790, y: 412, width: 790, height: 460))
    }

    @MainActor func testFileMenuOverridesAndPreferenceChangesKeepTheExistingGroupIntact() throws {
        let app = try XCTUnwrap(NSApp.delegate as? Application)
        let file = try XCTUnwrap(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "File" })
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        let existing = Set(app.mcpWindows.map(\.automationID))
        defer {
            for controller in app.mcpWindows where !existing.contains(controller.automationID) {
                controller.window?.close()
            }
            defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
            defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain)
        }
        func use(_ mode: DocumentOpeningMode) {
            var overrides = original
            overrides[DocumentOpeningMode.defaultsKey] = mode.rawValue
            defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
            defaults.setVolatileDomain(overrides, forName: UserDefaults.argumentDomain)
        }
        func create(_ command: String) throws -> DocumentWindow {
            let item = try XCTUnwrap(file.item(withTitle: command))
            let previous = Set(app.mcpWindows.map(\.automationID))
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
            return try XCTUnwrap(app.mcpWindows.first { !previous.contains($0.automationID) })
        }

        use(.windows)
        let first = try create("New")
        let second = try create("New Tab")
        let a = try XCTUnwrap(first.window), b = try XCTUnwrap(second.window)
        let group = try XCTUnwrap(a.tabGroup)
        XCTAssertEqual(group.windows, [a, b])
        XCTAssertTrue(group.selectedWindow === b)
        XCTAssertNotEqual(a.tab.title, b.tab.title)
        XCTAssertNotEqual(first.sceneDocument.part.package.manifest.documentId,
                          second.sceneDocument.part.package.manifest.documentId)

        let separate = try create("New")
        XCTAssertFalse(group.windows.contains(try XCTUnwrap(separate.window)))
        use(.tabs)
        let detached = try create("New Window")
        let next = try create("New")
        let detachedWindow = try XCTUnwrap(detached.window)
        XCTAssertEqual(detachedWindow.tabGroup?.windows, [detachedWindow, try XCTUnwrap(next.window)])
        XCTAssertEqual(group.windows, [a, b])

        first.focusDocument()
        XCTAssertTrue(group.selectedWindow === a)
        // The tab bar sends this selector through the responder chain without a menu target.
        XCTAssertTrue(NSApp.sendAction(#selector(NSResponder.newWindowForTab(_:)), to: nil, from: a))
        XCTAssertEqual(group.windows.count, 3)
        first.focusDocument()
        a.performClose(nil)
        XCTAssertFalse(app.mcpWindows.contains(first))
        XCTAssertTrue(app.mcpWindows.contains(second))
    }
}
