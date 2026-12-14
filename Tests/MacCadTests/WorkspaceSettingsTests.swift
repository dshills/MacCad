import AppKit
import XCTest
@testable import MacCad

final class WorkspaceSettingsTests: XCTestCase {
    @MainActor private func captureCompactIfRequested() async throws {
        guard let folder = ProcessInfo.processInfo.environment["MACCAD_COMPACT_SHOT"] else { return }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = try temporaryFolder().appendingPathComponent("Crank.maccad")
        try FileManager.default.copyItem(at: root.appendingPathComponent("Examples/215 Saros Crank.maccad"), to: url)
        let document = try await openDocument(at: url)
        let controller = DocumentWindow(document: document, openSTEP: {}, exportToFile: { _ in }, save: { nil }, attachWorkspace: true)
        let window = try XCTUnwrap(controller.window)
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.appearance = NSAppearance(named: .darkAqua)
        window.setContentSize(NSSize(width: 790, height: 480))
        window.orderBack(nil)
        defer { window.orderOut(nil); controller.close(); document.cancelOperations() }
        let host = try XCTUnwrap(window.contentView)
        let view = try XCTUnwrap(document.part.package.manifest.savedCameraViews.first { $0.name == "Swing plane" })
        document.recallCameraView(view.id)
        if document.showsStudio { document.toggleStudio() }
        func capture(_ name: String) async throws {
            try await Task.sleep(for: .milliseconds(300))
            host.layoutSubtreeIfNeeded()
            let viewport = try XCTUnwrap(document.solidViewport)
            viewport.update(increasedContrast: false, light: false)
            let model = try await ViewportPNG.image(viewport.pngSnapshot(), resolution: .viewport)
            let slot = try XCTUnwrap(viewport.superview)
            let frame = NSImageView(frame: viewport.frame)
            frame.imageScaling = .scaleAxesIndependently
            frame.image = NSImage(cgImage: model, size: viewport.bounds.size)
            slot.addSubview(frame, positioned: .above, relativeTo: viewport)
            defer { frame.removeFromSuperview() }
            host.displayIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("compact-" + name + ".png"))
        }
        try await capture("navigator")
        let crank = try XCTUnwrap(document.part.package.manifest.bodies.first { $0.name == "Pierced crank" })
        document.selectBody(crank.id)
        try await capture("inspector")
        document.findInNavigator()
        try await capture("find")
        let field = try XCTUnwrap(window.firstResponder as? NSTextView, String(describing: window.firstResponder))
        field.insertText("Handle", replacementRange: field.selectedRange())
        try await Task.sleep(for: .milliseconds(140))
        func press(_ characters: String, _ key: UInt16) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: key))
            window.sendEvent(event)
        }
        try press("\u{f701}", 125)
        try await Task.sleep(for: .milliseconds(80))
        try press("\u{f701}", 125)
        try await capture("search")
        XCTAssertEqual(document.selectedBody, crank.id)
        try press("\r", 36)
        try await capture("select")
        let match = try XCTUnwrap(document.part.package.manifest.bodies.first { $0.name == "Handle foot" })
        XCTAssertEqual(document.selectedBody, match.id)
        for width in [900, 1050, 1150] {
            window.setContentSize(NSSize(width: width, height: 550))
            try await capture(String(width))
        }
    }

    @MainActor func testCompactNavigation() async throws {
        try await captureCompactIfRequested()
        let (history, stock, extrusion) = try await makeStockHistory(thickness: 8)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        let rows: [NavigatorTarget] = [.component(nil), .body(stock.id), .feature(extrusion.id)]
        let selection = NavigatorTarget.advance(rows.first, in: rows, by: 1)
        XCTAssertEqual(selection, .body(stock.id))
        XCTAssertNil(doc.selectedBody, "Browsing rows must not alter the model selection")
        selection?.select(in: doc)
        XCTAssertEqual(doc.selectedBody, stock.id)
        let filtered = [NavigatorTarget.feature(extrusion.id)]
        let result = NavigatorTarget.advance(selection, in: filtered, by: 1)
        XCTAssertEqual(result, .feature(extrusion.id))
        XCTAssertNil(NavigatorTarget.advance(result, in: [], by: -1))
        result?.select(in: doc)
        XCTAssertEqual(doc.selectedFeature, extrusion.id)
        XCTAssertNil(doc.selectedBody)
        doc.showCommandSearch()
        selection?.select(in: doc)
        XCTAssertEqual(doc.selectedFeature, extrusion.id, "A stale shortcut must not select through a sheet")
    }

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
