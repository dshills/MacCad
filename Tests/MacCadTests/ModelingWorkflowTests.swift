import AppKit
import MacCadCore
import MacCadSketch
import XCTest
@testable import MacCad

final class ModelingWorkflowTests: XCTestCase {
    @MainActor func testRecordsNativeSketchAndFeatureAndReplaysWithDifferentThickness() async throws {
        let source = try makeDocument()
        try source.startWorkflowRecording()
        source.beginSketch(plane: .xy)
        source.editSketch { try $0.rectangle(.zero, Point2(30, 20)) }
        source.finishSketch()
        try await waitUntil { !source.editing }
        source.orient(.top, animated: false)
        source.beginCommand(.extrude)
        await source.applyCommand { $0.amount = "4" }
        let nativeBody = try source.firstBody()
        source.setBodyAppearance(.aluminum, for: nativeBody.id)
        let steps = try source.stopWorkflowRecording()
        XCTAssertEqual(steps.count, 3)
        XCTAssertNil(source.workflowRecordingIssue)
        var workflow = try ModelingWorkflow(name: "Stock", steps: steps)
        try workflow.parameterize(step: 1, path: ["feature", "parameters", "distance"], name: "thickness")

        let destination = try makeDocument()
        let automation = MacCadMCP(application: Application())
        let plan = try workflow.plan(values: ["thickness": 7])
        try automation.beginPlan(plan, in: destination, revision: 0)
        try await waitUntil { destination.modelingPlan?.phase != .preparing }
        XCTAssertEqual(destination.modelingPlan?.phase, .ready, destination.modelingPlan?.issue ?? "")
        XCTAssertTrue(destination.part.package.manifest.features.isEmpty)
        let proposed = try XCTUnwrap(destination.visibleGeometry.first)
        XCTAssertNotEqual(proposed.id, nativeBody.id)
        XCTAssertEqual(proposed.scene.properties.volume, 4_200, accuracy: 1e-6)
        destination.keepChange()
        XCTAssertEqual(destination.bodyAppearance(for: proposed.id), .aluminum)
        XCTAssertEqual(destination.part.package.manifest.features.count, 2)
        destination.undo()
        XCTAssertTrue(destination.part.bodies.isEmpty)
        destination.redo()
        XCTAssertEqual(try destination.firstBody().id, proposed.id)
        await assertDiscardRecovery(source)
        await assertDiscardRecovery(destination)
    }

    @MainActor func testFinishPaletteIncludesEachPresetOnceAndRendersColorSwatches() throws {
        let choices = BodyFinishPalette.families.flatMap(\.presets)
        XCTAssertEqual(Set(choices), Set(BodyAppearancePreset.allCases).subtracting([.default]))
        XCTAssertEqual(choices.count, Set(choices).count)
        func sample(_ preset: BodyAppearancePreset) throws -> NSColor {
            let image = try XCTUnwrap(BodyFinishPalette.swatch(for: preset))
            XCTAssertFalse(image.isTemplate)
            let rendered = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
            let pixels = NSBitmapImageRep(cgImage: rendered)
            let center = pixels.colorAt(x: pixels.pixelsWide / 2, y: pixels.pixelsHigh / 2)
            return try XCTUnwrap(center?.usingColorSpace(.sRGB))
        }
        let red = try sample(.anodizedRed)
        XCTAssertGreaterThan(red.redComponent, red.blueComponent)
        let blue = try sample(.custom(.init(hex: "#0866DD", metallic: 0.9, roughness: 0.2)))
        XCTAssertGreaterThan(blue.blueComponent, blue.redComponent)
    }

    @MainActor func testFilteredFinishRecordsOneStepAndRestoresDifferentMaterials() async throws {
        let history = makeHistory()
        let sketch = try Feature.rectSketch(.zero, Point2(20, 12))
        let other = try Feature.rectSketch(Point2(40, 0), Point2(70, 12))
        try await append([sketch, .extrude(sketch.id, distance: 8), other, .extrude(other.id, distance: 4)], to: history)
        let a = try XCTUnwrap(history.current.bodies.first), b = try XCTUnwrap(history.current.bodies.last)
        XCTAssertNotEqual(a.id, b.id)
        XCTAssertTrue(try history.setBodyAppearance(.steel, for: a.id))
        XCTAssertFalse(try history.setBodyAppearance(.brass, for: [a.id, CADID()]))
        let doc = try await saveAndOpenDocument(history)
        func commonFinish(_ ids: Set<CADID>) -> BodyAppearancePreset? {
            let records = Dictionary(uniqueKeysWithValues: doc.part.package.manifest.bodies.map { ($0.id, $0) })
            return BodyFinishPalette.commonFinish(in: ids, records: records)
        }
        XCTAssertNil(commonFinish([a.id, b.id]))
        XCTAssertEqual(commonFinish([a.id]), .steel)
        let gold = BodyAppearancePreset.custom(try BodyFinish(hex: "#FFA811", metallic: 0.9, roughness: 0.27))
        try doc.startWorkflowRecording()
        doc.setBodyAppearance(gold, for: [a.id, b.id])
        let steps = try doc.stopWorkflowRecording()
        XCTAssertEqual(steps.count, 1)
        XCTAssertEqual(doc.customFinishSamples.count, 1)
        XCTAssertEqual(commonFinish([a.id, b.id]), gold)
        XCTAssertEqual(doc.bodyAppearance(for: a.id), gold)
        XCTAssertEqual(doc.bodyAppearance(for: b.id), gold)
        doc.undo()
        XCTAssertNil(commonFinish([a.id, b.id]))
        XCTAssertEqual(doc.bodyAppearance(for: a.id), .steel)
        XCTAssertEqual(doc.bodyAppearance(for: b.id), .default)
        let workflow = try ModelingWorkflow(name: "Gold finish", steps: steps)
        let automation = MacCadMCP(application: Application())
        try automation.beginPlan(workflow.plan(values: [:]), in: doc, revision: doc.part.package.manifest.revision)
        try await waitUntil { doc.modelingPlan?.phase != .preparing }
        XCTAssertEqual(doc.modelingPlan?.phase, .ready, doc.modelingPlan?.issue ?? "")
        doc.keepChange()
        XCTAssertEqual(doc.bodyAppearance(for: a.id), gold)
        XCTAssertEqual(doc.bodyAppearance(for: b.id), gold)
        await assertDiscardRecovery(doc)
    }

