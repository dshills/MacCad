import AppKit
import MacCadSketch
import XCTest
@testable import MacCad
@testable import MacCadCore

final class PartTemplateTests: XCTestCase {
    @MainActor func testParametricBoxStartsFreshAndEditsIndependently() async throws {
        let first = try makeDocument(), second = try makeDocument()
        defer { first.cancelOperations(); second.cancelOperations() }
        await first.openTemplate(.parametricBox).value
        await second.openTemplate(.parametricBox).value
        let original = first.part.package.manifest
        let fresh = second.part.package.manifest
        XCTAssertNil(first.error)
        XCTAssertNil(second.error)
        XCTAssertNil(first.url)
        XCTAssertNil(second.url)
        XCTAssertTrue(first.dirty)
        XCTAssertTrue(second.dirty)
        XCTAssertFalse(first.canUndo)
        XCTAssertFalse(second.canUndo)
        XCTAssertNotEqual(original.documentId, fresh.documentId)
        XCTAssertTrue(Set(original.features.map(\.id)).isDisjoint(with: fresh.features.map(\.id)))
        XCTAssertTrue(Set(original.bodies.map(\.id)).isDisjoint(with: fresh.bodies.map(\.id)))
        let firstSketch = try XCTUnwrap(first.part.sketches.values.first)
        let secondSketch = try XCTUnwrap(second.part.sketches.values.first)
        XCTAssertTrue(Set(firstSketch.solution.sketch.entities.map(\.id)).isDisjoint(with: secondSketch.solution.sketch.entities.map(\.id)))
        XCTAssertEqual(first.documentParameters.map(\.name), ["width", "height", "depth"])
        let body = try first.firstBody()
        assertSolid(body.scene.properties, volume: 80_000, min: SIMD3(-40, -25, 0), max: SIMD3(40, 25, 20))

        let proposal = try parameterEdit(first, changes: ["width": "100 mm", "depth": "width / 4"])
        first.beginParameterEditing()
        await first.previewParametersAndWait(proposal)
        XCTAssertTrue(first.canApplyParameterPreview(proposal), first.error ?? "")
        let displayed = try XCTUnwrap(first.visibleGeometry.first)
        XCTAssertEqual(displayed.id, body.id)
        assertSolid(displayed.scene.properties, volume: 125_000,
                    min: SIMD3(-50, -25, 0), max: SIMD3(50, 25, 25))
        first.applyParameterPreview(proposal)
        XCTAssertEqual(try first.firstBody().id, body.id)
        XCTAssertEqual(second.part.package.manifest, fresh)
        assertSolid(try second.firstBody().scene.properties, volume: 80_000)
        first.undo()
        assertSolid(try first.firstBody().scene.properties, volume: 80_000)
        XCTAssertFalse(first.canUndo)
        first.redo()
        assertSolid(try first.firstBody().scene.properties, volume: 125_000)
    }

    @MainActor func testNativeFileMenuCreatesEditableMountingPlateWithLiveDrawingCallouts() async throws {
        let application = try XCTUnwrap(NSApp.delegate as? Application)
        let file = try XCTUnwrap(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "File" })
        let submenu = try XCTUnwrap(file.item(withTitle: "New from Template")?.submenu)
        XCTAssertEqual(submenu.items.map(\.title), ["Parametric Box", "Mounting Plate"])

        func choose(_ item: NSMenuItem) throws -> DocumentWindow {
            let openWindows = Set(application.mcpWindows.map(\.automationID))
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
            let opened = application.mcpWindows.filter { !openWindows.contains($0.automationID) }
            XCTAssertEqual(opened.count, 1)
            return try XCTUnwrap(opened.first)
        }

        let blank = try choose(XCTUnwrap(file.item(withTitle: "New")))
        defer { blank.window?.close() }
        XCTAssertTrue(blank.sceneDocument.part.package.manifest.features.isEmpty)
        XCTAssertTrue(blank.sceneDocument.documentParameters.isEmpty)
        XCTAssertFalse(blank.sceneDocument.dirty)

