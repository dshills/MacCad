import AppKit
import XCTest
@testable import MacCad

final class DocumentTabsTests: XCTestCase {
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
