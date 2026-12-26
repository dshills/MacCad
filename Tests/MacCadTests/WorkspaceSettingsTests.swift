import AppKit
import XCTest
import MacCadCore
@testable import MacCad

final class WorkspaceSettingsTests: XCTestCase {
    @MainActor private func captureCompactIfRequested() async throws {
        guard let folder = ProcessInfo.processInfo.environment["MACCAD_COMPACT_SHOT"] else { return }
        let root = repoRoot, url = try temporaryFolder().appendingPathComponent("Crank.maccad")
        try FileManager.default.copyItem(at: root.appendingPathComponent("Examples/215 Saros Crank.maccad"), to: url)
        let document = try await openDocument(at: url)
        let controller = makeDocumentWindow(document, attachWorkspace: true)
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
            try await captureLiveViewportHost(host, document: document).write(to: URL(fileURLWithPath: folder).appendingPathComponent("compact-" + name + ".png"))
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

    @MainActor func testStartPageYieldsToSketchAndProtectsEmptyDesignHistory() async throws {
        let document = try makeDocument()
        defer { document.cancelOperations() }
        XCTAssertTrue(document.canOfferDesignStart)
        for plane in DatumPlane.allCases {
            document.beginSketch(plane: plane)
            XCTAssertEqual(document.sketch?.support, .datum(plane))
            XCTAssertFalse(document.canOfferDesignStart)
            document.cancelSketchEditing()
            XCTAssertTrue(document.canOfferDesignStart)
        }
        document.setUnits(.inch)
        await document.waitUntilIdle()
        XCTAssertFalse(document.canOfferDesignStart)
        document.undo()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canRedo)
        XCTAssertFalse(document.canOfferDesignStart, "An example must never replace a redoable design")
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
        XCTAssertEqual(result, .feature(extrusion.id)); XCTAssertNil(NavigatorTarget.advance(result, in: [], by: -1))
        result?.select(in: doc)
        XCTAssertEqual(doc.selectedFeature, extrusion.id); XCTAssertNil(doc.selectedBody)
        doc.showCommandSearch()
        selection?.select(in: doc)
        XCTAssertEqual(doc.selectedFeature, extrusion.id, "A stale shortcut must not select through a sheet")
    }

    @MainActor func testSettingsReusesAnIndependentWindowWithoutOpeningAModel() throws {
        let application = try XCTUnwrap(NSApp.delegate as? Application)
        let documents = application.mcpWindows.map(\.automationID)
        let menu = try XCTUnwrap(NSApp.mainMenu?.items.first?.submenu)
        let item = try XCTUnwrap(menu.item(withTitle: "Settings…")), action = try XCTUnwrap(item.action)
        XCTAssertEqual(item.keyEquivalent, ","); XCTAssertTrue(NSApp.sendAction(action, to: item.target, from: item))
        let window = try XCTUnwrap(NSApp.windows.first { $0.windowController is WorkspaceSettingsController })
        defer { window.close() }
        XCTAssertEqual(window.tabbingMode, .disallowed); XCTAssertTrue(window.isVisible)
        XCTAssertTrue(NSApp.sendAction(action, to: item.target, from: item))
        XCTAssertEqual(NSApp.windows.filter { $0.windowController is WorkspaceSettingsController }, [window])
        XCTAssertEqual(application.mcpWindows.map(\.automationID), documents)
    }

    @MainActor func testMergeUsesModelWindowsAndKeepsTheOpeningPreference() throws {
        let app = Application()
        let file = try XCTUnwrap(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "File" })
        let item = try XCTUnwrap(file.item(withTitle: "New Window")), action = try XCTUnwrap(item.action)
        let initial = DocumentOpeningMode.preferred
        defer { app.mcpWindows.forEach { $0.window?.close() } }
        XCTAssertTrue(NSApp.sendAction(action, to: app, from: item))
        let first = try XCTUnwrap(app.mcpWindows.first?.window)
        let settingsItem = try XCTUnwrap(NSApp.mainMenu?.items.first?.submenu?.item(withTitle: "Settings…"))
        let openSettings = try XCTUnwrap(settingsItem.action), previous = Set(NSApp.windows)
        XCTAssertTrue(NSApp.sendAction(openSettings, to: app, from: settingsItem))
        let settings = try XCTUnwrap(NSApp.windows.filter { !previous.contains($0) }
            .compactMap { $0.windowController as? WorkspaceSettingsController }.first)
        defer { settings.window?.close() }
        XCTAssertFalse(settings.options.canMerge); XCTAssertTrue(NSApp.sendAction(action, to: app, from: item))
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

    // UI-01, UI-07. A command must have one predictable home in Modify,
    // including actions that are also available as drag tools.
    func testModifyMenuCoversEachSolidOperationOnce() {
        XCTAssertEqual(ModificationGroup.allCases.flatMap(\.commands).map(\.rawValue).sorted(),
                       ModelCommand.Kind.allCases.map(\.rawValue).sorted())
    }

    // UI-01, UI-31. A formerly side-by-side inspector must release its width.
    @MainActor func testCompactResizeKeepsBothViewportEdgesVisible() async throws {
        let (history, stock, extrusion) = try await makeStockHistory(thickness: 8)
        let doc = try await openDocument(copyOf: history.current.package)
        doc.selectBody(stock.id)
        let controller = makeDocumentWindow(doc, attachWorkspace: true)
        defer { controller.window?.orderOut(nil); controller.close(); doc.cancelOperations() }
        let window = try XCTUnwrap(controller.window)
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.setContentSize(NSSize(width: 1440, height: 850))
        window.orderBack(nil)
        let host = try XCTUnwrap(window.contentView)
        func frame() -> CGRect {
            guard let view = doc.solidViewport else { return .zero }
            return view.convert(view.bounds, to: host)
        }
        try await waitUntil { frame().minX > 200 && host.bounds.width - frame().maxX >= 299 }
        XCTAssertGreaterThan(frame().minX, 200)
        XCTAssertGreaterThanOrEqual(host.bounds.width - frame().maxX, 299)
        window.setContentSize(NSSize(width: 790, height: 480))
        try await waitUntil { frame().minX >= 300 && abs(frame().maxX - host.bounds.width) <= 1 }
        XCTAssertGreaterThanOrEqual(frame().minX, 300)
        XCTAssertEqual(frame().maxX, host.bounds.width, accuracy: 1)
        XCTAssertGreaterThanOrEqual(frame().width, 365)
        XCTAssertEqual(doc.selectedBody, stock.id)

        // A dedicated feature editor uses the right edge even when the
        // navigator no longer fits. Repeat the resize while correcting a draft.
        window.setContentSize(NSSize(width: 1150, height: 735))
        await doc.editFeatureAndPreview(extrusion.id) { $0.amount = "14 mm" }
        try await waitUntil { frame().minX > 200 && host.bounds.width - frame().maxX >= 299 }
        doc.changeCommand { $0.amount = "-2" }
        window.setContentSize(NSSize(width: 790, height: 500))
        try await waitUntil { frame().width >= 365 && frame().minX <= 1 && host.bounds.width - frame().maxX >= 299 }
        XCTAssertEqual(frame().minX, 0, accuracy: 1)
        XCTAssertGreaterThanOrEqual(frame().width, 365)
        XCTAssertGreaterThanOrEqual(host.bounds.width - frame().maxX, 299)
        XCTAssertFalse(doc.canApplyPreview)
        doc.cancelCommand()
    }
}
