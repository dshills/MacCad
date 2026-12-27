import XCTest
import MacCadCore
import MacCadPersistence
import MacCadSketch
@testable import MacCad

final class ScriptRuntimeTests: XCTestCase {
    // SCR-01, SCR-02, SCR-03. Rebuilding cannot erase unrelated manual history.
    @MainActor func testRegenerationAndStalePreview() async throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        doc.beginSketch(plane: .xy)
        doc.editSketch { try $0.rectangle(.zero, Point2(12, 18)) }
        doc.finishSketch()
        try await waitUntil { !doc.editing }
        let original = try XCTUnwrap(doc.part.package.manifest.features.first)
        let studio = ScriptStudio(document: doc)
        await studio.preview(images: false)
        XCTAssertTrue(studio.canApply, studio.status)
        studio.values = ["width":200]
        XCTAssertThrowsError(try studio.apply())
        await studio.preview(images: false)
        XCTAssertTrue(studio.canApply, studio.status)
        try studio.apply()
        let first = doc.part.package.manifest
        XCTAssertEqual(first.features.first, original)
        let recipe = try XCTUnwrap(first.scriptRecipe)
        let second = ScriptStudio(document: doc)
        XCTAssertFalse(second.previewOnOpen)
        XCTAssertEqual(second.values["width"], 200)
        second.values = ["width":220]
        await second.preview(images: false)
        XCTAssertTrue(second.canApply, second.status)
        try second.apply()
        XCTAssertEqual(doc.part.package.manifest.features.first, original)
        XCTAssertEqual(doc.part.package.manifest.scriptRecipe?.bodyIDs, recipe.bodyIDs)
        XCTAssertEqual(doc.part.package.manifest.features.count, first.features.count)
        await studio.preview(images: false)
        doc.undo()
        XCTAssertThrowsError(try studio.apply())
        XCTAssertEqual(doc.part.package.manifest.scriptRecipe, recipe)
    }

    // SCR-04. Record real editor commands including the nested extrusion distance.
    @MainActor func testRecordedPythonChangesExtrusion() async throws {
        let doc = try makeDocument(), target = try makeDocument()
        defer { doc.cancelOperations(); target.cancelOperations() }
        let recorder = ScriptStudio(document: doc)
        try recorder.startRecording()
        doc.beginSketch(plane: .xy)
        doc.editSketch { try $0.rectangle(.zero, Point2(30, 20)) }
        doc.finishSketch()
        try await waitUntil { !doc.editing }
        doc.beginCommand(.extrude)
        await doc.applyCommand { $0.amount = "4" }
        let body = try doc.firstBody()
        doc.setBodyAppearance(.aluminum, for: body.id)
        try recorder.stopRecording()
        XCTAssertTrue(recorder.source.contains("distance_2"))
        let studio = ScriptStudio(document: target)
        studio.source = recorder.source
        studio.values = ["distance_2":7]
        await studio.preview(images: false)
        XCTAssertTrue(studio.canApply, studio.status)
        try studio.apply()
        let result = try target.firstBody()
        XCTAssertEqual(result.scene.properties.volume, 4200, accuracy: 1e-5)
        XCTAssertEqual(target.bodyAppearance(for: result.id), .aluminum)
        target.undo()
        XCTAssertTrue(target.part.active.isEmpty)
    }

    // SCR-05. Bad input must not abort the batch or overwrite earlier output.
    @MainActor func testBatchAndLocalTools() async throws {
        let doc = try makeDocument(), root = try temporaryFolder()
        defer { doc.cancelOperations() }
        let studio = ScriptStudio(document: doc)
        let tool = UUID().uuidString
        try studio.install(tool, replace: false)
        defer { try? studio.remove(tool) }
        XCTAssertThrowsError(try studio.install(tool, replace: false))
        XCTAssertThrowsError(try studio.remove("Fabrica"))
        try studio.load(tool)
        await studio.preview(images: false)
        XCTAssertTrue(studio.canApply, studio.status)
        try studio.apply()
        let file = root.appendingPathComponent("Plate.maccad")
        _ = try await NativePackage.save(doc.part.package, to: file)
        await studio.batch(files: [root.appendingPathComponent("Missing.maccad"), file], destination: root, formats: ScriptBatch.formats)
        XCTAssertEqual(studio.rows.map(\.success), [false, true], studio.automationResult)
        let row = try XCTUnwrap(studio.rows.last)
        XCTAssertEqual(row.outputs.count, 5)
        for output in row.outputs { XCTAssertFalse(try Data(contentsOf: URL(fileURLWithPath: output)).isEmpty) }
        await studio.batch(files: [file], destination: root, formats: ["report"])
        XCTAssertNotEqual(studio.rows.first?.outputs.first, row.outputs.last)
        let saved = try await NativePackage.open(file)
        XCTAssertEqual(saved.manifest.scriptRecipe, doc.part.package.manifest.scriptRecipe)
    }

    // SCR-06. Breakpoints and failed runs invalidate previous review IDs.
    @MainActor func testMCPRequiresCompletedPreview() async throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        let api = MacCadMCP(application: Application())
        func call(_ action: String, _ args: MacCadMCP.Object = [:]) async throws -> MacCadMCP.Object {
            var values = args
            values["revision"] = doc.part.package.manifest.revision
            values["action"] = action
            return try await api.scriptStudio(.init(values: values), in: doc).0
        }
        let first = try await call("preview")
        let paths = try XCTUnwrap(first["interpreters"] as? [String])
        XCTAssertTrue(paths.contains(try XCTUnwrap(first["python"] as? String)))
        XCTAssertNotNil(first["pythonVersion"])
        do {
            _ = try await call("interpreter", ["python":"/tmp/executable"])
            XCTFail("A client can choose only a discovered Python installation")
        } catch {}
        let old = try XCTUnwrap(first["reviewID"] as? String, "\(first)")
        let stop = try await call("preview", ["stopLine":4])
        XCTAssertNil(stop["reviewID"])
        XCTAssertEqual(stop["stoppedLine"] as? Int, 4)
        let failed = try await call("preview", ["source":"from maccad import *\nimport os"])
        XCTAssertEqual(failed["errorLine"] as? Int, 2)
        do { _ = try await call("apply", ["reviewID":old]); XCTFail("Stale apply") } catch {}
        XCTAssertTrue(doc.part.active.isEmpty)
        _ = try await call("load", ["name":"Mounting plate"])
        let result = try await call("study", ["driver":"width", "samples":[130, 170, 500]])
        let samples = try XCTUnwrap(result["samples"] as? [MacCadMCP.Object])
        XCTAssertEqual(samples.compactMap { $0["valid"] as? Bool }, [true,true,false])
        let next = try await call("preview")
        _ = try await call("apply", ["reviewID":try XCTUnwrap(next["reviewID"])])
        XCTAssertEqual(doc.part.active.count, 1)
        let edit = try await call("preview", ["source":"from maccad import *\nfinish_body('Plate','brass')"])
        XCTAssertEqual(edit["canApply"] as? Bool, true, "\(edit)")
    }
}
