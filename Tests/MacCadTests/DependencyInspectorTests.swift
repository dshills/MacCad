import AppKit
import XCTest
@testable import MacCad
@testable import MacCadCore

final class DependencyInspectorTests: XCTestCase {
    @MainActor func testNativeModelMenuTracesCommittedGeometryAndRefreshesAfterSuppression() async throws {
        let application = try XCTUnwrap(NSApp.delegate as? Application)
        let originalWindows = Set(application.mcpWindows.map(\.automationID))
        try invokeMenuItem("New", in: "File")
        let opened = application.mcpWindows.filter { !originalWindows.contains($0.automationID) }
        XCTAssertEqual(opened.count, 1)
        let controller = try XCTUnwrap(opened.first), window = try XCTUnwrap(controller.window)
        defer {
            controller.dependencyInspectorPanel?.close()
            window.close()
            XCTAssertEqual(Set(application.mcpWindows.map(\.automationID)), originalWindows)
        }

        let document = controller.sceneDocument
        var plate = try await PartTemplate.mountingPlate.makePackage(using: document.geometry)
        let parameters = try (plate.manifest.parameters ?? []).map { parameter -> DocumentParameter in
            guard parameter.name == "plate_width" else { return parameter }
            return .init(name: parameter.name, kind: .length, formula: try ParameterFormula("blank_width", unit: .mm))
        }
        plate.manifest.setParameters(parameters + [
            .init(name: "blank_width", kind: .length, formula: try ParameterFormula("80 mm", unit: .mm))
        ])
        await document.openCopy(plate).value
        XCTAssertNil(document.error)
        let destination = try temporaryFolder().appendingPathComponent("Mounting Plate.maccad")
        await document.saveAndAssert(to: destination)

        let original = document.part.package.manifest, body = try document.firstBody()
        let hole = try XCTUnwrap(original.features.first { if case .hole = $0.parameters { true } else { false } })
        let extrude = try XCTUnwrap(original.features.first { if case .extrude = $0.parameters { true } else { false } })
        let outline = try XCTUnwrap(original.features.first { $0.name == "Plate Outline" })
        let graph = DependencyGraph(original), blankWidth = graph.parameter(named: "blank_width")
        let plateWidth = graph.parameter(named: "plate_width")
        let bodyNode: DependencyNode.ID = .body(body.id)
        let holeNode: DependencyNode.ID = .feature(hole.id)
        let extrudeNode: DependencyNode.ID = .feature(extrude.id)
        let outlineNode: DependencyNode.ID = .feature(outline.id)
        let drilledVolume = (80.0 * 50 - 4 * .pi * 1.6 * 1.6) * 5
        let minimum = SIMD3<Double>(-40, -25, 0), maximum = SIMD3<Double>(40, 25, 5)
        XCTAssertEqual(body.version.featureId, hole.id)
        assertSolid(body.scene.properties, volume: drilledVolume, min: minimum, max: maximum)
        XCTAssertFalse(document.canUndo); XCTAssertFalse(document.canRedo)
        XCTAssertFalse(document.dirty)

        document.selectFeature(hole.id)
        try await openInspector(for: controller, at: window)
        let panel = try XCTUnwrap(controller.dependencyInspectorPanel)
        let browser = try XCTUnwrap(controller.dependencyBrowser)
        XCTAssertTrue(panel.isVisible); XCTAssertEqual(browser.root, holeNode)
        browser.setDirection(.inputs)
        let holeInputs = try XCTUnwrap(browser.trace?.entries)
        XCTAssertEqual(holeInputs.first { $0.node.id == extrudeNode }?.distance, 1)
        XCTAssertEqual(holeInputs.first { $0.node.id == outlineNode }?.distance, 2)
        XCTAssertGreaterThan(holeInputs.first { $0.node.id == blankWidth }?.distance ?? 0, 2)

        browser.select(extrudeNode)
        XCTAssertEqual(browser.root, extrudeNode)
        XCTAssertEqual(browser.trace?.entries.first { $0.node.id == outlineNode }?.distance, 1)
        browser.select(outlineNode)
        XCTAssertEqual(browser.trace?.entries.first { $0.node.id == plateWidth }?.distance, 1)
        browser.select(plateWidth)
        XCTAssertEqual(browser.trace?.entries.first { $0.node.id == blankWidth }?.distance, 1)
        browser.select(blankWidth)
        browser.setDirection(.outputs)
        let widthOutputs = try XCTUnwrap(browser.trace?.entries)
        XCTAssertEqual(widthOutputs.first { $0.node.id == plateWidth }?.distance, 1)
        XCTAssertEqual(widthOutputs.first { $0.node.id == outlineNode }?.distance, 2)
        XCTAssertEqual(widthOutputs.first { $0.node.id == extrudeNode }?.distance, 3)
        let stockPath = try XCTUnwrap(widthOutputs.first { $0.node.id == extrudeNode })
        XCTAssertEqual(browser.path(to: stockPath), "blank_width → plate_width → Plate Outline → Plate Extrude")
        XCTAssertNotNil(widthOutputs.first { $0.node.id == holeNode })
        XCTAssertNotNil(widthOutputs.first { $0.node.id == bodyNode })
        browser.goBack()
        XCTAssertEqual(browser.root, plateWidth)
        browser.goForward()
        XCTAssertEqual(browser.root, blankWidth)

        browser.select(bodyNode)
        browser.setDirection(.inputs)
        XCTAssertEqual(browser.trace?.entries.first { $0.node.id == holeNode }?.distance, 1)
        XCTAssertEqual(browser.trace?.entries.first { $0.node.id == extrudeNode }?.distance, 2)
        XCTAssertEqual(document.selectedFeature, hole.id); XCTAssertEqual(document.part.package.manifest, original)
        XCTAssertFalse(document.canUndo); XCTAssertFalse(document.canRedo)
        XCTAssertFalse(document.dirty)
        let afterBrowsing = try document.firstBody()
        XCTAssertEqual(afterBrowsing.version, body.version)
        XCTAssertTrue(afterBrowsing.scene.solid === body.scene.solid, "Read-only dependency navigation should reuse the exact OCCT shape.")
        assertSolid(afterBrowsing.scene.properties, volume: drilledVolume, min: minimum, max: maximum)

        document.toggleSuppressed()
        await document.waitUntilIdle()
        XCTAssertNil(document.error); XCTAssertEqual(document.part.states[hole.id], .suppressed)
        XCTAssertEqual(browser.root, bodyNode)
        try await waitUntil { browser.trace?.entries.first { $0.node.id == extrudeNode }?.distance == 1 }
        XCTAssertEqual(browser.trace?.entries.first { $0.node.id == extrudeNode }?.distance, 1)
        XCTAssertNil(browser.trace?.entries.first { $0.node.id == holeNode })
        let suppressed = try document.firstBody()
        XCTAssertEqual(suppressed.id, body.id)
        assertSolid(suppressed.scene.properties, volume: 20_000, min: minimum, max: maximum)

        browser.select(extrudeNode)
        browser.setDirection(.outputs)
        XCTAssertEqual(browser.trace?.entries.first { $0.node.id == holeNode }?.node.status, .suppressed)
        document.undo()
        XCTAssertFalse(document.canUndo); XCTAssertTrue(document.canRedo)
        try await waitUntil { browser.trace?.entries.first { $0.node.id == holeNode }?.node.status == .available }
        XCTAssertEqual(browser.trace?.entries.first { $0.node.id == holeNode }?.node.status, .available)
        assertSolid(try document.firstBody().scene.properties, volume: drilledVolume, min: minimum, max: maximum)

        panel.close()
        XCTAssertNil(controller.dependencyInspectorPanel); XCTAssertNil(controller.dependencyBrowser)

        let beforeSketchInspection = document.part.package.manifest
        document.editFeature(outline.id)
        let sketch = try XCTUnwrap(document.sketch)
        let selected = try XCTUnwrap(sketch.draft.entities.first).wholeReference
        document.sketchTools.select(selected, additive: false)
        try await openInspector(for: controller, at: window)
        XCTAssertEqual(controller.dependencyBrowser?.root, outlineNode)
        XCTAssertEqual(document.sketch?.id, outline.id); XCTAssertEqual(document.sketch?.draft, sketch.draft)
        XCTAssertEqual(document.sketchTools.selection, [selected])
        XCTAssertEqual(document.part.package.manifest, beforeSketchInspection)
        controller.dependencyInspectorPanel?.close()
        document.cancelEditing()
    }