        let plate = try choose(XCTUnwrap(submenu.item(withTitle: "Mounting Plate")))
        defer { plate.window?.close() }
        let document = plate.sceneDocument
        await document.waitUntilIdle()
        XCTAssertNil(document.error)
        XCTAssertEqual(plate.window?.title, "Untitled Mounting Plate — MacCad")
        XCTAssertNil(document.url)
        XCTAssertTrue(document.dirty)
        XCTAssertFalse(document.canUndo)
        XCTAssertEqual(document.documentParameters.map(\.name),
                       ["plate_width", "plate_height", "plate_thickness", "hole_diameter", "hole_offset_x", "hole_offset_y"])
        let baseline = document.part.package.manifest
        let body = try document.firstBody()
        XCTAssertEqual(document.part.package.manifest.bodies.first?.name, "Mounting Plate")
        try assertPlate(in: document.part, width: 80, depth: 5, insetX: 10, diameter: 3.2)

        let proposal = try parameterEdit(document, changes: [
            "plate_width": "100 mm", "plate_thickness": "6 mm", "hole_diameter": "4 mm", "hole_offset_x": "15 mm"
        ])
        document.beginParameterEditing()
        await document.previewParametersAndWait(proposal)
        XCTAssertTrue(document.canApplyParameterPreview(proposal), document.error ?? "")
        XCTAssertEqual(document.part.package.manifest, baseline)
        let candidate = try XCTUnwrap(document.preview?.result)
        try assertPlate(in: candidate, width: 100, depth: 6, insetX: 15, diameter: 4)

        document.applyParameterPreview(proposal)
        XCTAssertEqual(try document.firstBody().id, body.id)
        XCTAssertEqual(document.part.package.manifest.features.map(\.id), baseline.features.map(\.id))
        document.undo()
        try assertPlate(in: document.part, width: 80, depth: 5, insetX: 10, diameter: 3.2)
        XCTAssertFalse(document.canUndo)
        document.redo()
        try assertPlate(in: document.part, width: 100, depth: 6, insetX: 15, diameter: 4)

        let saved = try await saveAndReopenDocument(document, named: "Mounting Plate.maccad")
        defer { saved.document.cancelOperations() }
        let reopened = try saved.document.firstBody()
        try assertPlate(in: saved.document.part, width: 100, depth: 6, insetX: 15, diameter: 4)
        XCTAssertEqual(reopened.id, body.id)
        XCTAssertEqual(saved.document.documentParameters, document.documentParameters)
        let sheet = try await ShopDrawingSheet.prepare(for: reopened, sectionPosition: .fraction(0.5),
                                                       in: saved.document.part, geometry: saved.document.geometry)
        let callout = try XCTUnwrap(sheet.holes.first)
        XCTAssertEqual(callout.centers.count, 4)
        XCTAssertNil(callout.issue)
        XCTAssertEqual(callout.entranceRadius, 2, accuracy: 1e-8)
        XCTAssertEqual(sheet.visibleEntries[.top]?.count, 4)
    }

    @MainActor private func parameterEdit(_ document: SceneDocument, changes: [String: String]) throws -> PartManifest {
        var manifest = document.part.package.manifest
        manifest.setParameters(try document.documentParameters.map { parameter in
            guard let replacement = changes[parameter.name] else { return parameter }
            return .init(name: parameter.name, kind: parameter.kind, formula: try ParameterFormula(replacement, unit: .mm))
        })
        return manifest
    }

    private func assertPlate(in part: PartEvaluation, width: Double, depth: Double, insetX: Double, diameter: Double,
                             file: StaticString = #filePath, line: UInt = #line) throws {
        for feature in part.package.manifest.features {
            XCTAssertEqual(part.states[feature.id], .valid, file: file, line: line)
        }
        XCTAssertEqual(part.bodies.count, 1, file: file, line: line)
        let body = try firstBody(in: part, file: file, line: line), radius = diameter / 2
        assertSolid(body.scene.properties, volume: (width * 50 - 4 * .pi * radius * radius) * depth,
                    min: SIMD3(-width / 2, -25, 0), max: SIMD3(width / 2, 25, depth), file: file, line: line)
        let x = width / 2 - insetX
        let centers = [Point2(-x, -15), Point2(x, -15), Point2(x, 15), Point2(-x, 15)]
        for height in [0, depth] {
            let rims = try centers.map { try body.holeRim(center: $0, height: height, radius: radius, file: file, line: line) }
            XCTAssertEqual(Set(rims).count, 4, file: file, line: line)
        }
    }
}