    @MainActor func testWorkflowLibraryReopensImportsNewIdentityAndPreservesDamagedFile() throws {
        let root = try temporaryFolder()
        let file = root.appendingPathComponent("Workflows-v1.json")
        let export = root.appendingPathComponent("Units.json")
        let workflow = try ModelingWorkflow(name: "Units", steps: [
            ["command": "maccad_set_units", "arguments": ["unit": "in"]]
        ])
        let store = ModelingWorkflowLibrary(file: file)
        let stale = ModelingWorkflowLibrary(file: file)
        try store.save(workflow)
        let saved = try Data(contentsOf: file)
        try stale.save(workflow)
        XCTAssertNotNil(stale.storageIssue)
        XCTAssertEqual(try Data(contentsOf: file), saved)
        XCTAssertThrowsError(try store.save(workflow))
        try workflow.encoded().write(to: export)
        let imported = try store.importWorkflow(from: export)
        XCTAssertNotEqual(imported.id, workflow.id)
        XCTAssertEqual(ModelingWorkflowLibrary(file: file).workflows.map(\.id), [workflow.id, imported.id])
        let invalid = Data("Unrecognized workflow library".utf8)
        try invalid.write(to: file, options: .atomic)
        let damaged = ModelingWorkflowLibrary(file: file)
        XCTAssertNotNil(damaged.storageIssue)
        try damaged.save(workflow)
        XCTAssertEqual(damaged.workflows.map(\.id), [workflow.id])
        XCTAssertEqual(try Data(contentsOf: file), invalid)
    }

    func testTypedDefaultsAndReferencesAreValidatedWhenLoading() throws {
        let steps: [ModelingWorkflow.Object] = [
            ["command": "maccad_create_sketch", "as": "stock",
             "arguments": ["plane": "XY", "shape": "rectangle", "width": 30, "height": 20]],
            ["command": "maccad_extrude", "arguments": ["sketch": "$stock", "distance": 4]],
        ]
        var workflow = try ModelingWorkflow(name: "Stock", steps: steps)
        try workflow.parameterize(step: 1, path: ["distance"], name: "thickness")
        XCTAssertEqual(workflow.variables.first?.type, .number)
        XCTAssertThrowsError(try workflow.plan(values: ["thickness": true]))
        XCTAssertThrowsError(try workflow.plan(values: ["unknown": 4]))
        let reopened = try ModelingWorkflow(object: ModelingWorkflow.decodeObject(workflow.encoded()))
        XCTAssertEqual(try reopened.plan(values: ["thickness": 9]).steps[1].arguments["distance"] as? Int, 9)
        XCTAssertEqual(try reopened.plan(values: [:]).steps[1].arguments["distance"] as? Int, 4)
        XCTAssertThrowsError(try ModelingWorkflow(name: "Forward", steps: [
            ["command": "maccad_extrude", "arguments": ["sketch": ["$result": ["step": 1, "path": ["id"]]], "distance": 4]],
            steps[0]
        ]))
        XCTAssertThrowsError(try ModelingWorkflow(name: "External action", steps: [
            ["command": "maccad_export_model", "arguments": ["path": "external.step"]]
        ]))
    }

    @MainActor func testUndoStopsRecordingAndReplacingDocumentDiscardsTheDraft() async throws {
        let document = try makeDocument()
        try document.startWorkflowRecording()
        document.setUnits(.inch)
        try await waitUntil { !document.editing && document.workflowRecording?.steps.count == 1 }
        document.undo()
        XCTAssertNil(document.workflowRecording)
        XCTAssertEqual(document.workflowDraft.count, 1)
        XCTAssertNotNil(document.workflowRecordingIssue)
        XCTAssertThrowsError(try document.startWorkflowRecording())

        let replacement = makeHistory()
        await document.openCopy(replacement.current.package).value
        XCTAssertTrue(document.workflowDraft.isEmpty)
        XCTAssertNil(document.workflowRecordingIssue)
        XCTAssertNoThrow(try document.startWorkflowRecording())
        document.discardWorkflowRecording()
        await assertDiscardRecovery(document)
    }
}