    @MainActor func testCommandSearchHoldsTheInspectorRequestUntilItsSheetCloses() async throws {
        let (history, _, extrusion) = try await makeStockHistory(thickness: 4)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        document.selectFeature(extrusion.id)
        document.commandSearch = true
        CommandSearch.Command.dependencyInspector.run(in: document)
        XCTAssertFalse(document.commandSearch)
        XCTAssertNil(document.dependencyInspectorRequest, "The search sheet still covers the document window.")
        let request = try XCTUnwrap(document.takeDependencyInspectorRequest())
        XCTAssertEqual(request.root, .feature(extrusion.id)); XCTAssertEqual(request.direction, .inputs)
        XCTAssertNil(document.takeDependencyInspectorRequest())
        document.requestDependencyInspector(request.root, direction: request.direction)
        XCTAssertEqual(document.dependencyInspectorRequest?.root, request.root)
    }

    @MainActor private func invokeMenuItem(_ item: String, in menu: String) throws {
        let nativeMenu = try XCTUnwrap(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == menu })
        let command = try XCTUnwrap(nativeMenu.item(withTitle: item))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(command.action), to: command.target, from: command))
    }

    @MainActor private func openInspector(for controller: DocumentWindow, at window: NSWindow) async throws {
        window.makeMain()
        window.makeKeyAndOrderFront(nil)
        await Task.yield()
        try invokeMenuItem("Dependency Inspector…", in: "Model")
        if controller.dependencyInspectorPanel == nil {
            // A hosted test without a display cannot always make its document window key or main.
            XCTAssertFalse(NSApp.keyWindow === window || NSApp.mainWindow === window,
                           "The native Model menu should open the inspector for its front document.")
            controller.sceneDocument.requestDependencyInspector()
        }
    }
}
