import AppKit
import XCTest
@testable import MacCad

final class WorkspaceSettingsTests: XCTestCase {
    @MainActor func testSettingsReusesAnIndependentWindowWithoutOpeningAModel() throws {
        let application = try XCTUnwrap(NSApp.delegate as? Application)
        let documents = application.mcpWindows.map(\.automationID)
        let menu = try XCTUnwrap(NSApp.mainMenu?.items.first?.submenu)
        let item = try XCTUnwrap(menu.item(withTitle: "Settings…"))
        let action = try XCTUnwrap(item.action)
        XCTAssertEqual(item.keyEquivalent, ",")
        XCTAssertTrue(NSApp.sendAction(action, to: item.target, from: item))
        let window = try XCTUnwrap(NSApp.windows.first { $0.windowController is WorkspaceSettingsController })
        defer { window.close() }
        XCTAssertEqual(window.tabbingMode, .disallowed)
        XCTAssertTrue(window.isVisible)
        XCTAssertTrue(NSApp.sendAction(action, to: item.target, from: item))
        XCTAssertEqual(NSApp.windows.filter { $0.windowController is WorkspaceSettingsController }, [window])
        XCTAssertEqual(application.mcpWindows.map(\.automationID), documents)
    }

    @MainActor func testMergeUsesModelWindowsAndKeepsTheOpeningPreference() throws {
        let app = Application()
        let file = try XCTUnwrap(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "File" })
        let item = try XCTUnwrap(file.item(withTitle: "New Window"))
        let action = try XCTUnwrap(item.action)
        let initial = DocumentOpeningMode.preferred
        defer { app.mcpWindows.forEach { $0.window?.close() } }
        XCTAssertTrue(NSApp.sendAction(action, to: app, from: item))
        let first = try XCTUnwrap(app.mcpWindows.first?.window)
        let settingsItem = try XCTUnwrap(NSApp.mainMenu?.items.first?.submenu?.item(withTitle: "Settings…"))
        let openSettings = try XCTUnwrap(settingsItem.action)
        let previous = Set(NSApp.windows)
        XCTAssertTrue(NSApp.sendAction(openSettings, to: app, from: settingsItem))
        let settings = try XCTUnwrap(NSApp.windows.filter { !previous.contains($0) }
            .compactMap { $0.windowController as? WorkspaceSettingsController }.first)
        defer { settings.window?.close() }
        XCTAssertFalse(settings.options.canMerge)
        XCTAssertTrue(NSApp.sendAction(action, to: app, from: item))
        let second = try XCTUnwrap(app.mcpWindows.last?.window)
        let documents = app.mcpWindows.map { $0.sceneDocument.part.package.manifest.documentId }
        XCTAssertTrue(NSApp.sendAction(openSettings, to: app, from: settingsItem))
        settings.options.refresh()
        XCTAssertTrue(settings.options.canMerge)
        settings.options.merge()
        XCTAssertEqual(Set(first.tabGroup?.windows ?? []), Set([first, second]))
        XCTAssertFalse(settings.options.canMerge)
        XCTAssertEqual(app.mcpWindows.map { $0.sceneDocument.part.package.manifest.documentId }, documents)
        XCTAssertEqual(DocumentOpeningMode.preferred, initial)
    }
}
